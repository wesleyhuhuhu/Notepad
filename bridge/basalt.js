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
// RAM ("freeGB"). To everything outside this file it is still the same model.
//
// Every request goes through send(), a gate with one rule: the model is only swapped when no reply
// is running, and requests that come in meanwhile wait for the swap. So a swap never cuts off a
// reply, and a request never reaches a model that is being unloaded.

const fs = require('fs');
const os = require('os');
const path = require('path');
const { spawn, execFile } = require('child_process');

const OFF = {
  enabled: false, id: '', ids: [], url: '', has: () => false, parallel: () => false, models: async () => [], context: async () => null,
  status: async () => null, ensureReady: async () => { throw new Error('No model is set up: see "basalt" in bridge/config.example.json.'); },
  send: async () => { throw new Error('No model is set up: see "basalt" in bridge/config.example.json.'); }, start() {},
};

const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

// Basalt's own words when a request was stopped because the PC ran short of RAM.
const RAM_ERROR = /"error"\s*:\s*\{[^}]*RAM (?:low|critical)/;

const NO_GAMES = { names: [], active: () => false, reason: () => '', pressure() {}, start: async () => {} };

module.exports = function basalt(cfg, log, gaming = NO_GAMES) {
  const c = cfg.basalt;
  if (!c || c.enabled === false || !c.id || !c.exe || !c.config) return OFF;
  const ids = [...new Set([c.id, ...(Array.isArray(c.models) ? c.models.map(String) : [])])];
  // id -> its low-memory settings, and every alias -> the model it belongs to.
  const tiers = {};
  const baseOf = Object.fromEntries(ids.map((id) => [id, id]));
  for (const [id, list] of Object.entries(c.lowMemory || {})) {
    if (!ids.includes(id) || !Array.isArray(list)) continue;
    tiers[id] = list.filter((x) => x && x.id && !ids.includes(x.id)).map((x) => ({ id: String(x.id), freeGB: Number(x.freeGB) || 0 }));
    for (const x of tiers[id]) baseOf[x.id] = id;
    if (!tiers[id].length) delete tiers[id];
  }
  const several = Object.keys(baseOf).length > 1;
  const port = Number(c.port) || 8090;
  const url = `http://127.0.0.1:${port}`;
  const exe = path.resolve(c.exe);
  const configFile = path.resolve(c.config);
  const loadTimeout = (Number(c.loadTimeoutSeconds) || 300) * 1000;
  const logFile = path.join(__dirname, 'logs', 'basalt.log');

  let child = null; // the basalt.exe this bridge started (null if adopted or stopped)
  let health = null; // last /health answer, null if it didn't answer
  let wanted = false;
  let target = c.id; // the model the last request was for
  let running = 0; // replies in progress
  let swap = null; // the load or swap in progress (a promise); requests wait for it
  let swapId = '';
  let lastUse = 0; // when the last reply ended
  let minTier = 0; // which low-memory setting to begin with; goes up when RAM still runs short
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
  // Can this request be answered by what is loaded? Beside a game a model with low-memory settings
  // has to be in one of them. Afterwards either will do: relax() brings the full one back.
  function fits(h, id) {
    const alias = aliasIn(h);
    if (!alias || baseOf[alias] !== id) return false;
    if (!tiers[id] || !gaming.active()) return true;
    return tiers[id].findIndex((x) => x.id === alias) >= Math.min(minTier, tiers[id].length - 1);
  }

  function launch() {
    if (!fs.existsSync(exe)) throw new Error(`Basalt not found at ${exe}`);
    if (!fs.existsSync(configFile)) throw new Error(`Basalt's config not found at ${configFile}`);
    fs.mkdirSync(path.dirname(logFile), { recursive: true });
    const out = fs.openSync(logFile, 'w');
    const env = { ...process.env };
    if (c.cudaPath) env.PATH = path.resolve(c.cudaPath) + path.delimiter + (env.PATH || '');
    if (c.gpu !== undefined) env.CUDA_VISIBLE_DEVICES = String(c.gpu);
    log(`Basalt: starting ${target} (port ${port})`);
    const started = Date.now();
    const proc = spawn(exe, ['serve', '--config', configFile, '--port', String(port), ...(several ? ['--lazy'] : []), ...(Array.isArray(c.args) ? c.args.map(String) : [])], {
      cwd: path.dirname(configFile), env, windowsHide: true, stdio: ['ignore', out, out],
    });
    fs.closeSync(out);
    child = proc;
    proc.on('error', (e) => (lastError = e.message));
    proc.on('exit', (code) => {
      if (child === proc) child = null;
      health = null;
      lastError = `Basalt exited (code ${code}); see bridge/logs/basalt.log`;
      log('Basalt: ' + lastError);
      quickExits = Date.now() - started < 120000 ? quickExits + 1 : 0;
      if (quickExits >= 3) {
        pausedUntil = Date.now() + 10 * 60000;
        log('Basalt: it stopped 3 times in a row right after starting; trying again in 10 minutes.');
      }
    });
  }

  // Which models take images (each has its own "vision" setting in Basalt's config).
  const vision = {};
  async function learnVision() {
    if (!several || ids.every((id) => id in vision)) return;
    try {
      const r = await fetch(url + '/v1/models', { signal: AbortSignal.timeout(2000) });
      for (const m of (await r.json()).data || []) {
        const inputs = m.architecture && m.architecture.input_modalities;
        if (ids.includes(m.id) && Array.isArray(inputs)) vision[m.id] = inputs.includes('image');
      }
    } catch {}
  }

  function logTail() {
    try {
      const lines = fs.readFileSync(logFile, 'utf8').split(/\r?\n/).filter((l) => /error|fail|refuse|out of memory/i.test(l));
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
  // The alias to load now: the model itself, or beside a game its biggest setting that fits.
  async function choose(id) {
    if (!tiers[id] || !gaming.active()) {
      await makeRoom(id);
      return id;
    }
    const list = tiers[id].slice(Math.min(minTier, tiers[id].length - 1));
    await makeRoom(list[0].id, list[0].freeGB);
    return (list.find((x) => freeGB() >= x.freeGB) || list[list.length - 1]).id;
  }
  async function clearAndLoad(id, h) {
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
    loadingAlias = await choose(id);
    return control('/v1/load', loadingAlias);
  }
  function askLoad(id, h) {
    loadError = '';
    clearAndLoad(id, h)
      .then(async (r) => {
        if (!r.ok) loadError = (await r.text()).slice(0, 300) || `HTTP ${r.status}`;
      })
      .catch((e) => (loadError = e.message));
  }

  // Loads the model: Basalt started (or adopted), weights loaded.
  async function startUp(id, onLoading) {
    const at = await probe();
    if (forced ? aliasIn(at) === id : fits(at, id)) return false;
    loadingAlias = '';
    if (onLoading) onLoading(`Loading ${id} in Basalt…`);
    if (!health) launch();
    const end = Date.now() + loadTimeout;
    let asked = !several;
    while (Date.now() < end) {
      await sleep(1000);
      const h = await probe();
      if (h && !asked) {
        asked = true;
        askLoad(id, h);
        continue;
      }
      if (loadError) break;
      if (aliasIn(h) && (!several || aliasIn(h) === loadingAlias)) {
        quickExits = 0;
        lastError = '';
        log(`Basalt: ${aliasIn(h)} loaded (context ${h.max_context || '?'})`);
        return true;
      }
      if (!h && !child) break; // it exited
    }
    const why = loadError || lastError || logTail() || `not loaded after ${loadTimeout / 1000} s`;
    throw Object.assign(new Error(`Basalt couldn't load ${id}: ${why}`), { status: 503 });
  }

  // The only way a model is loaded or swapped: one at a time, once every running reply has ended.
  function swapTo(id, onLoading) {
    swapId = id;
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
          return await startUp(id, onLoading);
        } catch (e) {
          // Beside a game, a setting that doesn't load gives way to the next smaller one.
          if (attempt >= 3 || !tiers[id] || !gaming.active()) throw e;
          if (loadingAlias !== id && minTier < tiers[id].length - 1) minTier++;
          log(`${e.message}. Trying again with less memory.`);
          await sleep(3000);
        }
      }
    })().finally(() => (swap = null));
    return swap;
  }

  // Waits until `id` can answer, then counts one reply as running until leave() is called. Nothing between the check and the count can wait, so no swap can slip in.
  async function enter(id, onLoading) {
    let had = false;
    let alias = '';
    for (;;) {
      if (swap) {
        const same = swapId === id;
        if (same && onLoading) onLoading(`Loading ${id} in Basalt…`);
        await swap.then((did) => (had = had || (same && did)), (e) => { if (same) throw e; });
        continue;
      }
      const h = await probe();
      if (swap) continue;
      target = id;
      if (fits(h, id)) {
        alias = aliasIn(h);
        break;
      }
      had = (await swapTo(id, onLoading)) || had;
    }
    running++;
    let done = false;
    return { had, alias, leave() { if (!done) { done = true; running--; lastUse = Date.now(); } } };
  }

  // RAM ran short during a reply: smaller settings from the next request on.
  function ramShort(id, alias) {
    const list = tiers[id];
    if (!list) return false;
    const at = list.findIndex((x) => x.id === alias);
    if (at === list.length - 1) return false; // already the smallest
    if (at >= 0) minTier = Math.max(minTier, at + 1);
    log(`Basalt: ${alias} ran short of RAM: using less from now on`);
    gaming.pressure();
    return gaming.active();
  }

  // A game started: swap to low memory now, not at the next request, so the game gets the RAM.
  // It is over: the full model again, once nobody has used it for a minute.
  let settling = false;
  async function settle() {
    if (settling || swap || !health) return;
    settling = true;
    try {
      const h = await probe();
      const alias = aliasIn(h);
      const id = baseOf[alias];
      if (!id || !tiers[id] || swap) return;
      const quiet = !running && Date.now() - lastUse > (Number(c.quietMs) || 60000);
      const swapNeeded = gaming.active() ? !fits(h, id) : alias !== id && quiet;
      if (!swapNeeded) return;
      log(gaming.active() ? `Basalt: ${id} gives memory back (${gaming.reason()})` : `Basalt: ${id} goes back to full speed`);
      forced = !gaming.active();
      const done = swapTo(id);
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
    return {
      id: target,
      url,
      wanted,
      state: loaded(h) ? 'loaded' : h || swap ? 'loading' : 'stopped',
      context: loaded(h) ? h.max_context || null : null,
      percent: h && h.percent != null ? h.percent : undefined,
      lowMemory: aliasIn(h) && aliasIn(h) !== baseOf[aliasIn(h)] ? aliasIn(h) : undefined,
      error: lastError || undefined,
    };
  }

  // Every 30 s: while Basalt is wanted, start it again if it stopped.
  async function tick() {
    if (!wanted || swap || Date.now() < pausedUntil) return;
    if (await probe()) return;
    if (swap) return;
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
    return new ReadableStream({
      async pull(ctl) {
        try {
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
            if (!rename) return ctl.enqueue(value);
            held += text;
            const cut = held.lastIndexOf('\n') + 1;
            if (!cut) continue;
            ctl.enqueue(named(held.slice(0, cut)));
            held = held.slice(cut);
            return;
          }
        } catch (e) {
          end();
          ctl.error(e);
        }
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
    // Whether it answers more than one request at a time ("max-running" in Basalt's own config).
    parallel(id) {
      try {
        const m = JSON.parse(fs.readFileSync(configFile, 'utf8')).models.find((x) => x.alias === id);
        return Number(m && m['max-running']) > 1;
      } catch {
        return false;
      }
    },
    async models() {
      const h = await probe();
      if (h) await learnVision();
      return ids.map((id) => {
        const on = loaded(h, id);
        const low = on && aliasIn(h) !== id;
        return {
          id, loaded: on, vision: on ? !!h.images : vision[id] !== false, context: on ? h.max_context || null : null, engine: 'basalt',
          note: low ? `low memory: ${gaming.reason() || 'full speed soon'}` : tiers[id] && gaming.active() ? `slower: ${gaming.reason()}` : undefined,
        };
      });
    },
    async context(id = target) {
      const h = health && loaded(health, id) ? health : await probe();
      return loaded(h, id) ? h.max_context || null : null;
    },
    status,
    // Loads the model if it isn't. Returns true if it had to.
    async ensureReady(id, onLoading) {
      wanted = true;
      const pass = await enter(id, onLoading);
      pass.leave();
      return pass.had;
    },
    // Sends a request to one of the models, loading it first if needed, and returns the response.
    // No swap happens until the reply has been read to the end (or dropped).
    async send(route, body, { headers, signal } = {}) {
      const id = body.model;
      wanted = true;
      for (let attempt = 0; ; attempt++) {
        const pass = await enter(id);
        let r;
        try {
          r = await fetch(url + route, {
            method: 'POST',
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
    onSwap() {}, // set by the bridge: a swap nobody asked for began (id, promise)
    // At bridge start: load Basalt if it's the default model (or adopt one already running).
    start(isDefault, defaultId = c.id) {
      gaming.start((on) => {
        if (!on) minTier = 0;
        settle();
      }).then(() => { if (isDefault) return api.ensureReady(defaultId); }).catch((e) => log(e.message));
      setInterval(tick, 30000).unref();
      if (Object.keys(tiers).length) setInterval(settle, Number(c.settleMs) || 10000).unref();
    },
  };
  return api;
};
