#!/usr/bin/env node
// agent-queue-web — the later queue's web app, for the owner on this Mac: serves the built app in web/dist and its API.
//
//   agent-queue-web.mjs    serves http://127.0.0.1:$AQ_WEB_PORT (default 8796)
//
//   GET  /api/jobs                  `later list` as {generated_at, jobs: [...]}, the shape of the MCP door's list_jobs
//   GET  /api/log?job=<name>        the last 64 KiB of that job's output, $AGENT_QUEUE_DIR/logs/<name>.log
//   GET  /api/activity?limit=<n>    the last n (default 500, at most 5000) events of activity.jsonl, oldest first
//   GET  /api/reports               the saved status reports in reports/, newest first; /api/reports/<name> is one
//   GET  /api/worktrees             the worktrees under ~/dev/worktrees, as <repo>/<slug>, for the queue form
//   POST /api/jobs                  queue a job: `later` with the fields of the JSON body (see QUEUE_FIELDS)
//   POST /api/jobs/<name>/move      {at}: `later move`
//   POST /api/jobs/<name>/cancel    {chain}: `later cancel`
//   GET  anything else              a file of web/dist, or index.html for an app route
//
// It listens on 127.0.0.1 only and answers only a Host of 127.0.0.1 or localhost on its port, so another site cannot
// read the queue through DNS rebinding. A POST must carry an Origin of that same host (or one in AQ_WEB_ORIGINS, for the
// Vite dev server) and a JSON body, so another site cannot queue, move or cancel through the owner's browser.
// It runs `later` as a local caller: the same rights as the owner's shell, and the checks `later` itself makes.
// Env: AQ_WEB_PORT, AGENT_QUEUE_DIR, AQ_ROOT (the worktrees root), AQ_WEB_DIST (default web/dist beside bin/),
// AQ_WEB_ORIGINS (comma-separated extra origins for POST); LATER (the later script, default bin/later beside this file).
import { execFile } from 'node:child_process';
import fs from 'node:fs/promises';
import http from 'node:http';
import os from 'node:os';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const HERE = path.dirname(fileURLToPath(import.meta.url));
const PORT = Number(process.env.AQ_WEB_PORT || 8796);
const LATER = process.env.LATER || path.join(HERE, 'later');
const Q = process.env.AGENT_QUEUE_DIR || path.join(os.homedir(), '.agent-queue');
const ROOT = process.env.AQ_ROOT || path.join(os.homedir(), 'dev', 'worktrees');
const DIST = path.resolve(process.env.AQ_WEB_DIST || path.join(HERE, '..', 'web', 'dist'));
const LOG_TAIL = 64 * 1024;
const ACTIVITY_TAIL = 2 * 1024 * 1024;
const MAX_BODY = 64 * 1024;
const HOSTS = [`127.0.0.1:${PORT}`, `localhost:${PORT}`];
const ORIGINS = [...HOSTS.map((h) => `http://${h}`), ...(process.env.AQ_WEB_ORIGINS || '').split(',').filter(Boolean)];
// Body field -> later option; each value is one argv word, and the prompt goes after --. No --deploy and no --token.
const QUEUE_FIELDS = {
  at: '--at', cwd: '--cwd', kind: '--kind', run: '--run', only: '--only', repo: '--repo', pr: '--pr', branch: '--branch',
  commit: '--commit', tag: '--tag', message: '--message', depends_on: '--depends-on', budget: '--budget', from: '--from',
};
const MIME = {
  '.html': 'text/html; charset=utf-8', '.js': 'text/javascript', '.css': 'text/css', '.svg': 'image/svg+xml',
  '.json': 'application/json', '.png': 'image/png', '.ico': 'image/x-icon', '.woff2': 'font/woff2', '.ttf': 'font/ttf',
};

const stamp = (d = new Date()) => {
  const p = (n) => String(n).padStart(2, '0');
  return `${d.getFullYear()}-${p(d.getMonth() + 1)}-${p(d.getDate())}T${p(d.getHours())}:${p(d.getMinutes())}:${p(d.getSeconds())}`;
};

function send(res, code, type, body) {
  res.writeHead(code, { 'content-type': type, 'cache-control': 'no-store', 'x-content-type-options': 'nosniff' });
  res.end(body);
}
const json = (res, code, o) => send(res, code, 'application/json', JSON.stringify(o));

// The last n bytes of a file, with how big it is.
async function tail(file, n) {
  const fh = await fs.open(file);
  try {
    const { size } = await fh.stat(), k = Math.min(size, n), buf = Buffer.alloc(k);
    await fh.read(buf, 0, k, size - k);
    return { size, text: buf.toString('utf8') };
  } finally {
    await fh.close();
  }
}

// A job name has no slash, so the path cannot leave logs/.
async function sendLog(res, job) {
  if (!/^[\w.-]+\.job$/.test(job || '')) return send(res, 400, 'text/plain', 'bad job name\n');
  try {
    const { size, text } = await tail(path.join(Q, 'logs', job.slice(0, -4) + '.log'), LOG_TAIL);
    send(res, 200, 'text/plain; charset=utf-8', (size > LOG_TAIL ? `[earlier output cut: showing the last ${LOG_TAIL} of ${size} bytes]\n` : '') + text);
  } catch (e) {
    send(res, e.code === 'ENOENT' ? 404 : 500, 'text/plain', e.code === 'ENOENT' ? 'no log\n' : `cannot read the log: ${e.message}\n`);
  }
}

async function sendActivity(res, limit) {
  const n = Math.min(Math.max(Number(limit) || 500, 1), 5000);
  let lines;
  try {
    const { size, text } = await tail(path.join(Q, 'activity.jsonl'), ACTIVITY_TAIL);
    lines = text.split('\n');
    if (size > ACTIVITY_TAIL) lines.shift(); // the first line was cut
  } catch (e) {
    if (e.code !== 'ENOENT') return json(res, 500, { error: `cannot read activity.jsonl: ${e.message}` });
    lines = [];
  }
  const events = [];
  for (const l of lines) {
    try { if (l) events.push(JSON.parse(l)); } catch { /* a half-written last line */ }
  }
  json(res, 200, { events: events.slice(-n) });
}

async function sendReports(res, name) {
  const dir = path.join(Q, 'reports');
  if (name !== undefined) {
    if (!/^[\w-]+\.md$/.test(name)) return send(res, 400, 'text/plain', 'bad report name\n');
    try { return send(res, 200, 'text/plain; charset=utf-8', await fs.readFile(path.join(dir, name), 'utf8')); } catch (e) {
      return send(res, e.code === 'ENOENT' ? 404 : 500, 'text/plain', e.code === 'ENOENT' ? 'no report\n' : `${e.message}\n`);
    }
  }
  let names = [];
  try { names = (await fs.readdir(dir)).filter((f) => /^[\w-]+\.md$/.test(f)); } catch { /* no reports yet */ }
  const reports = await Promise.all(names.map(async (f) => {
    const s = await fs.stat(path.join(dir, f));
    return { name: f, size: s.size, modified: stamp(s.mtime) };
  }));
  json(res, 200, { reports: reports.sort((a, b) => b.name.localeCompare(a.name)) });
}

async function sendWorktrees(res) {
  const dirs = async (d) => (await fs.readdir(d, { withFileTypes: true }).catch(() => [])).filter((e) => e.isDirectory() && !e.name.startsWith('.'));
  const out = [];
  for (const repo of await dirs(ROOT)) {
    for (const slug of await dirs(path.join(ROOT, repo.name))) {
      if (await fs.stat(path.join(ROOT, repo.name, slug.name, '.git')).catch(() => null)) out.push(`${repo.name}/${slug.name}`);
    }
  }
  json(res, 200, { root: ROOT, worktrees: out.sort() });
}

// Run later; answers {ok, job, pile} from the path it prints, or a 400 with later's own error line.
function runLater(res, argv) {
  execFile(LATER, argv, { timeout: 30_000 }, (err, out, errOut) => {
    if (err) {
      const line = String(errOut).split('\n').filter((l) => l.startsWith('later: ')).pop();
      return json(res, line ? 400 : 500, { ok: false, error: line ? line.slice(7) : (errOut || err.message).trim() });
    }
    const p = out.trim().split('\n').pop();
    json(res, 200, { ok: true, job: path.basename(p), pile: path.basename(path.dirname(p)) });
  });
}

function queueArgv(b) {
  const argv = [];
  for (const [k, v] of Object.entries(b)) {
    if (k !== 'prompt' && k !== 'review' && !(k in QUEUE_FIELDS)) throw new Error(`unknown field: ${k}`);
    if (k === 'review' ? typeof v !== 'boolean' : typeof v !== 'string') throw new Error(`${k} must be a ${k === 'review' ? 'boolean' : 'string'}`);
  }
  for (const [k, opt] of Object.entries(QUEUE_FIELDS)) if (b[k] !== undefined && b[k] !== '') argv.push(opt, b[k]);
  if (!b.from) argv.push('--from', 'web');
  if (b.review) argv.push('--review');
  if (b.prompt) argv.push('--', b.prompt);
  return argv;
}

async function readBody(req) {
  const chunks = [];
  let size = 0;
  for await (const c of req) {
    if ((size += c.length) > MAX_BODY) throw new Error('body too large');
    chunks.push(c);
  }
  const b = JSON.parse(Buffer.concat(chunks).toString() || '{}');
  if (!b || typeof b !== 'object' || Array.isArray(b)) throw new Error('body must be a JSON object');
  return b;
}

async function post(req, res, pathname) {
  if (!ORIGINS.includes(req.headers.origin)) return json(res, 403, { ok: false, error: 'forbidden origin' });
  if (!String(req.headers['content-type']).startsWith('application/json')) return json(res, 415, { ok: false, error: 'JSON only' });
  let b;
  try { b = await readBody(req); } catch (e) { return json(res, 400, { ok: false, error: e.message }); }
  if (pathname === '/api/jobs') {
    try { return runLater(res, queueArgv(b)); } catch (e) { return json(res, 400, { ok: false, error: e.message }); }
  }
  const m = pathname.match(/^\/api\/jobs\/([^/]+)\/(move|cancel)$/);
  if (!m) return json(res, 404, { ok: false, error: 'not found' });
  const job = decodeURIComponent(m[1]); // later checks the name
  if (m[2] === 'move') {
    if (typeof b.at !== 'string' || !b.at) return json(res, 400, { ok: false, error: 'move needs at' });
    return runLater(res, ['move', job, '--at', b.at]);
  }
  runLater(res, ['cancel', job, ...(b.chain === true ? ['--chain'] : [])]);
}

// A file of the built app; a path with no extension is an app route and gets index.html.
async function sendStatic(res, pathname) {
  let rel;
  try { rel = decodeURIComponent(pathname); } catch { return send(res, 400, 'text/plain', 'bad path\n'); }
  const file = path.join(DIST, path.normalize(rel));
  if (!file.startsWith(DIST + path.sep) && file !== DIST) return send(res, 404, 'text/plain', 'not found\n');
  const ext = path.extname(file);
  const target = ext ? file : path.join(DIST, 'index.html');
  try {
    const body = await fs.readFile(target);
    res.writeHead(200, {
      'content-type': MIME[path.extname(target)] || 'application/octet-stream',
      'x-content-type-options': 'nosniff',
      // Vite fingerprints everything under assets/; index.html must always be fresh.
      'cache-control': rel.startsWith('/assets/') ? 'public, max-age=31536000, immutable' : 'no-store',
    });
    res.end(body);
  } catch (e) {
    if (e.code !== 'ENOENT') return send(res, 500, 'text/plain', `${e.message}\n`);
    if (ext) return send(res, 404, 'text/plain', 'not found\n');
    send(res, 503, 'text/plain', `the web app is not built: run npm --prefix web ci && npm --prefix web run build\n`);
  }
}

http
  .createServer((req, res) => {
    if (!HOSTS.includes(req.headers.host)) return send(res, 403, 'text/plain', 'forbidden host\n');
    const url = new URL(req.url, 'http://x');
    const p = url.pathname;
    if (req.method === 'POST' && p.startsWith('/api/')) return post(req, res, p);
    if (req.method !== 'GET') return send(res, 405, 'text/plain', 'GET, or POST to /api\n');
    if (p === '/api/log') return sendLog(res, url.searchParams.get('job'));
    if (p === '/api/activity') return sendActivity(res, url.searchParams.get('limit'));
    if (p === '/api/reports') return sendReports(res);
    if (p.startsWith('/api/reports/')) return sendReports(res, p.slice('/api/reports/'.length));
    if (p === '/api/worktrees') return sendWorktrees(res);
    if (p === '/api/jobs') {
      return execFile(LATER, ['list'], { timeout: 15_000, maxBuffer: 16 * 1024 * 1024 }, (err, out, errOut) => {
        if (err) return json(res, 500, { error: (errOut || err.message).trim() });
        try {
          json(res, 200, { generated_at: stamp(), jobs: out.split('\n').filter(Boolean).map((l) => JSON.parse(l)) });
        } catch (e) {
          json(res, 500, { error: `later list printed a line that is not JSON: ${e.message}` });
        }
      });
    }
    if (p.startsWith('/api/')) return send(res, 404, 'text/plain', 'not found\n');
    sendStatic(res, p);
  })
  .listen(PORT, '127.0.0.1', () => console.log(`agent-queue-web: http://127.0.0.1:${PORT}`));
