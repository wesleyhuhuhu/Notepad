'use strict';
// The main model in Basalt (https://github.com/jesdga95/basalt) instead of LM Studio.
//
// Basalt is an inference engine for NVIDIA Blackwell cards that keeps the experts of a
// mixture-of-experts model that don't fit in VRAM in system RAM. It serves the OpenAI and
// Anthropic APIs itself, so requests for its model id go to it unchanged.
//
// The main GPU holds one big model at a time, so Basalt and LM Studio take turns on it:
//   a request for Basalt's model    unloads LM Studio's models, then starts Basalt
//   a request for an LM Studio model stops Basalt first; LM Studio then loads its model
// While Basalt is wanted (the last main-GPU request was for it) the bridge starts it again if it stops.
//
// Set it up with "basalt" in config.json (see config.example.json):
//   "basalt": { "id": "qwen4-35b-a3b", "exe": "C:/basalt/.../bin/basalt.exe", "config": "C:/basalt/basalt_config.json",
//               "port": 8090, "cudaPath": "C:/basalt/.../nvidia/cu13/bin/x86_64" }
// "id" must match the model's "alias" in Basalt's own config file.

const fs = require('fs');
const path = require('path');
const { spawn, execFile } = require('child_process');

const OFF = {
  enabled: false, id: '', url: '', has: () => false, wanted: () => false, models: async () => [], context: async () => null,
  status: async () => null, ensureReady: async () => false, stop: async () => false, start() {},
};

const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

module.exports = function basalt(cfg, log, lms) {
  const c = cfg.basalt;
  if (!c || c.enabled === false || !c.id || !c.exe || !c.config) return OFF;
  const port = Number(c.port) || 8090;
  const url = `http://127.0.0.1:${port}`;
  const exe = path.resolve(c.exe);
  const configFile = path.resolve(c.config);
  const loadTimeout = (Number(c.loadTimeoutSeconds) || 300) * 1000;
  const logFile = path.join(__dirname, 'logs', 'basalt.log');

  let child = null; // the basalt.exe this bridge started (null if adopted or stopped)
  let health = null; // last /health answer, null if it didn't answer
  let wanted = false;
  let starting = null;
  let stopping = null;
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
  const loaded = (h) => !!(h && h.loaded && !h.loading);

  // Basalt's server runs Python as a child of basalt.exe: stop the whole tree.
  function killTree(pid) {
    return new Promise((r) => execFile('taskkill', ['/PID', String(pid), '/T', '/F'], { windowsHide: true }, () => r()));
  }
  // A Basalt left running by an earlier bridge (or started by hand): found by its executable.
  function findPids() {
    return new Promise((resolve) => {
      execFile('powershell', ['-NoProfile', '-Command',
        `Get-CimInstance Win32_Process -Filter "Name='${path.basename(exe)}'" | Where-Object { $_.ExecutablePath -eq '${exe.replace(/'/g, "''")}' } | ForEach-Object { $_.ProcessId }`],
      { windowsHide: true, timeout: 30000 }, (e, out) => resolve(String(out || '').split(/\s+/).filter(Boolean).map(Number).filter((p) => p !== process.pid)));
    });
  }

  function launch() {
    if (!fs.existsSync(exe)) throw new Error(`Basalt not found at ${exe}`);
    if (!fs.existsSync(configFile)) throw new Error(`Basalt's config not found at ${configFile}`);
    fs.mkdirSync(path.dirname(logFile), { recursive: true });
    const out = fs.openSync(logFile, 'w');
    const env = { ...process.env };
    if (c.cudaPath) env.PATH = path.resolve(c.cudaPath) + path.delimiter + (env.PATH || '');
    if (c.gpu !== undefined) env.CUDA_VISIBLE_DEVICES = String(c.gpu);
    log(`Basalt: starting ${c.id} (port ${port})`);
    const started = Date.now();
    const proc = spawn(exe, ['serve', '--config', configFile, '--port', String(port), ...(Array.isArray(c.args) ? c.args.map(String) : [])], {
      cwd: path.dirname(configFile), env, windowsHide: true, stdio: ['ignore', out, out],
    });
    fs.closeSync(out);
    child = proc;
    proc.on('error', (e) => (lastError = e.message));
    proc.on('exit', (code) => {
      if (child === proc) child = null;
      health = null;
      if (proc.stopping) return;
      lastError = `Basalt exited (code ${code}); see bridge/logs/basalt.log`;
      log('Basalt: ' + lastError);
      quickExits = Date.now() - started < 120000 ? quickExits + 1 : 0;
      if (quickExits >= 3) {
        pausedUntil = Date.now() + 10 * 60000;
        log('Basalt: it stopped 3 times in a row right after starting; trying again in 10 minutes.');
      }
    });
  }

  function logTail() {
    try {
      const lines = fs.readFileSync(logFile, 'utf8').split(/\r?\n/).filter((l) => /error|fail|refuse|out of memory/i.test(l));
      return lines.slice(-2).join(' ').slice(-300);
    } catch {
      return '';
    }
  }

  // Loads the model: LM Studio's models off the GPU, Basalt started (or adopted), weights loaded.
  async function startUp(onLoading) {
    if (stopping) await stopping;
    if (loaded(await probe())) return false;
    if (onLoading) onLoading(`Loading ${c.id} in Basalt…`);
    if (!health) {
      // The GPU holds one big model: LM Studio's go first.
      try {
        await lms(['unload', '--all'], 60000);
      } catch (e) {
        log('Basalt: could not unload LM Studio: ' + e.message);
      }
      launch();
    }
    const end = Date.now() + loadTimeout;
    while (Date.now() < end) {
      await sleep(1000);
      const h = await probe();
      if (loaded(h)) {
        quickExits = 0;
        lastError = '';
        log(`Basalt: ${c.id} loaded (context ${h.max_context || '?'})`);
        return true;
      }
      if (!h && !child) break; // it exited
    }
    const why = lastError || logTail() || `not loaded after ${loadTimeout / 1000} s`;
    throw Object.assign(new Error(`Basalt couldn't load ${c.id}: ${why}`), { status: 503 });
  }

  async function stopServer() {
    const pids = child ? [child.pid] : await findPids();
    if (child) child.stopping = true;
    for (const pid of pids) await killTree(pid);
    for (let i = 0; i < 40 && (await probe()); i++) await sleep(250);
    child = null;
    health = null;
    if (pids.length) {
      log('Basalt: stopped.');
      await sleep(2000); // let the driver hand the memory back before LM Studio loads
    }
    return pids.length > 0;
  }

  async function status() {
    const h = await probe();
    return {
      id: c.id,
      url,
      wanted,
      state: stopping ? 'unloading' : loaded(h) ? 'loaded' : h || starting ? 'loading' : 'stopped',
      context: loaded(h) ? h.max_context || null : null,
      percent: h && h.percent != null ? h.percent : undefined,
      error: lastError || undefined,
    };
  }

  // Every 30 s: while Basalt is wanted, start it again if it stopped.
  async function tick() {
    if (!wanted || starting || stopping || Date.now() < pausedUntil) return;
    if (await probe()) return;
    log('Basalt is not answering: starting it again.');
    api.ensureReady().catch((e) => log(e.message));
  }

  const api = {
    enabled: true,
    id: c.id,
    url,
    has: (model) => model === c.id,
    wanted: () => wanted,
    async models() {
      const h = await probe();
      return [{ id: c.id, loaded: loaded(h), vision: h ? !!h.images : true, context: loaded(h) ? h.max_context || null : null, engine: 'basalt' }];
    },
    async context() {
      const h = health && loaded(health) ? health : await probe();
      return loaded(h) ? h.max_context || null : null;
    },
    status,
    // Before a request to Basalt's model. Returns true if it had to load.
    ensureReady(onLoading) {
      wanted = true;
      if (!starting) starting = startUp(onLoading).finally(() => (starting = null));
      else if (onLoading) onLoading(`Loading ${c.id} in Basalt…`);
      return starting;
    },
    // Before a request to an LM Studio model on the same GPU. Returns true if Basalt was running.
    async stop() {
      wanted = false;
      if (starting) await starting.catch(() => {});
      if (!stopping) stopping = stopServer().finally(() => (stopping = null));
      return stopping;
    },
    // At bridge start: load Basalt if it's the default model (or adopt one already running).
    start(isDefault) {
      if (isDefault) api.ensureReady().catch((e) => log(e.message));
      setInterval(tick, 30000).unref();
    },
  };
  return api;
};
