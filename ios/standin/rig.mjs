// The real bridge from this repository, with a stand-in model and a stand-in computer for Codepad,
// for testing the app:   node ios/standin/rig.mjs
// Bridge on http://127.0.0.1:8899, login "test-login-only" (only this test copy knows it).
import zlib from 'node:zlib';
import fs from 'node:fs';
import http from 'node:http';
import net from 'node:net';
import os from 'node:os';
import path from 'node:path';
import { spawn } from 'node:child_process';
import { fileURLToPath } from 'node:url';

const HERE = path.dirname(fileURLToPath(import.meta.url)), REPO = process.env.REPO || path.join(HERE, '..', '..');
const D = path.join(os.tmpdir(), 'llm-standin'), BASE = 'http://127.0.0.1:8899', H = { Authorization: 'Bearer test-login-only', 'Content-Type': 'application/json' };
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
fs.rmSync(D, { recursive: true, force: true });
for (const d of ['bridge', 'm', 'projects/Weather App', 'projects/demo']) fs.mkdirSync(path.join(D, d), { recursive: true });
for (const f of fs.readdirSync(path.join(REPO, 'bridge'))) if (/\.js$/.test(f)) fs.copyFileSync(path.join(REPO, 'bridge', f), path.join(D, 'bridge', f));
// The website and the app find the names of the files in a reply, and shorten paths, with the same code.
for (const name of ['nameFiles', 'shortPaths']) {
  const [a, b] = ['docs/index.html', 'ios/WesleysLLM/Resources/web/render.js'].map((f) => {
    const s = fs.readFileSync(path.join(f.startsWith('docs') ? REPO : path.join(HERE, '../..'), f), 'utf8').replace(/\r/g, ''), i = s.indexOf(`const ${name} = `), end = '\n  })();\n';
    return i < 0 ? f : s.slice(i, s.indexOf(end, i) + end.length);
  });
  if (a !== b) throw new Error(name + ' differs between docs/index.html and render.js');
}
// Every page and app gets a name in a stand-in for the mailbox, where a note wakes the PC (below, on 8892).
{
  const f = path.join(D, 'bridge/server.js'), s = fs.readFileSync(f, 'utf8'), at = 'invite: user && user.admin ? people.invite() : undefined,';
  if (!s.includes(at)) throw new Error('the status reply changed: look at the stand-in');
  fs.writeFileSync(f, s.replace(at, at + " wake: { url: 'http://127.0.0.1:8892', key: 'test-key', name: 'pc-test' }, sleep: user && user.admin ? { minutes: 0, times: [0, 10, 30, 60], proven: false, ready: true } : undefined,"));
}
const sizes = { 'qwen4-35b': 524288, nano: 720896, 'small-one': 9000 };
fs.copyFileSync(path.join(HERE, 'serve.cjs'), path.join(D, 'm/serve'));
fs.copyFileSync(path.join(HERE, 'showcase.md'), path.join(D, 'm/showcase.md'));
fs.writeFileSync(path.join(D, 'm/c.json'), JSON.stringify({ sizes, models: Object.keys(sizes).map((alias) => ({ alias, 'max-running': 2 })) }));
fs.writeFileSync(path.join(D, 'bridge/model-contexts.json'), JSON.stringify(sizes));
fs.writeFileSync(path.join(D, 'projects/Weather App/CLAUDE.md'), '# Weather App\n\n## Overview\nShows the forecast for a saved place.\n\n## Commands\n- `npm test`\n');
fs.writeFileSync(path.join(D, 'projects/demo/a.txt'), 'hi');
// A PDF with a coloured box on its one page.
function onePage() {
  const s = '0.5 0.3 0.9 rg 40 40 220 120 re f', at = [];
  let o = '%PDF-1.4\n%\0\n';
  for (const b of ['<</Type/Catalog/Pages 2 0 R>>', '<</Type/Pages/Kids[3 0 R]/Count 1>>', '<</Type/Page/Parent 2 0 R/MediaBox[0 0 300 200]/Contents 4 0 R>>', `<</Length ${s.length}>>\nstream\n${s}\nendstream`]) { at.push(o.length); o += `${at.length} 0 obj\n${b}\nendobj\n`; }
  const x = o.length;
  return Buffer.from(o + `xref\n0 5\n0000000000 65535 f \n${at.map((n) => String(n).padStart(10, '0') + ' 00000 n \n').join('')}trailer\n<</Size 5/Root 1 0 R>>\nstartxref\n${x}\n%%EOF\n`);
}
// What a reply can link to ("link the files").
for (const [n, x] of Object.entries({
  'wallpaper.png': picture(), 'server.js': "// The limiter\nconst limits = require('./limits');\n" + Array.from({ length: 60 }, (_, i) => `const line${i} = ${i};\n`).join(''),
  'drawing.svg': '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 160 90"><rect width="160" height="90" fill="#223"/><circle cx="80" cy="45" r="30" fill="#7c5cf6"/></svg>',
  'notes.md': '# Notes\n\n- The limiter is in [server.js](server.js)\n', 'my report.pdf': onePage(), '.env': 'KEY=not-a-real-one',
})) fs.writeFileSync(path.join(D, 'projects/demo', n), x);
fs.writeFileSync(path.join(D, 'CLAUDE.md'), '# Global notes\n\n- Keep answers short.\n');
const cfg = {
  port: 8899, accessToken: 'test-login-only', ownerName: 'Sam', users: [{ id: 'alex', name: 'Alex', token: 'test-login-for-alex' }], projectsRoot: path.join(D, 'projects'), claudeMdPath: path.join(D, 'CLAUDE.md'), model: 'qwen4-35b',
  basalt: { id: 'qwen4-35b', models: Object.keys(sizes), exe: process.execPath, config: path.join(D, 'm/c.json'), port: 8898 },
};
if (process.platform !== 'win32') {
  // llama-server is started as one program, so the stand-in gets a small wrapper.
  const sh = path.join(D, 'm/llama-server');
  fs.writeFileSync(sh, `#!/bin/sh\nexec "${process.execPath}" "${path.join(D, 'm/serve')}" "$@"\n`, { mode: 0o755 });
  cfg.secondModel = { enabled: true, id: 'small-9b', gpu: '6800 XT', port: 8896, server: sh, model: path.join(D, 'm/c.json'), context: 65536 };
}
fs.writeFileSync(path.join(D, 'bridge/config.json'), JSON.stringify(cfg));
fs.writeFileSync(path.join(D, 'bridge/people.json'), JSON.stringify({ invite: 'test' })); // new people sign in with ...#invite=test
// ---- a session as big as they get: 10 MB, most of it thinking and output that stay folded
{
  const words = 'limiter route bucket token refill server queue timer window header client socket config module handler buffer stream retry'.split(' ');
  let seed = 7;
  const text = (n) => { let s = ''; while (s.length < n) { seed = (seed * 48271) % 2147483647; s += words[seed % words.length] + (seed % 9 ? ' ' : `${seed % 1000}. `); } return s.slice(0, n); };
  const messages = [];
  for (let i = 1; i <= 160; i++) {
    const blocks = [], at = Date.now() - 40 * 86400000 + i * 60000;
    for (let k = 1; k <= 12; k++) {
      blocks.push({ type: 'thinking', text: text(3400) }, { type: 'tool', id: `h${i}-${k}`, name: k % 3 ? 'Bash' : 'Edit', input: k % 3 ? { command: `node check.js --part ${i}.${k} ` + text(300) } : { file_path: `/demo/part${i}.js`, old_string: text(500), new_string: text(600) }, ok: true, result: `Output of ${i}.${k}: ${text(900)} END` });
      if (k % 2) blocks.push({ type: 'text', text: `Part ${i}.${k} works. ` + text(160) });
    }
    if (i === 160) blocks.push({ type: 'text', text: 'The huge session ends here.' });
    messages.push({ id: `hugeu${i}`, role: 'user', content: `Huge step ${i}`, at }, { id: `hugea${i}`, role: 'assistant', blocks, at, result: { turns: 13, durationMs: 60000, isError: false } });
  }
  const dir = path.join(D, 'bridge/chats/hugesession01'), when = Date.now() - 30 * 86400000;
  fs.mkdirSync(dir, { recursive: true });
  fs.writeFileSync(path.join(dir, 'chat.json'), JSON.stringify({ id: 'hugesession01', kind: 'code', title: 'Huge session', project: 'demo', host: 'testpc', cwd: path.join(D, 'projects', 'demo'), permissionMode: 'allowAll', createdAt: when, updatedAt: when, seq: 9, messages }));
}
const bridge = spawn(process.execPath, [path.join(D, 'bridge/server.js')], { stdio: 'inherit' });
process.on('exit', () => bridge.kill());
bridge.on('exit', (c) => { console.log('bridge exit', c); process.exit(1); });
for (const s of ['SIGINT', 'SIGTERM']) process.on(s, () => { bridge.kill(); process.exit(); });

const api = async (p, body, method = body ? 'POST' : 'GET', headers = H) => {
  let r;
  // A kept connection can be closed by the bridge just as it's used again.
  for (let i = 0; !r; i++) { try { r = await fetch(BASE + p, { method, headers, body: body && JSON.stringify(body) }); } catch (e) { if (i > 3) throw e; await sleep(300); } }
  const j = await r.json().catch(() => ({}));
  if (!r.ok) throw new Error(`${method} ${p}: ${r.status} ${j.error && (j.error.message || j.error)}`);
  return j;
};
for (let i = 0; ; i++) { try { await api('/api/status'); break; } catch (e) { if (i > 60) throw e; await sleep(500); } }

// ---- a second way in, on 8890, that the tests can cut: "up", "down" (nobody knows why) or "nap" (it's asleep) on 8891
let napping = false;
const through = new Set();
const gate = net.createServer((c) => {
  const to = net.connect(8899, '127.0.0.1');
  for (const [a, b] of [[c, to], [to, c]]) { through.add(a); a.pipe(b); a.on('error', () => {}); a.on('close', () => { through.delete(a); b.destroy(); }); }
});
net.createServer((c) => {
  c.on('error', () => {});
  c.on('data', (d) => {
    const done = () => c.end('ok');
    napping = String(d).startsWith('nap');
    if (!String(d).startsWith('up')) { for (const s of through) s.destroy(); gate.close(done); } else if (gate.listening) done(); else gate.listen(8890, '127.0.0.1', done);
  });
}).listen(8891, '127.0.0.1');
// The mailbox (wake/mailbox.sql) and the Pico that wakes the PC: awake 12 seconds after a note.
http.createServer((q, r) => {
  let body = '';
  q.on('data', (c) => (body += c));
  q.on('end', () => {
    let name = '';
    try { name = JSON.parse(body).name; } catch {}
    if (name !== 'pc-test' || q.headers.apikey !== 'test-key') { r.writeHead(404); return r.end('{}'); }
    if (q.url === '/rest/v1/rpc/pc_wake' && napping) { console.log('waking'); setTimeout(() => { napping = false; if (!gate.listening) gate.listen(8890, '127.0.0.1'); }, 12000); }
    r.writeHead(200, { 'content-type': 'application/json' });
    r.end(JSON.stringify(q.url.endsWith('pc_look') ? { asleep: napping, note: 0, age: null } : true));
  });
}).listen(8892, '127.0.0.1');

// ---- a computer for Codepad that acts out a small job
const root = path.join(D, 'projects');
await api('/api/hosts/testpc/register', { bootId: 'b1', name: 'TestPC', os: 'test', roots: [root], folders: ['demo', 'Weather App'].map((n) => path.join(root, n)), managed: true });
const waiting = new Map(), stopped = new Set(); // stopped: jobs, by their message's id
const send = (chatId, ...events) => api('/api/hosts/testpc/events', { events: events.map((e) => ({ chatId, ...e })) });
const now = new Map(); // chat -> its latest job
async function job(c) {
  const id = c.chatId, off = () => stopped.has(c.uuid), seen = (n) => off() || send(id, { type: 'ctx_usage', used: n, context: 524288 }), t0 = Date.now();
  now.set(id, c.uuid);
  const say = async (text, kind = 'text', wait = 14) => { if (off()) return; await send(id, { type: 'block_start', kind }); for (const t of text.match(/[\s\S]{1,14}/g)) { if (off()) return; await send(id, { type: 'delta', text: t }); await sleep(wait); } };
  const tool = async (toolId, name, input, result, ok = true) => { if (off()) return; await send(id, { type: 'tool_use', toolId, name, input }); await sleep(260); if (!off()) await send(id, { type: 'tool_result', toolId, ok, result }); };
  const end = (text = '') => off() || send(id, { type: 'result', subtype: 'success', turns: 6, durationMs: Date.now() - t0, isError: false, text, stats: { output: 512, tps: 104.2, genSeconds: 4.9 } });
  await send(id, { type: 'session', sessionId: 's-' + id }, { type: 'gen', phase: 'reading', prompt: 21000, waited: 1 });
  if (c.content.startsWith('/compact')) { await sleep(700); await send(id, { type: 'compacted', before: 42000, after: 3000, context: 524288 }); return end(); }
  if (c.content.includes('many')) {
    // A long job: hundreds of steps, with texts of all sizes in between.
    for (let i = 1; i <= 240; i++) await send(id, { type: 'block_start', kind: 'text' }, { type: 'delta', text: `Part ${i}. ` + 'The next file needs the same change as the last one. '.repeat(1 + (i * 7) % 9) }, ...[1, 2, 3].slice(0, 1 + i % 3).flatMap((n) => [{ type: 'tool_use', toolId: `m${i}-${n}`, name: 'Read', input: { file_path: `src/part${i}-${n}.js` } }, { type: 'tool_result', toolId: `m${i}-${n}`, ok: true, result: 'const a = 1;' }]));
    await say('All 240 parts are done.');
    await seen(90000);
    return end();
  }
  // One that goes on until it's stopped, or for five minutes.
  if (c.content.includes('patiently')) { for (let i = 1; i <= 300 && !off(); i++) { await say(`Step ${i} is done. `); await sleep(900); } return end(); }
  await sleep(500);
  // A question, a plan and a checklist: each has a card of its own.
  const ask = async (toolName, input) => {
    const requestId = 'q' + Date.now();
    await send(id, { type: 'tool_use', toolId: requestId, name: toolName, input: JSON.stringify(input) }, { type: 'permission_request', requestId, toolName, input: JSON.stringify(input) });
    const a = await new Promise((r) => waiting.set(id, { requestId, r }));
    waiting.delete(id);
    if (!a) return null;
    await send(id, { type: 'permission_resolved', requestId, allow: a.allow, answers: a.answers, message: a.message, mode: a.mode }, { type: 'tool_result', toolId: requestId, ok: a.allow, result: 'answered' });
    return a;
  };
  const colour = { question: 'Which colour should the button be?', header: 'Colour', multiSelect: false, options: [{ label: 'Blue (Recommended)', description: 'Matches the rest of the page' }, { label: 'Red', description: 'Stands out more' }, { label: 'Green', description: 'Reads as "go"' }] };
  const extras = { question: 'Which extras do you want?', header: 'Extras', multiSelect: true, options: [{ label: 'Dark mode', description: 'Follows the system' }, { label: 'Sounds', description: 'A click when it is pressed' }] };
  if (/question/.test(c.content)) { if (await ask('AskUserQuestion', { questions: /two/.test(c.content) ? [colour, extras] : [colour] })) { await say('Your answer is noted.'); await seen(21500); await end(); } return; }
  if (/make a plan/i.test(c.content)) { if (await ask('ExitPlanMode', { plan: '# A greeting\n\n**Context:** the page has no greeting yet.\n\n1. Create `greet.txt`\n2. Show it on the page\n3. Check it in the browser\n\n| File | Change |\n|---|---|\n| greet.txt | new |' })) { await say('The plan is settled.'); await seen(21800); await end(); } return; }
  if (/in the browser/.test(c.content)) {
    const B = 'mcp__browser__browser_', url = 'http://127.0.0.1:5173/', requestId = 'b' + Date.now();
    await tool('d1', 'mcp__files__read_document', { file_path: 'uploads/brief.docx' }, 'The page is for a tiny shop.');
    await send(id, { type: 'tool_use', toolId: requestId, name: B + 'navigate', input: JSON.stringify({ url }) }, { type: 'permission_request', requestId, toolName: B + 'navigate', input: JSON.stringify({ url }) });
    const a = await new Promise((r) => waiting.set(id, { requestId, r }));
    waiting.delete(id);
    if (!a) return;
    await send(id, { type: 'permission_resolved', requestId, allow: a.allow, always: a.always }, { type: 'tool_result', toolId: requestId, ok: a.allow, result: '### Page' });
    await tool('b2', B + 'type', { element: 'Name box', target: 'e4', text: 'Ada' }, 'ok');
    await send(id, { type: 'tool_use', toolId: 'b3', name: B + 'take_screenshot', input: '{"scale":"css"}' });
    await send(id, { type: 'tool_result', toolId: 'b3', ok: true, result: '[Screenshot](page.png)', image: 'data:image/png;base64,' + picture().toString('base64') });
    await say('The page works.');
    await seen(22500);
    return end();
  }
  // What the status line says while the model reads, step by step.
  if (/what you read/.test(c.content)) {
    const reads = async (more = {}) => { for (let i = 1; i <= 4 && !off(); i++) { await send(id, { type: 'gen', phase: 'reading', waited: i, ...more }); await sleep(700); } };
    await reads();
    await tool('r1', 'Read', { file_path: path.join(c.cwd, 'server.js') }, 'const a = 1;'); await reads();
    await tool('r2', 'Bash', { command: 'npm test' }, 'ok'); await reads();
    await tool('r3', 'mcp__web__find_pictures', { query: 'red panda' }, '4 pictures'); await reads();
    await tool('r4', 'Read', { file_path: 'gone.js' }, 'File does not exist.', false); await reads();
    await reads({ waited: 25 });
    await say('That was all of it.');
    return end();
  }
  // A step left open in one reply and finished in the next: the first card follows.
  if (/leave a step open/i.test(c.content)) {
    await tool('o1', 'TaskCreate', { subject: 'Draw it', description: 'd' }, 'Task #11 created successfully: Draw it');
    await tool('o2', 'TaskCreate', { subject: 'Check it', description: 'd' }, 'Task #12 created successfully: Check it');
    await tool('o3', 'TaskUpdate', { taskId: '11', status: 'completed' }, 'Updated task #11 status');
    await say('It still has to be checked.');
    return end();
  }
  if (/finish the step/i.test(c.content)) { await tool('o4', 'TaskUpdate', { taskId: '12', status: 'completed' }, 'Updated task #12 status'); await say('It is checked.'); return end(); }
  if (/checklist/.test(c.content)) {
    const names = ['Read the code', 'Write the fix', 'Run the tests'], step = (n, status) => tool(`u${n}${status}`, 'TaskUpdate', { taskId: String(n), status }, `Updated task #${n} status`);
    for (const [i, subject] of names.entries()) await tool('c' + i, 'TaskCreate', { subject, description: subject, activeForm: ['Reading the code', 'Writing the fix', 'Running the tests'][i] }, `Task #${i + 1} created successfully: ${subject}`);
    for (const n of [1, 2, 3]) { await step(n, 'in_progress'); await tool('w' + n, 'Read', { file_path: `part${n}.js` }, 'const a = 1;'); await sleep(1800); await step(n, 'completed'); }
    await say('All three steps are done.');
    await seen(22000);
    return end();
  }
  // Full paths, as some models write them: none of them is shown.
  if (/where the file is/.test(c.content)) {
    const at = (n) => path.join(c.cwd, n);
    await say(`I'll make it in ${c.cwd}, next to server.js.`, 'thinking');
    await tool('w1', 'Write', { file_path: at('drawing.svg'), content: '<svg/>' }, `File created successfully at: ${at('drawing.svg')}`);
    await tool('w2', 'Bash', { command: `cd "${c.cwd}" && python render.py -o wallpaper.png` }, `saved ${at('wallpaper.png')}\nlog in ${path.join(os.homedir(), 'render.log')}`);
    const requestId = 'p' + Date.now(), input = { command: `del "${at('old.svg')}"`, description: 'Remove the old one' };
    await send(id, { type: 'permission_request', requestId, toolName: 'Bash', input });
    const a = await new Promise((r) => waiting.set(id, { requestId, r }));
    waiting.delete(id);
    if (!a) return;
    await send(id, { type: 'permission_resolved', requestId, allow: a.allow, always: a.always });
    await say(`Done. I created a custom wallpaper at:\n\n**\`${at('drawing.svg')}\`**\n\nThe picture is ${at('wallpaper.png')}. Both are in \`${c.cwd}\`, and \`wallpaper.png\` is made by \`python ${at('render.py')}\`. The log is in ${path.join(os.homedir(), 'render.log')}.\n\n- [${at('server.js')}](${at('server.js')})\n- \`np.array\` isn't a file\n\n\`\`\`\n${at('drawing.svg')}\n\`\`\`\n\n\`\`\`python\nopen(r"${at('drawing.svg')}")\n\`\`\``);
    await seen(21000);
    return end();
  }
  if (/link the files/.test(c.content)) {
    const at = (n) => path.join(c.cwd, n).replace(/\\/g, '/');
    await say(`The wallpaper is ready.\n\n- [PNG wallpaper](${at('wallpaper.png')})\n- [Drawing source](${at('drawing.svg')})\n- [The limiter](server.js:12)\n- [Notes](notes.md)\n- [Report 2026](my report.pdf)\n- [Old file](gone.txt)\n- [Elsewhere](${path.join(root, 'Weather App', 'CLAUDE.md').replace(/\\/g, '/')})\n- [Settings](.env)\n\n![The wallpaper](wallpaper.png)`);
    await seen(21000);
    return end();
  }
  if (c.content.includes('short')) { await say('Nothing to change here.'); await seen(21000); return end(); }
  await send(id, { type: 'gen', phase: 'thinking', tokens: 60, tps: 101 });
  await say('The limiter should sit in front of the routes. First find where requests come in, then check what the tests expect.', 'thinking', 8);
  await say("I'll look at how requests come in first.");
  await tool('t1', 'Glob', { pattern: '**/*.js' }, 'server.js\nlimits.js\ntest/limits.test.js');
  await tool('t2', 'Read', { file_path: path.join(c.cwd, 'server.js') }, Array.from({ length: 400 }, (_, i) => `${i + 1}  const line${i} = ${i};`).join('\n'));
  await tool('t3', 'Read', { file_path: 'missing.js' }, 'File does not exist.', false);
  await seen(24500);
  await say('The routes start in `server.js`. The checks come next.', 'thinking', 8);
  const requestId = 'p' + Date.now(), input = { command: 'npm test -- --all', description: 'Run the tests' };
  if (c.permissionMode !== 'allowAll' && !off()) {
    await send(id, { type: 'permission_request', requestId, toolName: 'Bash', input });
    const a = await new Promise((r) => waiting.set(id, { requestId, r }));
    waiting.delete(id);
    if (!a) return;
    await send(id, { type: 'permission_resolved', requestId, allow: a.allow, always: a.always });
    if (!a.allow) { await say("All right, I won't run the tests."); await seen(25100); return end(); }
  }
  await tool('t4', 'Bash', input, 'ok 1 - lets a burst through\nok 2 - refuses the 21st request\n\n2 passing');
  await send(id, { type: 'gen', phase: 'writing', tokens: 240, thinking: 60, tps: 104.2 });
  await say(fs.readFileSync(path.join(HERE, 'showcase.md'), 'utf8'), 'text', 9);
  await seen(27300);
  await end();
}
// A picture as a page would look: a header, and two boxes under it.
function picture(w = 1280, h = 800) {
  const rows = Buffer.alloc((w * 3 + 1) * h, 255);
  for (let y = 0; y < h; y++) {
    rows[y * (w * 3 + 1)] = 0;
    for (let x = 0; x < w; x++) {
      const c = y < 90 ? [76, 60, 200] : y > 180 && y < 520 && (x % 640) > 60 && (x % 640) < 580 ? [225, 228, 245] : [250, 250, 253];
      rows.set(c, y * (w * 3 + 1) + 1 + x * 3);
    }
  }
  const part = (type, data) => { const b = Buffer.concat([Buffer.from(type), data]), n = Buffer.alloc(4), s = Buffer.alloc(4); n.writeUInt32BE(data.length); s.writeUInt32BE(zlib.crc32(b)); return Buffer.concat([n, b, s]); };
  const head = Buffer.alloc(13); head.writeUInt32BE(w, 0); head.writeUInt32BE(h, 4); head.set([8, 2, 0, 0, 0], 8);
  return Buffer.concat([Buffer.from([137, 80, 78, 71, 13, 10, 26, 10]), part('IHDR', head), part('IDAT', zlib.deflateSync(rows)), part('IEND', Buffer.alloc(0))]);
}
async function listen() {
  const r = await fetch(BASE + '/api/hosts/testpc/commands', { headers: H });
  let buf = '';
  for await (const part of r.body.pipeThrough(new TextDecoderStream())) {
    buf += part;
    for (let i; (i = buf.indexOf('\n\n')) >= 0; buf = buf.slice(i + 2)) {
      const line = buf.slice(0, i).split('\n').find((l) => l.startsWith('data:'));
      if (!line) continue;
      const c = JSON.parse(line.slice(5));
      if (c.type === 'message') job(c).catch((e) => console.log('job', e.message));
      else if (c.type === 'permission') waiting.get(c.chatId)?.r(c);
      else if (c.type === 'interrupt') { stopped.add(now.get(c.chatId)); waiting.get(c.chatId)?.r(null); send(c.chatId, { type: 'result', subtype: 'success', turns: 2, durationMs: 3000, isError: false }); }
      else if (c.type === 'aside') sleep(900).then(() => send(c.chatId, { type: 'aside', asideId: c.asideId, text: 'It is in `server.js`, line 40.' }));
      else if (c.type === 'rewind') send(c.chatId, { type: 'rewind_point', requestId: c.requestId, point: 'start' });
    }
  }
}
listen().then(() => console.log('host stream ended'), (e) => console.log('host', e.message));
await sleep(500);

// ---- a few chats to start with
const idle = async (id) => { for (let i = 0; i < 240; i++) { const c = await api('/api/chats/' + id); if (!c.run) return c; await sleep(250); } throw new Error('still running: ' + id); };
async function chat(title, body, headers, ...texts) {
  const c = await api('/api/chats', body, 'POST', headers);
  for (const t of texts) { await api(`/api/chats/${c.id}/messages`, { content: t }, 'POST', headers); await idle(c.id); }
  await api('/api/chats/' + c.id, { title }, 'PATCH', headers);
  return c.id;
}
await chat('Rate limiter', {}, H, 'Write a rate limiter for the bridge, fast please');
await chat('Forecast page', { project: 'Weather App' }, H, 'Explain the forecast page');
await chat("Alex's trip", {}, { ...H, Authorization: 'Bearer test-login-for-alex' }, 'Plan a weekend trip');
await chat('With a file', {}, H, 'short');
await api(`/api/chats/${(await api('/api/chats')).chats.find((x) => x.title === 'With a file').id}/messages`, { content: 'What is in this?', attachments: [{ kind: 'file', name: 'notes.txt', data: Buffer.from('The code word is marigold.').toString('base64') }] });
await chat('Cards', { kind: 'code', host: 'testpc', cwd: path.join(root, 'demo'), permissionMode: 'default' }, H, 'A short one');
await chat('Elsewhere', { kind: 'code', host: 'testpc', cwd: path.join(root, 'Weather App'), permissionMode: 'default' }, H, 'A short one');
await chat('Many steps', { kind: 'code', host: 'testpc', cwd: path.join(root, 'demo'), permissionMode: 'allowAll' }, H, 'Take many steps');
await chat('Three files', {}, H, 'Show me the three files, fast');
const long = await chat('Long chat', {}, H, ...Array.from({ length: 12 }, (_, i) => `Fast showcase number ${i + 1}: write the limiter again`));
await idle(long);
fs.writeFileSync(path.join(D, 'ready'), 'yes');
console.log('READY');
