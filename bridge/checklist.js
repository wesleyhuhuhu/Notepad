'use strict';
// The checklist Codepad keeps while it works, put together from the calls that change it (Claude Code's
// TaskCreate and TaskUpdate). chat.tasks is the whole list; turn.checklist is what one reply shows of it:
// what was still open when it began, and what it added or changed. An item: { id, text, doing, state },
// with state pending | in_progress | completed.

const STATES = ['pending', 'in_progress', 'completed'];
const MAX = 200;
const cut = (s) => (typeof s === 'string' && s.trim() ? s.trim().slice(0, 300) : undefined);

// `b` is a finished step of `turn`. Returns whether the list changed.
exports.follow = function follow(chat, turn, b) {
  if (!b.ok || (b.name !== 'TaskCreate' && b.name !== 'TaskUpdate')) return false;
  let a = b.input;
  if (typeof a === 'string') try { a = JSON.parse(a); } catch { a = {}; } // cut off: a very long description
  const list = chat.tasks || [];
  const shown = new Set((turn.checklist || list.filter((t) => t.state !== 'completed')).map((t) => t.id));
  let id;
  if (b.name === 'TaskCreate') {
    // "Task #3 created successfully: Write the tests"
    const m = /#(\w+)[^:]*:([^]*)/.exec(String(b.result || ''));
    const text = m && (cut(a.subject) || cut(m[2]));
    if (!text) return false;
    id = m[1];
    chat.tasks = [...list.filter((t) => t.id !== id), { id, text, doing: cut(a.activeForm), state: 'pending' }].slice(-MAX);
  } else {
    id = String(a.taskId || '');
    const t = list.find((x) => x.id === id);
    if (!t) return false;
    if (a.status === 'deleted') chat.tasks = list.filter((x) => x !== t);
    else Object.assign(t, { text: cut(a.subject) || t.text, doing: cut(a.activeForm) || t.doing, state: STATES.includes(a.status) ? a.status : t.state });
  }
  shown.add(id);
  turn.checklist = chat.tasks.filter((t) => shown.has(t.id)).map((t) => ({ ...t }));
  return true;
};
