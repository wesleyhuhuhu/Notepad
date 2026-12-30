'use strict';
// Reddit, through Brave's search. Reddit doesn't let programs open its pages, and Exa has none of
// them, so a search that asks for Reddit goes to Brave, which has its own index and gives back
// passages from the threads. Used by web_search in chats and WebSearch in Codepad (searchWeb in
// server.js). Without a "braveApiKey" in config.json everything goes to Exa, as before.
//
// Which searches: only for Reddit (site "reddit.com", with or without /r/name, or site:reddit.com in
// the words), or also for Reddit (the words mention it): then both services are asked. Any other
// search that isn't limited to a site gets the best few threads after the usual results.

const ADDRESS = 'https://api.search.brave.com/res/v1/llm/context';
const PRICE = 0.005; // dollars per search
const WAIT = 20000; // ms: a slow answer doesn't hold the other results up for long
const WAIT_FEW = 4000; // when nobody asked for Reddit
const PER_THREAD = 6000; // characters
const SUB = '[A-Za-z0-9][A-Za-z0-9_]{1,20}';

const isReddit = (host) => /(^|\.)(reddit\.com|redd\.it)$/i.test(String(host || ''));
const hostOf = (address) => String(address).replace(/^https?:\/\//i, '').split(/[/?#:]/)[0].replace(/^\*\./, '');
const subOf = (address) => (new RegExp(`(?:^|/)r/(${SUB})(?![A-Za-z0-9_])`, 'i').exec(String(address)) || [])[1] || '';

// A link to a thread, in the words of a search. Its last part is the title; a short link (/s/...) has none.
const LINK = /(^|[\s"'<(])((?:https?:\/\/)?(?:[\w-]+\.)*(?:reddit\.com|redd\.it)\/[^\s"'<>)]+)/i;
const threadOf = (address) => {
  const [, id = '', title = ''] = /\/comments\/([a-z0-9]+)(?:\/([^/?#]*))?/i.exec(address) || [];
  return { id: id.toLowerCase(), title: title.replace(/[_-]+/g, ' ').trim() };
};

// What a search wants from Reddit: null (nothing), or { only, query, sub, thread, others }, with
// few: true when it didn't ask for Reddit.
function wanted(query, sites = [], blocked = []) {
  // Models also write just the name.
  const allowed = sites.map((d) => (/^\/?r\//i.test(d) ? 'reddit.com/' + d.replace(/^\//, '') : /^reddit$/i.test(d) ? 'reddit.com' : d));
  if (blocked.some((d) => isReddit(hostOf(d)))) return null;
  const here = allowed.filter((d) => isReddit(hostOf(d)));
  const others = allowed.filter((d) => !here.includes(d));
  const op = /(^|\s)site:(\S+)/gi;
  const named = [...query.matchAll(op)].map((m) => m[2]);
  const inWords = named.length > 0 && named.every((d) => isReddit(hostOf(d)));
  const mentioned = /\b(reddit|subreddits?|redd\.it)\b/i.test(query) || new RegExp(`(^|\\s)/?r/${SUB}\\b`, 'i').test(query);
  if (!here.length && (allowed.length || (named.length && !inWords))) return null;
  if (!here.length && !inWords && !mentioned) return { few: true, only: false, query, sub: '', thread: '', others: [] };

  // Brave gets the site apart from the words, where "reddit" would only be noise.
  let q = query;
  const link = !inWords && LINK.exec(query);
  const thread = link ? threadOf(link[2]) : { id: '', title: '' };
  const rest = link ? query.replace(link[2], ' ').replace(/(^|[\s"'/])s\/\w{8,}/g, ' ').replace(/["'<>()\s]+/g, ' ').trim() : '';
  if (link) q = `${rest} ${thread.title}`;
  if (inWords) q = q.replace(op, ' ').replace(/(^|\s)OR(?=\s|$)/g, ' ');
  const sub = [...(link ? [link[2]] : []), ...here, ...(inWords ? named : [])].map(subOf).find(Boolean) || subOf(q.replace(/(^|\s)(r\/)/gi, '$1/$2'));
  if (sub) q = q.replace(new RegExp(`(^|\\s)/?r/${sub}\\b`, 'i'), ' ');
  const bare = q.replace(/\b(on|from|in|according to)\s+reddit\b/gi, ' ').replace(/\breddit\b/gi, ' ').replace(/\s+/g, ' ').trim();
  if (link) return { only: here.length ? !others.length : !rest, query: bare, sub, thread: thread.id, others };
  return { only: here.length ? !others.length : inWords, query: bare || q.replace(/\s+/g, ' ').trim() || sub, sub, thread: '', others };
}

// Brave takes 600 characters and 75 words, and the site needs some of them.
const cut = (q) => q.split(/\s+/).slice(0, 60).join(' ').slice(0, 500);

const WHY = {
  SUBSCRIPTION_TOKEN_INVALID: 'Brave rejected the API key. Check "braveApiKey" in bridge/config.json',
  SUBSCRIPTION_NOT_FOUND: 'the Brave account has no plan yet: subscribe to its Search plan',
  OPTION_NOT_IN_PLAN: 'the Brave plan does not include this search: it needs the Search plan',
  RESOURCE_NOT_ALLOWED: 'the Brave account may not use this search',
  CREDIT_EXHAUSTED: "Brave's credit is used up",
  USAGE_LIMIT_EXCEEDED: 'the monthly limit set at Brave is reached',
  QUOTA_LIMITED: "this month's Brave searches are used up",
  RATE_LIMITED: 'too many Brave searches at once. Try again shortly',
};

module.exports = function reddit(cfg, fail = (code, message) => Object.assign(new Error(message), { code })) {
  const key = () => cfg.braveApiKey || process.env.BRAVE_API_KEY || '';

  // The same form as the other search services: { results: [{ title, url, published, text }], cost }.
  async function search(want) {
    const found = await ask(want);
    // Models like to put words in quotes, which then all have to be there. Once more without them.
    if (found.results.length || want.few || !/["“”]/.test(want.query)) return found;
    const again = await ask({ ...want, query: want.query.replace(/["“”]/g, ' ').replace(/(^|\s)(OR|AND)(?=\s|$)/g, ' ').replace(/\s+/g, ' ').trim() });
    return { ...again, cost: found.cost + again.cost };
  }

  async function ask({ query, sub, thread, few, signal }) {
    if (!query) throw fail('invalid_input', "That link doesn't say what the thread is about, and Reddit's pages can't be opened. Ask the user for its title, or to paste its text");
    const wait = few ? WAIT_FEW : WAIT;
    const slow = AbortSignal.timeout(wait);
    let r, data;
    try {
      r = await fetch(ADDRESS, {
        method: 'POST',
        headers: { 'Content-Type': 'application/json', Accept: 'application/json', 'X-Subscription-Token': key() },
        body: JSON.stringify({
          q: `${cut(query)}${sub ? ` r/${sub}` : ''} site:reddit.com`,
          maximum_number_of_tokens: few ? Math.max(1024, cfg.redditThreads * 1024) : cfg.redditTokens,
          ...(few ? { maximum_number_of_urls: cfg.redditThreads } : {}),
          operators_fallback: false, // nothing found is an answer too, not a reason to leave the site out
        }),
        signal: signal ? AbortSignal.any([signal, slow]) : slow,
      });
      data = await r.json().catch(() => ({}));
    } catch (e) {
      if (signal && signal.aborted) throw e;
      throw fail('unavailable', slow.aborted ? `Brave took over ${wait / 1000} s to answer` : `Brave can't be reached (${(e.cause && e.cause.code) || e.message})`);
    }
    if (!r.ok) {
      const code = (data.error && data.error.code) || '';
      throw fail(r.status === 429 ? 'too_many_requests' : 'unavailable', WHY[code] || `Brave's search failed (${code || `HTTP ${r.status}`})`);
    }
    const sources = data.sources || {};
    let results = ((data.grounding && data.grounding.generic) || [])
      .filter((x) => x && isReddit(hostOf(x.url)))
      .map((x) => ({
        title: x.title || x.url,
        url: x.url,
        published: String(((sources[x.url] || {}).age || [])[1] || '').slice(0, 10),
        text: (x.snippets || []).join('\n…\n').trim().slice(0, PER_THREAD),
        reddit: subOf(x.url) || true,
      }))
      .filter((x) => x.text);
    let note = '';
    if (sub && results.length) {
      const inside = results.filter((x) => String(x.reddit).toLowerCase() === sub.toLowerCase());
      if (inside.length) results = inside;
      else note = `Nothing was found in r/${sub}, so these are from other parts of Reddit.`;
    }
    if (thread && results.length) {
      const same = (x) => threadOf(x.url).id === thread;
      if (results.some(same)) results = [...results.filter(same), ...results.filter((x) => !same(x))];
      else note = "The thread in that link wasn't found. These are other threads, so say that in your answer.";
    }
    return { results, cost: PRICE, note };
  }

  // Whether an address is a Reddit page, also by way of a site that copies pages for others.
  const closed = (address) => /(?:^|[/.@])(?:reddit\.com|redd\.it)(?:[/:?#]|%2F|$)/i.test(String(address));
  // What to do instead. Without this, models go through one way in after another.
  function instead(address) {
    const why = "Reddit doesn't let programs open its pages, at this address or any other, so don't try others.";
    const { title } = threadOf(address);
    const sub = subOf(address);
    if (!key()) return `${why} Ask the user to paste the text.`;
    if (!title && /\/(s|comments)\/|redd\.it/i.test(address)) return `${why} This link doesn't say what the thread is about: ask the user for its title, or to paste its text.`;
    return `${why} Search instead: web_search with the site "reddit.com${sub ? `/r/${sub}` : ''}"${title ? ` and the query "${title}"` : ''}.`;
  }

  return { ready: () => !!key(), wanted, search, closed, instead };
};
