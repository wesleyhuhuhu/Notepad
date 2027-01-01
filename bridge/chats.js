'use strict';
// Chats stored on this PC, and replies that run in the background.
//
// Every chat is a folder in bridge/chats/<id>/ with chat.json (the messages) and files/ (the full
// images sent with them). Replies and compactions run here, not in the browser: closing the tab
// or losing the connection doesn't stop them. Any number of devices can watch a chat live; each
// change goes out as an event with an increasing `seq`, so a device that reconnects asks for
// "everything after seq N" and catches up.

const fs = require('fs');
const fsp = fs.promises;
const path = require('path');
const crypto = require('crypto');
const documents = require('./documents');
const checklist = require('./checklist');

module.exports = function createChats(d) {
  const { cfg, log, friendlyError, httpError, readJson, json, openEventStream } = d;
  // Which GPU a model runs on: chats for different ones don't wait for each other.
  const laneOf = d.laneOf || (() => 'main');
  const ROOT = path.join(__dirname, 'chats');
  const TRASH = path.join(ROOT, '.trash');
  const BUFFER_MAX = 20000; // events kept per chat for devices that reconnect
  const BUFFER_IDLE_MS = 10 * 60 * 1000;

  const newId = () => Date.now().toString(36) + crypto.randomBytes(5).toString('hex');
  const validId = (id) => typeof id === 'string' && /^[a-z0-9]{8,40}$/.test(id);
  const dirOf = (id) => path.join(ROOT, id);

  const chats = new Map(); // id -> chat, all kept in memory (text and small thumbnails only)
  const marks = require('./read-marks')(path.join(__dirname, 'read-marks.json'), log);
  const watchers = new Map(); // chat id -> Set of send functions
  const listWatchers = new Map(); // send function for /api/events -> which owner's chats it shows
  const buffers = new Map(); // chat id -> { events, timer }
  const saveTimers = new Map();
  const locks = new Map();
  const running = new Map(); // chat id -> AbortController of its active run
  let queue = []; // chat ids waiting for the model, in order
  let code = null; // Claude Code sessions (hosts.js), set by setCode()
  const pumping = new Set(); // lanes (GPUs) with a run going

  // ------------------------------------------------------------ storage --
  function withLock(id, fn) {
    const prev = locks.get(id) || Promise.resolve();
    const run = prev.then(fn, fn);
    locks.set(id, run.catch(() => {}));
    return run;
  }

  // Written so a power cut or a Windows crash can't cost the chat: the new file is on the disk
  // (sync) before it replaces the old one, and the version before it stays as chat.json.bak.
  // Without the sync, Windows can keep the new file's name and size but lose its contents.
  async function writeChat(file, text) {
    const fh = await fsp.open(file + '.tmp', 'w');
    try {
      await fh.writeFile(text, 'utf8');
      await fh.sync();
    } finally {
      await fh.close();
    }
    await fsp.rename(file, file + '.bak').catch(() => {}); // a new chat has no older version
    await fsp.rename(file + '.tmp', file);
  }

  async function readChat(dir) {
    const file = path.join(dir, 'chat.json');
    try {
      return JSON.parse(await fsp.readFile(file, 'utf8'));
    } catch (err) {
      const chat = await fsp.readFile(file + '.bak', 'utf8').then(JSON.parse).catch(() => null);
      if (!chat) throw err;
      log(`Chat ${chat.id}: chat.json was damaged (${err.message}); using the version saved before it`);
      return chat;
    }
  }

  function saveNow(chat) {
    clearTimeout(saveTimers.get(chat.id));
    saveTimers.delete(chat.id);
    return withLock(chat.id, async () => {
      if (!chats.has(chat.id)) return; // deleted meanwhile
      const dir = dirOf(chat.id);
      await fsp.mkdir(dir, { recursive: true });
      await writeChat(path.join(dir, 'chat.json'), JSON.stringify(chat));
    }).catch((e) => log(`Could not save chat ${chat.id}: ${e.message}`));
  }

  function saveSoon(chat) {
    if (saveTimers.has(chat.id)) return;
    saveTimers.set(chat.id, setTimeout(() => saveNow(chat), 1000));
  }

  async function init() {
    await fsp.mkdir(ROOT, { recursive: true });
    for (const e of await fsp.readdir(ROOT, { withFileTypes: true })) {
      if (!e.isDirectory() || !validId(e.name)) continue;
      try {
        const chat = await readChat(path.join(ROOT, e.name));
        chats.set(chat.id, chat);
        let changed = false;
        for (const m of chat.messages)
          if (m.role === 'aside' && m.state === 'pending') {
            Object.assign(m, { state: 'error', error: 'The bridge restarted before this was answered.' });
            changed = true;
          }
        for (const q of chat.queued || []) if (q.now) { delete q.now; changed = true; } // they wait for you now
        if (checklist.catchUp(chat)) changed = true;
        if (changed && !chat.run) await saveNow(chat);
        if (chat.run) {
          // The bridge stopped while this chat was replying or compacting.
          const a = chat.messages.find((m) => m.id === chat.run.messageId);
          if (a) {
            a.notice = '';
            a.error = 'Stopped: the bridge restarted before this reply finished.';
          }
          chat.lastRun = { state: 'stopped', kind: chat.run.kind, at: Date.now() };
          delete chat.run;
          // Past anything a device saw before the restart, so it reloads instead of waiting.
          chat.seq = (chat.seq || 0) + 1000;
          await saveNow(chat);
        }
      } catch (err) {
        log(`Skipped chat folder ${e.name}: ${err.message}`);
      }
    }
    log(`Chats: ${chats.size} stored in ${ROOT}`);
  }

  // ------------------------------------------------------------- users --
  // Every chat belongs to the user who started it (bridge/server.js, "users" in config.json).
  // Chats from before users existed belong to the owner (the accessToken). Each user sees only
  // their own chats; an admin can also look at another user's chats, or everyone's.
  const OWNER = 'owner';
  const ownerOf = (c) => c.owner || OWNER;
  const canSee = (user, c) => !user || user.admin || ownerOf(c) === user.id;
  // Whose chats a list shows: your own, or (admins only) ?as=<user id> or ?as=all.
  function viewOf(user, url) {
    const as = url && url.searchParams.get('as');
    if (!user) return OWNER;
    if (as && user.admin) return as;
    return user.id;
  }
  // The files a chat's replies may use: its project, and whose general notes.
  const reach = (chat) => {
    const who = ownerOf(chat);
    d.people.need(who, chat.project);
    return { project: chat.project || null, ...(d.people.limited(who) ? { who } : {}) };
  };
  // How much a model should think in a chat: what its owner picked (bridge/thinking.js). It stays the same
  // until the reply or task is done, or the model would read everything again halfway.
  const levels = new WeakMap(); // run -> { model: level }
  function levelIn(chat) {
    const run = chat.run || {};
    if (!levels.has(run)) levels.set(run, {});
    const seen = levels.get(run);
    return (model) => (model in seen ? seen[model] : (seen[model] = d.thinking.level(ownerOf(chat), model)));
  }
  const inView = (view, c) => view === 'all' || ownerOf(c) === view;

  // -------------------------------------------------- opening a long chat --
  // Most of a long Codepad session is thinking and command output, which stay folded until someone
  // opens them (9 of 10 MB in one of them). GET /api/chats/<id>?brief=1 leaves them out and marks where
  // (`later`); GET /api/chats/<id>/messages/<message id> sends one message whole, for when they're opened.
  const SHORT = 200;
  const LINE = ['command', 'file_path', 'pattern', 'path', 'url', 'query', 'element', 'target', 'text', 'key']; // what the line of a step is made of
  const cut = (s, max) => (typeof s === 'string' && s.length > max ? s.slice(0, max) + '…' : s);
  // The files named in the part of a command that's left out. The website and the app make links of the
  // files that steps name, and read them from `filename` too.
  function namesIn(s, cwd) {
    const folder = String(cwd || '').split(/[\\/]+/).filter(Boolean).map((x) => x.replace(/[.*+?^${}()|[\]\\]/g, '\\$&'));
    const own = folder.length ? s.replace(new RegExp(folder.join('[\\\\/]+').replace(/^([a-z]):/i, '(?:$1:|/$1)') + '[\\\\/]+', 'gi'), ' ') : s;
    const all = own.match(/(?<![\w.@+~:\\/-])(?:\.[\\/])?(?:[\w@+-][\w.@+-]*[\\/])*[\w@+-][\w.@+-]*\.[a-z]\w{0,5}(?![\w.-])/gi) || [];
    return [...new Set(all)].join('\n').slice(0, 1500);
  }
  function briefInput(input, cwd) {
    let a = input;
    if (typeof a === 'string') try { a = JSON.parse(a); } catch { return cut(a, SHORT); }
    if (!a || typeof a !== 'object') return a;
    const out = Object.fromEntries(LINE.filter((k) => a[k] !== undefined).map((k) => [k, cut(a[k], SHORT)]));
    const names = typeof a.filename === 'string' ? cut(a.filename, SHORT) : size(a.command) > SHORT ? namesIn(String(a.command).slice(SHORT - 80), cwd) : '';
    return names ? { ...out, filename: names } : out;
  }
  const size = (v) => (v === undefined ? 0 : typeof v === 'string' ? v.length : JSON.stringify(v).length);
  function briefBlock(b, cwd) {
    if (b.type === 'thinking') return /\S/.test(b.text) ? { type: b.type, text: '', later: true } : b;
    if ((b.type !== 'tool' && b.type !== 'permission') || b.state === 'pending' || b.toolName === 'AskUserQuestion' || (!b.shot && size(b.input) + size(b.result) <= SHORT)) return b;
    const out = { ...b, input: briefInput(b.input, cwd), later: true };
    if (size(b.result) > SHORT) delete out.result;
    return out;
  }
  function briefMessage(m, cwd) {
    if (m.blocks) {
      // The id of a step only matters until its output is there.
      const blocks = m.blocks.map((b) => briefBlock(b, cwd)).map((b) => (b.type === 'tool' && b.ok !== undefined ? { ...b, id: undefined } : b));
      return { ...m, blocks, later: blocks.some((b) => b.later) || undefined };
    }
    if (m.role !== 'assistant') return m;
    const out = { ...m };
    if (size(m.reasoning) > SHORT) Object.assign(out, { reasoning: '', later: true });
    // The output of a step that worked is never shown in a chat, and of the earlier answers only how many there are.
    if (m.tools) out.tools = m.tools.map((t) => (t.ok ? { ...t, result: undefined } : t));
    if (m.versions) out.versions = m.versions.map(() => null);
    return out;
  }
  function briefChat(chat) {
    const now = chat.run && chat.run.messageId; // still being written: its changes go on from what's there
    const all = (list) => list.map((m) => (m.id === now ? m : briefMessage(m, chat.cwd)));
    return { ...chat, messages: all(chat.messages), ...(chat.rewound ? { rewound: { ...chat.rewound, messages: all(chat.rewound.messages) } } : {}) };
  }

  // ------------------------------------------------------------- events --
  const summaryOf = (c) => ({
    id: c.id,
    owner: ownerOf(c),
    kind: c.kind,
    title: c.title,
    project: c.project,
    createdAt: c.createdAt,
    updatedAt: c.updatedAt,
    state: c.run ? c.run.state : 'idle',
    lastRun: c.lastRun || null,
    read: marks.at(c.id), // read up to here, on any of its owner's devices
    messages: c.messages.length,
    host: c.host || undefined,
    cwd: c.cwd || undefined,
    waiting: c.waiting || 0,
    queued: (c.queued && c.queued.length) || undefined, // messages still to be sent
    origin: c.origin || undefined, // 'terminal': a Note session started in a terminal
    closed: c.closed || undefined,
  });

  // A list event about one chat goes only to the devices showing that chat's owner; others (hosts) go to all.
  function broadcastList(ev, chat) {
    for (const [send, w] of listWatchers) if (!chat || inView(w.view, chat)) send(typeof ev === 'function' ? ev(w.user) : ev);
  }
  const listChanged = (chat) => broadcastList({ type: 'chat', chat: summaryOf(chat) }, chat);

  function emit(chat, ev) {
    // A copy: this event may be sent again to a device that reconnects, followed by the changes since.
    if (ev.message && typeof ev.message === 'object') ev = { ...ev, message: structuredClone(ev.message) };
    chat.seq = (chat.seq || 0) + 1;
    ev.seq = chat.seq;
    let b = buffers.get(chat.id);
    if (!b) buffers.set(chat.id, (b = { events: [], timer: null }));
    b.events.push(ev);
    if (b.events.length > BUFFER_MAX) b.events.splice(0, b.events.length - BUFFER_MAX);
    clearTimeout(b.timer);
    b.timer = setTimeout(() => buffers.delete(chat.id), BUFFER_IDLE_MS);
    for (const send of watchers.get(chat.id) || []) send(ev);
    saveSoon(chat);
  }

  // --------------------------------------------- what goes to the model --
  // The latest summary (if any) plus the messages after it that aren't compacted.
  function sendable(messages) {
    let s = -1;
    for (let i = messages.length - 1; i >= 0; i--) {
      if (messages[i].role === 'summary' && !messages[i].archived) {
        s = i;
        break;
      }
    }
    const live = messages
      .slice(s + 1)
      .filter((m) => m.role !== 'summary' && m.role !== 'aside' && !m.archived && (m.role === 'user' || m.content));
    return { summary: s >= 0 ? messages[s] : null, live };
  }

  const MIME = { jpg: 'image/jpeg', jpeg: 'image/jpeg', png: 'image/png', webp: 'image/webp', gif: 'image/gif' };

  async function apiMessage(chat, m) {
    if (m.role === 'user' && m.attachments && m.attachments.length) {
      const urls = [];
      const texts = [];
      for (const a of m.attachments) {
        if (a.kind === 'file') {
          const text = await fsp.readFile(path.join(dirOf(chat.id), 'files', a.files[0]), 'utf8').catch(() => null);
          const name = a.name.replace(/["<>]/g, '');
          texts.push(text === null ? `[The file "${name}" was attached here earlier but is no longer available.]`
            : `<file name="${name}">\n${text}\n</file>${a.kept ? `\n[Only the first ${a.kept} of the file's ${a.chars} characters are above; the rest was left out because of its length.]` : ''}`);
          continue;
        }
        for (const f of a.files || []) {
          try {
            const buf = await fsp.readFile(path.join(dirOf(chat.id), 'files', f));
            urls.push(`data:${MIME[path.extname(f).slice(1)] || 'image/jpeg'};base64,${buf.toString('base64')}`);
          } catch {}
        }
      }
      const notes = m.attachments.map((a) => a.note).filter(Boolean);
      if (urls.length) {
        const intro = [...texts, m.content || (urls.length > 1 ? 'Here are some images.' : 'Here is an image.'), ...notes].join('\n\n');
        return { role: 'user', content: [{ type: 'text', text: intro }, ...urls.map((url) => ({ type: 'image_url', image_url: { url } }))] };
      }
      if (texts.length) return { role: 'user', content: [...texts, m.content || (texts.length > 1 ? 'Here are some files.' : 'Here is a file.')].join('\n\n') };
      const gone = m.attachments
        .map((a) => `[${a.kind === 'video' ? 'A video' : 'An image'} ("${a.name}") was attached here earlier but is no longer available.]`)
        .join('\n');
      return { role: 'user', content: [m.content, gone].filter(Boolean).join('\n\n') };
    }
    return { role: m.role, content: m.content };
  }

  async function payloadOf(chat, summary, live) {
    const out = summary ? [{ role: 'summary', content: summary.content }] : [];
    for (const m of live) out.push(await apiMessage(chat, m));
    return out;
  }

  // The model summarized the first `count` live messages: mark them compacted and put the summary after them.
  function applyCompaction(chat, ev, prev, live) {
    const victims = live.slice(0, ev.count);
    for (const m of victims) m.archived = true;
    if (prev) prev.archived = true;
    const s = {
      id: newId(),
      role: 'summary',
      content: ev.summary,
      auto: !!ev.auto,
      progressSaved: !!ev.progressSaved,
      count: ev.count + ((prev && prev.count) || 0),
      tokensBefore: ev.tokensBefore,
      tokensAfter: ev.tokensAfter,
      context: ev.context,
      at: Date.now(),
    };
    const last = victims[victims.length - 1];
    chat.messages.splice(last ? chat.messages.indexOf(last) + 1 : chat.messages.length, 0, s);
    return { type: 'compacted', summary: s, archived: [...victims, ...(prev ? [prev] : [])].map((m) => m.id), after: last ? last.id : null };
  }

  // -------------------------------------------------------------- runs --
  function setRun(chat, run) {
    chat.run = run;
    delete chat.rewound; // the conversation went on: the rewind can't be undone any more
    emit(chat, { type: 'run', state: run.state, kind: run.kind, messageId: run.messageId || null });
    listChanged(chat);
  }

  function endRun(chat, state, error) {
    const kind = chat.run ? chat.run.kind : 'reply';
    const messageId = chat.run ? chat.run.messageId : null;
    const turn = messageId && chat.messages.find((m) => m.id === messageId);
    if (turn && turn.blocks) {
      for (const b of turn.blocks) if (b.type === 'permission' && b.state === 'pending') b.state = 'expired';
      turn.notice = '';
    }
    chat.waiting = 0;
    delete chat.run;
    running.delete(chat.id);
    chat.lastRun = { state, kind, at: Date.now() };
    chat.updatedAt = Date.now();
    emit(chat, { type: 'run', state, kind, messageId, error: error || undefined });
    listChanged(chat);
    saveNow(chat);
    log(`Chat "${chat.title || chat.id}": ${kind} ${state}${error ? ` (${error})` : ''}`);
    // After a Stop or an error the queue waits for you, except for a message you chose to send now.
    if (chat.queued && (state === 'done' || chat.queued[0].now)) setImmediate(() => sendNext(chat));
  }

  // The model a message asks for, if the chat's owner may use it. Without one it's the model in use.
  const asked = (chat, body) => (typeof body.model === 'string' && body.model ? d.modelFor(ownerOf(chat), body.model) : undefined);

  const laneOfChat = (chat) => laneOf((chat.run && chat.run.opts && chat.run.opts.model) || '');

  function enqueue(chat) {
    queue.push(chat.id);
    pump(laneOfChat(chat));
  }

  // One run at a time per lane, in order.
  async function pump(lane) {
    if (pumping.has(lane)) return;
    pumping.add(lane);
    try {
      for (;;) {
        const i = queue.findIndex((id) => {
          const c = chats.get(id);
          return !c || !c.run || c.run.state !== 'queued' || laneOfChat(c) === lane;
        });
        if (i < 0) break;
        const chat = chats.get(queue.splice(i, 1)[0]);
        if (!chat || !chat.run || chat.run.state !== 'queued') continue;
        const ac = new AbortController();
        running.set(chat.id, ac);
        setRun(chat, { ...chat.run, state: 'running', startedAt: Date.now() });
        try {
          if (chat.run.kind === 'compact') await runCompact(chat, ac.signal);
          else await runReply(chat, ac.signal);
        } catch (e) {
          log(`Run error in chat ${chat.id}: ${e.message}`);
          if (chat.run) endRun(chat, 'error', friendlyError(e));
        }
      }
    } finally {
      pumping.delete(lane);
    }
  }

  async function runReply(chat, signal) {
    const opts = chat.run.opts || {};
    const a = chat.messages.find((m) => m.id === chat.run.messageId);
    if (!a) return endRun(chat, 'error', 'The reply message is missing.');
    const before = chat.messages.slice(0, chat.messages.indexOf(a));
    const { summary: prev, live } = sendable(before);
    let firstPrompt = 0;
    a.model = (await d.modelState(opts.model).catch(() => ({}))).id || undefined; // named when a reply has versions
    if (a.versions) emit(chat, { type: 'answered_by', id: a.id, model: a.model });
    const send = (ev) => {
      switch (ev.type) {
        case 'compacted':
          return emit(chat, applyCompaction(chat, ev, prev, live));
        case 'context':
          a.ctxEstimate = ev.estimate;
          a.ctxContext = ev.context;
          return emit(chat, { type: 'context', id: a.id, estimate: ev.estimate, context: ev.context });
        case 'usage': {
          // What the next message will start from: this request's prompt plus the visible answer.
          // Tool results from this reply are not sent again, so later steps only count as the peak.
          if (!firstPrompt) firstPrompt = ev.prompt;
          const peak = Math.max((a.usage && a.usage.peak) || 0, ev.prompt + ev.completion);
          a.usage = { used: firstPrompt + Math.max(0, ev.completion - ev.reasoning), peak, context: ev.context };
          // Stats: tokens, tokens per second, time to first token, prompt size.
          const st = a.stats || { tokens: 0, thinking: 0, genSeconds: 0, ttft: ev.ttft, prompt: ev.prompt, rounds: 0 };
          st.tokens += ev.completion || 0;
          st.thinking += ev.reasoning || 0;
          st.genSeconds += ev.genSeconds || 0;
          st.rounds++;
          st.tps = st.genSeconds > 0 ? Math.round((st.tokens / st.genSeconds) * 10) / 10 : 0;
          a.stats = st;
          return emit(chat, { type: 'usage', id: a.id, usage: a.usage, stats: a.stats });
        }
        case 'token':
          a.content += ev.text;
          break;
        case 'reasoning':
          a.reasoning = (a.reasoning || '') + ev.text;
          break;
        case 'round_end':
          if (a.content && !a.content.endsWith('\n\n')) a.content += '\n\n';
          break;
        case 'tool_call':
          a.tools.push({ id: ev.id, name: ev.name, args: ev.args });
          break;
        case 'tool_result': {
          const t = a.tools.find((x) => x.id === ev.id);
          if (t) {
            t.ok = ev.ok;
            t.result = ev.result;
          }
          break;
        }
        case 'status':
          a.notice = ev.text;
          break;
        case 'gen':
          // Live progress isn't saved; it goes to the devices that are watching.
          for (const send of watchers.get(chat.id) || []) send({ ...ev, id: a.id });
          return;
      }
      emit(chat, { ...ev, id: ev.type === 'claude_md_updated' ? undefined : a.id, toolId: ev.id });
    };

    try {
      await d.chatCore(
        {
          messages: await payloadOf(chat, prev, live),
          ...reach(chat),
          model: opts.model,
          allowEdits: opts.allowEdits,
          system: opts.system,
          level: levelIn(chat),
        },
        send,
        signal
      );
      a.notice = '';
      endRun(chat, 'done');
    } catch (e) {
      a.notice = '';
      if (signal.aborted) {
        if (!a.content) a.error = 'Stopped.';
        emit(chat, { type: 'error', id: a.id, message: a.error || '' });
        endRun(chat, 'stopped');
      } else {
        a.error = friendlyError(e);
        log('chat error: ' + e.message);
        emit(chat, { type: 'error', id: a.id, message: a.error });
        endRun(chat, 'error', a.error);
      }
    }
  }

  async function runCompact(chat, signal) {
    const opts = chat.run.opts || {};
    const { summary: prev, live } = sendable(chat.messages);
    const send = (ev) => {
      if (ev.type === 'compacted') return emit(chat, applyCompaction(chat, ev, prev, live));
      if (ev.type === 'status') return emit(chat, { type: 'compact_status', text: ev.text });
      emit(chat, ev);
    };
    try {
      await d.compactCore(
        {
          messages: await payloadOf(chat, prev, live),
          ...reach(chat),
          model: opts.model,
          allowEdits: opts.allowEdits,
          // The custom instructions of the last reply, so the request matches the chat's (cache reuse).
          system: chat.lastSystem,
          instructions: opts.instructions,
          saveProgress: opts.saveProgress,
        },
        send,
        signal
      );
      endRun(chat, 'done');
    } catch (e) {
      if (signal.aborted) endRun(chat, 'stopped');
      else endRun(chat, 'error', friendlyError(e));
    }
  }

  function stop(chat) {
    if (!chat.run) return false;
    const ac = running.get(chat.id);
    if (ac) {
      ac.abort();
      return true;
    }
    // Still waiting in the queue.
    queue = queue.filter((id) => id !== chat.id);
    const a = chat.run.messageId && chat.messages.find((m) => m.id === chat.run.messageId);
    if (a && !a.content) {
      a.error = 'Stopped.';
      emit(chat, { type: 'error', id: a.id, message: a.error });
    }
    endRun(chat, 'stopped');
    return true;
  }

  // ---------------------------------------------------------- messages --
  const IMAGE_RE = /^data:image\/(png|jpe?g|webp|gif);base64,([A-Za-z0-9+/]+=*)$/;
  const MAX_IMAGES = 24;

  const MAX_FILE_BYTES = 25 * 1024 * 1024;
  async function saveAttachments(chat, msgId, list, model) {
    const out = [];
    let n = 0;
    let bytes = 0;
    let room = -1; // characters left for the text of files, less when the model holds less
    for (const a of Array.isArray(list) ? list : []) {
      if (!a || typeof a !== 'object') continue;
      const files = [];
      if (a.kind === 'file') {
        const name = String(a.name || 'file').slice(0, 200);
        const buf = Buffer.from(typeof a.data === 'string' ? a.data : '', 'base64');
        bytes += buf.length;
        if (bytes > MAX_FILE_BYTES) throw httpError(413, 'Attached files can be up to 25 MB in total.');
        if (room < 0) {
          const ctx = d.contextOf ? await d.contextOf((await d.modelState(model)).id).catch(() => 0) : 0;
          room = Math.min(documents.MAX_CHARS, ctx ? Math.floor(ctx * 1.2) : Infinity);
        }
        let text;
        try {
          text = await documents.textOf(name, buf);
        } catch (e) {
          throw httpError(400, e.message);
        }
        const kept = documents.fit(text, room);
        room -= documents.weigh(kept);
        const file = `${msgId}-${n++}.txt`;
        await fsp.mkdir(path.join(dirOf(chat.id), 'files'), { recursive: true });
        await fsp.writeFile(path.join(dirOf(chat.id), 'files', file), kept);
        out.push({ kind: 'file', name, size: buf.length, chars: text.length, kept: kept.length < text.length ? kept.length : undefined, files: [file] });
        continue;
      }
      for (const url of Array.isArray(a.images) ? a.images : []) {
        const m = typeof url === 'string' && IMAGE_RE.exec(url);
        if (!m || n >= MAX_IMAGES) continue;
        const ext = m[1] === 'jpeg' ? 'jpg' : m[1];
        const name = `${msgId}-${n++}.${ext}`;
        await fsp.mkdir(path.join(dirOf(chat.id), 'files'), { recursive: true });
        await fsp.writeFile(path.join(dirOf(chat.id), 'files', name), Buffer.from(m[2], 'base64'));
        files.push(name);
      }
      if (!files.length) continue;
      out.push({
        kind: a.kind === 'video' ? 'video' : 'image',
        name: String(a.name || 'image').slice(0, 200),
        thumb: typeof a.thumb === 'string' && IMAGE_RE.test(a.thumb) && a.thumb.length < 200000 ? a.thumb : '',
        frames: files.length,
        note: typeof a.note === 'string' ? a.note.slice(0, 2000) : undefined,
        files,
      });
    }
    return out;
  }

  const titleFrom = (text) => {
    const t = String(text || '').replace(/\s+/g, ' ').trim();
    return t.length > 60 ? t.slice(0, 57).replace(/\s+\S*$/, '') + '…' : t;
  };

  function getChat(id, user) {
    const chat = validId(id) && chats.get(id);
    // Someone else's chat looks exactly like one that doesn't exist.
    if (!chat || !canSee(user, chat)) throw httpError(404, 'That chat no longer exists.');
    return chat;
  }

  async function createChat(body, user) {
    const owner = user && user.id !== OWNER ? { owner: user.id } : {};
    if (body.kind === 'code') {
      if (!code) throw httpError(400, 'Codepad sessions are not available on this bridge.');
      const extra = await code.validateNew(body, user);
      const now = Date.now();
      const chat = { id: newId(), kind: 'code', title: extra.title, project: null, createdAt: now, updatedAt: now, seq: 0, messages: [], ...owner, ...extra.fields };
      chats.set(chat.id, chat);
      await saveNow(chat);
      listChanged(chat);
      return chat;
    }
    const project = typeof body.project === 'string' && body.project ? body.project : null;
    if (user) d.people.need(user, project);
    if (project) await d.getProjectDir(project);
    const now = Date.now();
    const chat = { id: newId(), kind: 'chat', title: '', project, createdAt: now, updatedAt: now, seq: 0, messages: [], ...owner };
    chats.set(chat.id, chat);
    await saveNow(chat);
    listChanged(chat);
    return chat;
  }

  // `from`: it comes from the queue (sendNext).
  async function addMessage(chat, body, from) {
    if (chat.kind !== 'chat') throw httpError(400, 'This is not a model chat.');
    const busy = () => {
      if (chat.run) throw httpError(409, 'A reply is still running in this chat. Stop it first.');
    };
    busy();
    const text = typeof body.content === 'string' ? body.content.slice(0, 500000) : '';
    const userId = newId();
    const attachments = await saveAttachments(chat, userId, body.attachments, asked(chat, body));
    if (!text.trim() && !attachments.length) throw httpError(400, 'The message is empty.');
    const user = { id: userId, role: 'user', content: text, at: Date.now() };
    if (attachments.length) user.attachments = attachments;
    busy(); // saving the images took a moment
    if (from) { from.still(); from.taken(); }
    const a = { id: newId(), role: 'assistant', content: '', reasoning: '', tools: [], at: Date.now() };
    chat.messages.push(user, a);
    if (!chat.title) chat.title = titleFrom(text) || (attachments.length ? attachments[0].name : 'New chat');
    chat.updatedAt = Date.now();
    emit(chat, { type: 'message', message: user });
    emit(chat, { type: 'message', message: a });
    await startReply(chat, a, body);
    return { userId: user.id, assistantId: a.id };
  }

  async function startReply(chat, a, body) {
    const system = typeof body.system === 'string' ? body.system.slice(0, 20000) : undefined;
    chat.lastSystem = system;
    setRun(chat, {
      kind: 'reply',
      state: 'queued',
      messageId: a.id,
      opts: {
        model: asked(chat, body),
        allowEdits: body.allowEdits !== false,
        system,
      },
    });
    await saveNow(chat);
    enqueue(chat);
  }

  // ------------------------------------------------------------- queue --
  // Messages sent while something runs. Each goes out when the run before it is done (endRun). It
  // happens here, so the page can be closed. chat.queued: { id, content, attachments, at, error,
  // now } and the settings it was sent with; the full images and files wait in files/.
  const MAX_QUEUED = 20;
  const sendingNext = new Set(); // chat ids
  const fileOf = (chat, name) => path.join(dirOf(chat.id), 'files', name + '.json');
  const keep = async (chat, name, list) => {
    await fsp.mkdir(path.join(dirOf(chat.id), 'files'), { recursive: true });
    await fsp.writeFile(fileOf(chat, name), JSON.stringify(list));
  };
  const kept = (chat, name) => fsp.readFile(fileOf(chat, name), 'utf8').then(JSON.parse);
  const drop = (chat, name) => fsp.unlink(fileOf(chat, name)).catch(() => {});
  // What a list of attachments looks like while it waits.
  const shownOf = (list) =>
    list.map((a) => ({
      kind: a.kind === 'video' || a.kind === 'file' ? a.kind : 'image',
      name: String(a.name || 'file').slice(0, 200),
      thumb: typeof a.thumb === 'string' && IMAGE_RE.test(a.thumb) && a.thumb.length < 200000 ? a.thumb : '',
      frames: Array.isArray(a.images) ? a.images.length : undefined,
    }));

  function queueChanged(chat) {
    if (chat.queued && !chat.queued.length) delete chat.queued;
    emit(chat, { type: 'queue', queue: (chat.queued || []).map((q) => ({ ...q })) });
    listChanged(chat);
  }
  function unqueue(chat, q) {
    const i = (chat.queued || []).indexOf(q);
    if (i < 0) return false;
    chat.queued.splice(i, 1);
    queueChanged(chat);
    return true;
  }

  // { content, attachments, … }: adds a message, or sends it if nothing runs any more.
  // { remove: id }: takes one out and returns it, to edit it. { now: id }: stops what runs and sends it.
  async function queueMessage(chat, body) {
    const id = String(body.remove || body.now || '');
    if (id) {
      const q = (chat.queued || []).find((x) => x.id === id);
      if (!q) throw httpError(409, 'That message has already been sent.');
      if (body.remove) {
        const attachments = q.attachments ? await kept(chat, 'queued-' + q.id).catch(() => []) : [];
        if (!unqueue(chat, q)) throw httpError(409, 'That message has already been sent.');
        if (q.attachments) drop(chat, 'queued-' + q.id);
        // It may have been the one that couldn't be sent and held up the rest.
        if (q.error && !chat.run && chat.queued && !chat.queued[0].error) setImmediate(() => sendNext(chat));
        await saveNow(chat);
        return { ok: true, content: q.content, attachments };
      }
      for (const x of chat.queued) delete x.now;
      chat.queued.splice(chat.queued.indexOf(q), 1);
      chat.queued.unshift(q);
      delete q.error;
      if (chat.run) q.now = true; // endRun sends it
      queueChanged(chat);
      if (chat.run) chat.kind === 'code' ? code.stop(chat) : stop(chat);
      else await sendNext(chat);
      return { ok: true, error: q.error };
    }
    const list = (Array.isArray(body.attachments) ? body.attachments : []).filter((a) => a && typeof a === 'object');
    const content = typeof body.content === 'string' ? body.content.slice(0, 500000) : '';
    if (!content.trim() && !list.length) throw httpError(400, 'The message is empty.');
    if (!chat.run && !sendingNext.has(chat.id)) return { sent: true, ...(await (chat.kind === 'code' ? code.message(chat, body) : addMessage(chat, body))) };
    if ((chat.queued || []).length >= MAX_QUEUED) throw httpError(409, `Up to ${MAX_QUEUED} messages can wait. Remove one first.`);
    if (chat.kind === 'code') code.attachments(list); // refuses what it couldn't send later
    const text = (v, n) => (typeof v === 'string' && v ? v.slice(0, n) : undefined);
    const q = { id: newId(), content, at: Date.now(), model: text(body.model, 200), allowEdits: body.allowEdits !== false, system: text(body.system, 20000) };
    if (list.length) {
      await keep(chat, 'queued-' + q.id, list);
      q.attachments = shownOf(list);
    }
    chat.queued = [...(chat.queued || []), q];
    queueChanged(chat);
    if (!chat.run) setImmediate(() => sendNext(chat)); // it ended while the attachments were saved
    await saveNow(chat);
    return { queued: q.id };
  }

  async function sendNext(chat) {
    const q = chat.queued && chat.queued[0];
    if (!q || chat.run || sendingNext.has(chat.id) || !chats.has(chat.id)) return;
    sendingNext.add(chat.id);
    const from = {
      still() {
        if (!(chat.queued || []).includes(q)) throw httpError(409, 'Removed from the queue.');
      },
      taken: () => unqueue(chat, q),
    };
    try {
      const attachments = q.attachments ? await kept(chat, 'queued-' + q.id) : undefined;
      const body = { content: q.content, attachments, model: q.model, allowEdits: q.allowEdits, system: q.system };
      if (chat.kind === 'code') await code.message(chat, body, from);
      else await addMessage(chat, body, from);
      if (q.attachments) drop(chat, 'queued-' + q.id);
    } catch (e) {
      delete q.now;
      // Taken out meanwhile, or something else started first: then it goes out after that.
      if (!(chat.queued || []).includes(q) || chat.run) return;
      q.error = e.status ? e.message : friendlyError(e);
      log(`Chat "${chat.title || chat.id}": a queued message wasn't sent: ${e.message}`);
      queueChanged(chat);
    } finally {
      sendingNext.delete(chat.id);
    }
  }

  // --------------------------------------------------------- try again --
  // The last reply once more. In a chat the earlier answer stays as a version: a.versions has one
  // entry per version, null for the one on show (a.version), whose text is in the message itself.
  // A Codepad session goes back to before your message and sends it again.
  const PARTS = ['content', 'reasoning', 'tools', 'error', 'usage', 'stats', 'ctxEstimate', 'ctxContext', 'model', 'at'];
  const takeOut = (a) => Object.fromEntries(PARTS.map((k) => [k, a[k]]));
  function putIn(a, v) {
    for (const k of PARTS) {
      if (v[k] === undefined) delete a[k];
      else a[k] = v[k];
    }
  }

  async function retry(chat, body) {
    const busy = () => {
      if (chat.run || sendingNext.has(chat.id)) throw httpError(409, 'Something is still running in this chat. Stop it first.');
    };
    busy();
    const talk = chat.messages.filter((m) => m.role === 'user' || m.role === 'assistant');
    const a = talk[talk.length - 1];
    const user = talk[talk.length - 2];
    if (!a || a.role !== 'assistant' || a.archived || !user || user.role !== 'user' || (body.messageId && body.messageId !== a.id)) throw httpError(409, 'Only the last reply can be tried again.');
    if (chat.kind === 'code') {
      if (body.version !== undefined) throw httpError(400, 'Codepad sessions keep one version.');
      if (!rewindable(chat, chat.messages.indexOf(user))) throw httpError(400, 'This one can\'t be tried again: its message was compacted or is a command.');
      let attachments;
      if (user.attachments) {
        attachments = await kept(chat, 'sent-' + user.id).catch(() => null);
        if (!attachments) throw httpError(409, 'Its attachments aren\'t stored any more. Use Rewind on your message and attach them again.');
      }
      await rewind(chat, { messageId: user.id });
      try {
        return await code.message(chat, { content: user.content, attachments });
      } catch (e) {
        if (chat.rewound && !chat.run) await rewind(chat, { undo: true }).catch(() => {});
        throw e;
      }
    }
    a.versions = a.versions || [null];
    a.version = a.version || 0;
    const show = Number(body.version);
    if (body.version !== undefined) {
      if (show === a.version) return { ok: true };
      if (!a.versions[show]) throw httpError(404, 'That version no longer exists.');
      a.versions[a.version] = takeOut(a);
      putIn(a, a.versions[show]);
      a.versions[show] = null;
      a.version = show;
      emit(chat, { type: 'replace', message: a });
      await saveNow(chat);
      return { ok: true };
    }
    // One that never said anything isn't worth keeping.
    if ((a.content || '').trim()) {
      a.versions[a.version] = takeOut(a);
      a.version = a.versions.push(null) - 1;
    }
    putIn(a, { content: '', reasoning: '', tools: [], at: Date.now() });
    chat.updatedAt = Date.now();
    emit(chat, { type: 'replace', message: a });
    await startReply(chat, a, body);
    return { assistantId: a.id };
  }

  function startCompact(chat, body) {
    if (chat.kind !== 'chat') throw httpError(400, 'This is not a model chat.');
    if (chat.run) throw httpError(409, 'Something is still running in this chat. Stop it first.');
    const { summary, live } = sendable(chat.messages);
    if (!live.length) throw httpError(400, summary ? 'Nothing new to compact since the last summary.' : 'This chat is empty.');
    setRun(chat, {
      kind: 'compact',
      state: 'queued',
      opts: {
        model: asked(chat, body),
        allowEdits: body.allowEdits !== false,
        instructions: typeof body.instructions === 'string' ? body.instructions : '',
        saveProgress: body.saveProgress !== false,
      },
    });
    enqueue(chat);
  }

  // ----------------------------------------------------------- rewind --
  // Goes back to before one of the user's messages: it and everything after it leave the chat.
  // They are kept in chat.rewound, so it can be undone until something new runs (setRun). Compacted
  // messages can't be rewound to: the model only has their summary.
  function rewindable(chat, i) {
    const m = chat.messages[i];
    if (!m || m.role !== 'user' || m.archived) return false;
    if (chat.kind !== 'code') return true;
    // A command such as /compact isn't part of the conversation the agent keeps.
    if (chat.origin === 'terminal' || /^\//.test(m.content || '')) return false;
    // Sessions compacted before the `compacted` mark existed only have the text.
    return !chat.messages.slice(i + 1).some((x) => x.role === 'info' && (x.compacted || /^Conversation compacted/.test(x.content)));
  }

  async function rewind(chat, body) {
    if (chat.origin === 'terminal') throw httpError(400, 'Sessions started in a terminal can\'t be rewound here.');
    const busy = () => {
      if (chat.run || sendingNext.has(chat.id)) throw httpError(409, 'Something is still running in this chat. Stop it first.');
    };
    busy();
    if (body.undo) {
      const r = chat.rewound;
      if (!r) throw httpError(409, 'There is no rewind left to undo.');
      chat.messages.splice(r.at, 0, ...r.messages);
      chat.lastPrompt = r.lastPrompt || undefined;
      chat.resumeAt = r.resumeAt || undefined;
      delete chat.rewound;
      emit(chat, { type: 'restored' });
      listChanged(chat);
      await saveNow(chat);
      return { ok: true };
    }
    const m = chat.messages.find((x) => x.id === String(body.messageId || ''));
    if (!m || m.role !== 'user') throw httpError(404, 'That message is no longer in this chat.');
    if (!rewindable(chat, chat.messages.indexOf(m))) throw httpError(400, 'That message was compacted or is a command, so the chat can\'t go back to it.');
    // A session's own copy of the conversation has to be cut at the same place.
    const point = chat.kind === 'code' ? await code.rewindPoint(chat, m) : undefined;
    busy();
    const at = chat.messages.indexOf(m);
    if (at < 0) throw httpError(409, 'The chat changed in the meantime. Try again.');
    const removed = chat.messages.splice(at);
    const first = chat.rewound || { lastPrompt: chat.lastPrompt, resumeAt: chat.resumeAt, messages: [] };
    chat.rewound = { ...first, at, messages: [...removed, ...first.messages] };
    if (point) chat.resumeAt = point;
    // The size of the last call no longer applies; what the system prompt and tools take still does.
    if (chat.lastPrompt) chat.lastPrompt = { ...chat.lastPrompt, tokens: 0 };
    emit(chat, { type: 'rewound', from: m.id });
    listChanged(chat);
    await saveNow(chat);
    log(`Chat "${chat.title || chat.id}": rewound, ${removed.length} messages removed`);
    return { ok: true, content: m.content, attachments: (m.attachments || []).length };
  }

  // ---------------------------------------------------- side questions --
  // "/btw": a quick question about the conversation, answered while a reply or task goes on. The
  // question and its answer are one message with role 'aside', which the model never gets to see
  // again (sendable leaves it out, and a session's agent doesn't store it).
  const asides = new Map(); // message id -> AbortController

  async function aside(chat, body) {
    if (body.dismiss) {
      const m = chat.messages.find((x) => x.id === String(body.dismiss) && x.role === 'aside');
      if (!m) return { ok: true };
      chat.messages.splice(chat.messages.indexOf(m), 1);
      asides.get(m.id)?.abort();
      emit(chat, { type: 'aside_gone', id: m.id });
      return { ok: true };
    }
    const question = typeof body.question === 'string' ? body.question.trim().slice(0, 20000) : '';
    if (!question) throw httpError(400, 'Type a question after /btw.');
    if (chat.origin === 'terminal') throw httpError(400, 'Side questions don\'t work in sessions started in a terminal.');
    if (!chat.messages.some((m) => m.role === 'user')) throw httpError(400, 'Side questions are about the conversation, so start it first.');
    const one = () => {
      if (chat.messages.some((m) => m.role === 'aside' && m.state === 'pending')) throw httpError(409, 'Your last side question is still being answered.');
    };
    one();
    // The same settings as the reply in progress, so the model can reuse what it has already read.
    const opts = (chat.run && chat.run.kind === 'reply' && chat.run.opts) || {
      model: asked(chat, body),
      allowEdits: body.allowEdits !== false,
      system: chat.lastSystem,
    };
    const model = await d.modelState(chat.kind === 'code' ? d.modelFor(ownerOf(chat), chat.model) : opts.model);
    if (!model.loaded) throw httpError(409, `${model.id || 'The model'} isn't loaded right now. Send a normal message to load it.`);
    one();
    // A model that runs one request at a time gets to it between two steps.
    const m = { id: newId(), role: 'aside', question, content: '', state: 'pending', waits: (!!chat.run && !model.parallel) || undefined, at: Date.now() };
    chat.messages.push(m);
    emit(chat, { type: 'message', message: m });
    const ac = new AbortController();
    asides.set(m.id, ac);
    const t0 = Date.now();
    const text = (t) => {
      m.content += t;
      if (chat.messages.includes(m)) emit(chat, { type: 'aside_text', id: m.id, text: t });
    };
    (chat.kind === 'code' ? code.aside(chat, m, ac.signal) : chatAside(chat, m, opts, text, ac.signal))
      .then((answer) => {
        if (!answer || !answer.trim()) throw new Error('The model gave no answer. Try asking it differently.');
        Object.assign(m, { state: 'done', content: answer, seconds: Math.round((Date.now() - t0) / 100) / 10 });
      })
      .catch((e) => {
        Object.assign(m, { state: 'error', error: e.status ? e.message : friendlyError(e) });
        if (!ac.signal.aborted) log(`Side question in "${chat.title || chat.id}" failed: ${e.message}`);
      })
      .finally(() => {
        asides.delete(m.id);
        delete m.waits;
        if (chat.messages.includes(m)) emit(chat, { type: 'aside_done', id: m.id, state: m.state, content: m.content, error: m.error, seconds: m.seconds });
      });
    return { id: m.id };
  }

  async function chatAside(chat, m, opts, text, signal) {
    // Everything before the question, with what the reply in progress has written so far.
    const { summary, live } = sendable(chat.messages.slice(0, chat.messages.indexOf(m)));
    return d.asideCore({ ...opts, messages: await payloadOf(chat, summary, live), ...reach(chat), question: m.question, level: levelIn(chat) }, text, signal);
  }

  async function deleteChat(chat) {
    for (const m of chat.messages) asides.get(m.id)?.abort();
    if (chat.kind === 'code') {
      if (code) code.end(chat);
    } else stop(chat);
    chats.delete(chat.id);
    marks.forget(chat.id);
    clearTimeout(saveTimers.get(chat.id));
    saveTimers.delete(chat.id);
    buffers.delete(chat.id);
    for (const send of watchers.get(chat.id) || []) send({ type: 'deleted' });
    await withLock(chat.id, async () => {
      await fsp.mkdir(TRASH, { recursive: true });
      await fsp.rename(dirOf(chat.id), path.join(TRASH, chat.id)).catch(async (e) => {
        if (e.code !== 'ENOENT') throw e;
      });
    });
    broadcastList({ type: 'chat_deleted', id: chat.id }, chat);
    log(`Chat "${chat.title || chat.id}" moved to ${TRASH}`);
  }

  // A device watching one chat: replay what it missed after `since`, then stream live.
  function watch(req, res, chat, since) {
    const { send, close } = openEventStream(req, res, () => {
      const set = watchers.get(chat.id);
      if (set) {
        set.delete(send);
        if (!set.size) watchers.delete(chat.id);
      }
    });
    const seq = chat.seq || 0;
    if (Number.isFinite(since) && since > seq) {
      // The device saw changes this bridge no longer has (it restarted before saving them).
      send({ type: 'reload', current: seq });
    } else if (Number.isFinite(since) && since < seq) {
      const b = buffers.get(chat.id);
      if (b && b.events.length && b.events[0].seq <= since + 1) {
        for (const ev of b.events) if (ev.seq > since) send(ev);
      } else {
        send({ type: 'reload', current: seq });
      }
    }
    if (!watchers.has(chat.id)) watchers.set(chat.id, new Set());
    watchers.get(chat.id).add(send);
    return close;
  }

  // ------------------------------------------------------------ routes --
  // Returns true if it handled the request.
  async function handle(req, res, url) {
    const p = url.pathname.replace(/\/+$/, '');
    if (req.method === 'GET' && p === '/api/events') {
      const view = viewOf(req.user, url);
      const { send } = openEventStream(req, res, () => listWatchers.delete(send));
      listWatchers.set(send, { view, user: req.user });
      send({ type: 'hello', running: [...chats.values()].filter((c) => c.run && inView(view, c)).map((c) => c.id), ...(code ? { hosts: code.list(req.user) } : {}) });
      return true;
    }
    if (p === '/api/chats') {
      if (req.method === 'GET') {
        const view = viewOf(req.user, url);
        const list = [...chats.values()].filter((c) => inView(view, c)).map(summaryOf).sort((a, b) => b.updatedAt - a.updatedAt);
        json(res, 200, { chats: list });
        return true;
      }
      if (req.method === 'POST') {
        json(res, 201, await createChat(await readJson(req), req.user));
        return true;
      }
    }
    const one = /^\/api\/chats\/([a-z0-9]+)\/messages\/([a-z0-9]+)$/.exec(p);
    if (one && req.method === 'GET') {
      const msg = getChat(one[1], req.user).messages.find((x) => x.id === one[2]);
      if (!msg) throw httpError(404, 'That message is no longer in the conversation.');
      const pic = async (b) => (b.shot ? { ...b, image: await fsp.readFile(path.join(dirOf(one[1]), 'files', b.shot)).then((x) => `data:${MIME[path.extname(b.shot).slice(1)]};base64,${x.toString('base64')}`, () => undefined) } : b);
      json(res, 200, msg.blocks ? { ...msg, blocks: await Promise.all(msg.blocks.map(pic)) } : msg);
      return true;
    }
    const m = /^\/api\/chats\/([a-z0-9]+)(?:\/(messages|queue|retry|stop|compact|stream|permission|mode|model|rewind|aside|read|file))?$/.exec(p);
    if (!m) return false;
    const chat = getChat(m[1], req.user);
    const action = `${req.method} ${m[2] || ''}`;
    switch (action) {
      case 'GET ':
        json(res, 200, url.searchParams.get('brief') ? briefChat(chat) : chat);
        return true;
      case 'PATCH ': {
        const body = await readJson(req);
        if (typeof body.title === 'string') chat.title = body.title.replace(/\s+/g, ' ').trim().slice(0, 120) || chat.title;
        chat.updatedAt = Date.now();
        emit(chat, { type: 'chat', title: chat.title });
        listChanged(chat);
        await saveNow(chat);
        json(res, 200, summaryOf(chat));
        return true;
      }
      case 'DELETE ':
        await deleteChat(chat);
        json(res, 200, { ok: true });
        return true;
      case 'POST messages':
        // Larger limit: messages can carry images.
        if (chat.kind === 'code') json(res, 202, await code.message(chat, await readJson(req, 48 * 1024 * 1024)));
        else json(res, 202, await addMessage(chat, await readJson(req, 64 * 1024 * 1024)));
        return true;
      case 'POST queue':
        // A message for when the run in progress is done; or take one out, or send it now.
        json(res, 202, await queueMessage(chat, await readJson(req, 64 * 1024 * 1024)));
        return true;
      case 'POST retry':
        // The last reply again, or another version of it ({ version: n }).
        json(res, 202, await retry(chat, await readJson(req)));
        return true;
      case 'POST stop':
        json(res, 200, { stopped: chat.kind === 'code' ? code.stop(chat) : stop(chat) });
        return true;
      case 'POST permission':
        if (chat.kind !== 'code') throw httpError(400, 'Only Codepad sessions ask for approval.');
        json(res, 200, code.permission(chat, await readJson(req)));
        return true;
      case 'POST mode':
        // Ask / auto-accept edits / auto / plan, for a Claude Code or Note session.
        if (chat.kind !== 'code') throw httpError(400, 'Only Codepad and Note sessions have a permission mode.');
        json(res, 200, code.setMode(chat, await readJson(req)));
        return true;
      case 'POST model':
        // A Claude Code session's model (compacts first if the chat won't fit the new one).
        if (chat.kind !== 'code') throw httpError(400, 'Only Codepad sessions switch models this way; chats use the Model menu.');
        json(res, 200, await code.setModel(chat, await readJson(req)));
        return true;
      case 'POST compact':
        startCompact(chat, await readJson(req));
        json(res, 202, { ok: true });
        return true;
      case 'POST rewind':
        // Back to before a message ({ messageId }), or undo that ({ undo: true }).
        json(res, 200, await rewind(chat, await readJson(req)));
        return true;
      case 'POST aside':
        // A side question ({ question }), or remove one ({ dismiss: id }), which also stops it.
        json(res, 200, await aside(chat, await readJson(req)));
        return true;
      case 'POST read': {
        // The person it belongs to has read it, up to the reply that finished `at`. An admin looking
        // at someone else's conversation doesn't change what that person has read.
        const at = Math.min(Number((await readJson(req)).at) || 0, (chat.lastRun && chat.lastRun.at) || 0);
        if ((!req.user || ownerOf(chat) === req.user.id) && marks.mark(chat.id, at)) listChanged(chat);
        json(res, 200, { read: marks.at(chat.id) });
        return true;
      }
      case 'GET file':
        // A file a reply links to ({ path } as the reply has it).
        await d.sendFile(res, chat, req.user, url.searchParams.get('path') || '');
        return true;
      case 'GET stream':
        watch(req, res, chat, Number(url.searchParams.get('since')));
        return true;
      default:
        throw httpError(405, 'Not supported.');
    }
  }

  return {
    init, handle, chats, emit, listChanged, broadcastList, levelOf: (id) => (chats.has(id) ? levelIn(chats.get(id)) : undefined), summaryOf, newId, saveNow, saveSoon, setRun, endRun, titleFrom, ownerOf, OWNER,
    setCode: (c) => { code = c; },
    // The attachments of a session's latest message, in full, for "Try again".
    async keepSent(chat, id, list) {
      const dir = path.join(dirOf(chat.id), 'files');
      for (const f of await fsp.readdir(dir).catch(() => [])) if (f.startsWith('sent-')) await fsp.unlink(path.join(dir, f)).catch(() => {});
      if (list && list.length) await keep(chat, 'sent-' + id, list);
    },
    // A picture a step gave back (a screenshot, or an image file it read), as a data URL. It's kept as a
    // file, so the chat stays small, and goes out with the message when the step is opened.
    keepShot(chat, block, url) {
      const m = IMAGE_RE.exec(url);
      if (!m) return false;
      const dir = path.join(dirOf(chat.id), 'files');
      block.shot = `shot-${newId()}.${m[1] === 'jpeg' ? 'jpg' : m[1]}`;
      fsp.mkdir(dir, { recursive: true }).then(() => fsp.writeFile(path.join(dir, block.shot), Buffer.from(m[2], 'base64'))).catch((e) => log(`A picture in ${chat.id} wasn't kept: ${e.message}`));
      return true;
    },
    // Sends an event to the devices watching a chat without storing it (live progress).
    live: (chat, ev) => { for (const send of watchers.get(chat.id) || []) send(ev); },
  };
};
