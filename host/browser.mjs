// browser.mjs - the browser Codepad sessions can open pages with: Microsoft's Playwright MCP server, driving
// the Chrome or Edge installed here without a window, with an empty profile of its own (none of the
// user's logins).
//
// Its tools go through here, which makes them quicker and harder to get stuck with:
// - The server and the browser start with the first page, and end after 5 minutes without use or with
//   the session. A session that never opens a page costs nothing.
// - Files in the session's folder can be opened directly (they're served on 127.0.0.1).
// - What a page shows and its error messages come with opening it, instead of in two more steps.
// - A page that hangs or crashes ends the browser, and the model is told what happened.
import fs from 'node:fs';
import http from 'node:http';
import os from 'node:os';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { Client } from '@modelcontextprotocol/sdk/client/index.js';
import { StdioClientTransport } from '@modelcontextprotocol/sdk/client/stdio.js';
import { Server } from '@modelcontextprotocol/sdk/server/index.js';
import { CallToolRequestSchema, ListToolsRequestSchema } from '@modelcontextprotocol/sdk/types.js';

const CLI = path.join(path.dirname(fileURLToPath(import.meta.url)), 'node_modules', '@playwright', 'mcp', 'cli.js');
const BROWSER = fs.existsSync(CLI) && [
  ['chrome', process.env.ProgramFiles && path.join(process.env.ProgramFiles, 'Google/Chrome/Application/chrome.exe')],
  ['chrome', process.env.LOCALAPPDATA && path.join(process.env.LOCALAPPDATA, 'Google/Chrome/Application/chrome.exe')],
  ['msedge', process.env['ProgramFiles(x86)'] && path.join(process.env['ProgramFiles(x86)'], 'Microsoft/Edge/Application/msedge.exe')],
  ['chrome', '/Applications/Google Chrome.app'],
  ['chrome', '/opt/google/chrome/chrome'],
].find(([, p]) => p && fs.existsSync(p))?.[0];

// Left out: running code in the server itself (outside the page), and what a local model hardly needs.
const LEFT_OUT = new Set(['run_code_unsafe', 'file_upload', 'drop', 'find', 'network_request', 'emulate_media'].map((n) => 'browser_' + n));
const IDLE_MS = Number(process.env.CLAUDE_REMOTE_BROWSER_IDLE_MS) || 5 * 60 * 1000;
const LONG = 40000; // characters of one result; Claude Code puts one of 50,000 in a file instead
const INLINE = 8000; // a page's content up to this comes with opening it
const PREFIX = 'codepad-browser-';

const text = (t, isError) => ({ content: [{ type: 'text', text: t }], ...(isError ? { isError: true } : {}) });

// Folders of sessions that ended together with the computer or this program.
export function sweep() {
  try {
    for (const f of fs.readdirSync(os.tmpdir())) {
      const dir = path.join(os.tmpdir(), f);
      if (f.startsWith(PREFIX) && Date.now() - fs.statSync(dir).mtimeMs > 86400000) fs.rmSync(dir, { recursive: true, force: true });
    }
  } catch {}
}

async function launch(cwd, out) {
  const transport = new StdioClientTransport({
    command: process.execPath,
    args: [CLI, '--headless', '--isolated', '--browser', BROWSER, '--viewport-size', '1280x800', '--codegen', 'none', '--console-level', 'warning', '--file-paths', 'absolute', '--timeout-navigation', '20000', '--idle-timeout', '0', '--output-dir', out],
    cwd,
    stderr: 'ignore',
  });
  const client = new Client({ name: 'codepad', version: '1.0.0' });
  await client.connect(transport);
  return client;
}

// The tools, asked once: they're the same for every session, so the model's prompt starts the same.
let list = null;
function toolList() {
  list = list || (async () => {
    const client = await launch(os.tmpdir(), os.tmpdir());
    try {
      return (await client.listTools()).tools.filter((t) => !LEFT_OUT.has(t.name)).map((t) => {
        const schema = structuredClone(t.inputSchema);
        delete schema.$schema;
        if (t.name !== 'browser_take_screenshot') delete schema.properties?.filename; // results come back as text
        const out = { name: t.name, description: t.description, inputSchema: schema, annotations: t.annotations };
        if (t.name === 'browser_navigate') {
          out.description = 'Open a page. Shows what is on it and its errors. A file in the working directory can be opened by its path, without a web server.';
          schema.properties.url.description = 'Address, or path of a file';
        }
        return out;
      });
    } finally {
      client.close().catch(() => {});
    }
  })().catch((e) => { list = null; throw e; });
  return list;
}

// ---------------------------------------------- files of the folder --
const TYPES = { html: 'text/html', htm: 'text/html', js: 'text/javascript', mjs: 'text/javascript', css: 'text/css', json: 'application/json', svg: 'image/svg+xml', png: 'image/png', jpg: 'image/jpeg', jpeg: 'image/jpeg', gif: 'image/gif', webp: 'image/webp', ico: 'image/x-icon', woff: 'font/woff', woff2: 'font/woff2', ttf: 'font/ttf', wasm: 'application/wasm', mp3: 'audio/mpeg', wav: 'audio/wav', mp4: 'video/mp4', webm: 'video/webm', txt: 'text/plain', md: 'text/plain', csv: 'text/plain', xml: 'text/xml', pdf: 'application/pdf' };
const inside = (dir, p) => { const r = path.relative(dir, p); return r === '' || (!r.startsWith('..') && !path.isAbsolute(r)); };
function serve(dir) {
  const root = fs.realpathSync.native(dir);
  const server = http.createServer((req, res) => {
    const end = (code, body, type) => { res.writeHead(code, { 'Content-Type': type || 'text/plain; charset=utf-8', 'Cache-Control': 'no-store' }); res.end(body); };
    if (!/^127\.0\.0\.1(:\d+)?$/.test(req.headers.host || '')) return end(403, 'Not here.'); // not through another name
    let file;
    try {
      file = path.join(root, decodeURIComponent(new URL(req.url, 'http://x').pathname));
      if (fs.statSync(file).isDirectory()) file = path.join(file, 'index.html');
      file = fs.realpathSync.native(file);
    } catch {
      return /favicon\.ico$/.test(req.url) ? end(204) : end(404, 'No such file.');
    }
    if (!inside(root, file)) return end(403, 'Not in this folder.');
    const type = TYPES[path.extname(file).slice(1).toLowerCase()] || 'application/octet-stream';
    fs.readFile(file, (e, body) => (e ? end(404, 'No such file.') : end(200, body, /^text|json|javascript|svg/.test(type) ? type + '; charset=utf-8' : type)));
  });
  return new Promise((resolve, reject) => {
    server.once('error', reject);
    server.listen(0, '127.0.0.1', () => { server.unref(); resolve(server); });
  });
}
// The file that an "address" means, or null if it is one.
function fileOf(url, cwd) {
  const u = String(url || '').trim();
  if (/^file:/i.test(u)) {
    try { return { file: fileURLToPath(u.replace(/[?#].*$/, '')), rest: (/[?#].*$/.exec(u) || [''])[0] }; } catch { return { file: '', rest: '' }; }
  }
  if (/^[a-z][a-z0-9+.-]*:\/\//i.test(u) || /^(about|data|blob):/i.test(u)) return null;
  const rest = (/[?#].*$/.exec(u) || [''])[0];
  const file = path.resolve(cwd, u.slice(0, u.length - rest.length));
  const p = u.slice(0, u.length - rest.length);
  if (!p) return null;
  if (fs.existsSync(file)) return { file, rest };
  // Not there: was a file meant ("./src/a.html"), or a site without its https:// ("example.com/a")?
  const site = /^(localhost|\d[\d.]*|[^\\/.][^\\/]*\.[a-z]{2,})(:\d+)?\//i.test(p) || /^localhost(:\d+)?$/i.test(p);
  return !site && (/[\\/]/.test(p) || /^[^.]+\.(html?|svg|js|css|png|jpe?g|json|pdf)$/i.test(p)) ? { file, rest } : null;
}

// ------------------------------------------------------- one session --
export async function browserFor(cwd) {
  if (!BROWSER) return null;
  const tools = await toolList();
  const out = fs.mkdtempSync(path.join(os.tmpdir(), PREFIX));
  let client = null;
  let files = null; // serves the folder's files
  let page = ''; // the address of the page that was open
  let gone = ''; // why there is no browser any more
  let timer = null;
  let line = Promise.resolve(); // one call at a time

  async function end(why) {
    const c = client;
    client = null;
    gone = why || '';
    clearTimeout(timer);
    if (files) { files.closeAllConnections?.(); files.close(); files = null; }
    if (c) await c.close().catch(() => {});
  }
  const raw = (name, args, ms, signal) => client.callTool({ name, arguments: args }, undefined, { timeout: ms, signal });

  // Results as the model should see them.
  function read(file) {
    try { return inside(out, file) ? fs.readFileSync(file, 'utf8') : ''; } catch { return ''; }
  }
  function tidy(t) {
    let s = t.replace(/\x1b?\[\d+m/g, '').replace(/browserBackend\.callTool: /g, '');
    const at = /^- Page URL: (.+)$/m.exec(s);
    if (at) page = at[1].trim();
    s = s.replace(/^- \[Snapshot\]\((.+)\)$/m, (line, file) => {
      if (s.includes('```diff')) return ''; // what changed is there already
      const y = read(file);
      return !y ? '' : y.length <= INLINE ? '```yaml\n' + y.trim() + '\n```' : `(${y.length} characters: too long to show here. Use browser_snapshot with a target for one part, or Grep in ${file})`;
    });
    s = s.replace(/^- New console entries: (.+?)(?:#L(\d+)(?:-L(\d+))?)?$/gm, (line, file, a, b) => {
      const lines = read(file).split('\n').slice(a ? a - 1 : 0, a ? Number(b || a) : undefined).join('\n').trim();
      return lines ? 'Console:\n' + (lines.length > 3000 ? lines.slice(0, 3000) + '\n…' : lines) : line;
    });
    s = s.replace(/^### (Events|Snapshot[^\n]*)\n(?=\n*(###|$))/gm, '').trim();
    return s.length > LONG ? s.slice(0, LONG) + `\n[… cut: ${s.length} characters in all. Ask for a part, for example with a target.]` : s;
  }

  async function run(name, args, signal) {
    if (name === 'browser_close') {
      await end('');
      return text('Closed.');
    }
    if (name === 'browser_navigate' || (name === 'browser_tabs' && args.url)) {
      const f = fileOf(args.url, cwd);
      if (f) {
        let real = '';
        try { real = fs.realpathSync.native(f.file); } catch {}
        const root = fs.realpathSync.native(cwd);
        if (!real) return text(`There is no file ${args.url} in ${cwd}.`, true);
        if (!inside(root, real)) return text(`Only files in ${cwd} can be opened by their path.`, true);
        files = files || (await serve(cwd));
        args = { ...args, url: `http://127.0.0.1:${files.address().port}/${path.relative(root, real).split(path.sep).map(encodeURIComponent).join('/')}${f.rest}` };
      }
    } else if (!client) return text(`${gone || 'No page is open.'} Open one with browser_navigate${page ? ` (the last one was ${page})` : ''}.`, true);
    if (!client) {
      client = await launch(cwd, out);
      gone = '';
      const mine = client;
      mine.onclose = () => { if (client === mine) end('The browser was closed.'); };
    }
    const wait = name === 'browser_wait_for' ? Math.min(Number(args.time) || 0, 240) * 1000 : 0;
    let r = null;
    let why = '';
    try {
      r = await raw(name, args, 40000 + wait, signal);
      // A server that was only just started may need a moment, and the error page of a failed attempt
      // can get in the way of the next one.
      const again = () => name === 'browser_navigate' && r.isError && r.content.some((c) => /is interrupted by another navigation/.test(c.text) || (/ERR_CONNECTION_REFUSED/.test(c.text) && /^(https?:\/\/)?(localhost|127\.0\.0\.1|\[::1\])[:/]/i.test(args.url)));
      for (let i = 0; i < 8 && again(); i++) {
        await new Promise((ok) => setTimeout(ok, 750));
        r = await raw(name, args, 40000, signal);
      }
    } catch (e) {
      if (signal?.aborted) throw e;
      why = e.message;
    }
    const said = r ? r.content.filter((c) => c.type === 'text').map((c) => c.text).join('\n') : why;
    // A step that ran out of time, or a crash: is the page still there? A script in an endless loop
    // would make every later step wait, too.
    if (!r || (r.isError && /Timeout|crashed|has been closed|Target closed/i.test(said))) {
      const alive = client && (await raw('browser_evaluate', { function: '() => 1' }, 4000).then((x) => !x.isError, () => false));
      if (!alive) {
        await end('The browser was closed because the page stopped responding.');
        return text(`${tidy(said)}\n\nThe page stopped responding, so the browser was closed. A script on it may be in an endless loop, or the server doesn't answer. Check that before you open it again with browser_navigate.`, true);
      }
    }
    if (!r) return text(`This step was stopped: ${/timed out/i.test(why) ? `it took longer than ${(40000 + wait) / 1000} seconds` : why}. The page is still open and answers.`, true);
    const content = r.content.map((c) => (c.type === 'text' ? { ...c, text: tidy(c.text) } : c)).filter((c) => c.type !== 'text' || c.text);
    return { ...r, content: content.length ? content : text('Done.').content };
  }

  const server = new Server({ name: 'browser', version: '1.0.0' }, { capabilities: { tools: {} } });
  server.setRequestHandler(ListToolsRequestSchema, () => ({ tools }));
  server.setRequestHandler(CallToolRequestSchema, (req, extra) => {
    const next = line.then(async () => {
      clearTimeout(timer);
      try {
        return await run(req.params.name, req.params.arguments || {}, extra.signal);
      } catch (e) {
        return text(e.message, true);
      } finally {
        if (client) timer = setTimeout(() => end('The browser was closed after a while without use.'), IDLE_MS);
        timer?.unref?.();
      }
    });
    line = next.catch(() => {});
    return next;
  });
  return {
    config: { type: 'sdk', name: 'browser', instance: server },
    out,
    async close() {
      await end('');
      fs.rm(out, { recursive: true, force: true, maxRetries: 5, retryDelay: 1000 }, () => {});
    },
  };
}
