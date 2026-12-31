'use strict';
// Notices when a game is running, for models that need a low-memory setting beside it (basalt.js).
//
//   "gaming": { "processes": ["cs2.exe"], "backAfterMinutes": 10 }
//
// active() is true while one of the processes runs and for "backAfterMinutes" after the last one
// closed, so closing and reopening the game (or a crash) doesn't reload the model twice. It is also
// true for that long after pressure(): Basalt reported too little free RAM without a known game.

const fs = require('fs');
const path = require('path');
const { execFile } = require('child_process');

const STATE_FILE = path.join(__dirname, 'gaming-state.json');

module.exports = function gaming(cfg, log) {
  const c = cfg.gaming || {};
  const names = (Array.isArray(c.processes) ? c.processes : []).map((n) => String(n).toLowerCase()).filter(Boolean);
  const wait = (c.backAfterMinutes === undefined ? 10 : Math.max(0, Number(c.backAfterMinutes) || 0)) * 60000;
  const every = Number(c.checkMs) || 5000;
  let game = ''; // the game that is running, '' for none
  let until = 0; // after it closed: stay in low memory until then
  let cause = ''; // what `until` is about, for messages
  let was = false;
  let pid = 0;
  let looked = 0;
  let onChange = () => {};

  const label = (exe) => exe.replace(/\.exe$/i, '').toUpperCase();
  const save = () => fs.writeFile(STATE_FILE, JSON.stringify({ game, until, cause }), () => {});

  // The process id of `name`, 0 if it isn't running, null if tasklist failed. Asking for one name is
  // about five times cheaper than listing every process, which matters beside a game.
  const find = (name) => new Promise((resolve) => {
    execFile('tasklist', ['/FI', `IMAGENAME eq ${name}`, '/FO', 'CSV', '/NH'], { windowsHide: true, timeout: 10000 }, (e, out) =>
      resolve(e ? null : Number((String(out).match(/^"[^"]+","(\d+)"/m) || [])[1]) || 0));
  });
  const alive = (id) => {
    try {
      process.kill(id, 0); // signal 0 only asks whether it exists
      return true;
    } catch (e) {
      return e.code === 'EPERM';
    }
  };

  function settle() {
    const now = api.active();
    if (now === was) return;
    was = now;
    onChange(now);
  }

  async function check() {
    // While the game runs, its process id is enough (free); once a minute the name is checked too,
    // in case Windows gave the id to another program.
    if (pid && Date.now() - looked < 60000 && alive(pid)) return settle();
    let found = '';
    for (const n of names) {
      const id = await find(n);
      if (id === null) return; // tasklist failed: keep what we know
      if (id) {
        found = n;
        pid = id;
        break;
      }
    }
    if (!found) pid = 0;
    looked = Date.now();
    if (found && !game) {
      log(`${label(found)} started: low-memory settings from now on`);
      game = found;
      until = 0;
      save();
    } else if (!found && game) {
      cause = label(game);
      log(`${cause} closed: normal settings again in ${wait / 60000} minutes`);
      game = '';
      until = Date.now() + wait;
      save();
    }
    settle();
  }

  const api = {
    enabled: names.length > 0,
    names: names.map((n) => n.replace(/\.exe$/, '')),
    active: () => !!game || Date.now() < until,
    // Low memory because of a game, not because Basalt ran short of RAM by itself.
    played: () => !!game || (Date.now() < until && !!cause),
    // Why low memory is on, in words for the website.
    reason: () => (game ? `${label(game)} is running` : Date.now() < until ? (cause ? `${cause} closed less than ${wait / 60000} minutes ago` : 'other apps need the memory') : ''),
    pressure() {
      if (!api.enabled || game) return;
      cause = '';
      until = Date.now() + Math.max(wait, 60000);
      save();
      settle();
    },
    // Calls back when active() changes. Resolves after the first look.
    async start(fn) {
      onChange = fn;
      if (!api.enabled) return;
      try {
        // The game may have closed while the bridge was off: then the wait starts now.
        const s = JSON.parse(fs.readFileSync(STATE_FILE, 'utf8'));
        if (s.game && names.includes(s.game)) game = s.game;
        else if (s.until > Date.now() && s.until <= Date.now() + wait) { until = s.until; cause = s.cause || ''; }
      } catch {}
      was = api.active();
      await check();
      const loop = async () => {
        await check().catch(() => {});
        setTimeout(loop, every).unref();
      };
      setTimeout(loop, every).unref();
    },
  };
  return api;
};
