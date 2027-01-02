'use strict';
// The main models, in Basalt (https://github.com/jesdga95/basalt).
//
// Basalt is an inference engine for NVIDIA Blackwell cards that keeps the experts of a
// mixture-of-experts model that don't fit in VRAM in system RAM. It serves the OpenAI and
// Anthropic APIs itself, so requests for its model id go to it unchanged.
//
// Basalt holds one model at a time: a request for another one makes it swap. Once a request has
// needed it, the bridge starts Basalt again if it stops.
//
// Set it up with "basalt" in config.json (see config.example.json):
//   "basalt": { "id": "qwen4-35b-a3b-unbound", "exe": "C:/basalt/.../bin/basalt.exe", "config": "C:/basalt/basalt_config.json",
//               "port": 8090, "cudaPath": "C:/basalt/.../nvidia/cu13/bin/x86_64" }
// "id" must match the model's "alias" in Basalt's own config file. More models in that file:
// list all their aliases in "models": ["qwen4-35b-a3b-unbound", "mistral-5-nano-heretic"].
// A model that needs a lot of free RAM to load whole: "freeRamGB": { "mistral-5-nano-heretic": 55 }. With
// less than that free, the bridge first takes back RAM that other apps hold but don't use.
//
// Low memory beside a game (gaming.js): a model can have smaller settings of itself in Basalt's
// config, each its own alias with a "resident-budget-gib", biggest first:
//   "lowMemory": { "mistral-5-nano-heretic": [{ "id": "mistral-5-nano-heretic-36gb", "freeGB": 48 }, ...] }
// While a game runs (and for a while after), the bridge loads the first one that fits in the free
// RAM ("freeGB"). To everything outside this file it is still the same model. Once the game's time is
// over, the next request brings the better settings back, also in the middle of long tasks.
//
// The RAM can also run short without a game. The model then comes back once nobody has used it for a
// minute, or between two steps of a session that keeps going, after "backAfterShortMinutes" (15) and
// only with enough RAM.
//
// A low-memory setting can run in another build of Basalt, such as SSDamn, which is faster when part
// of a model stays on the SSD:
//   "engines": { "ssdamn": { "name": "SSDamn", "exe": "C:/ssdamn/.../bin/ssdamn.exe", "config": "C:/ssdamn/ssdamn_config.json" } }
//   "lowMemory": { "mistral-5-nano-heretic": [{ "id": "mistral-5-nano-heretic-ssd-28gb", "freeGB": 39, "engine": "ssdamn" }, ...] }
// Its own config file lists those ids. Only one build runs at a time, on the same port, so two models
// never share the RAM. If it doesn't start or keeps stopping, the settings after it are used.
//
// A model whose image encoder takes too much RAM to keep around can load it only when needed:
//   "imageSettings": { "mistral-5-nano-heretic": [{ "id": "mistral-5-nano-heretic-images-ssd-41gb", "freeGB": 52, "engine": "ssdamn" }, ...] }
// A request with pictures in it (also earlier in the conversation, or in one being compacted) loads
// the first of these that fits. It answers text too and stays loaded: the model itself comes back once
// nobody has needed pictures for "imagesMinutes" (5).
// Low-memory settings that take pictures say "images": true.
//
// Every request goes through send(), a gate with one rule: the model is only swapped when no reply
// is running, and requests that come in meanwhile wait for the swap. So a swap never cuts off a
// reply, and a request never reaches a model that is being unloaded.
//
// The requests wait in line here, not in Basalt, which only gets as many as it answers at a time. Each
// is checked when its turn comes, so a swap that is due happens after the running reply, before the
// ones that already wait.

const fs = require('fs');
const os = require('os');
const path = require('path');
const { spawn, execFile } = require('child_process');
const { hasImages } = require('./images');
const ask = require('./patient');

const OFF = {
  enabled: false, id: '', ids: [], url: '', current: () => '', use() {}, ready: async () => false, has: () => false, parallel: () => false, models: async () => [], context: async () => null,
  busy: () => false, rest: async () => true, status: async () => null, ensureReady: async () => { throw new Error('No model is set up: see "basalt" in bridge/config.example.json.'); },
  send: async () => { throw new Error('No model is set up: see "basalt" in bridge/config.example.json.'); }, start() {},
};

const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

// Basalt's own words when a request was stopped because the PC ran short of RAM.
const RAM_ERROR = /"error"\s*:\s*\{[^}]*RAM (?:low|critical)/;

const NO_GAMES = { names: [], active: () => false, played: () => false, reason: () => '', pressure() {}, start: async () => {} };

module.exports = function basalt(cfg, log, gaming = NO_GAMES) {
  const c = cfg.basalt;
  if (!c || c.enabled === false || !c.id || !c.exe || !c.config) return OFF;
  const ids = [...new Set([c.id, ...(Array.isArray(c.models) ? c.models.map(String) : [])])];
  const configFile = path.resolve(c.config);
  // What can run the models: Basalt, and other builds of it for some low-memory settings.
  const engines = { basalt: { name: 'Basalt', exe: path.resolve(c.exe), config: configFile, cudaPath: c.cudaPath, log: path.join(__dirname, 'logs', 'basalt.log') } };
  for (const [key, e] of Object.entries(c.engines || {})) {
    if (engines[key] || !/^[\w-]+$/.test(key) || !e || !e.exe || !e.config) continue;
    engines[key] = { name: String(e.name || key), exe: path.resolve(e.exe), config: path.resolve(e.config), cudaPath: e.cudaPath || c.cudaPath, log: path.join(__dirname, 'logs', key + '.log') };
  }
  // id -> its low-memory settings, every alias -> the model it belongs to, and -> what runs it.
  const tiers = {};
  const pics = {}; // id -> its settings with images, when the model itself is loaded without
  const seeing = new Set(); // the settings that take pictures
  const baseOf = Object.fromEntries(ids.map((id) => [id, id]));
  const engineOf = Object.fromEntries(ids.map((id) => [id, 'basalt']));
  for (const [to, from] of [[tiers, c.lowMemory], [pics, c.imageSettings]]) {
    for (const [id, list] of Object.entries(from || {})) {
      if (!ids.includes(id) || !Array.isArray(list)) continue;
      const good = list.filter((x) => x && x.id && !ids.includes(x.id) && (!x.engine || engines[x.engine])).map((x) => ({ id: String(x.id), freeGB: Number(x.freeGB) || 0, engine: x.engine || 'basalt', images: to === pics || !!x.images }));
      for (const x of good) {
        baseOf[x.id] = id;
        engineOf[x.id] = x.engine;
        if (x.images) seeing.add(x.id);
      }
      if (good.length) to[id] = good;
    }
  }
  const several = Object.keys(baseOf).length > 1;
  const port = Number(c.port) || 8090;
  const url = `http://127.0.0.1:${port}`;
  const loadTimeout = (Number(c.loadTimeoutSeconds) || 300) * 1000;

  let child = null; // the server this bridge started (null if adopted or stopped)
  let engine = 'basalt'; // which build it is, or was
  let health = null; // last /health answer, null if it didn't answer
  let wanted = false;
  let target = c.id; // the model in use: the one picked last, or the last request was for
  function aim(id) {
    if (target === id) return;
    target = id;
    api.onUse(id);
  }
  let running = 0; // replies in progress
  // Everyone who wants a reply, the oldest first: { slots, on } says how many the model answers at once and
  // whether this one has begun. { held: id } keeps a place for a moment (ensureReady).
  const line = [];
  let moved = () => {}; // tells those who wait that the line changed
  let change = new Promise((r) => (moved = r));
  const step = () => {
    const tell = moved;
    change = new Promise((r) => (moved = r));
    tell();
  };
  const drop = (me) => {
    const i = line.indexOf(me);
    if (i >= 0) line.splice(i, 1);
    step();
  };
  // In turn: the first of those that haven't begun, if the model has room for one more.
  const myTurn = (me) => line.find((x) => !x.on) === me && running < me.slots;
  let swap = null; // the load or swap in progress (a promise); requests wait for it
  let swapId = '';
  let swapImages = false; // it is for a request with pictures
  let lastUse = 0; // when the last reply ended
  // Until the game is over, or the full model is loaded again:
  let limit = Infinity; // only low-memory settings that want at most this many GB; goes down when RAM still runs short
  const failed = new Set(); // settings that didn't load
  const off = new Set(); // engines that don't run
  function fresh() {
    limit = Infinity;
    failed.clear();
    off.clear();
    for (const e of Object.values(engines)) e.exits = 0;
  }
  // Pictures: which model had them last, and whether what is loaded was loaded for them.
  const pictures = {}; // id -> { at, running }: when the last one was needed, how many run or wait
  let forImages = false;
  // What is loaded was loaded beside a game, or stayed loaded beside one: once no game runs, the model
  // itself is due back at the next request. Also set when it is due back after RAM ran short by itself.
  let forGame = false;
  // RAM ran short without a game: when, how long the model itself stays away at least, when it last came
  // back from that during a session, and when to look for enough RAM again. Each switch makes the model
  // read its conversation again, so the wait doubles each time it doesn't last (KEPT), up to MOST.
  const shortBase = (c.backAfterShortMinutes === undefined ? 15 : Math.max(0, Number(c.backAfterShortMinutes) || 0)) * 60000;
  const KEPT = 2 * shortBase;
  const MOST = 8 * shortBase;
  let shortAt = 0;
  let shortWait = shortBase;
  let cameBack = 0;
  let lookAt = 0;
  let toldShort = false;
  // wouldBeFree() comes out about 6 GB too low (measured: drivers give back more when the engine ends),
  // and squeezing other apps brings about 3 more.
  const ROOM_SLACK = 9;
  const imagesMs = (c.imagesMinutes === undefined ? 5 : Math.max(0, Number(c.imagesMinutes) || 0)) * 60000;
  const picturing = (id) => !!pictures[id] && (pictures[id].running > 0 || Date.now() - pictures[id].at < imagesMs);
  let lastError = '';
  let quickExits = 0;
  let pausedUntil = 0;

  async function probe() {
    try {
      const r = await fetch(url + '/health', { signal: AbortSignal.timeout(2000) });
      health = r.ok ? await r.json() : null;
    } catch {
      health = null;
    }
    return health;
  }
  // The alias that is loaded and ready, or ''.
  const aliasIn = (h) => (h && h.loaded && !h.loading && !h.swap ? (several ? h.model : c.id) : '');
  const loaded = (h, id = target) => !!aliasIn(h) && baseOf[aliasIn(h)] === id;
  // The settings of a list that can be used now, the preferred one first.
  const smallest = (list) => list.reduce((a, x) => (x.freeGB < a.freeGB ? x : a));
  function usable(all) {
    const runs = all.filter((x) => !off.has(x.engine));
    const good = runs.filter((x) => !failed.has(x.id));
    const list = good.length ? good : runs;
    const small = list.filter((x) => x.freeGB <= limit);
    return small.length || !list.length ? small : [smallest(list)];
  }
  // Which of them a request needs: none means the model itself.
  function settings(id, images) {
    if (tiers[id] && gaming.active()) {
      if (!images || !pics[id]) return usable(tiers[id]);
      const list = usable(tiers[id].filter((x) => x.images));
      if (list.length) return list;
    }
    return images && pics[id] ? usable(pics[id]) : [];
  }
  // Can this request be answered by what is loaded? Beside a game a model with low-memory settings
  // has to be in one of them. Once the game is over they no longer do. One that was loaded for pictures
  // answers text too, until nobody has needed pictures for a while.
  function fits(h, id, images = false) {
    const alias = aliasIn(h);
    if (!alias || baseOf[alias] !== id) return false;
    if (images && pics[id] && !seeing.has(alias)) return false;
    if (forGame && alias !== id && !gaming.active()) return false;
    if (!tiers[id] || !gaming.active()) return images || !forImages || picturing(id);
    const list = [...settings(id, images), ...(picturing(id) ? settings(id, true) : [])];
    return !list.length || list.some((x) => x.id === alias);
  }

  // Not used again until fresh(): the settings after its own take over.
  function giveUp(key, why) {
    if (key === 'basalt' || off.has(key)) return;
    off.add(key);
    log(`${engines[key].name}: ${why}. Using Basalt ${gaming.active() ? 'until the game is over' : 'for now'}.`);
  }

  function launch(key = 'basalt') {
    const e = engines[key];
    for (const [what, file] of [['', e.exe], ["'s config", e.config]]) {
      if (fs.existsSync(file)) continue;
      giveUp(key, 'not found');
      throw new Error(`${e.name}${what} not found at ${file}`);
    }
    fs.mkdirSync(path.dirname(e.log), { recursive: true });
    const out = fs.openSync(e.log, 'w');
    const env = { ...process.env };
    if (e.cudaPath) env.PATH = path.resolve(e.cudaPath) + path.delimiter + (env.PATH || '');
    if (c.gpu !== undefined) env.CUDA_VISIBLE_DEVICES = String(c.gpu);
    log(`${e.name}: starting ${target} (port ${port})`);
    const started = Date.now();
    const proc = spawn(e.exe, ['serve', '--config', e.config, '--port', String(port), ...(several ? ['--lazy'] : []), ...(Array.isArray(c.args) ? c.args.map(String) : [])], {
      cwd: path.dirname(e.config), env, windowsHide: true, stdio: ['ignore', out, out],
    });
    fs.closeSync(out);
    child = proc;
    engine = key;
    const ended = (why) => {
      if (child !== proc) return; // stopped on purpose
      child = null;
      health = null;
      lastError = `${e.name} ${why}; see bridge/logs/${path.basename(e.log)}`;
      log(`${e.name}: ${lastError}`);
      if (key !== 'basalt') {
        e.exits = (e.exits || 0) + 1;
        if (e.exits > 1 || Date.now() - started < 120000) giveUp(key, 'it stopped');
        return;
      }
      quickExits = Date.now() - started < 120000 ? quickExits + 1 : 0;
      if (quickExits >= 3) {
        pausedUntil = Date.now() + 10 * 60000;
        log('Basalt: it stopped 3 times in a row right after starting; trying again in 10 minutes.');
      }
    };
    proc.on('error', (x) => ended(`didn't start (${x.message})`));
    proc.on('exit', (code) => ended(`exited (code ${code})`));
  }

  // Which build answers on the port. One that was already running is known by the models it lists.
  async function engineNow() {
    if (child) return engine;
    try {
      const r = await fetch(url + '/v1/models', { signal: AbortSignal.timeout(2000) });
      const other = ((await r.json()).data || []).map((m) => engineOf[m.id]).find((k) => k && k !== 'basalt');
      return other || 'basalt';
    } catch {
      return 'basalt';
    }
  }
  const run = (file, args) => new Promise((resolve) => execFile(file, args, { windowsHide: true, timeout: 30000 }, (e, out) => resolve(e ? '' : String(out).trim())));
  async function stopServer() {
    const proc = child;
    child = null; // so its end is not taken for a crash
    let pid = proc && proc.exitCode === null ? proc.pid : 0;
    if (!pid) {
      if (!(await probe())) return;
      // Not started by this bridge: only stopped if it is one of our programs.
      const exes = Object.values(engines).map((e) => `'${e.exe.replace(/'/g, "''")}'`).join(',');
      pid = Number(await run('powershell', ['-NoProfile', '-Command', `$p = (Get-NetTCPConnection -LocalPort ${port} -State Listen -ErrorAction SilentlyContinue | Select-Object -First 1).OwningProcess; while ($p) { $q = Get-CimInstance Win32_Process -Filter "ProcessId=$p"; if (-not $q) { break }; if (@(${exes}) -contains $q.ExecutablePath) { $q.ProcessId; break }; $p = $q.ParentProcessId }`]));
      if (!pid) throw new Error(`Another program answers on port ${port}`);
    }
    await run('taskkill', ['/PID', String(pid), '/T', '/F']);
    for (let i = 0; i < 30; i++) {
      if (!(await probe())) return;
      await sleep(500);
    }
    throw new Error(`The server on port ${port} didn't stop`);
  }
  // Makes this build the one that runs. Nothing is loaded in either at this point.
  let moving = false;
  async function useEngine(key) {
    if (health && (await engineNow()) === key) return;
    moving = true;
    try {
      await stopServer();
      launch(key);
      for (let i = 0; i < 120 && child; i++) {
        await sleep(500);
        if (await probe()) return;
      }
      if (!child) throw new Error(lastError);
      giveUp(key, "it doesn't answer");
      await stopServer(); // or it would keep its RAM
      throw new Error(`${engines[key].name} doesn't answer`);
    } finally {
      moving = false;
    }
  }

  // Which models take images (each has its own "vision" setting in Basalt's config), and how much they
  // can think. A server knows only the models in its own config.
  const vision = {};
  const told = new Set(); // whose levels are known
  async function learnModels() {
    if (ids.every((id) => told.has(id) && (!several || id in vision))) return;
    try {
      const r = await fetch(url + '/v1/models', { signal: AbortSignal.timeout(2000) });
      for (const m of (await r.json()).data || []) {
        const inputs = m.architecture && m.architecture.input_modalities;
        if (ids.includes(m.id) && Array.isArray(inputs)) vision[m.id] = inputs.includes('image');
        if (baseOf[m.id] && m.reasoning && !told.has(baseOf[m.id])) {
          told.add(baseOf[m.id]);
          api.onLevels(baseOf[m.id], m.reasoning);
        }
      }
    } catch {}
  }

  function logTail() {
    try {
      const lines = fs.readFileSync(engines[engine].log, 'utf8').split(/\r?\n/).filter((l) => /error|fail|refuse|out of memory/i.test(l));
      return lines.slice(-2).join(' ').slice(-300);
    } catch {
      return '';
    }
  }

  // With several models Basalt starts empty and loads the one asked for. It answers when the load
  // is done, so this only starts it; startUp watches /health.
  // The old model is unloaded first, with a pause: Windows takes a few seconds to give its RAM
  // back, and a big model that finds too little free RAM leaves part of itself on the SSD.
  let loadError = '';
  let loadingAlias = '';
  let forced = false; // the full model is wanted, not just one that will do
  const control = (what, id) => fetch(url + what, {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({ model: id }),
    signal: AbortSignal.timeout(loadTimeout),
  });
  // Basalt only takes the RAM that is free when it starts loading, so Windows never squeezes the
  // other apps for it. For a model in "freeRamGB", squeeze-ram.ps1 does that first (up to about
  // 25 s, only when RAM is short). The model loads anyway if there still isn't enough.
  const freeGB = () => os.freemem() / 2 ** 30;
  // How much would be free at least without the setting that is loaded: what is free now, and what its
  // engine's processes hold.
  async function wouldBeFree(alias) {
    const out = await run('tasklist', ['/FI', `IMAGENAME eq ${path.basename(engines[engineOf[alias]].exe)}`, '/FO', 'CSV', '/NH']);
    const kb = out.split(/\r?\n/).reduce((sum, l) => sum + (Number((l.match(/"([^"]*)"\s*$/) || ['', ''])[1].replace(/\D/g, '')) || 0), 0);
    return freeGB() + kb / 2 ** 20;
  }
  const squeeze = (need) => new Promise((resolve) => {
    execFile('powershell', ['-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', path.join(__dirname, 'squeeze-ram.ps1'),
      // Beside a game only the light part: the heavy one leaves the PC without free RAM for some seconds.
      '-NeedGB', String(gaming.active() ? 0 : need), '-AlsoSkip', gaming.names.join(',')],
      { windowsHide: true, timeout: 60000 }, (e, out) => resolve(e ? null : String(out).trim().split(' ').map(Number)));
  });
  async function makeRoom(id, need = Number((c.freeRamGB || {})[id]) || 0) {
    const before = freeGB();
    if (before >= need) return;
    const done = await squeeze(need);
    for (let i = 0; done && i < 10 && freeGB() < need; i++) await sleep(1000); // Windows is still writing the last of it out
    log(`Basalt: ${done ? 'made room' : 'could not make room'} for ${id}: ${before.toFixed(1)} -> ${freeGB().toFixed(1)} GB of RAM free (wants ${need})${done ? `, ${done[0]} apps squeezed` : ''}`);
  }
  // The alias to load now: the model itself, or the first of its settings that fits.
  async function choose(id, images) {
    const list = settings(id, images);
    if (!list.length) {
      await makeRoom(id);
      return id;
    }
    await makeRoom(list[0].id, list[0].freeGB);
    return (list.find((x) => freeGB() >= x.freeGB) || smallest(list)).id;
  }
  async function clearAndLoad(id, h, images) {
    if (h.loaded && h.model) {
      // Basalt won't unload a model that is answering (409): wait up to a minute for the reply to
      // end. After that /v1/load queues behind it.
      for (let i = 0; i < 60; i++) {
        const r = await control('/v1/unload', h.model);
        await r.text();
        if (r.ok) await sleep(8000);
        if (r.status !== 409) break;
        await sleep(1000);
      }
    }
    loadingAlias = await choose(id, images);
    forImages = loadingAlias !== id && !gaming.active();
    if (!gaming.active()) shortAt = 0; // not in low memory any more
    forGame = loadingAlias !== id && gaming.active() && gaming.played();
    await useEngine(engineOf[loadingAlias]);
    return control('/v1/load', loadingAlias);
  }
  function askLoad(id, h, images) {
    loadError = '';
    clearAndLoad(id, h, images)
      .then(async (r) => {
        if (!r.ok) loadError = (await r.text()).slice(0, 300) || `HTTP ${r.status}`;
      })
      .catch((e) => (loadError = e.message));
  }

  // Loads the model: Basalt started (or adopted), weights loaded.
  const loadingText = (id, images) => `Loading ${id}${images && pics[id] ? ' with images' : ''} in Basalt…`;
  async function startUp(id, onLoading, images) {
    const ready = (h) => (forced ? aliasIn(h) === id : fits(h, id, images));
    if (ready(await probe())) return false;
    loadingAlias = '';
    if (onLoading) onLoading(loadingText(id, images));
    if (!health) {
      // One that runs but stopped answering would keep its RAM and the port.
      for (let i = 0; child && i < 5 && !(await probe()); i++) await sleep(1000);
      if (ready(health)) return false;
      if (!health && child) await stopServer();
    }
    if (!health) {
      const list = settings(id, images);
      launch(list.length ? list[0].engine : 'basalt');
    }
    const end = Date.now() + loadTimeout;
    let asked = !several;
    while (Date.now() < end) {
      await sleep(1000);
      const h = await probe();
      if (h && !asked) {
        asked = true;
        askLoad(id, h, images);
        continue;
      }
      if (loadError) break;
      if (aliasIn(h) && (!several || aliasIn(h) === loadingAlias)) {
        quickExits = 0;
        lastError = '';
        log(`${engines[engine].name}: ${aliasIn(h)} loaded (context ${h.max_context || '?'})`);
        if (aliasIn(h) === id && !gaming.active()) fresh();
        return true;
      }
      if (!h && !child && !moving) break; // it exited
    }
    const why = loadError || lastError || logTail() || `not loaded after ${loadTimeout / 1000} s`;
    throw Object.assign(new Error(`${engines[engine].name} couldn't load ${id}: ${why}`), { status: 503 });
  }

  // The only way a model is loaded or swapped: one at a time, once every running reply has ended.
  function swapTo(id, onLoading, images = false) {
    swapId = id;
    swapImages = images;
    swap = (async () => {
      // A game started during a reply: until the reply ends, the big model and the game share the
      // RAM. Other apps give back what they aren't using, at once and again if it gets tight.
      let trimAt = 0;
      while (running) {
        if (gaming.active() && tiers[baseOf[aliasIn(health)]] && Date.now() >= trimAt && (!trimAt || freeGB() < 3)) {
          const before = freeGB();
          const done = await squeeze(0);
          trimAt = Date.now() + 60000;
          if (done) log(`Basalt: a reply is still running; ${done[0]} apps gave back memory: ${before.toFixed(1)} -> ${freeGB().toFixed(1)} GB of RAM free`);
        }
        await sleep(200);
      }
      for (let attempt = 0; ; attempt++) {
        try {
          return await startUp(id, onLoading, images);
        } catch (e) {
          // A setting that doesn't load gives way to the next one.
          const list = settings(id, images);
          if (!list.length || attempt >= Math.max(3, (tiers[id] || []).length, (pics[id] || []).length)) throw e;
          if (loadingAlias && loadingAlias !== id) failed.add(loadingAlias);
          log(`${e.message}. Trying the next setting.`);
          await sleep(3000);
        }
      }
    })().finally(() => (swap = null));
    return swap;
  }

  // How many requests a model answers at a time ("max-running" in Basalt's own config).
  function slots(id) {
    try {
      const m = JSON.parse(fs.readFileSync(configFile, 'utf8')).models.find((x) => x.alias === id);
      return Math.max(1, Number(m && m['max-running']) || 1);
    } catch {
      return 1;
    }
  }

  // Waits until `id` can answer, then counts one reply as running until leave() is called. Nothing between the check and the count can wait, so no swap can slip in.
  // place: gets ahead() and loading(). signal: leaves the line. first: goes before the others who wait.
  async function enter(id, { onLoading, images = false, place, signal, first } = {}) {
    if (!images || !pics[id]) return admit(id, { onLoading, images: false, place, signal, first });
    const seen = (pictures[id] = pictures[id] || { at: 0, running: 0 });
    const over = () => {
      seen.running--;
      seen.at = Date.now();
    };
    seen.running++;
    try {
      return await admit(id, { onLoading, images: true, place, signal, first }, over);
    } catch (e) {
      over();
      throw e;
    }
  }
  async function admit(id, { onLoading, images, place, signal, first }, over = () => {}) {
    const me = { slots: slots(id), on: false };
    const kept = line.findIndex((x) => x.held === id);
    if (kept >= 0) line.splice(kept, 1, me);
    else if (first && line.some((x) => !x.on)) line.splice(line.findIndex((x) => !x.on), 0, me);
    else line.push(me);
    if (place) {
      // How many replies have to end before this one can begin, and whether a model is loading for it.
      place.ahead = () => (line.includes(me) && !me.on ? Math.max(0, line.indexOf(me) + 1 - me.slots) : 0);
      place.loading = () => !!swap && !running && !me.on && line.includes(me);
    }
    if (signal) signal.addEventListener('abort', step);
    try {
      return await turn(id, me, { onLoading, images, signal }, over);
    } catch (e) {
      drop(me);
      throw e;
    } finally {
      if (signal) signal.removeEventListener('abort', step);
    }
  }
  async function turn(id, me, { onLoading, images, signal }, over) {
    let had = false;
    let alias = '';
    for (;;) {
      if (signal && signal.aborted) throw signal.reason;
      if (!swap && !myTurn(me)) {
        await change;
        continue;
      }
      if (swap) {
        const same = swapId === id && swapImages === images;
        if (swapId === id && onLoading) onLoading(loadingText(id, swapImages));
        await swap.then((did) => (had = had || (same && did)), (e) => { if (same) throw e; });
        continue;
      }
      const h = await probe();
      if (swap || !myTurn(me) || (signal && signal.aborted)) continue;
      aim(id);
      if (fits(h, id, images)) {
        alias = aliasIn(h);
        break;
      }
      // After a game: text beside a conversation with pictures loads what answers both.
      const swapping = swapTo(id, onLoading, images || (forGame && !gaming.active() && picturing(id)));
      api.onSwap(id, swapping);
      had = (await swapping) || had;
    }
    running++;
    me.on = true;
    step();
    let done = false;
    return {
      had,
      alias,
      // keep: the place in line stays for a moment, for the request this was loaded for.
      leave(keep) {
        if (done) return;
        done = true;
        running--;
        lastUse = Date.now();
        over();
        if (keep && line.length > 1) {
          const held = { slots: me.slots, on: false, held: id };
          line.splice(line.indexOf(me), 1, held);
          setTimeout(() => line.includes(held) && drop(held), 3000).unref();
          step();
        } else drop(me);
      },
    };
  }

  // RAM ran short during a reply: smaller settings from the next request on.
  function ramShort(id, alias) {
    const list = tiers[id];
    if (!list) return false;
    const now = list.find((x) => x.id === alias);
    if (now) {
      const less = list.filter((x) => x.freeGB < now.freeGB && !off.has(x.engine)).map((x) => x.freeGB);
      if (!less.length) return false; // already the smallest
      limit = Math.min(limit, Math.max(...less));
    }
    log(`${engines[engine].name}: ${alias} ran short of RAM: using less from now on`);
    if (!shortAt) shortWait = cameBack && Date.now() - cameBack < KEPT ? Math.min(shortWait * 2, MOST) : shortBase;
    shortAt = Date.now();
    toldShort = false;
    gaming.pressure();
    return gaming.active();
  }

  // A game started: swap to low memory now, not at the next request, so the game gets the RAM.
  // It is over, or nobody needed pictures for a while: the full one, as soon as no reply runs. In low
  // memory for another reason (RAM ran short by itself), once nobody has used it for a minute, or after
  // shortWait if there is enough RAM: then the next request brings it back, also between two steps.
  let settling = false;
  async function settle() {
    if (settling || swap || !health) return;
    settling = true;
    try {
      const h = await probe();
      const alias = aliasIn(h);
      const id = baseOf[alias];
      if (!id || (!tiers[id] && !pics[id]) || swap) return;
      // In low memory before the game started (RAM ran short by itself): the end of the game counts too.
      if (tiers[id] && alias !== id && gaming.active() && gaming.played()) forGame = true;
      if (shortAt && !forGame && !gaming.active() && tiers[id] && alias !== id && Date.now() >= Math.max(shortAt + shortWait, lookAt)) {
        lookAt = Date.now() + (Number(c.lookMs) || 60000);
        const need = (Number((c.freeRamGB || {})[id]) || 0) - ROOM_SLACK;
        const room = await wouldBeFree(alias);
        if (swap) return;
        if (room >= need) {
          log(`Basalt: ${id} can come back, about ${room.toFixed(0)} GB of RAM would be free: after the running step`);
          forGame = true;
          shortAt = 0;
          cameBack = Date.now();
        } else if (!toldShort) {
          toldShort = true;
          log(`Basalt: ${id} stays in low memory for now: about ${room.toFixed(0)} GB of RAM would be free, it takes ${need.toFixed(0)}`);
        }
      }
      const due = forGame || (forImages && !picturing(id));
      const free = !line.length && (due || Date.now() - lastUse > (Number(c.quietMs) || 60000));
      const low = !!tiers[id] && gaming.active();
      const swapNeeded = low ? !fits(h, id) : alias !== id && free && (forGame || !picturing(id));
      const full = !low && !picturing(id);
      if (!swapNeeded) return;
      log(low ? `Basalt: ${id} gives memory back (${gaming.reason()})` : `Basalt: ${id} goes back to ${full ? 'full speed' : 'more memory, with images'}`);
      forced = full;
      const done = swapTo(id, undefined, !full && picturing(id));
      api.onSwap(id, done);
      await done;
    } catch (e) {
      log(e.message);
    } finally {
      forced = false;
      settling = false;
    }
  }

  async function status() {
    const h = await probe();
    // The model being loaded, else the one that is loaded: something else may have loaded it, not a
    // request that came through here.
    const id = swap ? swapId : baseOf[aliasIn(h)] || target;
    return {
      id,
      url,
      wanted,
      state: loaded(h, id) ? 'loaded' : swap || (h && (h.loading || h.swap)) ? 'loading' : h ? 'unloaded' : 'stopped',
      context: loaded(h, id) ? h.max_context || null : null,
      percent: h && h.percent != null ? h.percent : undefined,
      lowMemory: aliasIn(h) && aliasIn(h) !== baseOf[aliasIn(h)] ? aliasIn(h) : undefined,
      error: lastError || undefined,
    };
  }

  // Every 30 s: while Basalt is wanted, start it again if it stopped.
  async function tick() {
    if (!wanted || swap || Date.now() < pausedUntil) return;
    const h = await probe();
    if (swap) return;
    if (h) {
      if (baseOf[aliasIn(h)]) aim(baseOf[aliasIn(h)]); // loaded by something else, or the one to load again if Basalt stops
      return;
    }
    log('Basalt is not answering: starting it again.');
    api.ensureReady(target).catch((e) => log(e.message));
  }

  // Passes a reply through and frees the gate at its end: read to the end, failed, dropped by the
  // reader, or not read any further for 10 minutes. A low-memory setting answers under its own
  // name; the reply carries the model's.
  function watched(stream, id, pass, signal) {
    const reader = stream.getReader();
    const dec = new TextDecoder();
    const enc = new TextEncoder();
    const rename = pass.alias !== id;
    let held = ''; // the start of a line whose end hasn't come yet
    let tail = '';
    let timer = null;
    const end = () => {
      clearTimeout(timer);
      if (signal) signal.removeEventListener('abort', end);
      pass.leave();
    };
    const arm = () => {
      clearTimeout(timer);
      timer = setTimeout(() => {
        reader.cancel().catch(() => {});
        end();
      }, 600000);
      timer.unref();
    };
    arm();
    if (signal) signal.addEventListener('abort', end);
    const named = (s) => enc.encode(s.replaceAll(`"${pass.alias}"`, `"${id}"`));
    // Read as fast as it comes, not as fast as it is taken: others wait in line for its end.
    return new ReadableStream({
      async start(ctl) {
        // start() may not take long, or nothing could be read or cancelled meanwhile.
        (async () => {
          for (;;) {
            const { done, value } = await reader.read();
            if (done) {
              end();
              held += dec.decode();
              if (rename && held) ctl.enqueue(named(held));
              return ctl.close();
            }
            arm();
            const text = dec.decode(value, { stream: true });
            tail = (tail + text).slice(-4000);
            if (tail.includes('"error"') && RAM_ERROR.test(tail)) {
              tail = '';
              ramShort(id, pass.alias);
            }
            if (!rename) {
              ctl.enqueue(value);
              continue;
            }
            held += text;
            const cut = held.lastIndexOf('\n') + 1;
            if (!cut) continue;
            ctl.enqueue(named(held.slice(0, cut)));
            held = held.slice(cut);
          }
        })().catch((e) => {
          end();
          try {
            ctl.error(e);
          } catch {}
        });
      },
      cancel(why) {
        end();
        return reader.cancel(why).catch(() => {});
      },
    }, { highWaterMark: 0 });
  }

  const api = {
    enabled: true,
    id: c.id,
    url,
    ids,
    has: (model) => ids.includes(model),
    // Whether it answers more than one request at a time.
    parallel: (id) => slots(id) > 1,
    async models() {
      const h = await probe();
      if (h) await learnModels();
      return ids.map((id) => {
        const on = loaded(h, id);
        const low = on && aliasIn(h) !== id;
        return {
          id, loaded: on, vision: pics[id] ? true : on ? !!h.images : vision[id] !== false, context: on ? h.max_context || null : null, engine: 'basalt',
          note: low && forImages ? 'with images' : low ? `low memory: ${gaming.reason() || 'full speed soon'}` : tiers[id] && gaming.active() ? `slower: ${gaming.reason()}` : undefined,
        };
      });
    },
    async context(id = target) {
      const h = health && loaded(health, id) ? health : await probe();
      return loaded(h, id) ? h.max_context || null : null;
    },
    status,
    // Whether it can answer right now, without loading anything (images: a request with pictures).
    ready: async (id, images = false) => fits(await probe(), id, images),
    // Loads the model if it isn't. Returns true if it had to.
    async ensureReady(id, onLoading, images = false) {
      wanted = true;
      let had = false;
      for (;;) {
        while (swap) {
          const same = swapId === id && swapImages === images;
          if (swapId === id && onLoading) onLoading(loadingText(id, swapImages));
          await swap.then((did) => (had = had || (same && did)), (e) => { if (same) throw e; });
        }
        // Others are in line and it is loaded, if perhaps not in the version this needs: the request
        // itself sees to that when its turn comes, and says meanwhile that it waits.
        const h = await probe();
        if (swap) continue;
        if (line.length && loaded(h, id)) return had;
        const pass = await enter(id, { onLoading, images });
        pass.leave(true);
        return pass.had || had;
      }
    },
    // Sends a request to one of the models, loading it first if needed, and returns the response.
    // No swap happens until the reply has been read to the end (or dropped). `place`: an object that
    // gets ahead(), how many replies this one still waits for, and loading().
    async send(route, body, { headers, signal, place } = {}) {
      const id = body.model;
      const images = !!pics[id] && hasImages(body.messages);
      wanted = true;
      for (let attempt = 0; ; attempt++) {
        const pass = await enter(id, { images, place, signal, first: attempt > 0 });
        let r;
        try {
          r = await ask(url + route, {
            headers: { 'Content-Type': 'application/json', ...headers },
            body: JSON.stringify({ ...body, model: pass.alias }),
            signal,
          });
        } catch (e) {
          pass.leave();
          throw e;
        }
        if (!r.ok || !r.body) {
          const text = await r.text().catch(() => '');
          pass.leave();
          if (!r.ok && RAM_ERROR.test(text) && ramShort(id, pass.alias) && attempt < 2) continue; // nothing was sent yet: ask again
          return new Response(text.replaceAll(`"${pass.alias}"`, `"${id}"`), { status: r.status, headers: { 'content-type': r.headers.get('content-type') || 'application/json' } });
        }
        return new Response(watched(r.body, id, pass, signal), { status: r.status, headers: r.headers });
      }
    },
    busy: () => line.length > 0 || !!swap || moving,
    // Before the PC sleeps (sleep.js): stops the server, because what's on the graphics card may not
    // outlast it. The next request, or ensureReady, starts it again. False if it's working.
    async rest() {
      if (api.busy()) return false;
      wanted = false;
      swapId = ''; // requests wait for this, then load the model
      swap = stopServer().finally(() => (swap = null));
      try {
        await swap;
        return true;
      } catch (e) {
        log(e.message);
        return false;
      }
    },
    // The model in use. use() makes it another one; the next request, or ensureReady, loads it.
    current: () => target,
    use(id) {
      if (ids.includes(id)) aim(id);
    },
    onUse() {}, // set by the bridge: another model is in use (id)
    onLevels() {}, // set by the bridge: how much a model can think (id, what its server says)
    onSwap() {}, // set by the bridge: a swap nobody asked for began (id, promise)
    // At bridge start: load the model that was in use (or adopt one already running).
    start(isDefault, defaultId = c.id) {
      if (isDefault && ids.includes(defaultId)) target = defaultId;
      gaming.start((on) => {
        if (!on) fresh();
        settle();
      }).then(() => { if (isDefault) return api.ensureReady(defaultId); }).catch((e) => log(e.message));
      setInterval(tick, 30000).unref();
      if (Object.keys({ ...tiers, ...pics }).length) setInterval(settle, Number(c.settleMs) || 10000).unref();
    },
  };
  return api;
};
