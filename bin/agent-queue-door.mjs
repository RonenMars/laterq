#!/usr/bin/env node
// agent-queue-door — the internet-facing half of the later queue: an MCP server a remote caller reaches through the
// Cloudflare Tunnel, behind an Access application that lets in service tokens and, through Access managed OAuth, its owner.
//
//   agent-queue-door.mjs serve    MCP over streamable HTTP on AQ_DOOR_PORT (default 8790), POST /mcp, JSON answers only
//   agent-queue-door.mjs verify   read an Access JWT on stdin, print its service token Client ID or its email, or exit 1
//
// The door holds no policy and runs no job. It checks the Access JWT on every request, drops queue, move and cancel
// requests in $AQ_DOOR_DIR/requests/ for `later intake` (which checks the JWT again on the Mac and maps the Client ID
// to a policy token), waits for the answer in responses/, and reads list and show from snapshot.json.
// Design: docs/tools/agent-queue.md, "MCP door".
//
// Env: AQ_TEAM_DOMAIN (https://<team>.cloudflareaccess.com), AQ_AUD (the Access application's AUD tag); without both
// every request is refused. AQ_ALLOW: the comma-separated Client IDs and emails the policy names (bin/agent-queue-door
// passes them); a verified caller not on it gets 403, and an empty list refuses everyone. AQ_DOOR_DIR (default /queue, the container's one mount). Test overrides: AQ_JWKS_FILE
// (signing keys from a file instead of the team domain), AQ_DOOR_WAIT_MS (how long to wait for intake).
import crypto from 'node:crypto';
import fs from 'node:fs';
import http from 'node:http';

const TEAM = process.env.AQ_TEAM_DOMAIN || '';
const AUD = process.env.AQ_AUD || '';
const ALLOW = (process.env.AQ_ALLOW || '').split(',');
const DIR = process.env.AQ_DOOR_DIR || '/queue';
const WAIT_MS = Number(process.env.AQ_DOOR_WAIT_MS || 20000);
const MAX_BODY = 256 * 1024;
const MAX_PROMPT = 16 * 1024;
const VERSIONS = ['2025-11-25', '2025-06-18', '2025-03-26'];
const PILES = ['pending', 'inbox', 'running', 'done', 'failed'];

let keys = new Map();
let fetchedAt = 0;
async function loadKeys() {
  // ponytail: refetch at most once a minute, so tokens naming unknown keys cannot make the door hammer the team domain
  if (Date.now() - fetchedAt < 60_000 && keys.size) return;
  fetchedAt = Date.now();
  const jwks = process.env.AQ_JWKS_FILE
    ? JSON.parse(fs.readFileSync(process.env.AQ_JWKS_FILE, 'utf8'))
    : await (await fetch(`${TEAM}/cdn-cgi/access/certs`, { signal: AbortSignal.timeout(10_000) })).json();
  keys = new Map(jwks.keys.filter((k) => k.kty === 'RSA').map((k) => [k.kid, crypto.createPublicKey({ key: k, format: 'jwk' })]));
}

// Who an Access JWT was issued to: a service token's Client ID, or the signed-in person's email; throws for anything else.
export async function verify(jwt) {
  if (!TEAM || !AUD) throw new Error('door has no Access team domain or audience');
  const parts = String(jwt || '').split('.');
  if (parts.length !== 3) throw new Error('malformed token');
  const [h, p, s] = parts;
  const header = JSON.parse(Buffer.from(h, 'base64url'));
  if (header.alg !== 'RS256') throw new Error('token is not RS256');
  if (!keys.has(header.kid)) await loadKeys();
  const key = keys.get(header.kid);
  if (!crypto.verify('RSA-SHA256', Buffer.from(`${h}.${p}`), key, Buffer.from(s, 'base64url'))) throw new Error('bad signature');
  const c = JSON.parse(Buffer.from(p, 'base64url'));
  const now = Date.now() / 1000;
  if (c.iss !== TEAM) throw new Error('token from another team');
  if (!(Array.isArray(c.aud) ? c.aud : [c.aud]).includes(AUD)) throw new Error('token for another application');
  if (!(typeof c.exp === 'number' && c.exp > now)) throw new Error('token expired');
  if (typeof c.nbf === 'number' && c.nbf > now + 60) throw new Error('token not valid yet');
  // A service token's JWT names it in common_name and has an empty sub; a person's has an email instead. A Client ID
  // never holds an @ and an email always does, so intake tells them apart by it.
  if (c.common_name) {
    if (typeof c.common_name !== 'string' || !/^[A-Za-z0-9._-]+$/.test(c.common_name)) throw new Error('bad service token name');
    return c.common_name;
  }
  if (!c.email?.includes?.('@')) throw new Error('no service token or email');
  return c.email;
}

const str = { type: 'string' };
const TOOLS = [
  { name: 'queue_job', description: 'Queue a Claude Code prompt to run unattended on the Mac, inside a worktree under ~/dev/worktrees. Or, with run and no prompt: "push-prs" (with only) pushes a worktree branch and opens its PR; "fork-pr" (with only) does the same through your fork; "merge-pr" (with repo and pr or branch) squash-merges your own PR once CI is green. Single git actions: "commit" (only, message), "amend" (only, message optional), "revert" and "cherry-pick" (only, commit), "sync" (only), "branch" (only, branch), "tag" (only, tag), "close-pr" (repo, pr), "delete-branch" (repo, branch). Your own PR (repo, pr): "edit-pr" and "comment-pr" (also message), "draft-pr", "ready-pr", "reopen-pr", "rerun-ci". "status" (only optional) reports unpushed work and open PRs into the job log on the Mac. The job waits in inbox/ for approval unless the caller\'s token skips review. Answers the job name.',
    inputSchema: { type: 'object', properties: {
      prompt: { ...str, description: 'What the job should do. Required unless run is set.' },
      run: { ...str, enum: ['push-prs', 'fork-pr', 'merge-pr', 'commit', 'amend', 'revert', 'cherry-pick', 'sync', 'branch', 'tag', 'close-pr', 'delete-branch', 'edit-pr', 'comment-pr', 'draft-pr', 'ready-pr', 'reopen-pr', 'rerun-ci', 'status'], description: 'A git script instead of a prompt.' }, only: { ...str, description: 'The worktree as <repo>/<slug> under ~/dev/worktrees; every run but merge-pr, the PR actions and delete-branch; optional for status.' },
      repo: { ...str, description: 'merge-pr, the PR actions, delete-branch: owner/name.' }, pr: { type: ['number', 'string'], description: 'merge-pr and the PR actions: the PR number.' }, branch: { ...str, description: 'merge-pr (instead of pr), branch, delete-branch: the branch.' },
      commit: { ...str, description: 'revert, cherry-pick: the commit sha.' }, tag: { ...str, description: 'tag: the tag name.' }, message: { ...str, description: 'commit, amend, edit-pr: a conventional title, optionally with a body; comment-pr: the comment.' }, cwd: { ...str, description: 'Worktree path under ~/dev/worktrees (prompt jobs).' },
      kind: { ...str, description: 'A job kind such as web-test, instead of cwd.' }, at: { ...str, description: 'HH:MM or YYYY-MM-DDTHH:MM, local time; default now.' },
      depends_on: { ...str, description: 'A job name that must finish first.' }, budget: { type: ['number', 'string'], description: 'Dollars, within the token cap.' },
      review: { type: 'boolean', description: 'Hold the job for approval even if the token skips review.' }, from: { ...str, description: 'A label for who queued it.' } } } },
  { name: 'list_jobs', description: 'List the queue: pending, inbox, running, and jobs that finished in the last day. Prompt text is never shown.',
    inputSchema: { type: 'object', properties: { pile: { type: 'string', enum: PILES } } } },
  { name: 'show_job', description: 'Show one job from the queue by name.', inputSchema: { type: 'object', required: ['job'], properties: { job: str } } },
  { name: 'move_job', description: 'Give one of your queued (pending or inbox) jobs a new due time. Answers its new name.',
    inputSchema: { type: 'object', required: ['job', 'at'], properties: { job: str, at: { ...str, description: 'HH:MM or YYYY-MM-DDTHH:MM' } } } },
  { name: 'cancel_job', description: 'Cancel one of your queued (pending or inbox) jobs; chain also cancels your jobs that depend on it.',
    inputSchema: { type: 'object', required: ['job'], properties: { job: str, chain: { type: 'boolean' } } } },
];

const text = (o, isError = false) => ({ content: [{ type: 'text', text: JSON.stringify(o) }], ...(isError ? { isError } : {}) });
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

function snapshot() {
  try { return JSON.parse(fs.readFileSync(`${DIR}/snapshot.json`, 'utf8')); } catch { return { generated_at: null, jobs: [] }; }
}

// Hand a request to `later intake` and wait for its answer.
async function ask(jwt, op, args) {
  const id = crypto.randomBytes(16).toString('hex');
  const tmp = `${DIR}/requests/.${id}.tmp`;
  fs.writeFileSync(tmp, JSON.stringify({ id, jwt, op, args }), { mode: 0o600 });
  fs.renameSync(tmp, `${DIR}/requests/${id}.json`);   // intake globs *.json, so it never reads a half-written file
  const res = `${DIR}/responses/${id}.json`;
  for (const end = Date.now() + WAIT_MS; Date.now() < end; await sleep(150)) {
    let body;
    try { body = fs.readFileSync(res, 'utf8'); } catch { continue; }
    fs.rmSync(res, { force: true });
    const r = JSON.parse(body);
    return text(r, r.ok !== true);
  }
  return text({ ok: false, error: `not answered in ${WAIT_MS / 1000}s; request ${id} may still be queued later, check list_jobs` }, true);
}

async function callTool(jwt, name, a = {}) {
  const pick = (...ks) => Object.fromEntries(ks.filter((k) => a[k] !== undefined).map((k) => [k, a[k]]));
  switch (name) {
    case 'queue_job':
      // later checks what each run needs.
      if (a.run === undefined && (typeof a.prompt !== 'string' || !a.prompt.trim())) return text({ ok: false, error: 'prompt is required' }, true);
      if (a.prompt?.length > MAX_PROMPT) return text({ ok: false, error: `prompt is over ${MAX_PROMPT} characters` }, true);
      if (a.budget !== undefined) a.budget = String(a.budget);
      if (a.pr !== undefined) a.pr = String(a.pr);
      return ask(jwt, 'queue', pick('prompt', 'cwd', 'kind', 'run', 'only', 'repo', 'pr', 'branch', 'commit', 'tag', 'message', 'at', 'depends_on', 'budget', 'review', 'from'));
    case 'move_job': return ask(jwt, 'move', pick('job', 'at'));
    case 'cancel_job': return ask(jwt, 'cancel', pick('job', 'chain'));
    case 'list_jobs': {
      if (a.pile !== undefined && !PILES.includes(a.pile)) return text({ ok: false, error: `pile must be one of ${PILES.join(', ')}` }, true);
      const s = snapshot();
      return text({ generated_at: s.generated_at, jobs: a.pile ? s.jobs.filter((j) => j.pile === a.pile) : s.jobs });
    }
    case 'show_job': {
      const j = snapshot().jobs.find((x) => x.name === a.job);
      return j ? text(j) : text({ ok: false, error: `no such job in the snapshot: ${a.job}` }, true);
    }
    default: return null;
  }
}

async function rpc(jwt, m) {
  const ok = (result) => ({ jsonrpc: '2.0', id: m.id, result });
  const err = (code, message) => ({ jsonrpc: '2.0', id: m.id ?? null, error: { code, message } });
  switch (m.method) {
    case 'initialize': {
      const v = m.params?.protocolVersion;
      return ok({ protocolVersion: VERSIONS.includes(v) ? v : VERSIONS[0], capabilities: { tools: {} },
        serverInfo: { name: 'later', version: '1.0.0' },
        instructions: 'The later queue on the owner\'s Mac. Queue, list, show, move and cancel jobs; jobs never run here.' });
    }
    case 'ping': return ok({});
    case 'tools/list': return ok({ tools: TOOLS });
    case 'tools/call': {
      const r = await callTool(jwt, m.params?.name, m.params?.arguments || {});
      return r ? ok(r) : err(-32602, `unknown tool: ${m.params?.name}`);
    }
    default: return err(-32601, `method not found: ${m.method}`);
  }
}

function serve() {
  const send = (res, code, body) => {
    res.writeHead(code, body === undefined ? {} : { 'Content-Type': 'application/json' });
    res.end(body === undefined ? undefined : JSON.stringify(body));
  };
  http.createServer(async (req, res) => {
    if (req.url !== '/mcp') return send(res, 404, { error: 'not found' });
    if (req.method !== 'POST') return send(res, 405, { error: 'POST only' });
    const jwt = req.headers['cf-access-jwt-assertion'];
    let who;
    try { who = await verify(jwt); } catch (e) { return send(res, 401, { error: `unauthorized: ${e.message}` }); }
    // Access admits whoever its policies allow; the door serves only the callers the queue's policy names.
    if (!ALLOW.includes(who)) return send(res, 403, { error: 'forbidden: not named in the queue policy' });
    const chunks = []; let size = 0;
    for await (const c of req) {
      size += c.length;
      if (size > MAX_BODY) return send(res, 413, { error: 'body too large' });
      chunks.push(c);
    }
    let m;
    try { m = JSON.parse(Buffer.concat(chunks)); } catch { return send(res, 400, { jsonrpc: '2.0', id: null, error: { code: -32700, message: 'parse error' } }); }
    if (!m || typeof m !== 'object' || Array.isArray(m) || typeof m.method !== 'string') {
      return send(res, 400, { jsonrpc: '2.0', id: null, error: { code: -32600, message: 'invalid request' } });
    }
    if (m.id === undefined) return send(res, 202);   // a notification
    try { send(res, 200, await rpc(jwt, m)); } catch (e) { send(res, 500, { jsonrpc: '2.0', id: m.id, error: { code: -32603, message: e.message } }); }
  }).listen(Number(process.env.AQ_DOOR_PORT || 8790), process.env.AQ_DOOR_HOST || '127.0.0.1');
}

const cmd = process.argv[2];
if (cmd === 'serve') serve();
else if (cmd === 'verify') {
  const chunks = [];
  for await (const c of process.stdin) chunks.push(c);
  try { process.stdout.write(`${await verify(Buffer.concat(chunks).toString().trim())}\n`); }
  catch (e) { process.stderr.write(`${e.message}\n`); process.exit(1); }
} else { process.stderr.write('usage: agent-queue-door.mjs serve|verify\n'); process.exit(2); }
