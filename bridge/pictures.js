'use strict';
// Pictures of something, through Brave's image search, so a model can see how it really looks before
// it draws or describes it (find_pictures in Codepad, host/claude-remote.mjs). Only the small copies
// Brave itself serves are fetched, never an address from the web.

const ADDRESS = 'https://api.search.brave.com/res/v1/images/search';
const PRICE = 0.005; // dollars per search
const MAX = 6;
const MAX_BYTES = 2 * 1024 * 1024;

const typeOf = (b) => (b[0] === 0xff && b[1] === 0xd8 ? 'image/jpeg' : b.length > 8 && b[0] === 0x89 && b.toString('latin1', 1, 4) === 'PNG' ? 'image/png' : '');
const fromBrave = (address) => {
  try {
    const u = new URL(address);
    return u.protocol === 'https:' && /(^|\.)search\.brave\.com$/.test(u.hostname);
  } catch {
    return false;
  }
};

module.exports = function pictures(cfg, fail = (status, message) => Object.assign(new Error(message), { status })) {
  const key = () => cfg.braveApiKey || process.env.BRAVE_API_KEY || '';

  async function load(address, signal) {
    const r = await fetch(address, { redirect: 'error', signal });
    if (!r.ok || Number(r.headers.get('content-length')) > MAX_BYTES) return null;
    const b = Buffer.from(await r.arrayBuffer());
    const mime = b.length <= MAX_BYTES && typeOf(b);
    return mime ? { mime, data: b.toString('base64') } : null;
  }

  // { pictures: [{ title, page, mime, data }], cost }
  async function find({ query, count, signal }) {
    const q = String(query || '').replace(/\s+/g, ' ').trim().split(' ').slice(0, 50).join(' ').slice(0, 400);
    if (!q) throw fail(400, 'Say what to look for.');
    if (!key()) throw fail(503, 'Picture search needs a Brave key: run node bridge/brave-key.js.');
    const want = Math.min(MAX, Math.max(1, Math.round(Number(count)) || 4));
    const until = (ms) => (signal ? AbortSignal.any([signal, AbortSignal.timeout(ms)]) : AbortSignal.timeout(ms));
    let r, data;
    try {
      r = await fetch(`${ADDRESS}?${new URLSearchParams({ q, count: '20', safesearch: 'strict' })}`, { headers: { Accept: 'application/json', 'X-Subscription-Token': key() }, signal: until(15000) });
      data = await r.json().catch(() => ({}));
    } catch (e) {
      throw fail(502, `Brave can't be reached (${(e.cause && e.cause.code) || e.message}).`);
    }
    if (!r.ok) throw fail(r.status === 429 ? 429 : 502, `Brave's picture search failed (${(data.error && data.error.code) || `HTTP ${r.status}`}).`);
    const seen = new Set();
    const found = (data.results || []).filter((x) => {
      const src = x && x.thumbnail && x.thumbnail.src;
      return src && fromBrave(src) && !seen.has(src) && seen.add(src);
    });
    // A few more than asked for, since some can't be used. The best ones come first.
    const got = await Promise.all(found.slice(0, want + 4).map(async (x) => {
      const p = await load(x.thumbnail.src, until(10000)).catch(() => null);
      return p && { title: String(x.title || '').slice(0, 150), page: String(x.url || ''), ...p };
    }));
    return { pictures: got.filter(Boolean).slice(0, want), cost: PRICE };
  }

  return { ready: () => !!key(), find };
};
