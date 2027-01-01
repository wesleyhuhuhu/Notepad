'use strict';
// The checklist Codepad keeps while it works, put together from the calls that change it (Claude Code's
// TaskCreate and TaskUpdate). chat.tasks is the whole list; turn.checklist is what one reply shows of it:
// what was still open when it began, and what it added or changed. Later changes reach the cards of earlier
// replies too. An item: { id, text, doing, state }, with state pending | in_progress | completed.

const STATES = ['pending', 'in_progress', 'completed'];
const MAX = 200;
const cut = (s) => (typeof s === 'string' && s.trim() ? s.trim().slice(0, 300) : undefined);

// The same step on the card of an earlier reply: `now` is how it is today, or undefined if it was removed.
// The text has to match too, since a new session counts from 1 again. What was done stays done.
function carry(turn, id, text, now) {
  const t = (turn.checklist || []).find((x) => x.id === id && x.text === text && x.state !== 'completed');
  if (!t || (now && now.state === t.state && now.text === t.text && now.doing === t.doing)) return false;
  turn.checklist = now ? turn.checklist.map((x) => (x === t ? { ...now } : x)) : turn.checklist.filter((x) => x !== t);
  return true;
}

// For chats saved before cards kept up: brings every card up to date. Returns whether one changed.
exports.catchUp = function catchUp(chat) {
  const list = chat.tasks;
  if (!list || !list.length) return false; // unknown, or another session's
  let changed = false;
  for (const turn of chat.messages)
    for (const t of turn.checklist || []) {
      const now = list.find((x) => x.id === t.id);
      if (now ? now.text === t.text : list.length < MAX) changed = carry(turn, t.id, t.text, now) || changed;
    }
  return changed;
};

// `b` is a finished step of `turn`. Returns the replies whose card changed.
exports.follow = function follow(chat, turn, b) {
  if (!b.ok || (b.name !== 'TaskCreate' && b.name !== 'TaskUpdate')) return [];
  let a = b.input;
  if (typeof a === 'string') try { a = JSON.parse(a); } catch { a = {}; } // cut off: a very long description
  const list = chat.tasks || [];
  const shown = new Set((turn.checklist || list.filter((t) => t.state !== 'completed')).map((t) => t.id));
  const changed = [turn];
  let id;
  if (b.name === 'TaskCreate') {
    // "Task #3 created successfully: Write the tests"
    const m = /#(\w+)[^:]*:([^]*)/.exec(String(b.result || ''));
    const text = m && (cut(a.subject) || cut(m[2]));
    if (!text) return [];
    id = m[1];
    chat.tasks = [...list.filter((t) => t.id !== id), { id, text, doing: cut(a.activeForm), state: 'pending' }].slice(-MAX);
  } else {
    id = String(a.taskId || '');
    const t = list.find((x) => x.id === id);
    if (!t) return [];
    const was = t.text;
    if (a.status === 'deleted') chat.tasks = list.filter((x) => x !== t);
    else Object.assign(t, { text: cut(a.subject) || t.text, doing: cut(a.activeForm) || t.doing, state: STATES.includes(a.status) ? a.status : t.state });
    for (const m of chat.messages) if (m !== turn && carry(m, id, was, a.status === 'deleted' ? undefined : t)) changed.push(m);
  }
  shown.add(id);
  turn.checklist = chat.tasks.filter((t) => shown.has(t.id)).map((t) => ({ ...t }));
  return changed;
};
