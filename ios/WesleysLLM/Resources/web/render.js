// Turns a reply's Markdown into plain data the app draws natively. It runs in JavaScriptCore with
// the same marked and highlight.js files as the website (docs/index.html), and the same rules for
// math, so a reply is read the same way in both places.
(function (root) {
  'use strict';
  // ---- math, as in docs/index.html
  const MATH_ENV = '(?:equation|align|alignat|gather|multline|eqnarray|matrix|pmatrix|bmatrix|vmatrix|cases)\\*?';
  const MATH_BLOCK = new RegExp('^ {0,3}(?:\\$\\$([\\s\\S]+?)\\$\\$|\\\\\\[([\\s\\S]+?)\\\\\\]|(\\\\begin\\{(' + MATH_ENV + ')\\}[\\s\\S]+?\\\\end\\{\\4\\}))[ \\t]*(?:\\n+|$)');
  const MATH_BLOCK_START = new RegExp('\\n {0,3}(?:\\$\\$|\\\\\\[|\\\\begin\\{' + MATH_ENV + '\\})');
  function inlineMath(src) {
    let m = /^\$\$([\s\S]+?)\$\$/.exec(src) || /^\\\[([\s\S]+?)\\\]/.exec(src);
    if (m) return { raw: m[0], text: m[1], display: true };
    m = /^\\\(([\s\S]+?)\\\)/.exec(src);
    if (m) return { raw: m[0], text: m[1], display: false };
    m = /^\$(?![\s$])((?:\\[\s\S]|[^\\$\n`])+?)\$(?!\d)/.exec(src);
    if (!m || /\s$/.test(m[1])) return null;
    if (/^(?:[A-Z_][A-Z0-9_]+|env:\w+|\w+)[/:"']/.test(m[1]) && /^\w/.test(src.slice(m[0].length))) return null;
    return { raw: m[0], text: m[1], display: false };
  }
  marked.use({ extensions: [
    {
      name: 'mathBlock', level: 'block',
      start: (src) => { const i = src.search(MATH_BLOCK_START); return i < 0 ? undefined : i + 1; },
      tokenizer(src) {
        const m = MATH_BLOCK.exec(src);
        if (m) return { type: 'mathBlock', raw: m[0], text: m[1] || m[2] || m[3], display: true };
      },
      renderer: () => '',
    },
    {
      name: 'mathInline', level: 'inline',
      start: (src) => { const i = src.search(/\$|\\[([]/); return i < 0 ? undefined : i; },
      tokenizer(src, tokens) {
        const before = tokens.length ? tokens[tokens.length - 1].raw : '';
        if (src[0] === '$' && src[1] !== '$' && /\w$/.test(before)) return;
        const m = inlineMath(src);
        if (m) return { type: 'mathInline', ...m };
      },
      renderer: () => '',
    },
  ] });

  // ---- text
  const NAMED = { amp: '&', lt: '<', gt: '>', quot: '"', apos: "'", nbsp: '\u00a0', copy: '©', reg: '®', trade: '™', hellip: '…', mdash: '—', ndash: '–', lsquo: '‘', rsquo: '’', ldquo: '“', rdquo: '”', bull: '•', middot: '·', times: '×', divide: '÷', deg: '°', plusmn: '±', larr: '←', rarr: '→', uarr: '↑', darr: '↓', harr: '↔', rArr: '⇒', lArr: '⇐', le: '≤', ge: '≥', ne: '≠', infin: '∞', euro: '€', pound: '£', yen: '¥', cent: '¢', sect: '§', para: '¶', laquo: '«', raquo: '»', check: '✓', ensp: '\u2002', emsp: '\u2003', thinsp: '\u2009', zwnj: '\u200c', shy: '\u00ad', frac12: '½', frac14: '¼', frac34: '¾', sup2: '²', sup3: '³', micro: 'µ', alpha: 'α', beta: 'β', gamma: 'γ', delta: 'δ', pi: 'π', sigma: 'σ', omega: 'ω', lambda: 'λ', mu: 'μ', Delta: 'Δ', Omega: 'Ω', Sigma: 'Σ' };
  const decode = (s) => String(s || '').replace(/&(?:#x([0-9a-f]{1,6})|#(\d{1,7})|([a-z][a-z0-9]*));/gi, (all, hex, dec, name) => {
    if (name) return Object.prototype.hasOwnProperty.call(NAMED, name) ? NAMED[name] : all;
    const n = hex ? parseInt(hex, 16) : Number(dec);
    try { return n ? String.fromCodePoint(n) : all; } catch { return all; }
  });
  const B = 1, I = 2, CODE = 4, STRIKE = 8, SUB = 16, SUP = 32, MARK = 64, KBD = 128, UNDER = 256;
  const TAGS = { b: B, strong: B, i: I, em: I, cite: I, var: I, code: CODE, kbd: KBD, samp: CODE, tt: CODE, s: STRIKE, del: STRIKE, strike: STRIKE, sub: SUB, sup: SUP, mark: MARK, u: UNDER, ins: UNDER };

  // One flat list per paragraph: { s: text, f: style flags, l: link } | { m: formula, d: on its own line } | { img, alt }
  function inline(tokens) {
    const out = [];
    const html = []; // tags open in the source, e.g. <b>
    let hidden = 0;
    const flagsOf = (f) => html.reduce((n, t) => n | (TAGS[t.name] || 0), f);
    const linkOf = (l) => { for (let i = html.length - 1; i >= 0; i--) if (html[i].href) return html[i].href; return l; };
    const push = (s, f, l) => {
      if (!s || hidden) return;
      f = flagsOf(f); l = linkOf(l);
      const last = out[out.length - 1];
      if (last && last.s !== undefined && last.f === f && last.l === l) last.s += s;
      else out.push(l ? { s, f, l } : { s, f });
    };
    const tag = (raw) => {
      const m = /^<\s*(\/?)\s*([a-z][a-z0-9-]*)([^>]*)>/i.exec(raw);
      if (!m) return;
      const name = m[2].toLowerCase();
      if (/^(script|style|iframe|object|template)$/.test(name)) { hidden = Math.max(0, hidden + (m[1] ? -1 : 1)); return; }
      if (name === 'br') return push('\n', 0);
      if (name === 'img') {
        const src = /\bsrc\s*=\s*["']?([^"'\s>]+)/i.exec(m[3]);
        if (src && /^(https?:|data:image\/)/i.test(src[1])) out.push({ img: decode(src[1]), alt: decode((/\balt\s*=\s*"([^"]*)"/i.exec(m[3]) || [])[1]) });
        return;
      }
      if (m[1]) { for (let i = html.length - 1; i >= 0; i--) if (html[i].name === name) { html.splice(i, 1); break; } return; }
      if (/\/\s*$/.test(m[3])) return;
      const href = name === 'a' && /\bhref\s*=\s*["']?([^"'\s>]+)/i.exec(m[3]);
      if (TAGS[name] || href) html.push({ name, href: href && safe(decode(href[1])) });
    };
    const walk = (list, f, l) => {
      for (const t of list || []) {
        switch (t.type) {
          case 'text': if (t.tokens) walk(t.tokens, f, l); else push(decode(t.text), f, l); break;
          case 'escape': push(decode(t.text), f, l); break;
          case 'strong': walk(t.tokens, f | B, l); break;
          case 'em': walk(t.tokens, f | I, l); break;
          case 'del': walk(t.tokens, f | STRIKE, l); break;
          case 'codespan': push(decode(t.text), f | CODE, l); break;
          case 'br': push('\n', f, l); break;
          case 'link': walk(t.tokens, f, safe(decode(t.href)) || l); break;
          case 'image': if (/^(https?:|data:image\/)/i.test(t.href)) out.push({ img: decode(t.href), alt: decode(t.text) }); else push(decode(t.text), f, l); break;
          case 'mathInline': if (!hidden) out.push({ m: t.text.trim(), d: t.display ? 1 : 0, raw: t.raw.trim() }); break;
          case 'html': for (const x of String(t.raw || t.text).match(/<!--[\s\S]*?-->|<[^>]*>|[^<]+|</g) || []) { if (x.startsWith('<!--')) continue; if (/^<\/?[a-z]/i.test(x)) tag(x); else push(decode(x), f, l); } break;
          default: if (t.tokens) walk(t.tokens, f, l); else push(decode(t.text), f, l);
        }
      }
    };
    walk(tokens, 0, undefined);
    return out;
  }
  const safe = (href) => (/^(https?:|mailto:|tel:)/i.test(href) ? href : undefined);

  function blocks(tokens) {
    const out = [];
    for (const t of tokens || []) {
      switch (t.type) {
        case 'space': case 'def': break;
        case 'heading': out.push({ t: 'h', d: t.depth, i: inline(t.tokens) }); break;
        case 'paragraph': case 'text': { const i = inline(t.tokens || [t]); if (i.length) out.push({ t: 'p', i }); break; }
        case 'code': out.push({ t: 'code', lang: ((t.lang || '').match(/^\S*/) || [''])[0], s: t.text }); break;
        case 'mathBlock': out.push({ t: 'math', m: t.text.trim(), raw: t.raw.trim() }); break;
        case 'hr': out.push({ t: 'hr' }); break;
        case 'blockquote': out.push({ t: 'quote', b: blocks(t.tokens) }); break;
        case 'list': out.push({ t: 'list', o: t.ordered ? 1 : 0, n: t.start === '' ? 1 : Number(t.start) || 0, loose: t.loose ? 1 : 0, items: t.items.map((x) => ({ k: x.task ? (x.checked ? 2 : 1) : 0, b: blocks(x.tokens) })) }); break;
        case 'table': out.push({ t: 'table', a: t.align.map((x) => x || 'left'), h: t.header.map((c) => inline(c.tokens)), r: t.rows.map((r) => r.map((c) => inline(c.tokens))) }); break;
        case 'html': { const i = inline([t]); while (i.length && i[i.length - 1].s !== undefined && !i[i.length - 1].s.trim()) i.pop(); while (i.length && i[0].s !== undefined && !i[0].s.trim()) i.shift(); if (i.length) out.push({ t: 'p', i }); break; }
        default: if (t.tokens) out.push(...blocks(t.tokens)); else if (t.text) out.push({ t: 'p', i: [{ s: decode(t.text), f: 0 }] });
      }
    }
    return out;
  }
  root.llmMarkdown = (text) => JSON.stringify(blocks(marked.lexer(text || '', { ...marked.defaults, gfm: true, breaks: true })));

  // ---- code colours (the .hljs-* rules in docs/index.html), as [text, colour, style] runs
  const PAINT = [
    [/^(comment|quote)$/, 1, 1], [/^(keyword|selector-tag|literal|doctag)$/, 2, 0], [/^(string|regexp|addition)$/, 3, 0],
    [/^(number|symbol|bullet|link)$/, 4, 0], [/^(title|section|title function_.*)$/, 5, 0], [/^(type|built_in|tag|name|title class_.*)$/, 6, 0],
    [/^(attr|attribute|variable|template-variable|selector-class|selector-id|property|variable .*)$/, 7, 0], [/^(meta|params)$/, 8, 0], [/^deletion$/, 9, 0], [/^emphasis$/, 0, 1], [/^strong$/, 0, 2],
  ];
  const paints = {};
  function paintOf(cls) {
    if (paints[cls]) return paints[cls];
    const name = cls.replace(/hljs-/g, '').trim();
    const p = PAINT.find(([re]) => re.test(name)) || PAINT.find(([re]) => re.test(name.split(' ')[0]));
    return (paints[cls] = p ? [p[1], p[2]] : [0, 0]);
  }
  root.llmKnows = (lang) => !!(lang && hljs.getLanguage(lang));
  root.llmPaint = (code, lang) => {
    if (!hljs.getLanguage(lang)) return '';
    const html = hljs.highlight(code, { language: lang, ignoreIllegals: true }).value;
    const out = [];
    const stack = [[0, 0]];
    const re = /<span class="([^"]*)">|<\/span>|[^<]+/g;
    for (let m; (m = re.exec(html)); ) {
      if (m[1] !== undefined) { const p = paintOf(m[1]); const top = stack[stack.length - 1]; stack.push([p[0] || top[0], p[1] | top[1]]); }
      else if (m[0] === '</span>') stack.pop();
      else {
        const [c, s] = stack[stack.length - 1];
        const text = m[0].replace(/&(amp|lt|gt|quot|#x27);/g, (_, n) => ({ amp: '&', lt: '<', gt: '>', quot: '"', '#x27': "'" }[n]));
        const last = out[out.length - 1];
        if (last && last[1] === c && last[2] === s) last[0] += text; else out.push([text, c, s]);
      }
    }
    return JSON.stringify(out);
  };
})(globalThis);
