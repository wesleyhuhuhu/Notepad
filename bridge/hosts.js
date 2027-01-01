'use strict';
// Computers that run Claude Code sessions for the website ("hosts"), and those sessions.
//
// A host is host/claude-remote.mjs running on some computer (this PC starts one itself). It
// connects out to the bridge: it registers, keeps a command stream open (GET .../commands), and
// posts what its sessions do (POST .../events). A session is stored like any other chat
// (kind: 'code'), so it gets the same list, live streaming and catch-up on every device.
//
// A code session's messages: the user's messages, and one assistant "turn" per message with
// blocks: { type: 'text' | 'thinking', text }, { type: 'tool', id, name, input, ok, result },
// and { type: 'permission', requestId, toolName, input, state: pending | allowed | denied | expired }.
// A question (AskUserQuestion) and a finished plan (ExitPlanMode) come as permissions too, with what the
// user made of them: `answers` (question -> answer), `message` (their own words) and `mode` (the approval
// mode a plan was approved with). A turn's `checklist` is what Codepad set itself to do (checklist.js).
// Lines about the session itself (a model switch) are messages with role 'info'.
//
// Note (the terminal agent, its own repo) also connects as a host, one per terminal ("terminal"
// hosts). Its sessions start in the terminal, not from the website: it announces each one
// (session_open) and the messages typed there (user_message), and its events name the session
// (`session`) instead of a chat id. The website can watch, message, approve and stop them.

const path = require('path');
const fs = require('fs');
const crypto = require('crypto');
const checklist = require('./checklist');

module.exports = function createHosts(d) {
  const { log, httpError, readJson, json, openEventStream, chats } = d;
  const hosts = new Map(); // id -> host
  const OFFLINE_GRACE_MS = 15000;

  const summary = (h) => ({
    id: h.id,
    name: h.name,
    os: h.os,
    platform: h.platform,
    roots: h.roots,
    folders: h.folders,
    online: !!h.send,
    claude: h.claude,
    managed: h.managed,
    terminal: !!h.terminal,
    lastSeen: h.lastSeen,
  });
  const agentName = (chat) => (chat.origin === 'terminal' ? 'Note' : 'Codepad'); // the website calls Claude Code sessions Codepad
  // A session's permission mode: default = ask before changes and commands, acceptEdits = file
  // changes in the folder are automatic, allowAll = commands too (Note: its own Auto mode),
  // plan = plan only. The host applies it; it can change at any time.
  const MODES = ['default', 'acceptEdits', 'allowAll', 'plan'];
  // Someone with limited access only has this PC, with the projects they made.
  function mine(h, user) {
    if (!h.managed || d.people.level(user) !== 'own') return null;
    return { ...summary(h), roots: [], folders: h.folders.filter((f) => d.projectForFolder(f) && d.people.mayUse(user, d.projectForFolder(f))), limited: true };
  }
  const list = (user) => [...hosts.values()].map((h) => (user && d.people.limited(user) ? mine(h, user) : summary(h))).filter(Boolean).sort((a, b) => (b.managed ? 1 : 0) - (a.managed ? 1 : 0) || a.name.localeCompare(b.name));
  const announce = () => chats.broadcastList((user) => ({ type: 'hosts', hosts: list(user) }));

  function command(hostId, cmd) {
    const h = hosts.get(hostId);
    if (!h || !h.send) {
      const name = (h && h.name) || hostId;
      throw httpError(409, `The computer "${name}" isn't connected. Start its Codepad host (see the README), then try again.`);
    }
    h.send(cmd);
  }

  // ----------------------------------------------------- website side --
  async function validateNew(body, user) {
    const h = hosts.get(String(body.host || ''));
    const limited = !!user && d.people.limited(user);
    if (limited && d.people.level(user) !== 'own') throw httpError(403, 'Codepad is turned off for you. The owner of this PC can turn it on.');
    if (!h || (limited && !h.managed)) throw httpError(400, 'Pick a computer to run Codepad on.');
    if (h.terminal) throw httpError(400, 'Note sessions start in a terminal on that computer.');
    const cwd = typeof body.cwd === 'string' ? body.cwd : '';
    // On this PC, a project folder belongs to that project (its chats list, its CLAUDE.md).
    const project = h.managed ? d.projectForFolder(cwd) : null;
    if (limited && (!project || !d.people.mayUse(user, project))) throw httpError(403, 'You can use Codepad in projects you made. Make a new project first, or pick one of yours.');
    if (project) await d.getProjectDir(project); // must exist (a just-created one may not be in h.folders yet)
    else if (!h.folders.includes(cwd) && !h.roots.includes(cwd)) throw httpError(400, `That folder isn't one "${h.name}" allows.`);
    if (project && (await d.ensureProjectMd(project))) log(`Created a starter CLAUDE.md for project "${project}"`);
    return {
      title: `${path.basename(cwd) || cwd} · ${h.name}`,
      fields: { host: h.id, hostName: h.name, cwd, project, permissionMode: MODES.includes(body.permissionMode) ? body.permissionMode : 'default' },
    };
  }

  // Sessions made before they could belong to a project: attach the ones in a project folder.
  async function adoptExisting() {
    for (const chat of chats.chats.values()) {
      if (chat.kind !== 'code' || chat.project) continue;
      const project = d.projectForFolder(chat.cwd);
      if (!project) continue;
      chat.project = project;
      await chats.saveNow(chat);
    }
  }

  const IMAGE_RE = /^data:image\/(png|jpe?g|webp|gif);base64,[A-Za-z0-9+/]+=*$/;
  const MAX_IMAGES = 16;
  const MAX_FILE_BYTES = 25 * 1024 * 1024;

  // Images (and video frames) go to the model; other files are saved in the session folder.
  function attachments(list) {
    const images = [];
    const files = [];
    const notes = [];
    const shown = [];
    let bytes = 0;
    for (const a of Array.isArray(list) ? list : []) {
      if (!a || typeof a !== 'object') continue;
      const name = String(a.name || 'file').slice(0, 200);
      if (a.kind === 'file') {
        const data = typeof a.data === 'string' ? a.data : '';
        bytes += Math.floor((data.length * 3) / 4);
        if (!data || bytes > MAX_FILE_BYTES) throw httpError(413, 'Attached files can be up to 25 MB in total.');
        files.push({ name, data });
        shown.push({ kind: 'file', name, size: Math.floor((data.length * 3) / 4) });
        continue;
      }
      const urls = (Array.isArray(a.images) ? a.images : []).filter((u) => typeof u === 'string' && IMAGE_RE.test(u));
      if (!urls.length) continue;
      if (images.length + urls.length > MAX_IMAGES) throw httpError(400, `Up to ${MAX_IMAGES} images per message (a video counts as several).`);
      images.push(...urls);
      if (typeof a.note === 'string' && a.note) notes.push(a.note.slice(0, 2000));
      shown.push({
        kind: a.kind === 'video' ? 'video' : 'image',
        name,
        thumb: typeof a.thumb === 'string' && IMAGE_RE.test(a.thumb) && a.thumb.length < 200000 ? a.thumb : '',
        frames: urls.length,
      });
    }
    return { images, files, notes, shown };
  }

  // The model a session's next message runs on: the one in use, like everything else, unless the
  // session is set to the secondary model, or its conversation is too long for the one in use and the
  // one it ran on before can hold it.
  async function sessionModel(chat) {
    const now = await d.defaultModel(), who = chats.ownerOf(chat), own = d.modelFor(who, chat.model);
    if (own || !d.modelFor(who, chat.ranOn) || chat.ranOn === now) return { model: own || now };
    const ctx = await d.contextOf(now);
    const used = lastUsed(chat);
    if (!ctx || used <= ctx - compactMargin(ctx) || ((await d.contextOf(chat.ranOn)) || 0) <= ctx) return { model: now };
    return { model: chat.ranOn, why: `This conversation (about ${Math.round(used / 1000)}k tokens) is too long for ${now}, which holds ${Math.round(ctx / 1000)}k, so it stays on ${chat.ranOn}. To switch, pick ${now} in the model menu: the conversation is compacted first.` };
  }

  // What goes along with everything that can open a session: its own token for the model, and for
  // someone with limited access what it's limited to. Checked again each time, since it can change.
  async function reach(chat) {
    const who = chats.ownerOf(chat);
    const out = { token: d.people.sessionToken(chat.id) };
    if (!d.people.limited(who)) return out;
    if (d.people.level(who) !== 'own') throw httpError(403, 'Codepad is turned off for this person.');
    const h = hosts.get(chat.host);
    const project = h && h.managed ? d.projectForFolder(chat.cwd) : null;
    if (!project || !d.people.mayUse(who, project)) throw httpError(403, 'This session is in a folder its owner may no longer use.');
    const notes = [await d.readMd(await d.mdTarget(null, who)), await d.readMd(await d.mdTarget(project))].filter(Boolean);
    return { ...out, limit: { place: d.people.place(who), notes } };
  }

  // `from`: it comes from the queue (chats.js sendNext).
  async function message(chat, body, from) {
    const may = await reach(chat);
    const { model, why } = await sessionModel(chat);
    if (chat.run) throw httpError(409, `${agentName(chat)} is still working in this session. Stop it first, or wait.`);
    const text = typeof body.content === 'string' ? body.content.trim().slice(0, 100000) : '';
    const att = attachments(body.attachments);
    if (!text && !att.shown.length) throw httpError(400, 'The message is empty.');
    if (from) from.still(); // not taken out in the meantime
    // The message's id in Claude Code's own copy of the conversation, to find it again for a rewind.
    const uuid = crypto.randomUUID();
    command(chat.host, {
      type: 'message',
      ...may,
      chatId: chat.id,
      content: text,
      images: att.images,
      files: att.files,
      notes: att.notes,
      cwd: chat.cwd,
      permissionMode: chat.permissionMode,
      alwaysAllow: chat.alwaysAllow || undefined,
      model,
      resume: chat.resumeAt === 'start' ? undefined : chat.sdkSessionId || undefined,
      resumeAt: chat.resumeAt || undefined, // after a rewind
      uuid,
    });
    if (from) from.taken();
    if (why) info(chat, why);
    chat.ranOn = model;
    const user = { id: chats.newId(), role: 'user', content: text, at: Date.now(), uuid };
    if (att.shown.length) user.attachments = att.shown;
    const turn = { id: chats.newId(), role: 'assistant', blocks: [], at: Date.now() };
    chat.messages.push(user, turn);
    chat.updatedAt = Date.now();
    chats.emit(chat, { type: 'message', message: user });
    chats.emit(chat, { type: 'message', message: turn });
    chats.setRun(chat, { kind: 'turn', state: 'running', messageId: turn.id });
    await chats.keepSent(chat, user.id, att.shown.length ? body.attachments : null).catch((e) => log(`Attachments of ${chat.id} weren't kept: ${e.message}`));
    await chats.saveNow(chat);
    if (chat.origin !== 'terminal') showLoading(chat, turn, model, att.images.length > 0).catch(() => {});
    return { userId: user.id, assistantId: turn.id };
  }

  // While the session's model is being loaded (after a switch, or because another one was using
  // the GPU), the turn says so instead of just "Working…".
  async function showLoading(chat, turn, model, images) {
    if (!model || (await d.isLoaded(model, images))) return;
    const text = `Loading ${model}… this usually takes about 30 seconds`;
    const say = (t) => {
      turn.notice = t;
      chats.emit(chat, { type: 'status', id: turn.id, text: t });
    };
    const waiting = () => chat.run && chat.run.messageId === turn.id && !turn.blocks.length;
    if (!waiting() || turn.notice) return;
    say(text);
    const until = Date.now() + 480000;
    while (waiting() && Date.now() < until && !(await d.isLoaded(model, images))) await new Promise((r) => setTimeout(r, 1000));
    if (turn.notice === text) say('');
  }

  // Where Claude Code has to resume from to go back to before `m`: the id of the last entry before
  // it in its own copy of the conversation, or 'start'. That copy is on the host, so it looks it up.
  const lookups = new Map(); // request id -> resolve
  async function rewindPoint(chat, m) {
    if (!chat.sdkSessionId) return 'start'; // nothing reached Claude Code yet
    const requestId = crypto.randomUUID();
    const answer = new Promise((resolve) => lookups.set(requestId, resolve));
    const timer = setTimeout(() => lookups.get(requestId)?.({ late: true }), 15000);
    try {
      command(chat.host, { type: 'rewind', chatId: chat.id, requestId, cwd: chat.cwd, session: chat.sdkSessionId, uuid: m.uuid, content: m.content, attached: !!m.attachments, at: m.at });
      const r = await answer;
      if (r.late) throw httpError(504, `"${chat.hostName}" didn't answer. If it's another computer, update its Codepad host.`);
      // The newest message never reached Claude Code (it failed first): there is nothing to cut.
      const later = chat.messages.slice(chat.messages.indexOf(m) + 1);
      if (!r.point && !r.error && !later.some((x) => x.role === 'user' || (x.blocks && x.blocks.length))) return undefined;
      if (!r.point) throw httpError(409, r.error || 'That message isn\'t in the part of the conversation Codepad still has, so it can\'t go back to it.');
      return r.point;
    } finally {
      clearTimeout(timer);
      lookups.delete(requestId);
    }
  }

  // A side question (chats.js): Claude Code answers it from the session's conversation in a call of
  // its own, next to the turn in progress. The host says it got the question, then sends the answer.
  const asking = new Map(); // side question id -> { chat, got, done, fail }
  async function aside(chat, m, signal) {
    if (!chat.sdkSessionId && !chat.run) throw httpError(409, 'Codepad has no conversation here yet. Send it a normal message first.');
    const { model } = await sessionModel(chat);
    const may = await reach(chat);
    let timer;
    try {
      return await new Promise((resolve, reject) => {
        asking.set(m.id, { chat, got: () => clearTimeout(timer), done: resolve, fail: (text) => reject(httpError(409, text)) });
        timer = setTimeout(() => reject(httpError(504, `"${chat.hostName}" didn't answer. If it's another computer, update its Codepad host.`)), 15000);
        signal.addEventListener('abort', () => {
          try {
            command(chat.host, { type: 'aside_stop', chatId: chat.id, asideId: m.id });
          } catch {}
          reject(httpError(499, 'Stopped.'));
        });
        command(chat.host, {
          type: 'aside',
          ...may,
          chatId: chat.id,
          asideId: m.id,
          question: m.question,
          cwd: chat.cwd,
          permissionMode: chat.permissionMode,
          alwaysAllow: chat.alwaysAllow || undefined,
          model,
          resume: chat.resumeAt === 'start' ? undefined : chat.sdkSessionId || undefined,
          resumeAt: chat.resumeAt || undefined,
        });
      });
    } finally {
      clearTimeout(timer);
      asking.delete(m.id);
    }
  }
  function asideAnswer(ev) {
    const a = asking.get(ev.asideId);
    if (!a) return;
    if (ev.got) return a.got();
    if (ev.error) return a.fail(String(ev.error).replace(/Claude Code/g, 'Codepad'));
    a.done(String(ev.text || ''));
  }

  // A line in the conversation that isn't from the user or the agent, e.g. a model switch.
  function info(chat, text, more) {
    const m = { id: chats.newId(), role: 'info', content: text, at: Date.now(), ...more };
    chat.messages.push(m);
    chats.emit(chat, { type: 'message', message: m });
  }

  function stop(chat) {
    if (!chat.run) return false;
    chat.run.stopping = true;
    try {
      command(chat.host, { type: 'interrupt', chatId: chat.id });
    } catch {
      endTurn(chat, 'stopped', 'Stopped. The computer running this session is offline.');
    }
    return true;
  }

  // Only the user can answer these, one at a time: there is no "for this session".
  const ASKS = ['AskUserQuestion', 'ExitPlanMode'];
  const isAsk = (b) => ASKS.includes(b.toolName);

  // The answers to the questions that were asked, and nothing else.
  function answersTo(b, given) {
    let asked;
    try {
      asked = JSON.parse(b.input).questions.map((q) => q.question);
    } catch {
      return undefined;
    }
    const out = {};
    for (const q of asked) if (given && Object.hasOwn(given, q) && typeof given[q] === 'string' && given[q].trim()) out[q] = given[q].trim().slice(0, 5000);
    return Object.keys(out).length ? out : undefined;
  }

  function permission(chat, body) {
    const requestId = String(body.requestId || '');
    const turn = chat.run && chat.messages.find((m) => m.id === chat.run.messageId);
    const b = turn && turn.blocks.find((x) => x.type === 'permission' && x.requestId === requestId);
    if (!b || b.state !== 'pending') throw httpError(409, 'That request was already answered or has expired.');
    if (isAsk(b)) {
      const message = typeof body.message === 'string' ? body.message.trim().slice(0, 20000) : '';
      const mode = MODES.includes(body.mode) && body.mode !== 'plan' ? body.mode : 'default';
      command(chat.host, {
        type: 'permission', chatId: chat.id, requestId, allow: !!body.allow, message: message || undefined,
        ...(b.toolName === 'ExitPlanMode' ? { mode } : { answers: answersTo(b, body.answers) }),
      });
      return { ok: true };
    }
    command(chat.host, { type: 'permission', chatId: chat.id, requestId, allow: !!body.allow, always: !!body.always });
    // "Allow for this session" lasts as long as the chat, or until its permission mode is changed.
    // Not for a path outside the folder (each still asks), nor for Note, which keeps its own list.
    if (body.allow && body.always && !b.blockedPath && chat.origin !== 'terminal') {
      chat.alwaysAllow = [...new Set([...(chat.alwaysAllow || []), b.toolName])];
      chats.saveSoon(chat);
    }
    return { ok: true };
  }

  function setMode(chat, body) {
    const mode = String(body.mode || '');
    if (!MODES.includes(mode)) throw httpError(400, `Unknown mode "${mode}". Use one of: ${MODES.join(', ')}.`);
    try {
      command(chat.host, { type: 'mode', chatId: chat.id, mode });
    } catch (e) {
      // A Claude Code session that isn't running picks the mode up with its next message.
      if (chat.origin === 'terminal') throw e;
    }
    modeChanged(chat, mode);
    return { ok: true, mode };
  }

  function modeChanged(chat, mode) {
    // 'yolo' (Note, set in its terminal) is shown but can't be picked on the website.
    if (![...MODES, 'yolo'].includes(mode)) return;
    chat.alwaysAllow = undefined;
    if (chat.permissionMode === mode) return;
    chat.permissionMode = mode;
    chats.emit(chat, { type: 'mode', mode });
    chats.saveSoon(chat);
  }

  // ------------------------------------------------------------- model --
  // The model menu in a session. One of Basalt's models becomes the one in use, for everything; the
  // secondary model has its own GPU, so only this session moves to it (chat.model). Claude Code fixes
  // the model and context size when it starts, so the host restarts the session on the new model and resumes
  // the same conversation (from the next message). If the conversation is past the point where
  // Claude Code would compact on the new model, it is compacted on the current model first, as
  // its own turn, and the switch happens when that turn finishes.
  // Claude Code compacts at about context − reply cap − reserve: 65,536 and 8,000 with a 384k+ context, 32,768 and 8,000 with 192k+,
  // else 16,384 and 3,000 (host/claude-remote.mjs compactPoint).
  const compactMargin = (ctx) => (ctx >= 393216 ? 65536 + 8000 : ctx >= 196608 ? 32768 + 8000 : 16384 + 3000);

  // How big the conversation is now: what the latest turn reported (the number the website shows),
  // else the size of its last model call (server.js handleAnthropic), else the last number there is.
  // A compaction sets the first one.
  function lastUsed(chat) {
    const turns = [...chat.messages].reverse().filter((m) => m.role === 'assistant');
    const size = (t) => (t && t.ctx && t.ctx.used) || 0;
    return size(turns[0]) || (chat.lastPrompt && chat.lastPrompt.tokens) || size(turns.find(size));
  }

  async function setModel(chat, body) {
    if (chat.origin === 'terminal') throw httpError(400, 'Switch Note\'s model in its terminal, with /model.');
    if (chat.run) throw httpError(409, 'Codepad is still working in this session. Wait or stop it, then switch.');
    const model = (typeof body.model === 'string' && body.model) || (await d.defaultModel());
    const known = (await d.listModels(chats.ownerOf(chat)).catch(() => [])).map((m) => m.id);
    if (!known.includes(model)) throw httpError(400, `Unknown model "${model}".`);
    const now = await sessionModel(chat);
    if (model === now.model) return { ok: true, model: chat.model || '', compacting: false };
    const ctx = await d.contextOf(model);
    const used = lastUsed(chat);
    if (ctx && used > ctx - compactMargin(ctx)) {
      // Too big for the new model: compact first (on the current model), then switch.
      const { assistantId } = await message(chat, { content: '/compact' });
      chat.pendingModel = { model, turnId: assistantId };
      chats.emit(chat, { type: 'model', model: chat.model || '', pending: model });
      info(chat, `This conversation (about ${Math.round(used / 1000)}k tokens) is too long for ${model}, which holds ${Math.round(ctx / 1000)}k. Compacting it first, then switching.`);
      log(`Session ${chat.id}: compacting (~${used} tokens) before switching to ${model} (${ctx} context)`);
      return { ok: true, model, compacting: true };
    }
    switchModel(chat, model);
    return { ok: true, model: chat.model || '', compacting: false };
  }

  function switchModel(chat, model) {
    chat.pendingModel = undefined;
    const own = d.ownGpu(model);
    chat.model = own ? model : undefined;
    if (!own) d.useModel(model).catch((e) => log(e.message));
    // A session running on its computer restarts on the new model with the next message; an
    // offline one just gets the model with its next message.
    try {
      command(chat.host, { type: 'model', chatId: chat.id, model });
    } catch {}
    chats.emit(chat, { type: 'model', model: chat.model || '' });
    info(chat, own ? `Model switched to ${model}, for this session.` : `Model switched to ${model}, for all conversations. If it wasn't loaded, it's loading now.`);
    log(`Session ${chat.id}: switched to ${model}${own ? '' : ', for everything'}`);
  }

  // A turn ended: if it was the compaction before a switch, switch if it worked, otherwise
  // stay on the current model.
  function compactDone(chat, turnId, ok) {
    const p = chat.pendingModel;
    if (!p || p.turnId !== turnId) return;
    if (ok) return switchModel(chat, p.model);
    chat.pendingModel = undefined;
    chats.emit(chat, { type: 'model', model: chat.model || '' });
    info(chat, `Compacting didn't finish, so the model wasn't switched: it stays ${chat.model || chat.ranOn || 'as it was'}.`);
    log(`Session ${chat.id}: compaction didn't finish, so the model stays ${chat.model || chat.ranOn || 'as it was'}`);
  }

  function end(chat) {
    try {
      command(chat.host, { type: 'end', chatId: chat.id });
    } catch {}
  }

  // ------------------------------------------------------ host events --
  function endTurn(chat, state, error) {
    const turn = chat.run && chat.messages.find((m) => m.id === chat.run.messageId);
    if (turn && error && !turn.error) {
      turn.error = error;
      chats.emit(chat, { type: 'error', id: turn.id, message: error });
    }
    if (chat.run) chats.endRun(chat, state, error);
    if (turn) compactDone(chat, turn.id, false);
  }

  // Note: a terminal session the website hasn't seen yet becomes a code chat.
  async function openTerminalSession(hostId, ev) {
    const h = hosts.get(hostId);
    if (!h || !h.terminal || typeof ev.session !== 'string' || !ev.session) return;
    if (sessionChat(hostId, ev.session)) return;
    const cwd = typeof ev.cwd === 'string' ? ev.cwd : '';
    const now = Date.now();
    const chat = {
      id: chats.newId(),
      kind: 'code',
      origin: 'terminal',
      title: `${path.basename(cwd) || cwd || 'Terminal'} · ${h.name}`,
      project: null,
      createdAt: now,
      updatedAt: now,
      seq: 0,
      messages: [],
      host: hostId,
      hostName: h.name,
      cwd,
      noteSession: ev.session,
      permissionMode: 'default',
      ...(h.owner ? { owner: h.owner } : {}),
    };
    chats.chats.set(chat.id, chat);
    await chats.saveNow(chat);
    chats.listChanged(chat);
    log(`Note session opened on "${h.name}" (${cwd})`);
  }

  function sessionChat(hostId, session) {
    for (const c of chats.chats.values()) if (c.kind === 'code' && c.host === hostId && c.noteSession === session) return c;
    return null;
  }

  // A message typed in a Note terminal (the website's own messages are added when sent).
  function terminalMessage(chat, ev) {
    if (chat.run) endTurn(chat, 'done');
    const user = { id: chats.newId(), role: 'user', content: String(ev.text || '').slice(0, 100000), at: Date.now(), from: 'terminal' };
    const turn = { id: chats.newId(), role: 'assistant', blocks: [], at: Date.now() };
    chat.messages.push(user, turn);
    chat.updatedAt = Date.now();
    chats.emit(chat, { type: 'message', message: user });
    chats.emit(chat, { type: 'message', message: turn });
    chats.setRun(chat, { kind: 'turn', state: 'running', messageId: turn.id });
    chats.saveSoon(chat);
  }

  // A question or a plan is shown by its card, so the step it came with isn't.
  function markAsked(turn, id) {
    if (!turn.blocks.some((x) => x.type === 'permission' && x.requestId === id && isAsk(x))) return;
    const step = turn.blocks.find((x) => x.type === 'tool' && x.id === id);
    if (step) step.asked = true;
  }
  const said = (ev) => Object.fromEntries(['answers', 'message', 'mode'].filter((k) => ev[k]).map((k) => [k, ev[k]]));

  async function apply(hostId, ev) {
    if (ev.type === 'session_open') return openTerminalSession(hostId, ev);
    const chat = ev.chatId ? chats.chats.get(ev.chatId) : sessionChat(hostId, String(ev.session || ''));
    if (!chat || chat.kind !== 'code' || chat.host !== hostId) return;
    if (ev.type === 'aside') return asideAnswer(ev);
    if (ev.type === 'user_message') return terminalMessage(chat, ev);
    // The mode in effect on the host (it may also have been changed there, e.g. Shift+Tab in Note).
    if (ev.type === 'mode') return modeChanged(chat, String(ev.mode || ''));
    const turn =
      (chat.run && chat.messages.find((m) => m.id === chat.run.messageId)) ||
      [...chat.messages].reverse().find((m) => m.role === 'assistant');
    if (ev.type === 'session') {
      if (chat.sdkSessionId !== ev.sessionId) chat.tasks = undefined; // each has its own
      chat.sdkSessionId = ev.sessionId;
      chats.saveSoon(chat);
      return;
    }
    if (ev.type === 'rewind_point') return lookups.get(ev.requestId)?.(ev);
    // The model is answering from the rewound conversation, so Claude Code has saved that branch:
    // from here a plain resume continues it. (Until then, a message that failed is sent from there again.)
    if (chat.resumeAt && ['block_start', 'delta', 'tool_use', 'compacted'].includes(ev.type)) chat.resumeAt = undefined;
    if (ev.type === 'compacted') {
      // Claude Code compacted the conversation: the last call's size no longer applies. Its own
      // number for the new size leaves out the system prompt and tools, so those are added (measured
      // by the bridge on the last call). The next call replaces this estimate with the exact size.
      const base = (chat.lastPrompt && chat.lastPrompt.base) || 0;
      chat.lastPrompt = undefined;
      const after = ev.after > 0 ? ev.after + base : 0;
      if (turn) {
        turn.ctx = after && ev.context > 0 ? { used: after, context: ev.context, approx: true } : undefined;
        if (turn.ctx) chats.emit(chat, { type: 'ctx_usage', id: turn.id, ctx: turn.ctx });
      }
      let text = 'Conversation compacted.';
      if (ev.before > 0 && after) {
        const k = (n) => (n < 1000 ? String(Math.round(n)) : `${Math.round(n / 1000)}k`);
        text = `Conversation compacted: about ${k(ev.before)} → ${k(after)} tokens. The model now works from a summary of the older messages.`;
      }
      info(chat, text, { compacted: true }); // messages before it can't be rewound to
      chats.saveSoon(chat);
      return;
    }
    if (!turn) return;
    const out = { type: ev.type, id: turn.id };
    switch (ev.type) {
      case 'status':
        turn.notice = String(ev.text || '');
        out.text = turn.notice;
        break;
      case 'block_start':
        turn.blocks.push({ type: ev.kind === 'thinking' ? 'thinking' : 'text', text: '' });
        out.kind = ev.kind === 'thinking' ? 'thinking' : 'text';
        break;
      case 'delta': {
        let b = turn.blocks[turn.blocks.length - 1];
        if (!b || (b.type !== 'text' && b.type !== 'thinking')) turn.blocks.push((b = { type: 'text', text: '' }));
        b.text += String(ev.text || '');
        out.text = String(ev.text || '');
        break;
      }
      case 'tool_use':
        turn.blocks.push({ type: 'tool', id: ev.toolId, name: ev.name, input: ev.input });
        markAsked(turn, ev.toolId);
        Object.assign(out, { toolId: ev.toolId, name: ev.name, input: ev.input });
        break;
      case 'tool_result': {
        const b = turn.blocks.find((x) => x.type === 'tool' && x.id === ev.toolId);
        if (b) {
          b.ok = !!ev.ok;
          b.result = ev.result;
          if (typeof ev.image === 'string' && chats.keepShot(chat, b, ev.image)) out.image = ev.image;
          for (const m of checklist.follow(chat, turn, b)) chats.emit(chat, { type: 'checklist', id: m.id, items: m.checklist });
        }
        Object.assign(out, { toolId: ev.toolId, ok: !!ev.ok, result: ev.result });
        break;
      }
      case 'permission_request':
        turn.blocks.push({ type: 'permission', requestId: ev.requestId, toolName: ev.toolName, input: ev.input, blockedPath: ev.blockedPath, state: 'pending' });
        markAsked(turn, ev.requestId);
        chat.waiting = (chat.waiting || 0) + 1;
        Object.assign(out, { requestId: ev.requestId, toolName: ev.toolName, input: ev.input, blockedPath: ev.blockedPath });
        chats.emit(chat, out);
        chats.listChanged(chat);
        return;
      case 'permission_resolved': {
        const b = turn.blocks.find((x) => x.type === 'permission' && x.requestId === ev.requestId);
        if (b && b.state === 'pending') {
          b.state = ev.allow ? 'allowed' : 'denied';
          if (ev.always) b.always = true;
          Object.assign(b, said(ev));
          chat.waiting = Math.max(0, (chat.waiting || 0) - 1);
        }
        Object.assign(out, { requestId: ev.requestId, allow: !!ev.allow, always: !!ev.always, ...said(ev) });
        chats.emit(chat, out);
        chats.listChanged(chat);
        return;
      }
      case 'ctx_usage':
        turn.ctx = { used: Number(ev.used) || 0, context: Number(ev.context) || null };
        out.ctx = turn.ctx;
        break;
      case 'gen':
        chats.live(chat, { type: 'gen', id: turn.id, phase: ev.phase, tokens: ev.tokens, thinking: ev.thinking, tps: ev.tps, waited: ev.waited, quiet: ev.quiet, ...(ev.phase === 'reading' ? d.inLine(chat.id) : null) });
        return;
      case 'result': {
        const stopping = !!(chat.run && chat.run.stopping);
        turn.result = { subtype: ev.subtype, turns: ev.turns, durationMs: ev.durationMs, isError: !!ev.isError, stopped: stopping, stats: ev.stats || undefined };
        turn.notice = '';
        Object.assign(out, { result: turn.result });
        chats.emit(chat, out);
        if (chat.run) chats.endRun(chat, stopping ? 'stopped' : ev.isError ? 'error' : 'done', ev.isError && !stopping ? String(ev.text || ev.subtype).replace(/Claude Code/g, 'Codepad') : undefined);
        compactDone(chat, turn.id, !stopping && !ev.isError && !ev.commandFailed);
        return;
      }
      case 'error':
        endTurn(chat, 'error', String(ev.message || `${agentName(chat)} failed.`).replace(/Claude Code/g, 'Codepad'));
        return;
      case 'ended':
        if (chat.run) endTurn(chat, 'stopped', 'The session ended on its computer.');
        if (chat.origin === 'terminal' && !chat.closed) {
          chat.closed = true;
          chats.saveSoon(chat);
          chats.listChanged(chat);
        }
        return;
      default:
        return;
    }
    chats.emit(chat, out);
  }

  function hostGone(h) {
    for (const a of asking.values()) if (a.chat.host === h.id) a.fail(`"${h.name}" disconnected before answering.`);
    for (const chat of chats.chats.values())
      if (chat.kind === 'code' && chat.host === h.id && chat.run) endTurn(chat, 'stopped', `"${h.name}" disconnected while ${agentName(chat)} was working.`);
  }

  // ------------------------------------------------------------ routes --
  async function handle(req, res, url) {
    const p = url.pathname.replace(/\/+$/, '');
    if (p === '/api/hosts' && req.method === 'GET') {
      json(res, 200, { hosts: list(req.user) });
      return true;
    }
    const m = /^\/api\/hosts\/([a-z0-9-]{1,60})\/(register|commands|events|pictures)$/.exec(p);
    if (!m) return false;
    // A computer can run commands for everyone's sessions, so it takes full access to connect one.
    if (d.people.limited(req.user)) throw httpError(403, 'Connecting a computer needs full access.');
    const id = m[1];
    const action = `${req.method} ${m[2]}`;
    if (action === 'POST register') {
      const b = await readJson(req);
      const strs = (a, n) => (Array.isArray(a) ? a.filter((x) => typeof x === 'string').slice(0, n) : []);
      const h = hosts.get(id) || { id, send: null };
      const restarted = h.bootId !== b.bootId;
      Object.assign(h, {
        bootId: String(b.bootId || ''),
        name: String(b.name || id).slice(0, 60),
        os: String(b.os || '').slice(0, 80),
        platform: String(b.platform || ''),
        roots: strs(b.roots, 20),
        folders: strs(b.folders, 400),
        claude: b.claude !== false,
        managed: !!b.managed,
        terminal: !!b.terminal,
        lastSeen: Date.now(),
      });
      // Note sessions started in this host's terminal belong to the user whose token registered it.
      h.owner = req.user && req.user.id !== chats.OWNER ? req.user.id : undefined;
      hosts.set(id, h);
      // The host restarted: sessions it no longer has can't finish their running turns.
      if (restarted) {
        const alive = new Set(strs(b.sessions, 1000));
        for (const chat of chats.chats.values())
          if (chat.kind === 'code' && chat.host === id && chat.run && !alive.has(chat.id)) endTurn(chat, 'stopped', `"${h.name}" restarted while Codepad was working.`);
      }
      announce();
      json(res, 200, { ok: true, pictures: d.pictures.ready() });
      return true;
    }
    const h = hosts.get(id);
    if (!h) throw httpError(404, 'Register first.');
    // For find_pictures. The computer asks, not the session, so it works for everyone's sessions.
    if (action === 'POST pictures') {
      const { query, count } = await readJson(req);
      const t0 = Date.now();
      const out = await d.pictures.find({ query, count });
      log(`Picture search: "${String(query).slice(0, 80)}" -> ${out.pictures.length} in ${((Date.now() - t0) / 1000).toFixed(1)}s, $${out.cost}`);
      json(res, 200, { pictures: out.pictures });
      return true;
    }
    if (action === 'GET commands') {
      if (h.send) h.close();
      const { send, close } = openEventStream(req, res, () => {
        if (h.send !== send) return;
        h.send = null;
        h.close = null;
        h.lastSeen = Date.now();
        log(`Claude Code host "${h.name}" disconnected`);
        announce();
        // Give it a moment to reconnect before giving up on running sessions.
        setTimeout(() => {
          if (h.send) return;
          hostGone(h);
          // A Note terminal that closed won't come back under this id: forget it (its sessions stay).
          if (h.terminal && hosts.get(id) === h) {
            hosts.delete(id);
            announce();
          }
        }, OFFLINE_GRACE_MS);
      });
      h.send = send;
      h.close = close;
      h.lastSeen = Date.now();
      log(`Claude Code host "${h.name}" connected (${h.roots.join(', ')})`);
      announce();
      return true;
    }
    if (action === 'POST events') {
      const b = await readJson(req, 16 * 1024 * 1024);
      h.lastSeen = Date.now();
      for (const ev of Array.isArray(b.events) ? b.events : []) {
        try {
          await apply(id, ev);
        } catch (e) {
          log(`Bad event from "${h.name}": ${e.message}`);
        }
      }
      json(res, 200, { ok: true });
      return true;
    }
    throw httpError(405, 'Not supported.');
  }

  // --------------------------------------------- the PC's own host --
  // Started by the bridge so this PC can always run sessions in its projects folder.
  function startLocalHost({ port, token, root, name }) {
    const dir = path.join(__dirname, '..', 'host');
    const script = path.join(dir, 'claude-remote.mjs');
    if (!fs.existsSync(path.join(dir, 'node_modules', '@anthropic-ai', 'claude-agent-sdk'))) {
      log('Claude Code sessions: not set up on this PC. Run "npm install --omit=optional" in the host folder, then restart the bridge.');
      return;
    }
    const { spawn } = require('child_process');
    let delay = 2000;
    let child = null;
    const run = () => {
      const args = [script, '--managed', '--name', name, '--root', root];
      child = spawn(process.execPath, args, {
        cwd: root,
        env: { ...process.env, CLAUDE_REMOTE_BRIDGE: `http://127.0.0.1:${port}`, CLAUDE_REMOTE_TOKEN: token },
        stdio: ['ignore', 'pipe', 'pipe'],
        windowsHide: true,
      });
      const pipe = (s) => s.on('data', (b) => String(b).split(/\r?\n/).filter(Boolean).forEach((l) => log('[host] ' + l.replace(/^\[[^\]]*\]\s*/, ''))));
      pipe(child.stdout);
      pipe(child.stderr);
      const started = Date.now();
      child.on('exit', (code) => {
        child = null;
        if (stopped) return;
        if (Date.now() - started > 60000) delay = 2000;
        log(`[host] exited (${code}); restarting in ${delay / 1000} s`);
        setTimeout(run, delay);
        delay = Math.min(delay * 2, 60000);
      });
    };
    let stopped = false;
    process.on('exit', () => {
      stopped = true;
      if (child) child.kill();
    });
    for (const sig of ['SIGINT', 'SIGTERM'])
      process.on(sig, () => {
        stopped = true;
        if (child) child.kill();
        process.exit(0);
      });
    run();
  }

  // Someone's access changed. A session of theirs that's working was started with the old one, so it
  // stops if they have less now; the next message goes by the new one.
  function accessChanged(who) {
    announce();
    if (!d.people.limited(who)) return;
    for (const chat of chats.chats.values()) {
      if (chat.kind !== 'code' || chat.origin === 'terminal' || !chat.run || chats.ownerOf(chat) !== who) continue;
      try {
        stop(chat);
      } catch (e) {
        log(`Session ${chat.id} couldn't be stopped: ${e.message}`);
      }
    }
  }

  // The folder a session works in, if it's on this PC.
  const folderOf = (chat) => { const h = hosts.get(chat.host); return h && h.managed ? chat.cwd : null; };

  const api = { list, folderOf, accessChanged, validateNew, adoptExisting, attachments, message, stop, permission, setMode, setModel, rewindPoint, aside, end, handle, startLocalHost };
  chats.setCode(api);
  return api;
};
