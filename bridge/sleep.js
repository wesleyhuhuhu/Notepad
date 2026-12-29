'use strict';
// Puts the PC to sleep when nobody needs it. A Raspberry Pi Pico in one of its USB ports (wake/main.py)
// wakes it again when someone opens the website or app, or sends a message: they leave a note in a
// mailbox (a Supabase project with wake/mailbox.sql), under a name this bridge made up, and the Pico
// finds it there.
//
//   "sleep": { "url": "https://....supabase.co", "key": "sb_publishable_..." }
//
// How long it has to be unused is set in Settings on the website ("Never" until someone picks a time),
// and only once a wake-up has worked: "Sleep now" there, then open the website on a phone.
//
// It sleeps when all of this is true:
//   - no reply, Codepad task or model load is going (a session that waits for an answer may wait asleep)
//   - nobody used the website, the app or the model API for that long, nor the keyboard or mouse
//   - no other program keeps the PC awake (a video, a download), and no game runs
//   - the Pico answered within the last few minutes, and reaches the mailbox
// The models are unloaded first: a sleeping PC keeps its RAM, but maybe not what's on a graphics card.

const fs = require('fs');
const os = require('os');
const path = require('path');
const crypto = require('crypto');
const { spawn } = require('child_process');

const NONE = { enabled: false, touch() {}, status: () => undefined, wake: () => undefined, start() {} };

module.exports = function sleepy(cfg, log, d) {
  const c = cfg.sleep || {};
  const url = String(c.url || '').replace(/\/+$/, '');
  if (!url || !c.key) return NONE;
  const STATE_FILE = d.stateFile || path.join(__dirname, 'sleep-state.json');
  const every = Number(c.checkMs) || 30000;
  const AFTER_WAKE = Number(c.afterWakeMs) || 5 * 60000; // woken and not used: back to sleep after this
  const TIMES = [0, 10, 15, 30, 60, 120, 240];

  let state = { minutes: 0, proven: false, key: '' };
  try { state = { ...state, ...JSON.parse(fs.readFileSync(STATE_FILE, 'utf8')) }; } catch {}
  const save = () => fs.writeFileSync(STATE_FILE, JSON.stringify(state));
  // The name in the mailbox. Whoever has it can wake the PC and see whether it's asleep, nothing else.
  if (!state.key) { state.key = crypto.randomBytes(18).toString('base64url'); save(); }
  const box = { url, key: c.key, name: 'pc-' + state.key };

  let last = Date.now(); // when someone last used it
  let uses = 0;
  let rested = false; // the models were unloaded for a sleep
  let going = false; // on its way to sleep, or asleep
  let picoAt = 0; // when the Pico last answered, connected
  let problem = '';
  let looked = Date.now();
  let able = true;
  const pause = (ms) => new Promise((r) => setTimeout(r, ms));

  // ------------------------------------------------ power.ps1 --
  let helper = null;
  let asked = Promise.resolve();
  function power(cmd) {
    const run = asked.then(() => new Promise((resolve, reject) => {
      if (!helper) {
        helper = d.helper ? d.helper() : spawn('powershell', ['-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', path.join(__dirname, 'power.ps1')], { windowsHide: true, stdio: ['pipe', 'pipe', 'ignore'] });
        const mine = helper;
        const gone = () => { if (helper === mine) helper = null; };
        mine.on('exit', gone);
        mine.on('error', gone);
        mine.stdin.on('error', gone);
      }
      const p = helper;
      let text = '';
      // Asleep, it answers when the PC is awake again. That may be days later.
      const timer = cmd === 'sleep' ? 0 : setTimeout(() => { p.kill(); done(new Error("power.ps1 doesn't answer")); }, 20000);
      const read = (x) => {
        text += x;
        if (!text.includes('\n')) return;
        try { done(null, JSON.parse(text)); } catch (e) { done(e); }
      };
      const ended = () => done(new Error('power.ps1 ended'));
      function done(e, answer) {
        clearTimeout(timer);
        p.stdout.off('data', read);
        p.off('exit', ended);
        p.off('error', ended);
        if (e) reject(e); else resolve(answer);
      }
      p.stdout.on('data', read);
      p.on('exit', ended);
      p.on('error', ended);
      p.stdin.write(cmd + '\n');
    }));
    asked = run.catch(() => {});
    return run;
  }

  // --------------------------------------------------- the Pico --
  // Which network cards to wake, for its second way. It keeps what it was told last.
  function cards() {
    const macs = new Set(), nets = new Set();
    for (const list of Object.values(d.interfaces ? d.interfaces() : os.networkInterfaces())) {
      for (const a of list || []) {
        if (a.internal || a.family !== 'IPv4' || /^(00:){5}00$/.test(a.mac)) continue;
        if (!/^(192\.168\.|10\.|172\.(1[6-9]|2\d|3[01])\.)/.test(a.address)) continue; // not a VPN's
        const ip = a.address.split('.').map(Number), mask = a.netmask.split('.').map(Number);
        if (mask[3] === 255) continue; // a network of one
        macs.add(a.mac.toLowerCase());
        nets.add(ip.map((n, i) => (n & mask[i]) | (~mask[i] & 255)).join('.'));
      }
    }
    return { macs: [...macs], nets: [...nets] };
  }
  async function tell(now) {
    const mine = cards();
    if (!mine.macs.length) { delete mine.macs; delete mine.nets; } // not on the network yet: it knows from before
    try {
      const j = await power('pico ' + JSON.stringify({ say: 'hello', asleep: now === 'asleep', box, ...mine }));
      if (j.error) throw new Error(j.error);
      // It says so once, to whichever part of this program asks first after waking.
      if (j.woke && !state.proven) {
        state.proven = true;
        save();
        log('Sleep: waking this PC from the website works. Automatic sleep can be turned on in Settings.');
      }
      // It answers over the cable as soon as the PC is up. Its own connection may come later.
      if (!j.online) throw Object.assign(new Error(!j.wifi ? "it isn't on the Wi-Fi" : j.why === 'unknown name' ? "its mailbox doesn't know this PC" : "it can't reach its mailbox"), { answer: j });
      if (!picoAt) log(`Sleep: the Pico is ready${j.key ? '' : ', but only over the network: it has no keyboard part'}`);
      picoAt = Date.now();
      problem = '';
      return j;
    } catch (e) {
      if (problem !== e.message) {
        log(`Sleep: the Pico isn't ready (${e.message}), so the PC stays awake`);
        if (e.answer && e.answer.why === 'unknown name') log(`Sleep: add this to pc.names there (wake/mailbox.sql): ${crypto.createHash('sha256').update(box.name).digest('hex')}`);
      }
      problem = e.message;
      picoAt = 0;
      return e.answer || null;
    }
  }

  // ------------------------------------------------ going to sleep --
  // Why it can't sleep now, '' if it can. `asked`: someone pressed "Sleep now".
  async function reason(now) {
    if (process.platform !== 'win32' && !d.helper) return 'only Windows can do this';
    const busy = d.busy();
    if (busy) { last = Date.now(); return busy; }
    const ms = state.minutes * 60000;
    if (!now) {
      if (!ms) return 'automatic sleep is off';
      if (!state.proven) return 'waking it has not worked yet';
      if (Date.now() - last < ms) return 'it was used a moment ago';
      if (d.gaming && d.gaming()) return 'a game is running';
    }
    if (Date.now() - picoAt > 5 * 60000) return `the Pico that wakes it isn't ready${problem ? ` (${problem})` : ''}`;
    const s = await power('state');
    able = s.able !== false;
    if (!able) return "Windows doesn't allow it";
    if (now) return '';
    if (s.input * 1000 < ms && s.input * 1000 < Date.now() - wokeAt) return 'someone is at the PC';
    if (s.others) return 'another program keeps it awake';
    return '';
  }
  let wokeAt = 0;

  let pressed = false; // someone pressed "Sleep now", and it isn't asleep yet
  async function sleepNow(byHand = false) {
    if (going) return;
    going = true;
    pressed = byHand;
    const before = uses;
    const changed = () => uses !== before || !!d.busy();
    try {
      rested = true;
      if (!(await d.rest()) || changed()) return log('Sleep: used again, so it stays awake');
      await tell('asleep');
      if (!picoAt || changed()) return log('Sleep: it stays awake');
      d.announce({ type: 'sleep' });
      log('Sleep: going to sleep');
      const at = Date.now();
      await pause(d.settleMs === undefined ? 1500 : d.settleMs); // for the log and the open pages
      if (changed()) return log('Sleep: used again at the last moment, so it stays awake');
      pressed = false;
      held = false; // power.ps1 lets go before it sleeps
      const r = await power('sleep');
      if (r.error) problem = r.error;
      log(r.error ? `Sleep: ${r.error}` : `Sleep: awake again after ${Math.round((Date.now() - at) / 60000)} min`);
    } catch (e) {
      log(`Sleep: ${e.message}`);
    } finally {
      going = pressed = false;
      await awake(uses !== before);
    }
  }

  // Awake again, or it never slept. Windows would let a PC that the network woke sleep again after 2 minutes.
  async function awake(used) {
    looked = wokeAt = Date.now();
    if (used) last = Date.now();
    else last = Math.min(Date.now(), Date.now() - state.minutes * 60000 + AFTER_WAKE);
    await hold().catch((e) => log(`Sleep: ${e.message}`));
    if (used) load();
    // The USB port takes a moment to come back.
    for (let i = 0; i < 40; i++) {
      if (await tell('awake')) return;
      await pause(d.retryMs || 3000);
    }
  }
  function load() {
    if (!rested) return;
    rested = false;
    d.wake();
  }

  let held = false;
  async function hold() {
    const want = state.minutes > 0 || !!d.busy() || Date.now() - last < AFTER_WAKE || Date.now() - wokeAt < AFTER_WAKE;
    if (want === held && helper) return;
    held = want;
    if (want || helper) await power(want ? 'hold' : 'release');
  }

  async function check() {
    if (going) return;
    // It slept without being told to by this program, from the Start menu for example.
    if (Date.now() - looked > every + 60000) { held = false; return awake(false); }
    looked = Date.now();
    if (Date.now() - picoAt > 55000) await tell('awake');
    await hold();
    if (!(await reason(false)) && !going) await sleepNow();
  }

  return {
    enabled: true,
    // Someone used the website, the app or the API. `onlyLooked`: they only opened a page or a chat, which
    // doesn't call off a "Sleep now".
    touch(onlyLooked) {
      last = Date.now();
      if (onlyLooked && pressed) return;
      uses++;
      if (!going) load();
    },
    // For devices that signed in here: how to wake the PC when it doesn't answer.
    wake: () => box,
    status: () => ({ minutes: state.minutes, times: TIMES, proven: state.proven, ready: Date.now() - picoAt < 5 * 60000, problem: problem || undefined }),
    // "Sleep now". Resolves with why not, or '' if it is about to.
    async now() {
      if (going) return '';
      if (Date.now() - picoAt > 60000) await tell('awake');
      const why = await reason(true);
      if (!why) setTimeout(() => sleepNow(true), d.settleMs === undefined ? 500 : d.settleMs);
      return why;
    },
    setMinutes(n) {
      n = Number(n);
      if (!TIMES.includes(n)) throw Object.assign(new Error('Not one of the times to choose from.'), { status: 400 });
      if (n && !state.proven) throw Object.assign(new Error('Try "Sleep now" first, and wake the PC from your phone. That shows it works.'), { status: 409 });
      state.minutes = n;
      last = Date.now();
      save();
      log(n ? `Sleep: after ${n} min unused` : 'Sleep: never by itself');
      hold().catch(() => {});
    },
    start() {
      log(`Sleep:            ${state.minutes ? `after ${state.minutes} min unused` : 'never by itself'}; woken by the Pico`);
      const loop = async () => {
        await check().catch((e) => log(`Sleep: ${e.message}`));
        setTimeout(loop, picoAt ? every : Math.min(every, 8000)).unref(); // just plugged in, or still connecting
      };
      loop();
    },
  };
};
