// A stand-in for the model servers (Basalt, and llama-server for the secondary model), so the app
// can be tested against the real bridge without a graphics card. It answers with fixed text.
const { randomUUID } = require('crypto');
const fs = require('fs');
const path = require('path');
const arg = (n) => process.argv[process.argv.indexOf(n) + 1];
if (process.argv.includes('--list-devices')) { console.log('Vulkan0: AMD Radeon RX 6800 XT'); process.exit(); }
const second = process.argv.includes('--alias');
const sizes = JSON.parse(fs.readFileSync(path.join(__dirname, 'c.json'), 'utf8')).sizes;
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
// Three long files, each named in its own way, for the header that stays while you scroll.
const lines = (n, f) => Array.from({ length: n }, (_, i) => f(i)).join('\n');
const files = `Here are the three files.

## 1. \`pipeline.py\` — the engine

It runs every step in order.

\`\`\`python
${lines(45, (i) => `def step_${i}(value):\n    total = value * ${i}  # keep going\n    return {"step": ${i}, "total": total}\n`)}
\`\`\`

Then the styles.

**\`src/components/settings/panels/SettingsPanelContainer.css\`**

\`\`\`css
${lines(45, (i) => `.card-${i} {\n  padding: ${i}px;\n}`)}
\`\`\`

Save this as \`src/state.js\`:

\`\`\`js
${lines(60, (i) => `export const field${i} = (state) => ({ ...state, name${i}: 'a line of code that has to scroll sideways on a phone' });`)}
\`\`\`

Those are the three files.`;
const showcase = fs.readFileSync(path.join(__dirname, 'showcase.md'), 'utf8');
// Made-up words that never repeat in a pattern: the bridge stops replies that go round in circles.
const SOUND = 'ka lo mi ren tu sa vel do pi nor es ta bri un al fe go lin'.split(' '), pick = () => SOUND[Math.floor(Math.random() * SOUND.length)];
const word = () => pick() + pick() + (Math.random() < 0.4 ? pick() : '');
const ramble = (n) => Array.from({ length: n }, (_, i) => word() + (i % 11 === 10 ? '.' : '')).join(' ');
// Pictures as a picture service would make them: the first answers "busy" once and then takes a few seconds,
// the second isn't there the first time.
const png = (w, h) => {
  const row = (y) => Buffer.concat([Buffer.from([0]), ...Array.from({ length: w }, (_, x) => Buffer.from([20 + (x * 200) / w, 40 + (y * 120) / h, (x >> 5) + (y >> 5) & 1 ? 190 : 150]))]);
  const part = (t, d) => { const b = Buffer.concat([Buffer.from(t), d]), n = Buffer.alloc(4), c = Buffer.alloc(4); n.writeUInt32BE(d.length); c.writeUInt32BE(require('zlib').crc32(b)); return Buffer.concat([n, b, c]); };
  const head = Buffer.alloc(13); head.writeUInt32BE(w, 0); head.writeUInt32BE(h, 4); head[8] = 8; head[9] = 2;
  return Buffer.concat([Buffer.from([137, 80, 78, 71, 13, 10, 26, 10]), part('IHDR', head), part('IDAT', require('zlib').deflateSync(Buffer.concat(Array.from({ length: h }, (_, y) => row(y))))), part('IEND', Buffer.alloc(0))]);
};
const asked = {};
const pictures = (host) => {
  const at = `http://${host}/picture/`, id = Math.random().toString(36).slice(2, 8), one = `${at}slow-${id}.png?width=960&height=540`;
  return `Here's your wallpaper:\n\n[![A custom wallpaper](${one})](${one})\n\nAnd one that links to a page:\n\n[![A second picture](${at}gone-${id}.png)](https://example.com/)\n\nClick the picture to open it. Both are made as soon as you look at them, so give them a few seconds to arrive.`;
};
let loaded = '', loading = false;
// How much each model can think, as Basalt tells it. "how hard" answers with what was asked for.
const LEVELS = { 'qwen4-35b': { supported_efforts: ['xhigh', 'medium', 'low', 'none'], default_effort: 'xhigh' }, nano: { supported_efforts: ['max', 'high', 'low'], default_effort: 'high' } };

require('http').createServer((q, r) => {
  let d = '';
  q.on('data', (c) => (d += c));
  q.on('end', async () => {
    const J = (o, s = 200) => { r.writeHead(s, { 'content-type': 'application/json' }); r.end(JSON.stringify(o)); };
    let j = {};
    try { j = JSON.parse(d); } catch {}
    if (q.url === '/props') return J({ default_generation_settings: { n_ctx: 65536 } });
    if (q.url === '/slots') return J([]);
    if (q.url.startsWith('/picture/')) {
      const n = (asked[q.url] = (asked[q.url] || 0) + 1);
      console.log('picture', q.url, n);
      if (n === 1) return J({ error: 'not now' }, /slow/.test(q.url) ? 503 : 404);
      if (/slow/.test(q.url)) await sleep(5000);
      r.writeHead(200, { 'content-type': 'image/png', 'access-control-allow-origin': '*', 'cache-control': 'max-age=3600' });
      return r.end(png(960, 540));
    }
    if (q.url === '/health') return J({ status: 'ok', model: loaded, loaded: !!loaded, loading, max_context: sizes[loaded], images: loaded !== 'nano' });
    if (q.url === '/v1/models') return J({ data: Object.keys(sizes).map((id) => ({ id, architecture: { input_modalities: /nano$/.test(id) ? ['text'] : ['text', 'image'] }, ...LEVELS[id] && { reasoning: LEVELS[id] } })) });
    if (q.url === '/v1/load') { loading = true; await sleep(1500); loaded = j.model; loading = false; return J({}); }
    if (q.url === '/v1/unload') { loaded = ''; return J({}); }
    const ms = j.messages || [], last = JSON.stringify(ms.filter((m) => m.role === 'user').at(-1) || '');
    const side = /This is a side question from the user/.test(JSON.stringify(ms.slice(-2)));
    if (/boom/.test(last) && !side) return J({ error: { message: 'stand-in failure' } }, 400);
    const compact = /compact long conversations/i.test(JSON.stringify(ms));
    const usage = (n) => ({ prompt_tokens: 5000 + ms.length * 700 + Math.round(d.length / 4), completion_tokens: n });
    const text = compact ? '## Goal\nA rate limiter for the bridge.\n\n## Progress\n- Explained the idea\n- Wrote the class' : side ? 'It refills at `perSecond` tokens, so 5 a second here.' : /three files/i.test(last) ? files : /wallpaper/i.test(last) ? pictures(q.headers.host) : /showcase|limiter/i.test(last) ? showcase : /how hard/i.test(last) ? `Asked for: ${j.reasoning_effort || 'the usual'}. More at [the docs](https://example.com/docs) or www.example.com, and [below](#fn1).` : 'Sure. Here is a short answer with **bold**, *italics* and `code` in it.';
    if (!j.stream) return J({ choices: [{ message: { content: text }, finish_reason: 'stop' }], usage: usage(90) });
    r.writeHead(200, { 'content-type': 'text/event-stream' });
    const s = (delta, more) => r.write(`data: ${JSON.stringify({ choices: [{ delta, ...(more ? { finish_reason: 'stop' } : {}) }], ...more })}\n\n`);
    await sleep(500);
    if (/think/.test(last) && !side) for (let i = 0; i < 30 && !r.destroyed; i++) { s({ reasoning_content: ramble(9) + ' ' }); await sleep(50); }
    if (/slowly/.test(last) && !side && !compact) for (let i = 0; i < 400 && !r.destroyed; i++) { s({ content: word() + ' ' }); await sleep(150); }
    else for (const x of text.match(/[\s\S]{1,9}/g)) { if (r.destroyed) return; s({ content: x }); await sleep(/fast/.test(last) ? 1 : 12); }
    s({}, { usage: usage(second ? 40 : 212) });
    r.end('data: [DONE]\n\n');
  });
}).listen(+arg('--port'), '127.0.0.1');
