#!/usr/bin/env node
// agent-queue-web — a read-only web page of the later queue, for the owner on this Mac.
//
//   agent-queue-web.mjs    serves http://127.0.0.1:$AQ_WEB_PORT (default 8796): GET / is the page, GET /jobs is
//                          `later list` as {generated_at, jobs: [...]}, the same shape as the MCP door's list_jobs;
//                          GET /log?job=<name> is the last 64 KiB of that job's output, $AGENT_QUEUE_DIR/logs/<name>.log
//
// It listens on 127.0.0.1 only and answers only requests whose Host is 127.0.0.1 or localhost on its port, so another
// site cannot read the queue through DNS rebinding. It never queues, moves or cancels, and prompt text never appears,
// because `later list` does not print it; a log holds what the job printed. Env: AQ_WEB_PORT, AGENT_QUEUE_DIR;
// LATER (the later script, default bin/later beside this file).
import { execFile } from 'node:child_process';
import fs from 'node:fs/promises';
import os from 'node:os';
import http from 'node:http';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const PORT = Number(process.env.AQ_WEB_PORT || 8796);
const LATER = process.env.LATER || path.join(path.dirname(fileURLToPath(import.meta.url)), 'later');
const LOGS = path.join(process.env.AGENT_QUEUE_DIR || path.join(os.homedir(), '.agent-queue'), 'logs');
const LOG_TAIL = 64 * 1024;
const HOSTS = [`127.0.0.1:${PORT}`, `localhost:${PORT}`];

const stamp = (d = new Date()) => {
  const p = (n) => String(n).padStart(2, '0');
  return `${d.getFullYear()}-${p(d.getMonth() + 1)}-${p(d.getDate())}T${p(d.getHours())}:${p(d.getMinutes())}:${p(d.getSeconds())}`;
};

// A job name has no slash, so the path cannot leave logs/.
async function sendLog(res, job) {
  if (!/^[\w.-]+\.job$/.test(job || '')) return send(res, 400, 'text/plain', 'bad job name\n');
  let fh;
  try {
    fh = await fs.open(path.join(LOGS, job.slice(0, -4) + '.log'));
    const { size } = await fh.stat(), n = Math.min(size, LOG_TAIL), buf = Buffer.alloc(n);
    await fh.read(buf, 0, n, size - n);
    send(res, 200, 'text/plain; charset=utf-8', (size > n ? `[earlier output cut: showing the last ${n} of ${size} bytes]\n` : '') + buf.toString('utf8'));
  } catch (e) {
    send(res, e.code === 'ENOENT' ? 404 : 500, 'text/plain', e.code === 'ENOENT' ? 'no log\n' : `cannot read the log: ${e.message}\n`);
  } finally {
    await fh?.close();
  }
}

function send(res, code, type, body) {
  res.writeHead(code, { 'content-type': type, 'cache-control': 'no-store', 'x-content-type-options': 'nosniff' });
  res.end(body);
}

http
  .createServer((req, res) => {
    if (!HOSTS.includes(req.headers.host)) return send(res, 403, 'text/plain', 'forbidden host\n');
    if (req.method !== 'GET') return send(res, 405, 'text/plain', 'GET only\n');
    if (req.url === '/') return send(res, 200, 'text/html; charset=utf-8', PAGE);
    const url = new URL(req.url, 'http://x');
    if (url.pathname === '/log') return sendLog(res, url.searchParams.get('job'));
    if (req.url !== '/jobs') return send(res, 404, 'text/plain', 'not found\n');
    execFile(LATER, ['list'], { timeout: 15_000, maxBuffer: 16 * 1024 * 1024 }, (err, out, errOut) => {
      if (err) return send(res, 500, 'application/json', JSON.stringify({ error: (errOut || err.message).trim() }));
      try {
        const jobs = out.split('\n').filter(Boolean).map((l) => JSON.parse(l));
        send(res, 200, 'application/json', JSON.stringify({ generated_at: stamp(), jobs }));
      } catch (e) {
        send(res, 500, 'application/json', JSON.stringify({ error: `later list printed a line that is not JSON: ${e.message}` }));
      }
    });
  })
  .listen(PORT, '127.0.0.1', () => console.log(`agent-queue-web: http://127.0.0.1:${PORT}`));

const PAGE = `<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<title>Later queue</title>
<style>
:root{color-scheme:light dark;--bg:light-dark(#fff,#0d1416);--ink:light-dark(#14161a,#e8eef0);--mute:light-dark(#5b626b,#93a1a6);--rule:light-dark(#dde1e4,#25343a);--card:light-dark(#f6f8f8,#132024);--teal:light-dark(#0b5d63,#5cc3c9);--bad:light-dark(#a4262c,#ff8a8f)}
*{box-sizing:border-box;min-width:0}
body{margin:0;background:var(--bg);color:var(--ink);font:16px/1.55 system-ui,-apple-system,sans-serif}
header,main{max-width:1240px;margin:0 auto;padding:0 20px}
header{padding:28px 20px 18px;display:flex;flex-wrap:wrap;gap:12px 24px;align-items:end;justify-content:space-between;border-bottom:1px solid var(--rule)}
h1{font:400 clamp(32px,5vw,48px)/1.05 Georgia,serif;margin:0}
#fresh{color:var(--mute);font-size:14px;margin:6px 0 0}
button{font:500 15px system-ui,sans-serif;min-height:44px;padding:0 18px;border-radius:6px;border:1px solid var(--teal);background:var(--teal);color:var(--bg);cursor:pointer}
button:focus-visible,summary:focus-visible{outline:3px solid var(--teal);outline-offset:2px}
#counts{display:grid;grid-template-columns:repeat(5,minmax(0,1fr));border-bottom:1px solid var(--rule)}
#counts div{padding:16px 12px 14px;border-right:1px solid var(--rule)}
#counts div:last-child{border-right:0}
#counts b{display:block;font:400 clamp(28px,4vw,40px)/1 Georgia,serif}
#counts span{color:var(--mute);font-size:14px}
#counts .hot b{color:var(--teal)}#counts .bad b{color:var(--bad)}
#msg{margin:18px 0 0;padding:14px 16px;border-left:4px solid var(--bad);background:var(--card)}
#msg:empty{display:none}
#board{display:grid;grid-template-columns:repeat(5,minmax(0,1fr));gap:16px;padding:22px 0 48px}
h2{font:600 15px system-ui,sans-serif;margin:0 0 10px;padding-bottom:6px;border-bottom:2px solid var(--ink)}
.bad h2{border-color:var(--bad);color:var(--bad)}.hot h2{border-color:var(--teal);color:var(--teal)}
.empty{color:var(--mute);font-size:14px}
details{background:var(--card);border-radius:6px;margin-bottom:8px;border-left:3px solid var(--rule)}
details.running{border-left-color:var(--teal)}details.failed{border-left-color:var(--bad)}
summary{list-style:none;cursor:pointer;padding:10px 12px}
summary::-webkit-details-marker{display:none}
.k{font-weight:600;font-size:15px;overflow-wrap:anywhere}
.r,.m{font-size:13px;color:var(--mute);overflow-wrap:anywhere}
.w{display:block;font-size:13px;margin-top:4px;color:var(--teal);overflow-wrap:anywhere}.w.x{color:var(--bad)}
dl{margin:0;padding:0 12px 12px;font-size:13px;display:grid;grid-template-columns:auto minmax(0,1fr);gap:2px 10px}
dt{color:var(--mute)}dd{margin:0;overflow-wrap:anywhere}
.log{margin:0 12px 12px;padding:10px;max-height:320px;overflow:auto;background:var(--bg);border:1px solid var(--rule);border-radius:4px;font:12px/1.45 ui-monospace,Menlo,monospace;white-space:pre-wrap;overflow-wrap:anywhere}
@media(max-width:900px){#board{grid-template-columns:repeat(2,minmax(0,1fr))}}
@media(max-width:560px){#board{grid-template-columns:minmax(0,1fr)}#counts div{padding-inline:6px}}
</style>
</head>
<body>
<header><div><h1>Later queue</h1><p id="fresh">Loading…</p></div><button id="refresh" type="button">Refresh</button></header>
<main><div id="counts"></div><div id="msg" role="status"></div><div id="board"></div></main>
<script>
{
const PILES=[["inbox","Inbox",""],["pending","Pending",""],["running","Running","hot"],["done","Done (last day)",""],["failed","Failed (last day)","bad"]];
const $=id=>document.getElementById(id);
const esc=s=>String(s??"").replace(/[&<>"']/g,c=>({"&":"&amp;","<":"&lt;",">":"&gt;",'"':"&quot;","'":"&#39;"})[c]);
const short=n=>String(n||"").replace(/^\\d{4}-\\d\\d-\\d\\dT\\d\\d-\\d\\d_/,"").replace(/\\.job$/,"");
const MON=["Jan","Feb","Mar","Apr","May","Jun","Jul","Aug","Sep","Oct","Nov","Dec"];
const when=s=>{const m=String(s||"").match(/^(\\d{4})-(\\d\\d)-(\\d\\d)T(\\d\\d)[-:](\\d\\d)/);return m?MON[+m[2]-1]+" "+(+m[3])+", "+m[4]+":"+m[5]:String(s||"")};
let jobs=null;
const opened=new Set(),logs=new Map();

// Pending jobs in dependency order: a job sits below the job it waits on.
function chainOrder(list){
  const by=new Map(list.map(j=>[j.name,j])),depth=new Map();
  const d=(j,seen)=>{if(depth.has(j.name))return depth.get(j.name);if(seen.has(j.name))return 0;seen.add(j.name);
    const p=by.get(j.depends_on),v=p?d(p,seen)+1:0;depth.set(j.name,v);return v};
  list.forEach(j=>d(j,new Set()));
  return list.slice().sort((a,b)=>depth.get(a.name)-depth.get(b.name)||String(a.due).localeCompare(String(b.due)));
}

function card(j){
  let wait="";const queued=j.pile==="pending"||j.pile==="inbox";
  if(queued&&j.waiting_on_cancelled)wait='<span class="w x">Blocked: waits on a cancelled job</span>';
  else if(queued&&j.waiting_on_dependency)wait='<span class="w">Waits on '+esc(short(j.depends_on))+'</span>';
  const rows=[["Job",j.name],["Kind",j.kind],["Repo",j.repo],["Due",when(j.due)],["Depends on",j.depends_on],["Finished",j.finished&&when(j.finished)],
    ["From",j.from],["Budget",j.budget_usd!=null?"$"+j.budget_usd:""],["Worktree",j.cwd],["Token",j.token]]
    .filter(r=>r[1]).map(([k,v])=>"<dt>"+k+"</dt><dd>"+esc(v)+"</dd>").join("");
  return '<details class="'+esc(j.pile)+'" data-job="'+esc(j.name)+'"'+(opened.has(j.name)?" open":"")+'><summary><div class="k">'+esc(short(j.name))+'</div><div class="r">'+esc(j.kind)+(j.repo?" · "+esc(j.repo):"")+
    '</div><div class="m">Due '+esc(when(j.due))+(j.finished?" · finished "+esc(when(j.finished)):"")+'</div>'+wait+'</summary><dl>'+rows+'</dl><pre class="log" aria-label="Log">'+esc(logs.get(j.name)??"Loading log…")+'</pre></details>';
}

// A re-render replaces every card; an open log keeps its scroll, or its place at the end.
// The open cards then fire toggle, which fetches their logs again.
function render(){
  const at=new Map([...document.querySelectorAll("details[open] .log")].map(p=>[p.parentNode.dataset.job,p.scrollTop+p.clientHeight>=p.scrollHeight-4?-1:p.scrollTop]));
  const of=p=>(jobs||[]).filter(j=>j.pile===p);
  $("counts").innerHTML=PILES.map(([p,l,c])=>'<div class="'+(of(p).length?c:"")+'"><b>'+(jobs?of(p).length:"–")+"</b><span>"+l+"</span></div>").join("");
  $("board").innerHTML=PILES.map(([p,l,c])=>{
    const js=p==="pending"?chainOrder(of(p)):of(p);
    return '<section class="'+c+'"><h2>'+l+"</h2>"+(!jobs?'<p class="empty">No data yet.</p>':js.length?js.map(card).join(""):'<p class="empty">Nothing here.</p>')+"</section>"}).join("");
  document.querySelectorAll("details[open] .log").forEach(p=>{const t=at.get(p.parentNode.dataset.job);p.scrollTop=t==null||t<0?p.scrollHeight:t});
}

// Fetches the log of an open card and keeps it scrolled to the end unless the reader scrolled up.
async function loadLog(el){
  const job=el.dataset.job;let t;
  try{const r=await fetch("/log?job="+encodeURIComponent(job),{cache:"no-store"});t=r.status===404?"No log: the job has not run.":await r.text();if(!r.ok&&r.status!==404)t="Couldn't read the log: "+t}
  catch(e){t="Couldn't read the log: "+e.message}
  logs.set(job,t);
  const pre=el.querySelector(".log");if(!pre)return;
  const end=pre.scrollTop+pre.clientHeight>=pre.scrollHeight-4;pre.textContent=t;if(end)pre.scrollTop=pre.scrollHeight;
}

async function load(){
  try{
    const r=await fetch("/jobs",{cache:"no-store"}),b=await r.json();
    if(!r.ok)throw new Error(b.error||r.status);
    jobs=b.jobs;$("msg").textContent="";
    $("fresh").textContent="Queue as of "+when(b.generated_at)+":"+String(b.generated_at).slice(17,19)+" · refreshes every 10 s";
  }catch(e){$("msg").textContent="Couldn't read the queue: "+e.message+(jobs?" (showing the last result)":"")}
  render();
}

$("refresh").onclick=load;
$("board").addEventListener("toggle",e=>{const el=e.target;if(el.open){opened.add(el.dataset.job);loadLog(el)}else opened.delete(el.dataset.job)},true);
render();load();setInterval(()=>{if(!document.hidden)load()},10000);
document.addEventListener("visibilitychange",()=>{if(!document.hidden)load()});
}
</script>
</body>
</html>`;
