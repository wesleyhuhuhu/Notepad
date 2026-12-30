'use strict';
// Which replies someone has read, for all their devices: a conversation whose last reply finished
// after its mark gets a green dot. A conversation belongs to one person, so it has one mark.
// Everything that finished before this file existed counts as read.

const fs = require('fs');

module.exports = function readMarks(file, log = () => {}) {
  let data = null;
  try {
    data = JSON.parse(fs.readFileSync(file, 'utf8'));
  } catch (e) {
    if (e.code !== 'ENOENT') log(`Read marks: starting again, ${file} can't be read (${e.message})`);
  }

  // A few KB, and only when someone reads something: written at once, so a restart loses nothing.
  function save() {
    try {
      fs.writeFileSync(file + '.tmp', JSON.stringify(data));
      fs.renameSync(file + '.tmp', file);
    } catch (e) {
      log(`Read marks: couldn't be saved (${e.message})`);
    }
  }
  if (!data || !(data.since > 0) || !data.chats || typeof data.chats !== 'object') {
    data = { since: Date.now(), chats: {} };
    save();
  }
  const at = (id) => Math.max(data.since, Number(data.chats[id]) || 0);

  return {
    at,
    // Returns whether that was news.
    mark(id, time) {
      if (!(time > at(id))) return false;
      data.chats[id] = time;
      save();
      return true;
    },
    forget(id) {
      if (!(id in data.chats)) return;
      delete data.chats[id];
      save();
    },
  };
};
