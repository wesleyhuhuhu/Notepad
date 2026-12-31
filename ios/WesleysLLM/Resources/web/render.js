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

  // ---- which file a code block is, for its header (the same in docs/index.html and the app's render.js)
  // From the line that opens it (```js src/app.js), the text or heading before it, or a comment in its
  // first line. The name has to fit the block's language, and if it isn't clear which of several is
  // meant there is none: a wrong name is worse than no name.
  const nameFiles = (() => {
  const LANGS = `python py python3: py pyw pyi|javascript js jsx mjs node typescript ts tsx vue svelte: js mjs cjs jsx ts tsx mts cts vue svelte|html htm xhtml jinja: html htm xhtml vue svelte ejs hbs jinja j2 njk php|css scss sass less: css scss sass less|json jsonc json5: json jsonc json5 webmanifest geojson ipynb|yaml yml: yml yaml|toml: toml|ini cfg conf properties editorconfig: ini cfg conf properties cnf|xml svg xaml plist: xml svg xaml plist csproj vcxproj props targets config html storyboard|markdown md mdx: md mdx markdown|bash sh shell zsh fish: sh bash zsh fish|bat batch cmd dos: bat cmd|powershell ps1 pwsh ps: ps1 psm1 psd1|c h: c h|cpp c++ cc cxx hpp arduino: cpp cc cxx c h hpp hh ino|csharp cs c#: cs csx|java: java|kotlin kt kts: kt kts|groovy gradle: groovy gradle|swift: swift|objectivec objc objective-c: m mm h|go golang: go|rust rs: rs|ruby rb: rb rake|php: php|sql sqlite postgres postgresql mysql: sql|lua luau: lua luau|r: r|dart: dart|scala: scala|perl pl: pl pm|proto protobuf: proto|graphql gql: graphql gql|terraform hcl tf: tf tfvars hcl|asm nasm x86asm armasm assembly: asm s|glsl hlsl shader wgsl: glsl vert frag hlsl shader wgsl|vb vbnet vbscript vbs: vb vbs|registry reg: reg|autohotkey ahk: ahk|gdscript gd: gd|julia jl: jl|zig: zig|elixir ex exs: ex exs|haskell hs: hs|matlab: m|cmake: cmake|makefile make mk: mk|csv tsv: csv tsv|latex tex: tex bib|java-properties: properties|log: log`;
  const EXTS = {}; // language -> its extensions
  const LANG_OF = {}; // extension -> its language
  for (const l of LANGS.split('|')) {
    const [names, exts] = l.split(': ').map((x) => x.split(' '));
    for (const n of names) EXTS[n] = exts;
    for (const x of exts) LANG_OF[x] = LANG_OF[x] || names[0];
  }
  for (const x of ['txt', 'log', 'env', 'lock', 'sln', 'spec', 'service', 'desktop', 'map']) LANG_OF[x] = LANG_OF[x] || '';
  const PLAIN = /^(|text|txt|plain|plaintext|none|console|output|terminal|code|file)$/;
  const BARE = '(?:Dockerfile(?:\\.\\w+)?|Containerfile|Makefile|GNUmakefile|CMakeLists\\.txt|Jenkinsfile|Vagrantfile|Procfile|Gemfile|Rakefile|Caddyfile|\\.env(?:\\.\\w+)*|\\.(?:gitignore|gitattributes|dockerignore|npmrc|nvmrc|editorconfig|htaccess|bashrc|zshrc|profile|bash_profile|vimrc|babelrc|eslintrc|prettierrc))';
  const FOLDERS = '(?:[A-Za-z]:[\\\\/]|[~.]{0,2}[\\\\/])?(?:[\\w@.+-]+[\\\\/])*';
  const FILE = FOLDERS + '(?:' + BARE + '|[\\w@+][\\w@.+-]*\\.[A-Za-z]\\w{0,11})(?![\\w\\\\/])';
  const WHOLE = new RegExp('^' + FILE + '$');
  // Names of things that end like a file: Node.js, Next.js, Socket.io …
  const NOT_FILES = /^(?:[A-Z]\w*|p5|d3)\.js$/;
  const baseOf = (f) => f.replace(/^.*[\\/]/, '');
  const extOf = (f) => (/\.(\w+)$/.exec(baseOf(f)) || [])[1]?.toLowerCase();
  const isFile = (f) => new RegExp('^' + BARE + '$').test(baseOf(f)) || (extOf(f) in LANG_OF && /[^.]/.test(baseOf(f).replace(/\.\w+$/, '')));
  // 2: this language's kind of file. 1: the language doesn't say. 0: another language's.
  function fits(f, lang) {
    const base = baseOf(f);
    if (/^(diff|patch)$/.test(lang)) return 2;
    if (PLAIN.test(lang)) return 1;
    if (/^(Docker|Container)file/.test(base)) return /^docker/.test(lang) ? 2 : 0;
    if (/makefile$/i.test(base)) return /^(make|makefile|mk)$/.test(lang) ? 2 : 0;
    if (base === 'CMakeLists.txt') return lang === 'cmake' ? 2 : 0;
    if (/^\./.test(base)) return /^(bash|sh|shell|env|dotenv|ini|conf|properties|gitignore|git|json|yaml|yml|toml|apache|apacheconf|nginx)$/.test(lang) ? 2 : 0;
    const x = extOf(f);
    if (EXTS[lang]) return EXTS[lang].includes(x) ? 2 : 0;
    return x === lang ? 2 : 1;
  }

  // A block's words, with the start and end of `inline code` marked.
  function wordsOf(t) {
    if (t.type === 'codespan') return '\u0002' + t.text.replace(/&lt;/g, '<').replace(/&gt;/g, '>').replace(/&quot;/g, '"').replace(/&#39;/g, "'").replace(/&amp;/g, '&') + '\u0003';
    if (t.type === 'br') return '\n';
    if (t.type === 'list') return t.items.length ? wordsOf(t.items[t.items.length - 1]) : '';
    if (t.type === 'code' || t.type === 'html') return '';
    if (t.tokens) return t.tokens.map(wordsOf).join(t.type === 'list_item' || t.type === 'blockquote' ? '\n' : '');
    return t.text || t.raw || '';
  }
  // The files a line of text names: { name, before, after }, with what stands around each.
  function filesIn(line, lang) {
    const out = [];
    const clean = (s) => s.replace(/[\u0002\u0003*_]/g, '');
    const add = (name, at, end) => {
      if (!isFile(name)) return;
      const before = clean(line.slice(0, at));
      // "run app.py", "imported by app.py": the block is something else.
      if (/\b(?:run|running|runs|start|execute|used by|called by|calls?|imports?|imported (?:by|in|from)|not in|isn't in|unlike|same as|next to|output of|see|import|include|put)\s+(?:your |the )?$/i.test(before)) return;
      out.push({ name, before, after: clean(line.slice(end)), fit: fits(name, lang) });
    };
    const re = new RegExp('\\u0002([^\\u0003]*)\\u0003|https?:\\/\\/\\S+|(?<![\\w@.+\\\\/-])' + FILE, 'g');
    for (let m; (m = re.exec(line)); ) {
      if (m[1] !== undefined) {
        const s = m[1].trim().replace(/:$/, '');
        if (WHOLE.test(s) || /^(?:[A-Za-z]:|~|\.{0,2})[\\/][^<>:"|?*\n]+\.\w{1,12}$/.test(s) || (/^[\w@.+()[\]\\/-]+\.\w{1,12}$/.test(s) && /[()[\]]/.test(s))) add(s, m.index, re.lastIndex);
      } else if (!/^https?:/.test(m[0]) && !NOT_FILES.test(m[0])) add(m[0], m.index, re.lastIndex);
    }
    return out;
  }
  // "app.py", "3. app.py: the core", "File: app.py (new)", "Here's the updated app.py:"
  const LEAD = /^[^\p{L}]*(?:(?:here(?:'|’)?s|here is|this is|and|now|then|the|your|a|an|new|full|complete|updated|modified|corrected|fixed|final|whole|entire|main|file|filename|file name|path|save(?: this| it)? as|create|step \d+)[\s:.,–—-]*)*$/iu;
  const strong = (f) => LEAD.test(f.before) && /^\s*(?:$|[:：—–(,]|-\s|\.$|\.\s)/.test(f.after);
  const AND_MORE = new RegExp('^\\s*(?:and|or|&|,|\\/|\\+)\\s+(?:and\\s+)?' + FILE, 'i'); // "a.js and b.js"
  const STOP = /(?<!\b(?:e\.g|i\.e|etc|vs|approx))[.!?]\s+(?=\S)/;
  const one = (list) => (list.length && list.every((f) => f.name === list[0].name) ? list[0].name : '');
  function pick(text, lang, heading) {
    const lines = text.split('\n').filter((l) => l.trim()).slice(heading ? 0 : -2).reverse();
    for (const l of lines) {
      const all = filesIn(l, lang).filter((f) => f.fit);
      const s = all.find(strong);
      if (s) return s.name;
      const sure = all.filter((f) => f.fit === 2);
      if (!sure.length) continue;
      if (one(sure)) return sure[0].name;
      // Several: the one its last sentence is about ("In server.js, replace the import of config.js:").
      const end = sure.filter((f) => !STOP.test(f.after));
      if (one(end)) return end[0].name;
      return end.length && end[0].before.split(STOP).pop().length < 40 && !AND_MORE.test(end[0].after) ? end[0].name : '';
    }
    return '';
  }

  // The language and file of one block; `seen` are the blocks before it.
  function fileOf(token, seen) {
    const info = (token.lang || '').trim();
    let lang = (/^\{?\.?([^\s:{}=]*)/.exec(info) || [])[1].toLowerCase();
    let file = '';
    const named = /(?:title|file|filename|file_name|path|name)\s*[=:]\s*(?:"([^"]+)"|'([^']+)'|([^\s}]+))/i.exec(info);
    if (named) { file = named[1] || named[2] || named[3]; if (!named.index) lang = ''; }
    else file = info.split(/\s+|:(?![\\/])/).find((x) => WHOLE.test(x) && isFile(x)) || '';
    if (file && (lang === file.toLowerCase() || /^\d*$/.test(lang) || !/^[\w+#.-]+$/.test(lang) || /[\\/]/.test(lang) || (lang in EXTS === false && lang === baseOf(file).toLowerCase()))) lang = '';
    if (!file && /^(diff|patch)$/.test(lang)) file = (/^\+\+\+ (?:b\/)?([^\s]+)/m.exec(token.text.slice(0, 1000)) || [])[1] || '';
    if (file === '/dev/null') file = '';
    const before = seen[seen.length - 1];
    if (!file && before) file = pick(before.text, lang, before.heading);
    if (!file) {
      const line = token.text.split('\n', 3).filter((l) => l.trim() && !/^#!|^\s*(?:@echo off|<\?php|<!doctype[^>]*>)\s*$/i.test(l))[0] || '';
      const m = new RegExp('^\\s*(?:#+|\\/\\/+|\\/\\*+|\\{\\/\\*|<!--|--|;+|%+|::|(?:@?rem)\\b|"""|\'\'\'|\')\\s*(?:(?:file|filename|path)\\s*[:=]\\s*)?(' + FILE + ')\\s*(?:$|\\*\\/|-->|"""|\'\'\'|[—–:(,|]|-\\s)', 'i').exec(line);
      if (m && isFile(m[1]) && !NOT_FILES.test(m[1]) && fits(m[1], lang)) file = m[1];
    }
    // Further up, as far as the heading: only one that is what the text or heading is about.
    // Not for one without a language, which is as likely to be a command or its output.
    for (let i = seen.length - 2; !file && !PLAIN.test(lang) && i >= 0 && i >= seen.length - 5 && !(before && before.heading); i--) {
      if (seen[i].stop) break;
      file = seen[i].heading ? pick(seen[i].text, lang, true) : (filesIn(seen[i].text.split('\n')[0], lang).find((f) => f.fit === 2 && strong(f)) || {}).name || '';
      if (seen[i].heading) break;
    }
    if (file && PLAIN.test(lang)) lang = LANG_OF[extOf(file)] || lang;
    return { lang, file: file.replace(/^\.[\\/]/, '') };
  }
  // Goes through a reply's blocks and gives each code block `file` and its language as `kind`.
  return function name(tokens, seen = []) {
    for (const t of tokens || []) {
      if (t.type === 'space') continue;
      if (t.type === 'code') { const f = fileOf(t, seen); t.kind = f.lang; t.file = f.file; seen.push({ stop: true, text: '' }); continue; }
      if (t.type === 'hr') { seen.push({ stop: true, text: '' }); continue; }
      if (t.type === 'list') for (const x of t.items) name(x.tokens, seen.slice());
      if (t.type === 'blockquote') name(t.tokens, seen.slice());
      const hasCode = (x) => x.type === 'code' || (x.items || x.tokens || []).some(hasCode);
      seen.push({ text: wordsOf(t), heading: t.type === 'heading', stop: (t.type === 'list' || t.type === 'blockquote') && hasCode(t) });
    }
    return tokens;
  };
  })();

  // Where a session's folder is on the PC isn't shown. A file in it goes by its path from there and can be
  // opened, and the rest of the PC user's own folder is ~. `cwd` is the session's folder. (The same code is
  // in the website, docs/index.html, and the app, Resources/web/render.js.)
  const shortPaths = (() => {
  const SEP = '(?:\\\\{1,2}|\\/)', REST = '[^\\s"\'<>|*?`)\\]]*';
  const KIND = 'png|jpe?g|gif|webp|avif|bmp|ico|svg|pdf|docx?|xlsx?|pptx?|csv|tsv|txt|md|log|json|jsonc|ya?ml|toml|ini|cfg|conf|xml|html?|css|s[ac]ss|less|m?js|cjs|jsx|m?ts|tsx|vue|svelte|py|ipynb|rb|php|java|kt|swift|cs|cpp|cc|hpp|[ch]|go|rs|lua|sql|sh|ps1|bat|cmd|zip|7z|tar|gz|mp[34]|wav|ogg|webm|mov|blend|stl|obj|glb|gltf|ttf|otf|woff2?|exe|dll|db|sqlite';
  const FILE = new RegExp('\\.(?:' + KIND + ')(?:[:#]L?\\d+(?:[-:]L?\\d+)?)?$', 'i');
  const NAMES = new RegExp('(?:[\\w@+-][\\w.@+-]*[\\\\/])*[\\w@+-][\\w.@+-]*\\.(?:' + KIND + ')(?![\\w.-])', 'gi');
  const esc = (s) => s.replace(/[.*+?^${}()|[\]\\]/g, '\\$&').replace(/ /g, '(?: |%20)');
  let made = null;
  function forFolder(cwd) {
    if (made && made.cwd === cwd) return made;
    const parts = cwd.split(/[\\/]+/).filter(Boolean), win = /^[a-z]:$/i.test(parts[0] || '');
    const drive = (d) => `(?:(?:file:\\/{2,3})?${d}:|\\/(?:mnt\\/)?${d}(?=\\/))`;
    const root = win ? drive(parts.shift()[0]) + SEP : '(?:file:\\/\\/)?\\/';
    const from = '(?<![\\w.])', end = '(?![\\w-]|\\.\\w)';
    const at = /^(?:users|home)$/i.test(parts[0] || '') && parts.length > 1 ? 2 : 0; // the PC user's own folder
    const folder = from + root + parts.map(esc).join(SEP), flags = win ? 'i' : '';
    const home = at ? from + root + parts.slice(0, at).map(esc).join(SEP) + end : '(?!)';
    return (made = {
      cwd, name: parts[parts.length - 1] || cwd,
      folder: new RegExp(`${folder}(?:(${SEP})(?=[^\\s"'<>|*?\`)\\]])|${SEP}(?=\\W|$)|${end})`, 'g' + flags),
      home: new RegExp(home, 'g' + flags),
      slug: at && win ? new RegExp(`\\b[a-z]--${parts.slice(0, at).map((x) => x.replace(/[^a-z0-9]/gi, '-')).join('-')}(?=-)`, 'gi') : /(?!)/g, // as some tools name their folders
      any: new RegExp(`${folder}(?:${SEP}|${end})|${home}`, flags),
      bare: new RegExp(`^(?:${folder}(?:${SEP}${REST}|${end})|${home}${REST})`, flags),
    });
  }
  const api = {
    // Only ~, for a command someone is asked to approve: that keeps saying exactly where.
    home: (s, cwd) => (cwd && s ? String(s).replace(forFolder(cwd).home, '~') : s),
    text(s, cwd) {
      if (!cwd || !s) return s;
      const p = forFolder(cwd);
      return String(s).replace(p.folder, (_, more) => (more ? '' : p.name)).replace(p.home, '~').replace(p.slug, '~');
    },
    // A reply's Markdown, for Copy: code in a language stays as it is.
    reply: (s, cwd) => (cwd ? String(s).split(/(^[ \t]*(`{3,}|~{3,})[^\n]*\n[\s\S]*?(?:^[ \t]*\2[^\n]*$|(?![\s\S])))/m).filter((_, i) => i % 3 !== 2).map((x, i) => (i % 2 && !/^[ \t]*[`~]+[ \t]*(?:text|txt|plaintext)?[ \t]*\n/i.test(x) ? x : api.text(x, cwd))).join('') : s),
    // The files that steps name, from what the steps were given: name (or its last part) -> path.
    files(inputs, cwd) {
      const out = new Map();
      for (const s of inputs) for (const f of api.text(s, cwd).match(NAMES) || []) {
        const path = f.replace(/^\.[\\/]/, ''), all = path.replace(/\\/g, '/').toLowerCase(), base = all.split('/').pop();
        out.set(all, path);
        if (!out.has(base)) out.set(base, path);
      }
      return out;
    },
    start(src, cwd) { const i = src.search(forFolder(cwd).any); return i < 0 ? undefined : i; },
    // A path in running text: { raw, text, href (for a file) }.
    bare(src, cwd) {
      const m = forFolder(cwd).bare.exec(src);
      if (!m) return null;
      const raw = m[0].replace(/[.,;:!?]+$/, ''), text = api.text(raw, cwd);
      return { raw, text, href: FILE.test(text) && !/^~/.test(text) ? text : '' };
    },
    // `code` that is a path, or the name of a file the steps had.
    code(text, cwd, files) {
      const s = text.trim(), p = forFolder(cwd), whole = new RegExp(`^(?:${p.any.source})`, p.any.flags).test(s), short = whole ? api.text(s, cwd) : s;
      if (whole && FILE.test(short) && !/^~|[\n"|<>]|\s-/.test(short)) return { text: short, href: short };
      const known = !whole && files && files.get(s.replace(/^\.[\\/]/, '').replace(/\\/g, '/').replace(/[:#]L?\d+(?:[-:]L?\d+)?$/, '').toLowerCase());
      if (known) return { text: s, href: known };
      return { text: api.text(text, cwd), href: '' };
    },
  };
  return api;
  })();

  // ---- links to files on the PC, as in docs/index.html; the app opens pcfile:… (Views/FileScreen.swift)
  const isFileLink = (href) => !!href && !/^(?:#|\/\/|www\.|localhost\b|\d+\.\d+\.\d+\.\d+|(?!file:)[a-z][a-z\d+-]+:)/i.test(href);
  const PATH_LINK = /^(!?)\[((?:\\.|[^[\]\\\n]){0,300})\]\(\s*<?((?:(?:file:\/*)?\/?[a-z]:[\\/](?:[^()<>\n"]|\([^()<>\n]*\))+?|[^()<>\n":]+\.\w{1,8}))>?(?:\s+"[^"\n]*")?\s*\)/i;
  marked.use({ extensions: [{
    name: 'fileLink', level: 'inline',
    start: (src) => { const i = src.search(/!?\[[^[\]\n]{0,300}\]\(/); return i < 0 ? undefined : i; },
    tokenizer(src) {
      const m = PATH_LINK.exec(src);
      if (!m || !/[\s\\]/.test(m[3])) return;
      const tok = { type: m[1] ? 'image' : 'link', raw: m[0], href: m[3].trim(), title: null, text: m[2] };
      if (m[1]) return tok;
      const was = this.lexer.state.inLink;
      this.lexer.state.inLink = true; // no links in it
      const tokens = this.lexer.inlineTokens(m[2]);
      this.lexer.state.inLink = was;
      return { ...tok, tokens };
    },
  }] });
  const fileLink = (href) => (isFileLink(href) ? 'pcfile:' + encodeURIComponent(href.replace(/[\ud800-\udfff]/gu, '')) : undefined);

  let folder = ''; // the folder of the open session, while its text is formatted
  let files = null; // and the files its steps had
  marked.use({ extensions: [{
    name: 'pcPath', level: 'inline',
    start: (src) => (folder ? shortPaths.start(src, folder) : undefined),
    tokenizer(src) {
      const p = folder && shortPaths.bare(src, folder);
      if (!p) return;
      const words = { type: 'text', raw: p.raw, text: p.text.replace(/&/g, '&amp;') };
      return p.href && !this.lexer.state.inLink ? { type: 'link', raw: p.raw, href: p.href, title: null, text: p.text, tokens: [words] } : words;
    },
  }] });
  // As in docs/index.html: `code` that is a file of the session becomes a link to it, all other paths get short.
  function tidyPaths(x) {
    if (x.type === 'link' || x.type === 'image') x.href = shortPaths.text(x.href, folder);
    if (x.type === 'link') marked.walkTokens(x.tokens || [], (y) => { if (y.type === 'codespan') y.linked = true; });
    if (x.type === 'code' && /^(?:|text|txt|plaintext)$/i.test(x.lang || '')) x.text = shortPaths.text(x.text, folder);
    if (x.type !== 'codespan' || x.tidy) return;
    const p = shortPaths.code(decode(x.text), folder, files), text = p.text.replace(/&/g, '&amp;');
    if (p.href && !x.linked) Object.assign(x, { type: 'link', href: p.href, title: null, text, tokens: [{ type: 'codespan', raw: x.raw, text, tidy: true }] });
    else x.text = text;
  }

  // ---- text
  const NAMED = { amp: '&', lt: '<', gt: '>', quot: '"', apos: "'", nbsp: '\u00a0', copy: '©', reg: '®', trade: '™', hellip: '…', mdash: '—', ndash: '–', lsquo: '‘', rsquo: '’', ldquo: '“', rdquo: '”', bull: '•', middot: '·', times: '×', divide: '÷', deg: '°', plusmn: '±', larr: '←', rarr: '→', uarr: '↑', darr: '↓', harr: '↔', rArr: '⇒', lArr: '⇐', le: '≤', ge: '≥', ne: '≠', infin: '∞', euro: '€', pound: '£', yen: '¥', cent: '¢', sect: '§', para: '¶', laquo: '«', raquo: '»', check: '✓', ensp: '\u2002', emsp: '\u2003', thinsp: '\u2009', zwnj: '\u200c', shy: '\u00ad', frac12: '½', frac14: '¼', frac34: '¾', sup2: '²', sup3: '³', micro: 'µ', alpha: 'α', beta: 'β', gamma: 'γ', delta: 'δ', pi: 'π', sigma: 'σ', omega: 'ω', lambda: 'λ', mu: 'μ', Delta: 'Δ', Omega: 'Ω', Sigma: 'Σ' };
  const decode = (s) => String(s || '').replace(/&(?:#x([0-9a-f]{1,6})|#(\d{1,7})|([a-z][a-z0-9]*));/gi, (all, hex, dec, name) => {
    if (name) return Object.prototype.hasOwnProperty.call(NAMED, name) ? NAMED[name] : all;
    const n = hex ? parseInt(hex, 16) : Number(dec);
    try { return n ? String.fromCodePoint(n) : all; } catch { return all; }
  });
  const B = 1, I = 2, CODE = 4, STRIKE = 8, SUB = 16, SUP = 32, MARK = 64, KBD = 128, UNDER = 256;
  const TAGS = { b: B, strong: B, i: I, em: I, cite: I, var: I, code: CODE, kbd: KBD, samp: CODE, tt: CODE, s: STRIKE, del: STRIKE, strike: STRIKE, sub: SUB, sup: SUP, mark: MARK, u: UNDER, ins: UNDER };

  // One flat list per paragraph: { s: text, f: style flags, l: link } | { m: formula, d: on its own line } | { img, alt, l }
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
        if (src && /^(https?:|data:image\/)/i.test(src[1])) out.push({ img: decode(src[1]), alt: decode((/\balt\s*=\s*"([^"]*)"/i.exec(m[3]) || [])[1]), l: linkOf() });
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
          case 'link': walk(t.tokens, f, safe(decode(t.href)) || fileLink(decode(t.href)) || l); break;
          case 'image': if (/^(https?:|data:image\/)/i.test(t.href)) out.push({ img: decode(t.href), alt: decode(t.text), l: linkOf(l) }); else if (fileLink(decode(t.href))) out.push({ img: fileLink(decode(t.href)), alt: decode(t.text), l: linkOf(l) }); else push(decode(t.text), f, l); break;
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
        case 'code': out.push({ t: 'code', lang: t.kind, file: t.file || undefined, s: t.text }); break;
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
  // Which session the next texts are from: its folder, and what its steps were given. '' for none.
  root.llmFolder = (cwd, inputs) => { folder = cwd || ''; files = folder ? shortPaths.files(inputs || [], folder) : null; };
  root.llmMarkdown = (text) => {
    const tokens = nameFiles(marked.lexer(text || '', { ...marked.defaults, gfm: true, breaks: true }));
    if (folder) marked.walkTokens(tokens, tidyPaths);
    return JSON.stringify(blocks(tokens));
  };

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
