#!/usr/bin/env node
// claude-remote: lets the Local LLM website run Claude Code sessions on this computer.
//
// It connects OUT to the bridge on your PC (so nothing has to be opened on this computer), waits
// for messages sent from the website, and runs Claude Code with your local model through the
// Claude Agent SDK. Every tool call that needs approval is shown on the website as an
// Allow / Deny card. Sessions only work inside the folders you allow (--root).
//
//   node claude-remote.mjs                       use this folder, bridge and token from claude-local's config
//   node claude-remote.mjs --root D:\code --root C:\work --name laptop
//   node claude-remote.mjs --bridge https://pc.tailnet.ts.net --token ...
//
// The launchers cli/claude-remote.ps1 / .sh install the dependency and start this.

import { query, getSessionMessages, createSdkMcpServer, tool } from '@anthropic-ai/claude-agent-sdk';
import { z } from 'zod';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { execFileSync } from 'node:child_process';
import { createRequire } from 'node:module';
import { fileURLToPath } from 'node:url';

// ------------------------------------------------------------- options --
const args = process.argv.slice(2);
const opt = { roots: [], name: '', bridge: '', token: '', managed: false };
for (let i = 0; i < args.length; i++) {
  const a = args[i];
  if (a === '--root') opt.roots.push(args[++i]);
  else if (a === '--name') opt.name = args[++i];
  else if (a === '--bridge') opt.bridge = args[++i];
  else if (a === '--token') opt.token = args[++i];
  else if (a === '--managed') opt.managed = true; // started by the bridge itself
  else if (a === '--help' || a === '-h') {
    console.log('Usage: claude-remote [--root <folder>]... [--name <name>] [--bridge <url>] [--token <token>]');
    process.exit(0);
  }
}

function readLauncherConfig() {
  try {
    if (process.platform === 'win32') {
      const f = path.join(process.env.APPDATA || '', 'claude-local', 'config.json');
      const j = JSON.parse(fs.readFileSync(f, 'utf8').replace(/^\uFEFF/, ''));
      return { bridge: j.bridge, token: j.token };
    }
    const f = path.join(os.homedir(), '.config', 'claude-local', 'config');
    const out = {};
    for (const line of fs.readFileSync(f, 'utf8').split('\n')) {
      const m = /^(BRIDGE_URL|TOKEN)=(.*)$/.exec(line.trim());
      // Values were written with printf %q: drop simple quoting and backslash escapes.
      if (m) out[m[1]] = m[2].replace(/^'(.*)'$/, '$1').replace(/\\(.)/g, '$1');
    }
    return { bridge: out.BRIDGE_URL, token: out.TOKEN };
  } catch {
    return {};
  }
}

const saved = readLauncherConfig();
const BRIDGE = String(opt.bridge || process.env.CLAUDE_REMOTE_BRIDGE || saved.bridge || '').replace(/\/+$/, '');
const TOKEN = opt.token || process.env.CLAUDE_REMOTE_TOKEN || saved.token || '';
if (!BRIDGE || !TOKEN) {
  console.error('No bridge address or token. Run claude-local once to set them up, or pass --bridge and --token.');
  process.exit(1);
}
const NAME = (opt.name || os.hostname()).trim().slice(0, 60);
const HOST_ID = NAME.toLowerCase().replace(/[^a-z0-9]+/g, '-').replace(/^-|-$/g, '') || 'host';
const ROOTS = (opt.roots.length ? opt.roots : [process.cwd()]).map((r) => fs.realpathSync(path.resolve(r)));

const WIN = process.platform === 'win32';

// Claude Code itself: the installed `claude` (the SDK's bundled copy is optional and may be absent).
function findClaude() {
  if (process.env.CLAUDE_CODE_PATH) return process.env.CLAUDE_CODE_PATH;
  try {
    const cmd = process.platform === 'win32' ? 'where' : 'which';
    const out = execFileSync(cmd, ['claude'], { encoding: 'utf8', stdio: ['ignore', 'pipe', 'ignore'] });
    const lines = out.split(/\r?\n/).map((s) => s.trim()).filter(Boolean);
    return lines.find((l) => /\.exe$/i.test(l)) || lines[0];
  } catch {
    return undefined;
  }
}
const CLAUDE = findClaude();

// Changes every time this program starts, so the bridge can tell a restart from a re-register.
const BOOT_ID = Date.now().toString(36) + Math.random().toString(36).slice(2, 8);
const log = (msg) => console.log(`[${new Date().toLocaleTimeString()}] ${msg}`);
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const H = { Authorization: 'Bearer ' + TOKEN, 'Content-Type': 'application/json' };

// Folders the website may pick: each root and the folders directly inside it (not build or
// cache folders). The list is sent again whenever a root's contents change.
const SKIP_DIRS = new Set(['node_modules', '__pycache__', 'venv', 'env', 'dist', 'build', 'out', 'bin', 'obj', 'target', 'coverage']);
function folderList() {
  const out = [];
  for (const root of ROOTS) {
    out.push(root);
    try {
      const dirs = fs.readdirSync(root, { withFileTypes: true })
        .filter((e) => e.isDirectory() && !e.name.startsWith('.') && !e.name.startsWith('$') && !SKIP_DIRS.has(e.name.toLowerCase()))
        .map((e) => e.name)
        .sort((a, b) => a.localeCompare(b, undefined, { sensitivity: 'base' }));
      for (const name of dirs.slice(0, 300)) out.push(path.join(root, name));
    } catch {}
  }
  return out;
}

function insideRoots(dir) {
  let real;
  try {
    real = fs.realpathSync(path.resolve(dir));
  } catch {
    return null;
  }
  const ok = ROOTS.some((r) => real === r || real.startsWith(r + path.sep));
  return ok ? real : null;
}

// --------------------------------------------------- events to the bridge --
let outbox = [];
let flushing = null;
function send(chatId, ev) {
  outbox.push({ chatId, ...ev });
  if (!flushing) flushing = setTimeout(flush, 80);
}
async function flush() {
  const batch = outbox;
  outbox = [];
  try {
    if (batch.length) {
      const r = await fetch(`${BRIDGE}/api/hosts/${HOST_ID}/events`, { method: 'POST', headers: H, body: JSON.stringify({ events: batch }) });
      if (!r.ok) throw new Error('bridge returned ' + r.status);
    }
  } catch (e) {
    // Keep them for the next try (the bridge may be restarting).
    outbox = batch.concat(outbox).slice(-5000);
    log('Could not send updates: ' + e.message);
    await sleep(1000);
  } finally {
    flushing = null;
    if (outbox.length) flushing = setTimeout(flush, 80);
  }
}

// ------------------------------------------------------------ sessions --
const sessions = new Map(); // chatId -> session

const short = (v, n = 2000) => {
  const s = typeof v === 'string' ? v : JSON.stringify(v);
  return s && s.length > n ? s.slice(0, n) + '…' : s || '';
};

// The picture in a step's result (a screenshot, an image file), for the website to show.
function toolResultImage(content) {
  const im = Array.isArray(content) ? content.find((c) => c.type === 'image' && c.source && c.source.type === 'base64') : null;
  return im && im.source.data.length < 1500000 ? `data:${im.source.media_type};base64,${im.source.data}` : undefined;
}
function toolResultText(content) {
  if (typeof content === 'string') return content;
  if (Array.isArray(content)) return content.map((c) => (c.type === 'text' ? c.text : c.type === 'image' ? '[image]' : '')).join('\n');
  return '';
}

// The model to run (the bridge's default if none is given) and its context size.
async function modelInfo(requested) {
  const q = requested ? `&model=${encodeURIComponent(requested)}` : '';
  // The bridge may have to load the model first (up to ~7 minutes when another one is swapped out).
  const r = await fetch(`${BRIDGE}/api/claude-code?load=1${q}`, { headers: H, signal: AbortSignal.timeout(480000) });
  if (!r.ok) throw new Error(`The bridge returned ${r.status} when asked for the model.`);
  const text = await r.text();
  const model = (/^MODEL=(.*)$/m.exec(text) || [])[1];
  const ctx = Number((/^CONTEXT=(\d+)/m.exec(text) || [])[1]) || 0;
  if (!model) throw new Error('The bridge has no model available (see "basalt" in bridge/config.json).');
  // Guessing a context would make Claude Code compact far too early or too late: say so instead.
  if (!ctx) throw new Error(`${model} didn't finish loading, so its context size is unknown. Send the message again in a minute.`);
  return { model: model.trim(), ctx };
}

// Longest reply, thinking included: 65,536 with a 384k+ context (Qwen4 and Nano), 32,768 with 192k+, else 16,384,
// so a smaller model doesn't compact far earlier. CLAUDE_REMOTE_MAX_OUTPUT_TOKENS overrides it.
const replyCap = (ctx) => Number(process.env.CLAUDE_REMOTE_MAX_OUTPUT_TOKENS) || (ctx >= 393216 ? 65536 : ctx >= 196608 ? 32768 : 16384);

// Sessions should compact at (real context − reply cap, at most 32,768 − reserve), so the next request always has room
// for a full reply. The reserve covers Claude Code's own guess at the size of new tool results: 8k with
// a 192k+ context, where files read are bigger, else 3k. CLAUDE_REMOTE_RESERVE_TOKENS overrides it.
// A longer cap doesn't make them compact earlier: for the last stretch the bridge shortens a step to
// what still fits, 32,768 or more (bridge/server.js stepThatFits).
const compactPoint = (ctx) =>
  ctx - Math.min(replyCap(ctx), 32768) - (Number(process.env.CLAUDE_REMOTE_RESERVE_TOKENS) || (ctx >= 196608 ? 8000 : 3000));
// Claude Code compacts at (declared context − min(reply cap, 20,000) − 13,000): it never counts more
// than 20,000 of the reply cap. So the context to declare is worked back from the point we want.
// Checked in Claude Code 2.1.291. (With the 32,768 cap, declaring ctx + 10,000 compacted at 501k of
// 524k, after requests had stopped fitting at 491k.)
const declaredContext = (ctx) => compactPoint(ctx) + Math.min(replyCap(ctx), 20000) + 13000;

// "Allow for this session" covers the kind of action, not the exact command: Claude Code's own rule
// for a command matches only that text, and the model words the next one differently. Anything
// outside the session's folder still asks. The bridge keeps the list with the chat, so it lasts when
// Claude Code restarts (a model switch, a bridge restart); changing the permission mode clears it.
const allowKind = (tool) => (tool === 'Write' ? 'Edit' : tool.startsWith('mcp__browser__') ? 'browser' : tool);
const allowSet = (list) => new Set((Array.isArray(list) ? list : []).filter((x) => typeof x === 'string').map(allowKind));

// What the model can use, out of Claude Code's own tools: the rest would take room in the context and
// give a local model more to get wrong. The same list as CORE_TOOLS in cli/claude-local.
const TOOLS = ['Bash', 'Edit', 'Glob', 'Grep', 'Read', 'Write', 'WebFetch', 'WebSearch', 'AskUserQuestion', 'ExitPlanMode', 'TaskCreate', 'TaskUpdate', 'TaskList', 'TaskGet', 'TaskStop'];
// A question, and a finished plan: those are for the user to answer, whatever the approval mode.
const ASKS = new Set(['AskUserQuestion', 'ExitPlanMode']);

// ---- two tools that don't come with Claude Code, for a computer that has what they need
const HERE = path.dirname(fileURLToPath(import.meta.url));

// Reading PDF and Office files as text (../reader, set up on the PC with its setup.ps1).
let reader = null;
try {
  reader = createRequire(import.meta.url)(path.join(HERE, '..', 'reader', 'reader.js'));
  if (!reader.ready()) reader = null;
} catch {}
const READ_DOCUMENT = 'mcp__files__read_document';
const PART = 40000; // characters per call; Claude Code puts a result of 50,000 in a file instead
function documentTools(s, refuse) {
  let last = { key: '', text: '' }; // the parts of one file come one after the other
  const say = (text, isError) => ({ content: [{ type: 'text', text }], isError });
  return createSdkMcpServer({
    name: 'files',
    tools: [
      tool('read_document', 'Reads a PDF, Word (.docx), Excel, PowerPoint (.pptx) or EPUB file as text. A long one comes in parts.', {
        file_path: z.string().describe('Path of the file'),
        offset: z.number().int().min(0).optional().describe('Character to start from, for the next part'),
      }, async (a) => {
        try {
          const why = refuse(a);
          if (why) return say(why, true);
          const file = fs.realpathSync.native(path.resolve(s.cwd, a.file_path));
          if (!reader.isDocument(file)) return say('This tool is for PDF, .docx, .xlsx, .xls, .pptx and .epub files. Use Read for other files.', true);
          const st = fs.statSync(file);
          if (st.size > 100 * 1024 * 1024) return say('The file is over 100 MB.', true);
          const key = `${file} ${st.size} ${st.mtimeMs}`;
          if (last.key !== key) last = { key, text: await reader.readDocument(file) };
          const from = a.offset || 0;
          const part = last.text.slice(from, from + PART);
          const end = from + part.length;
          return say(from === 0 && end === last.text.length ? part || '(empty)' : `[Characters ${from} to ${end} of ${last.text.length}.${end < last.text.length ? ` The next part: offset ${end}.` : ' This is the end.'}]\n\n${part}`);
        } catch (e) {
          return say(e.code === 'ENOENT' ? `There is no file ${a.file_path}.` : `Couldn't read ${a.file_path}: ${e.message}.`, true);
        }
      }, { annotations: { readOnlyHint: true } }),
    ],
  });
}

// Real pictures of something, from the bridge (bridge/pictures.js). Web search only has text, and a model
// that draws from memory gets the looks of things wrong without noticing. What to do with them is said
// here, where it is read at the right moment, not in a standing rule.
let findsPictures = false; // whether the bridge can, said when registering
const FIND_PICTURES = 'mcp__web__find_pictures';
const pictureTools = () => createSdkMcpServer({
  name: 'web',
  tools: [
    tool('find_pictures', 'Finds pictures on the web and shows them to you. Use it BEFORE you draw, design or build anything that has to look like something real: a character, person, animal, product, logo, place, game or style. Do it even when you think you remember how it looks: details from memory are often wrong.', {
      query: z.string().describe('What to look for, with its full name and where it is from, e.g. "Totoro character Studio Ghibli"'),
      count: z.number().int().min(1).max(6).optional().describe('How many pictures (default 4)'),
    }, async ({ query, count }) => {
      const say = (text, isError) => ({ content: [{ type: 'text', text }], isError });
      try {
        const r = await fetch(`${BRIDGE}/api/hosts/${HOST_ID}/pictures`, { method: 'POST', headers: H, body: JSON.stringify({ query, count }), signal: AbortSignal.timeout(40000) });
        const j = await r.json().catch(() => ({}));
        if (!r.ok) return say(`The picture search didn't work: ${(j.error && j.error.message) || j.error || `error ${r.status}`}`, true);
        if (!j.pictures.length) return say(`No pictures found for "${query}". Try other words.`);
        return { content: [
          ...j.pictures.flatMap((p, i) => [{ type: 'text', text: `Picture ${i + 1}: ${p.title || 'no title'} (${p.page})` }, { type: 'image', data: p.data, mimeType: p.mime }]),
          { type: 'text', text: 'First write down what these have in common: shapes, proportions, colors, face, and what is NOT there. Leave out pictures of something else. Work from that list, also where it differs from what you remembered. When you are done, look at your result and go through the list again.' },
        ] };
      } catch (e) {
        return say(`The picture search didn't work: ${e.message}`, true);
      }
    }, { annotations: { readOnlyHint: true } }),
  ],
});

// A browser, to open and try the pages it makes (browser.mjs). Not for people with limited access: a
// page can reach whatever this computer can.
let browserFor = null;
try {
  const b = await import('./browser.mjs');
  b.sweep();
  browserFor = b.browserFor;
} catch (e) {
  if (e.code !== 'ERR_MODULE_NOT_FOUND') console.log(`The browser tools can't be used: ${e.message}`);
}

// Reddit doesn't let programs open its pages. Without this, a model goes from one way in to the next,
// up to clicking through the robot check in the browser. The bridge searches Reddit (bridge/reddit.js).
// Reddit's API for approved programs stays open to commands.
const REDDIT = /(?:^|[\s"'/.@])(?:reddit\.com|redd\.it)(?=[\s"'/:?#]|%2F|$)/i;
function redditPage(tool, input = {}) {
  let at = String(input.url || '');
  if (tool === 'Bash') {
    at = String(input.command || '').replace(/oauth\.reddit\.com|reddit\.com\/api\/v1/gi, '');
    if (!/\b(curl|wget|iwr|irm|Invoke-WebRequest|Invoke-RestMethod)\b/i.test(at)) return '';
  }
  if (!REDDIT.test(at)) return '';
  const title = ((/\/comments\/[a-z0-9]+\/([^/?#\s"']+)/i.exec(at) || [])[1] || '').replace(/[_-]+/g, ' ').trim();
  const what = title ? `the query "${title}"` : /\/(s|comments)\/|redd\.it/i.test(at) ? '' : 'a few words about it';
  return "Reddit doesn't let programs open its pages, so don't try other ways in (commands, the browser, copies on other sites): they are blocked too. " +
    (what ? `Search instead: WebSearch with allowed_domains ["reddit.com"] and ${what}. If that doesn't find it, ask the user to paste the text.` : "This link doesn't say what the thread is about: ask the user for its title, or to paste its text.");
}

// Claude Code names the path when a command reaches outside the folder (blockedPath), but not when a
// file change does, so that is checked here. Returns the outside path, or null.
function outsidePath(cwd, input) {
  const p = input && (input.file_path || input.notebook_path);
  if (typeof p !== 'string' || !p) return null;
  const full = path.resolve(cwd, p);
  // Follow links from the deepest folder that exists (a new file isn't there yet).
  let base = full;
  while (!fs.existsSync(base) && path.dirname(base) !== base) base = path.dirname(base);
  let real = full;
  try {
    real = path.join(fs.realpathSync.native(base), path.relative(base, full));
  } catch {}
  const rel = path.relative(fs.realpathSync.native(cwd), real);
  return rel === '..' || rel.startsWith('..' + path.sep) || path.isAbsolute(rel) ? full : null;
}

// Answers the requests already waiting that `ok` covers.
function allowWaiting(s, ok) {
  for (const [rid, p] of s.perms) {
    if (p.blockedPath || ASKS.has(p.toolName) || !ok(p)) continue;
    s.perms.delete(rid);
    p.resolve({ behavior: 'allow', updatedInput: p.input });
    send(s.chatId, { type: 'permission_resolved', requestId: rid, allow: true });
  }
}

// The user's answer to a question or a plan. In their own words (`message`), it's also the answer to a
// question that got no pick, and what to change in a plan.
function answerAsk(s, p, cmd) {
  const done = { type: 'permission_resolved', requestId: cmd.requestId, allow: false };
  const words = typeof cmd.message === 'string' ? cmd.message.trim() : '';
  if (p.toolName === 'AskUserQuestion') {
    const answers = cmd.allow && cmd.answers && Object.keys(cmd.answers).length ? cmd.answers : null;
    if (answers) p.resolve({ behavior: 'allow', updatedInput: { ...p.input, answers } });
    else p.resolve({ behavior: 'deny', message: words ? `The user answered in their own words: ${words}` : 'The user skipped this. Don\'t ask it again: decide yourself, say what you chose, and go on.' });
    return send(s.chatId, { ...done, allow: !!answers, answers: answers || undefined, message: words || undefined });
  }
  if (!cmd.allow) {
    p.resolve({ behavior: 'deny', message: words ? `The user read the plan and wants this changed first: ${words}` : 'The user doesn\'t want to start yet. Ask what they\'d like changed, then wait for their answer.' });
    return send(s.chatId, { ...done, message: words || undefined });
  }
  // Going ahead leaves plan mode, for the approval mode they picked.
  const mode = cmd.mode && siteMode(cmd.mode) !== 'plan' ? siteMode(cmd.mode) : 'default';
  s.mode = mode;
  s.allow.clear();
  p.resolve({ behavior: 'allow', updatedInput: p.input, updatedPermissions: [{ type: 'setMode', mode: sdkMode(mode), destination: 'session' }] });
  send(s.chatId, { ...done, allow: true, mode });
  send(s.chatId, { type: 'mode', mode });
}

// A side question can also open a session, so one that is still opening is waited for.
const opening = new Map(); // chat id -> promise
function openSession(chatId, cmd) {
  const p = startSession(chatId, cmd).finally(() => opening.delete(chatId));
  opening.set(chatId, p);
  return p;
}

// A side question ("/btw"): Claude Code answers it from the session's conversation in a call of its
// own, without tools, while the turn in progress goes on. Nothing of it stays in the conversation.
const asides = new Map(); // side question id -> AbortController
async function answerAside(cmd) {
  const id = cmd.chatId;
  const reply = (o) => send(id, { type: 'aside', asideId: cmd.asideId, ...o });
  reply({ got: true });
  const ac = new AbortController();
  asides.set(cmd.asideId, ac);
  try {
    await opening.get(id)?.catch(() => {});
    let s = sessions.get(id);
    // As for a message: the session was switched to another model, or rewound.
    if (s && !s.busy && (s.retired || cmd.resumeAt || s.requested !== (cmd.model || ''))) {
      await retire(s);
      s = null;
    }
    if (!s) s = await openSession(id, cmd);
    s.asides = (s.asides || 0) + 1;
    const r = await s.q.askSideQuestion(cmd.question, { signal: ac.signal }).finally(() => { s.asides--; s.quietSince = Date.now(); });
    if (!r) return reply({ error: 'There is nothing to ask about yet. Send a normal message first.' });
    // Its own words when the model tried to use a tool instead of answering.
    if (r.synthetic) return reply({ error: /tried to call/.test(r.response) ? 'That needs a file, a command or a search, which side questions can\'t do. Ask it as a normal message.' : r.response });
    reply({ text: r.response });
  } catch (e) {
    if (!ac.signal.aborted) log(`Side question in ${id} failed: ${e.message}`);
    reply({ error: e.message });
  } finally {
    asides.delete(cmd.asideId);
  }
}

// ------------------------------------------- people with limited access --
// `limit` comes from the bridge (bridge/people.js): this session may only use the files in its
// folder. A home and a temp folder of its own take the place of this PC user's, so programs that
// keep settings or caches there work, and ~ and /tmp lead nowhere else.
const PROGRAMS = WIN ? [process.env.ProgramFiles, process.env['ProgramFiles(x86)']].filter(Boolean) : ['/usr', '/bin', '/sbin', '/lib', '/opt', '/Library', '/System', '/Applications'];
async function limitedTo(limit, cwd, env) {
  const { folderGuard } = await import('./folder-guard.mjs'); // without it the session doesn't start
  const home = path.join(limit.place, 'home');
  const temp = path.join(home, 'temp');
  const config = process.env.CLAUDE_CONFIG_DIR || path.join(os.homedir(), '.claude');
  fs.mkdirSync(temp, { recursive: true });
  // Git's shell takes /tmp from TEMP when it starts, and then for every shell on this PC. So it starts
  // with the usual one, and this file, which it reads next, switches to the session's own.
  const shellEnv = path.join(limit.place, 'shell-env.sh');
  const unix = (p) => p.replace(/\\/g, '/');
  if (WIN) fs.writeFileSync(shellEnv, `export TEMP='${unix(temp)}' TMP='${unix(temp)}' TMPDIR='${unix(temp)}'\n`);
  // Nothing secret. The context size and reply cap have TOKENS in their names too: without them Claude
  // Code takes 200k for the context and compacts at 167k.
  for (const k of Object.keys(env)) if (/^(ONEDRIVE\w*|PUBLIC|GH_\w+|GITHUB_\w+|SSH_\w+|AWS_\w+|AZURE_\w+|GOOGLE_\w+|HF_\w+|OPENAI\w*|NPM_\w+|\w*(TOKEN|SECRET|PASSWORD|API_?KEY)\w*)$/i.test(k) && !/^(ANTHROPIC_|CLAUDE_CODE_MAX_(CONTEXT|OUTPUT)_TOKENS$)/.test(k)) env[k] = undefined;
  Object.assign(env, {
    HOME: home, USERPROFILE: home, CLAUDE_CODE_TMPDIR: temp, ...(WIN ? { BASH_ENV: shellEnv, TMPDIR: undefined } : { TMPDIR: temp }),
    APPDATA: path.join(home, 'AppData', 'Roaming'), LOCALAPPDATA: path.join(home, 'AppData', 'Local'),
    ...(WIN ? { HOMEDRIVE: home.slice(0, 2), HOMEPATH: home.slice(2) } : {}),
    CLAUDE_CONFIG_DIR: config, // Claude Code's own copy of the conversation stays where it is
    // Not this PC user's saved logins, and no packages into their Python.
    GIT_CONFIG_NOSYSTEM: '1', GCM_INTERACTIVE: 'never', GIT_TERMINAL_PROMPT: '0', PIP_REQUIRE_VIRTUALENV: '1',
  });
  // Long outputs, which Claude Code saves and tells the model to read.
  const saved = path.join(config, 'projects', cwd.replace(/[^a-zA-Z0-9]/g, '-'));
  const guard = folderGuard({ folder: cwd, also: [home, saved], tools: PROGRAMS, env: { ...env, TEMP: temp, TMP: temp, TMPDIR: temp } });
  const refuse = (name, input, at) => {
    const why = guard.refuse(name, input, at || cwd);
    if (why) log(`Refused in ${cwd}: ${name} ${short(name === 'Bash' ? input.command : input, 200)}`);
    return why;
  };
  return {
    refuse,
    usable: (p) => !guard.tool('Read', { file_path: p }) || PROGRAMS.some((d) => !path.relative(d, path.resolve(p)).startsWith('..')),
    options: {
      settingSources: [], // no hooks or permissions from settings files, not from this folder either
      systemPrompt: [...(limit.notes || []), `Only files in ${cwd} can be used here. ~ (${home}) and $TEMP (${temp}) belong to this session too; /tmp doesn't, so use $TEMP. Python packages go into a virtual environment in the folder. Anything else on this computer is refused; don't try to get around that, say what you'd need instead.`].join('\n\n'),
      additionalDirectories: [home],
      // Plans are files too, normally in this PC user's own folder.
      settings: { plansDirectory: './.claude/plans', permissions: { blockReadsOutsideWorkingDirectories: true, disableBypassPermissionsMode: 'disable' } },
      hooks: {
        PreToolUse: [{ hooks: [async (h) => {
          let why;
          try {
            why = refuse(h.tool_name, h.tool_input, h.cwd);
          } catch (e) {
            why = `Not allowed: this couldn't be checked (${e.message}).`;
          }
          return why ? { hookSpecificOutput: { hookEventName: 'PreToolUse', permissionDecision: 'deny', permissionDecisionReason: why } } : {};
        }] }],
      },
    },
  };
}

async function startSession(chatId, cmd) {
  const cwd = insideRoots(cmd.cwd);
  if (!cwd) throw new Error(`"${cmd.cwd}" is not inside the folders this computer allows (${ROOTS.join(', ')}).`);
  const { model, ctx } = await modelInfo(cmd.model);
  const declared = declaredContext(ctx);
  const env = {
    ...process.env,
    // Commands can print these: only a token for this session's model, not the one for everything.
    CLAUDE_REMOTE_TOKEN: undefined,
    ANTHROPIC_BASE_URL: BRIDGE,
    ANTHROPIC_AUTH_TOKEN: cmd.token || TOKEN,
    ANTHROPIC_API_KEY: undefined,
    ANTHROPIC_MODEL: model,
    ANTHROPIC_DEFAULT_OPUS_MODEL: model,
    ANTHROPIC_DEFAULT_SONNET_MODEL: model,
    ANTHROPIC_DEFAULT_HAIKU_MODEL: model,
    ANTHROPIC_SMALL_FAST_MODEL: model,
    CLAUDE_CODE_SUBAGENT_MODEL: model,
    CLAUDE_CODE_MAX_CONTEXT_TOKENS: String(declared),
    CLAUDE_CODE_MAX_OUTPUT_TOKENS: String(replyCap(ctx)),
    CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC: '1',
    CLAUDE_AGENT_SDK_CLIENT_APP: 'local-llm-claude-remote/1.0',
    // Tags this session's model calls, so the bridge knows how big its conversation is (it
    // compacts before switching to a model with a smaller context).
    ANTHROPIC_CUSTOM_HEADERS: `x-local-llm-chat: ${chatId}`,
  };

  // `requested` is the model the website picked ('' = the bridge's default); a different one
  // means a restart (Claude Code fixes the model and context size when it starts).
  const s = { chatId, cwd, ctx, model, requested: cmd.model || '', inbox: [], wake: null, perms: new Map(), q: null, closed: false, deltas: new Set(), seen: new Set(), turnAt: 0, listed: new Map(), commandFailed: false, mode: siteMode(cmd.permissionMode), allow: allowSet(cmd.alwaysAllow) };
  s.limit = cmd.limit ? cmd.limit.place : '';
  const limited = cmd.limit ? await limitedTo(cmd.limit, cwd, env) : null;
  async function* input() {
    while (!s.closed) {
      while (s.inbox.length) yield s.inbox.shift();
      await new Promise((r) => (s.wake = r));
      s.wake = null;
    }
  }
  s.push = (content, uuid) => {
    s.turnAt = Date.now();
    s.listed.clear();
    s.commandFailed = false;
    s.busy = true;
    s.inbox.push({ type: 'user', message: { role: 'user', content }, parent_tool_use_id: null, ...(uuid ? { uuid } : {}) });
    if (s.wake) s.wake();
  };

  const mcpServers = {};
  if (reader) {
    mcpServers.files = documentTools(s, (a) => (limited ? limited.refuse(READ_DOCUMENT, a) : null));
    env.MAX_MCP_OUTPUT_TOKENS = '50000'; // a part that is all numbers has many
  }
  if (findsPictures) mcpServers.web = pictureTools();
  const browser = browserFor && !limited ? await browserFor(cwd).catch((e) => void log(`No browser for ${chatId}: ${e.message}`)) : null;
  if (browser) mcpServers.browser = browser.config;
  const { hooks = {}, settings = {}, ...limits } = limited ? limited.options : {};
  if (reader) {
    // Claude Code's own Read can't open these, or sends them in a form the model doesn't take.
    hooks.PreToolUse = [...(hooks.PreToolUse || []), { matcher: 'Read', hooks: [async (h) => (reader.isDocument(h.tool_input?.file_path) ? { hookSpecificOutput: { hookEventName: 'PreToolUse', permissionDecision: 'deny', permissionDecisionReason: `Use the ${READ_DOCUMENT} tool for this kind of file.` } } : {})] }];
  }

  hooks.PreToolUse = [...(hooks.PreToolUse || []), { matcher: 'WebFetch|Bash|mcp__browser__browser_navigate|mcp__browser__browser_tabs', hooks: [async (h) => {
    const why = redditPage(h.tool_name, h.tool_input);
    return why ? { hookSpecificOutput: { hookEventName: 'PreToolUse', permissionDecision: 'deny', permissionDecisionReason: why } } : {};
  }] }];

  // A reply that ends with steps open on its checklist (s.listed: the ones it added or changed) is asked
  // about them, once: models finish the work and forget to tick it off, or stop a step early.
  hooks.PostToolUse = [...(hooks.PostToolUse || []), { matcher: 'TaskCreate|TaskUpdate', hooks: [async (h) => {
    const a = h.tool_input || {}, made = h.tool_response?.task;
    if (made) s.listed.set(String(made.id), { text: made.subject, open: true });
    else if (a.taskId && h.tool_response?.success !== false) {
      const t = s.listed.get(String(a.taskId)) || { open: true };
      s.listed.set(String(a.taskId), { text: a.subject || t.text, open: a.status ? a.status !== 'completed' && a.status !== 'deleted' : t.open });
    }
    return {};
  }] }];
  hooks.Stop = [...(hooks.Stop || []), { hooks: [async (h) => {
    const open = [...s.listed].filter(([, t]) => t.open);
    if (h.stop_hook_active || !open.length || s.mode === 'plan' || s.tasks) return {}; // s.tasks: it goes on when those are done
    return { decision: 'block', reason: `Your checklist still has open steps: ${open.map(([n, t]) => `#${n}${t.text ? ` (${t.text})` : ''}`).join(', ')}. Mark each one that is done as completed with TaskUpdate. If one isn't done and you can do it now, do it. If it has to wait, for example for the user's answer, leave it open. Then end with one short sentence about what is left, if anything; don't repeat your answer.` };
  }] }];

  s.q = query({
    prompt: input(),
    options: {
      cwd,
      env,
      model,
      pathToClaudeCodeExecutable: CLAUDE,
      tools: TOOLS,
      mcpServers,
      ...(browser ? { additionalDirectories: [browser.out] } : {}), // what's too long to show is there
      hooks,
      // Plan mode would otherwise ask the model whether what it wants to do is safe, not the user.
      settings: { ...settings, useAutoModeDuringPlan: false },
      // default: ask before file changes and commands. acceptEdits: file changes in the folder are
      // automatic. allowAll: commands too (allowed in canUseTool, so the mode can change mid-session).
      // plan: plan only. Web searches and page reads never ask. Anything outside the session's
      // folder still asks.
      permissionMode: sdkMode(s.mode),
      allowedTools: ['WebSearch', 'WebFetch', ...(findsPictures ? [FIND_PICTURES] : [])],
      includePartialMessages: true,
      ...(cmd.resume ? { resume: cmd.resume } : {}),
      // After a rewind: only the conversation up to this entry (findRewindPoint).
      ...(cmd.resume && cmd.resumeAt ? { resumeSessionAt: cmd.resumeAt } : {}),
      ...limits,
      canUseTool: (toolName, toolInput, o) =>
        new Promise((resolve) => {
          let blockedPath = o.blockedPath || outsidePath(cwd, toolInput);
          if (limited) {
            const why = limited.refuse(toolName, toolInput) || (blockedPath && !limited.usable(blockedPath) ? `Not allowed here: ${blockedPath} is outside this session's folder.` : '');
            if (why) return resolve({ behavior: 'deny', message: why });
            blockedPath = null;
          }
          if (toolName === READ_DOCUMENT && !blockedPath) return resolve({ behavior: 'allow', updatedInput: toolInput }); // like Read
          const asks = ASKS.has(toolName);
          if (!asks && (s.mode === 'allowAll' || s.allow.has(allowKind(toolName))) && !blockedPath) return resolve({ behavior: 'allow', updatedInput: toolInput });
          const requestId = o.toolUseID || Math.random().toString(36).slice(2);
          s.perms.set(requestId, { resolve, toolName, input: toolInput, suggestions: o.suggestions || [], blockedPath });
          send(chatId, { type: 'permission_request', requestId, toolName, input: short(toolInput, asks ? 60000 : 4000), blockedPath: blockedPath || undefined });
          o.signal.addEventListener('abort', () => {
            if (s.perms.delete(requestId)) resolve({ behavior: 'deny', message: 'Cancelled.' });
          });
        }),
    },
  });
  sessions.set(chatId, s);
  s.done = pump(s).catch((e) => {
    if (s.retired) return; // closed on purpose to switch models
    log(`Session ${chatId} failed: ${e.message}`);
    send(chatId, { type: 'error', message: e.message });
  }).finally(() => {
    s.closed = true;
    if (sessions.get(chatId) === s) sessions.delete(chatId);
    browser?.close();
    // A session closed to switch models carries on in its replacement: nothing ended.
    if (!s.retired) send(chatId, { type: 'ended' });
  });
  log(`Session ${chatId} started in ${cwd} on ${model} (${ctx} context, ${replyCap(ctx)} reply cap, compacts at ~${compactPoint(ctx)})${cmd.resume ? ' (resumed)' : ''}`);
  return s;
}

// An open session holds about 400 MB, so one that nobody used for a while is closed. The next message
// resumes it, with the conversation the model has already read. Not while a command it started still
// runs (a web server, say), which would end with it.
const IDLE_CLOSE_MS = Number(process.env.CLAUDE_REMOTE_IDLE_MS) || 30 * 60 * 1000;
setInterval(() => {
  for (const s of sessions.values()) {
    if (s.busy || s.tasks || s.perms.size || s.asides || s.closed || !s.quietSince || Date.now() - s.quietSince < IDLE_CLOSE_MS) continue;
    log(`Session ${s.chatId} closed: not used for ${Math.round(IDLE_CLOSE_MS / 60000)} min`);
    retire(s);
  }
}, Math.min(60000, IDLE_CLOSE_MS / 4)).unref();

// Closes a session so the next message resumes it on another model; waits (up to 15 s) for its
// Claude Code process to finish, so two never write the same conversation.
async function retire(s) {
  if (s.closed && !s.retired) return;
  s.retired = true;
  s.closed = true;
  if (s.wake) s.wake();
  try {
    s.q.close?.();
  } catch {}
  await Promise.race([s.done, sleep(15000)]);
}

// Live progress for one model call: reading the prompt, then thinking or writing, with tokens/s.
// The model server may hold a tool call back until it is complete, so the model can be busy for a while with
// nothing arriving. After QUIET_MS without a token the phase becomes 'quiet' (not 'writing'), and
// when the call ends the phase becomes 'done' so the website stops showing it.
const QUIET_MS = 3000;
function genStart(s) {
  genEnd(s);
  s.g = { phase: 'reading', t0: Date.now(), tFirst: 0, tLast: 0, n: 0, thinking: 0, last: 0 };
  genSend(s, true);
  s.g.timer = setInterval(() => {
    const g = s.g;
    if (!g) return;
    if (!g.tFirst) genSend(s, true);
    else if (Date.now() - g.tLast >= QUIET_MS) { g.phase = 'quiet'; genSend(s, true); }
  }, 1000);
}
function genToken(s, thinking) {
  if (!s.g) genStart(s);
  const g = s.g;
  g.tLast = Date.now();
  if (!g.tFirst) g.tFirst = g.tLast;
  g.n++;
  if (thinking) g.thinking++;
  g.phase = thinking ? 'thinking' : 'writing';
  genSend(s);
}
function genSend(s, force) {
  const g = s.g;
  const now = Date.now();
  if (!g || (!force && now - g.last < 500)) return;
  g.last = now;
  // The rate covers only the time tokens were arriving, so a pause doesn't drag it toward zero.
  const secs = g.tFirst ? (g.tLast - g.tFirst) / 1000 : 0;
  send(s.chatId, {
    type: 'gen',
    phase: g.phase,
    tokens: g.n,
    thinking: g.thinking,
    tps: secs > 0.5 ? Math.round((g.n / secs) * 10) / 10 : 0,
    waited: Math.round((now - g.t0) / 100) / 10,
    quiet: g.tFirst ? Math.round((now - g.tLast) / 1000) : 0,
  });
}
function genEnd(s) {
  const g = s.g;
  if (!g) return;
  clearInterval(g.timer);
  s.g = null;
  send(s.chatId, { type: 'gen', phase: 'done', tokens: g.n, thinking: g.thinking });
  const t = s.turn || (s.turn = { tokens: 0, thinking: 0, genSeconds: 0, ttft: null, calls: 0 });
  t.calls++;
  t.tokens += g.n;
  t.thinking += g.thinking;
  if (g.tFirst) {
    t.genSeconds += Math.max(0.001, (g.tLast - g.tFirst) / 1000);
    if (t.ttft === null) t.ttft = (g.tFirst - g.t0) / 1000;
  }
}

// Turns the SDK's messages into the small events the website shows.
async function pump(s) {
  const id = s.chatId;
  for await (const m of s.q) {
    switch (m.type) {
      case 'system':
        if (m.subtype === 'init') send(id, { type: 'session', sessionId: m.session_id, model: m.model, permissionMode: m.permissionMode });
        else if (m.subtype === 'status' && m.status === 'requesting') {
          send(id, { type: 'status', text: '' });
          genStart(s);
        } else if (m.subtype === 'status' && m.status) send(id, { type: 'status', text: String(m.status) });
        else if (m.subtype === 'api_retry') send(id, { type: 'status', text: `Retrying the model (attempt ${m.attempt})…` });
        else if (m.subtype === 'background_tasks_changed') s.tasks = (m.tasks || []).filter((t) => !t.ambient).length;
        else if (m.subtype === 'compact_boundary') {
          send(id, { type: 'status', text: 'Compacted the conversation to free up context.' });
          const c = m.compact_metadata || {};
          send(id, { type: 'compacted', before: c.pre_tokens, after: c.post_tokens, context: s.ctx });
        }
        break;
      case 'stream_event': {
        const e = m.event;
        if (e.type === 'message_start' && e.message && e.message.id) {
          s.current = e.message.id;
          const u = e.message.usage || {};
          s.promptTokens = (u.input_tokens || 0) + (u.cache_read_input_tokens || 0) + (u.cache_creation_input_tokens || 0);
          if (s.promptTokens) send(id, { type: 'ctx_usage', used: s.promptTokens, context: s.ctx });
        } else if (e.type === 'message_delta' && e.usage && s.promptTokens) {
          send(id, { type: 'ctx_usage', used: s.promptTokens + (e.usage.output_tokens || 0), context: s.ctx });
        }
        else if (e.type === 'content_block_start' && e.content_block && (e.content_block.type === 'text' || e.content_block.type === 'thinking')) {
          s.deltas.add(s.current);
          send(id, { type: 'block_start', kind: e.content_block.type });
        } else if (e.type === 'content_block_delta' && e.delta) {
          if (e.delta.type === 'text_delta') {
            send(id, { type: 'delta', text: e.delta.text });
            genToken(s, false);
          } else if (e.delta.type === 'thinking_delta') {
            send(id, { type: 'delta', text: e.delta.thinking });
            genToken(s, true);
          } else if (e.delta.type === 'input_json_delta') genToken(s, false);
        } else if (e.type === 'message_stop') genEnd(s);
        break;
      }
      case 'assistant': {
        // After compacting, Claude Code sends the command output it kept (such as an earlier failed
        // /compact) once more, with its original time and id. Showing it again would look like the
        // result of this turn.
        const old = Date.parse(m.timestamp) < s.turnAt || s.seen.has(m.uuid);
        s.seen.add(m.uuid);
        if (m.local_command_source && old) break;
        if (m.local_command_outcome && m.local_command_outcome.kind === 'failed') s.commandFailed = true;
        const streamed = s.deltas.has(m.message.id);
        for (const b of m.message.content || []) {
          if (b.type === 'tool_use') send(id, { type: 'tool_use', toolId: b.id, name: b.name, input: short(b.input, /^Task/.test(b.name) ? 60000 : 4000) });
          else if (!streamed && b.type === 'text' && b.text) {
            send(id, { type: 'block_start', kind: 'text' });
            send(id, { type: 'delta', text: b.text });
          }
        }
        break;
      }
      case 'user': {
        const content = m.message && m.message.content;
        if (Array.isArray(content))
          for (const b of content)
            if (b.type === 'tool_result')
              send(id, { type: 'tool_result', toolId: b.tool_use_id, ok: !b.is_error, result: short(toolResultText(b.content).replace(/^PreToolUse:\w+ hook error: /, ''), 3000), image: toolResultImage(b.content) });
        break;
      }
      case 'result': {
        genEnd(s);
        s.busy = false;
        s.quietSince = Date.now();
        const t = s.turn || { tokens: 0, thinking: 0, genSeconds: 0, ttft: null, calls: 0 };
        s.turn = null;
        const u = m.usage || {};
        const tokens = u.output_tokens || t.tokens;
        send(id, {
          type: 'result',
          subtype: m.subtype,
          turns: m.num_turns,
          durationMs: m.duration_ms,
          isError: !!m.is_error,
          // A command such as /compact that failed: Claude Code still reports the turn as a success.
          commandFailed: s.commandFailed || undefined,
          text: typeof m.result === 'string' ? short(m.result, 500) : '',
          stats: {
            tokens,
            thinking: t.thinking,
            tps: t.genSeconds > 0 ? Math.round((tokens / t.genSeconds) * 10) / 10 : 0,
            ttft: t.ttft,
            calls: t.calls,
            prompt: (u.input_tokens || 0) + (u.cache_read_input_tokens || 0) + (u.cache_creation_input_tokens || 0) || undefined,
          },
        });
        break;
      }
    }
  }
}

// Attached files are saved in <session folder>/uploads/ (never overwriting); images are shown
// to the model directly. Returns the message content for the SDK.
function saveUpload(cwd, f) {
  const dir = path.join(cwd, 'uploads');
  fs.mkdirSync(dir, { recursive: true });
  const clean = String(f.name || 'file').replace(/[<>:"/\\|?*\x00-\x1f]/g, '_').replace(/^\.+/, '').slice(0, 120) || 'file';
  const ext = path.extname(clean);
  const stem = clean.slice(0, clean.length - ext.length);
  let name = clean;
  const data = Buffer.from(String(f.data || ''), 'base64');
  for (let i = 1; fs.existsSync(path.join(dir, name)); i++) {
    // The same file again, e.g. after "Try again": the one that's there will do.
    const at = path.join(dir, name);
    if (fs.statSync(at).size === data.length && fs.readFileSync(at).equals(data)) return 'uploads/' + name;
    name = `${stem} (${i})${ext}`;
  }
  fs.writeFileSync(path.join(dir, name), data);
  return 'uploads/' + name;
}

function messageContent(s, cmd) {
  let text = String(cmd.content || '');
  const saved = (cmd.files || []).map((f) => saveUpload(s.cwd, f));
  const notes = (cmd.notes || []).filter(Boolean);
  if (notes.length) text = [text, ...notes].filter(Boolean).join('\n\n');
  if (saved.length) text = [text, saved.map((p) => `[Attached file, saved in this folder as ${p}${reader && reader.isDocument(p) ? `; ${READ_DOCUMENT} reads it` : ''}]`).join('\n')].filter(Boolean).join('\n\n');
  const images = (cmd.images || [])
    .map((url) => /^data:(image\/[a-z+]+);base64,(.+)$/.exec(String(url)))
    .filter(Boolean)
    .map((m) => ({ type: 'image', source: { type: 'base64', media_type: m[1], data: m[2] } }));
  if (!images.length) return text || '(see attached)';
  return [...images, { type: 'text', text: text || (images.length > 1 ? 'Here are some images.' : 'Here is an image.') }];
}

// Rewinding to before a message: finds it in Claude Code's own copy of the conversation and
// returns the id of the entry before it (where to resume from), or 'start' if it is the first.
// Null if it isn't there, e.g. because it was compacted.
async function findRewindPoint(cmd) {
  const dir = insideRoots(cmd.cwd);
  if (!dir) throw new Error('This computer doesn\'t allow that folder.');
  const all = await getSessionMessages(cmd.session, { dir });
  let i = cmd.uuid ? all.findIndex((m) => m.uuid === cmd.uuid) : -1;
  if (i < 0 && !cmd.uuid && cmd.content) {
    // Sent before messages had ids: the same text, sent closest to the same time.
    const textOf = (m) => {
      const c = m.message && m.message.content;
      return typeof c === 'string' ? c : Array.isArray(c) ? c.filter((b) => b.type === 'text').map((b) => b.text).join('\n') : '';
    };
    const off = (m) => Math.abs((Date.parse(m.timestamp) || 0) - cmd.at);
    all.forEach((m, j) => {
      if (m.type !== 'user' || m.isCompactSummary) return;
      const t = textOf(m).trim();
      const same = t === cmd.content || (cmd.attached && t.startsWith(cmd.content + '\n\n'));
      if (same && (i < 0 || off(m) < off(all[i]))) i = j;
    });
  }
  return i < 0 ? null : i === 0 ? 'start' : all[i - 1].uuid;
}

// The website's mode names (bridge/hosts.js) and the SDK's.
function siteMode(m) {
  return ['default', 'acceptEdits', 'allowAll', 'plan'].includes(m) ? m : 'default';
}
function sdkMode(m) {
  return m === 'plan' ? 'plan' : m === 'acceptEdits' || m === 'allowAll' ? 'acceptEdits' : 'default';
}

async function handleCommand(cmd) {
  const id = cmd.chatId;
  try {
    switch (cmd.type) {
      case 'mode': {
        // Takes effect at once in a running session; otherwise with its next message (the
        // bridge sends the saved mode along with it).
        const s = sessions.get(id);
        const mode = siteMode(cmd.mode);
        if (s) {
          s.mode = mode;
          s.allow.clear();
          await s.q.setPermissionMode(sdkMode(mode));
          // Commands already waiting for approval follow the new mode too.
          if (mode === 'allowAll') allowWaiting(s, () => true);
        }
        send(id, { type: 'mode', mode });
        break;
      }
      case 'model': {
        // Switched on the website: the next message restarts the session on the new model.
        const s = sessions.get(id);
        if (s && s.requested !== (cmd.model || '')) {
          await retire(s);
          log(`Session ${id}: switching to ${cmd.model || 'the default model'} with the next message`);
        }
        break;
      }
      case 'aside':
        await answerAside(cmd);
        break;
      case 'aside_stop':
        asides.get(cmd.asideId)?.abort();
        break;
      case 'message': {
        await opening.get(id)?.catch(() => {});
        let s = sessions.get(id);
        // The model was changed while this computer was offline, a switch is in progress, or the
        // conversation was rewound (a running session still has all of it).
        if (s && (s.retired || cmd.resumeAt || s.requested !== (cmd.model || '') || s.limit !== (cmd.limit ? cmd.limit.place : ''))) {
          await retire(s);
          s = null;
        }
        if (!s) s = await openSession(id, cmd);
        else if (cmd.permissionMode && siteMode(cmd.permissionMode) !== s.mode) {
          // Changed on the website while this computer was offline.
          s.mode = siteMode(cmd.permissionMode);
          await s.q.setPermissionMode(sdkMode(s.mode)).catch(() => {});
        }
        s.allow = allowSet(cmd.alwaysAllow);
        s.push(messageContent(s, cmd), cmd.uuid);
        break;
      }
      case 'rewind': {
        const answer = { type: 'rewind_point', requestId: cmd.requestId };
        try {
          send(id, { ...answer, point: await findRewindPoint(cmd) });
        } catch (e) {
          log(`Rewinding ${id} failed: ${e.message}`);
          send(id, { ...answer, error: e.message });
        }
        break;
      }
      case 'permission': {
        const s = sessions.get(id);
        const p = s && s.perms.get(cmd.requestId);
        if (!p) return send(id, { type: 'permission_resolved', requestId: cmd.requestId, allow: false, stale: true });
        s.perms.delete(cmd.requestId);
        if (ASKS.has(p.toolName)) return answerAsk(s, p, cmd);
        if (cmd.allow) {
          // Outside the folder, only what Claude Code suggests for that path is allowed, for this session.
          const rules = cmd.always && p.blockedPath ? p.suggestions.map((r) => ({ ...r, destination: 'session' })) : [];
          p.resolve({ behavior: 'allow', updatedInput: p.input, ...(rules.length ? { updatedPermissions: rules } : {}) });
          if (cmd.always && !p.blockedPath) {
            const kind = allowKind(p.toolName);
            s.allow.add(kind);
            allowWaiting(s, (w) => allowKind(w.toolName) === kind);
          }
        } else p.resolve({ behavior: 'deny', message: cmd.message || 'The user denied this from the website.' });
        send(id, { type: 'permission_resolved', requestId: cmd.requestId, allow: !!cmd.allow, always: !!cmd.always });
        break;
      }
      case 'interrupt': {
        const s = sessions.get(id);
        if (s) {
          for (const [rid, p] of s.perms) {
            p.resolve({ behavior: 'deny', message: 'Stopped by the user.', interrupt: true });
            send(id, { type: 'permission_resolved', requestId: rid, allow: false });
          }
          s.perms.clear();
          await s.q.interrupt().catch(() => {});
        } else send(id, { type: 'ended' });
        break;
      }
      case 'end': {
        const s = sessions.get(id);
        if (s) {
          s.closed = true;
          if (s.wake) s.wake();
          s.q.close?.();
        }
        break;
      }
    }
  } catch (e) {
    log(`Command ${cmd.type} for ${id} failed: ${e.message}`);
    send(id, { type: 'error', message: e.message });
  }
}

// ------------------------------------------------- connection to bridge --
async function register() {
  const folders = folderList();
  lastFolders = JSON.stringify(folders);
  const r = await fetch(`${BRIDGE}/api/hosts/${HOST_ID}/register`, {
    method: 'POST',
    headers: H,
    body: JSON.stringify({
      name: NAME,
      os: `${os.type()} ${os.release()}`,
      platform: process.platform,
      roots: ROOTS,
      folders,
      sessions: [...sessions.keys()],
      bootId: BOOT_ID,
      claude: !!CLAUDE,
      managed: opt.managed,
    }),
  });
  if (r.status === 401) throw Object.assign(new Error('The bridge rejected the access token.'), { fatal: !opt.managed });
  if (!r.ok) throw new Error('bridge returned ' + r.status);
  findsPictures = !!(await r.json().catch(() => ({}))).pictures;
}

async function listen() {
  const r = await fetch(`${BRIDGE}/api/hosts/${HOST_ID}/commands`, { headers: H });
  if (!r.ok) throw new Error('bridge returned ' + r.status);
  const dec = new TextDecoder();
  let buf = '';
  for await (const chunk of r.body) {
    buf += dec.decode(chunk, { stream: true });
    let i;
    while ((i = buf.indexOf('\n\n')) >= 0) {
      const block = buf.slice(0, i);
      buf = buf.slice(i + 2);
      for (const line of block.split('\n')) {
        if (!line.startsWith('data:')) continue;
        let cmd;
        try {
          cmd = JSON.parse(line.slice(5));
        } catch {
          continue;
        }
        if (cmd.type === 'ping') continue;
        handleCommand(cmd);
      }
    }
  }
}

// Started by the bridge: quit when the bridge is gone (on Windows a killed parent leaves children running).
if (opt.managed) {
  const parent = process.ppid;
  setInterval(() => {
    try {
      process.kill(parent, 0);
    } catch {
      log('The bridge stopped; exiting.');
      process.exit(0);
    }
  }, 3000).unref();
}

// Re-register when folders are added, removed or renamed in a root, so the website's list is current.
let lastFolders = '';
let refreshTimer = null;
function refreshFolders() {
  clearTimeout(refreshTimer);
  refreshTimer = setTimeout(async () => {
    const now = JSON.stringify(folderList());
    if (now === lastFolders) return;
    try {
      await register();
      log('Folder list updated.');
    } catch {}
  }, 1500);
}
for (const root of ROOTS) {
  try {
    fs.watch(root, { persistent: false }, refreshFolders);
  } catch {}
}
setInterval(refreshFolders, 60000).unref();

async function main() {
  if (!CLAUDE) log('Warning: the `claude` command was not found. Install Claude Code, or set CLAUDE_CODE_PATH.');
  log(`claude-remote "${NAME}" -> ${BRIDGE}`);
  log(`Allowed folders: ${ROOTS.join(', ')}`);
  let delay = 1000;
  for (;;) {
    try {
      await register();
      log('Connected. Sessions can now be started from the website.');
      delay = 1000;
      await listen();
      log('Connection to the bridge closed. Reconnecting…');
    } catch (e) {
      if (e.fatal) {
        console.error(e.message + ' Run claude-local --setup, or pass --token.');
        process.exit(1);
      }
      log(`Can't reach the bridge (${e.message}). Retrying in ${Math.round(delay / 1000)} s…`);
    }
    await sleep(delay);
    delay = Math.min(delay * 2, 30000);
  }
}

main();
