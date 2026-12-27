// folder-guard.mjs - keeps a Codepad session of someone with "Own folders" access in its folder.
//
// Looks at a command before it runs and names the first path in it that lies outside the folder. It
// reads the command like the shell does (quotes, variables, cd, $(...), here-documents) and also
// looks into code on the command line (python -c, node -e, powershell -Command) and into scripts
// that are run. Paths can be written as C:\x, C:/x, /c/x, ~, .., file:// or a link.
//
// It stops what a command says openly. A program that puts a path together by itself can't be seen
// here: only a separate Windows account with its own permissions stops that (see the README).
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';

const WIN = process.platform === 'win32';
const UNKNOWN = '\0'; // part of a word that is only known when it runs
const INTERPRETERS = new Set(['python', 'python3', 'py', 'node', 'deno', 'bun', 'bash', 'sh', 'zsh', 'perl', 'ruby', 'php', 'powershell', 'pwsh', 'cmd', 'tsx', 'ts-node']);
const SHELLS = new Set(['bash', 'sh', 'zsh', 'eval']);
const WRAPPERS = new Set(['env', 'time', 'nohup', 'exec', 'command', 'xargs', 'timeout', 'winpty', 'stdbuf', 'nice', 'then', 'do', 'else', 'if', 'while', 'until', '!', '{']);
const SEARCHERS = new Set(['grep', 'egrep', 'fgrep', 'rg', 'findstr', 'ag']);
const FILE_COMMANDS = new Set(['cd', 'pushd', 'ls', 'dir', 'cat', 'find', 'du', 'df', 'tree', 'cp', 'mv', 'rm', 'touch', 'mkdir', 'stat', 'head', 'tail', 'less', 'more', 'open', 'start', 'explorer']);
// Programs that change the whole computer or read the passwords saved on it, wherever the files are.
const PC_WIDE = new Set(['shutdown', 'reg', 'regedit', 'schtasks', 'sc', 'net', 'net1', 'netsh', 'setx', 'wmic', 'diskpart', 'format', 'bcdedit', 'takeown', 'icacls', 'cacls', 'runas', 'cmdkey', 'vaultcmd', 'git-credential-manager', 'tailscale', 'msiexec', 'winget', 'choco', 'scoop', 'dism', 'wsl', 'pkill', 'killall']);
const PC_WIDE_CODE = /\b(shutdown(?:\.exe)?\s+[/-]|Stop-Computer|Restart-Computer|Stop-Process\s+(?:-Force\s+)?-(?:Process)?Name|taskkill[^&|;]*\s\/{1,2}IM\b|schtasks|Register-ScheduledTask|New-LocalUser|Start-Process[^;|]*-Verb\s+RunAs|cmdkey|vaultcmd|CredRead|PasswordVault|credential-manager|reg(?:\.exe)?\s+(?:add|delete|query|save|export|import)|(?:HKLM|HKCU|HKEY_\w+):?\\)/gi;
// Other assistants: started from a command they'd work without this session's limits.
const AGENTS = new Set(['claude', 'claude-local', 'claude-remote', 'note', 'qwen', 'codex', 'gemini', 'opencode', 'aider', 'goose', 'cursor-agent']);
const AGENT_PACKAGES = /(^|\/)(claude-code|claude-agent-sdk|codex|gemini-cli|qwen-code|opencode-ai)(@|$)/;
// Folders Windows looks up by itself, whatever the environment says.
const KNOWN_FOLDERS = /GetFolderPath|SHGetKnownFolder|SHGetFolderPath|KNOWNFOLDERID|User Shell Folders|SpecialFolders/i;

export function folderGuard({ folder, also = [], tools = [], env = {} }) {
  const real = (p) => {
    let base = p;
    while (!fs.existsSync(base) && path.dirname(base) !== base) base = path.dirname(base);
    try {
      return path.join(fs.realpathSync.native(base), path.relative(base, p));
    } catch {
      return p;
    }
  };
  const within = (root, p) => {
    const rel = path.relative(root, p);
    return !(rel === '..' || rel.startsWith('..' + path.sep) || path.isAbsolute(rel));
  };
  const mine = [folder, ...also].map(real); // files here are the session's own
  const usable = tools.filter((t) => fs.existsSync(t)).map(real); // programs everyone may start
  const inside = (p, own) => [...mine, ...(own ? [] : usable)].some((r) => within(r, real(p)));
  const drives = new Map();
  const drive = (l) => {
    l = l.toLowerCase();
    if (!drives.has(l)) drives.set(l, fs.existsSync(l + ':\\'));
    return drives.get(l);
  };
  const vars = Object.fromEntries(Object.entries(env).filter(([, v]) => v !== undefined).map(([k, v]) => [k.toUpperCase(), String(v)]));
  const home = vars.HOME || vars.USERPROFILE || '';
  const temp = vars.TEMP || vars.TMPDIR || '';
  // /Users/name: a path without its drive, for Windows programs. Not /users/1 of a web address.
  const onDrive = (w) => {
    if (!/^[\\/](?![\\/])/.test(w)) return false;
    const [a, b] = path.normalize(w).split(/[\\/]+/).filter(Boolean);
    if (!a || /^(usr|bin|etc|dev|proc|tmp|mingw\w*|cmd)$/i.test(a) || /[<>"|?*\0:]/.test(a + (b || ''))) return false;
    const root = path.parse(folder).root;
    try {
      return fs.readdirSync(root).includes(a) || (!!b && fs.existsSync(path.join(root, a, b)));
    } catch {
      return false;
    }
  };

  // Where a word points, as a full path; null if it isn't a path that could lead out of the folder,
  // '' if it's fine wherever it leads.
  function place(w, cwd) {
    if (/^file:/i.test(w)) {
      try {
        w = decodeURIComponent(w.replace(/^file:\/*(?=[A-Za-z]:|[A-Za-z]\/)?/i, (m) => (/^file:\/*$/i.test(m) ? '' : m)));
      } catch {}
      w = w.replace(/^\/+(?=[A-Za-z]:)/, '');
      if (!/^[A-Za-z]:/.test(w)) w = '/' + w;
    }
    if (/^[a-z][a-z0-9+.-]+:\/\//i.test(w)) return null; // a web address
    if (WIN) {
      w = w.replace(/^(\\\\|\/\/)[?.][\\/]/, '');
      if (/^[A-Za-z]:[\\/]/.test(w)) return path.resolve(w);
      if (/^[A-Za-z]:$/.test(w)) return drive(w[0]) ? w + '\\' : null;
      if (/^\\\\[\w.$-]+\\/.test(w) || /^\/\/[\w.-]+\/[\w$.-]/.test(w)) return w; // another computer
      const m = /^(?:\/proc)?(?:\/cygdrive)?\/([A-Za-z])(\/.*)?$/.exec(w);
      if (m && (m[2] || w.length > 2) && drive(m[1])) return path.resolve(m[1] + ':' + (m[2] || '\\'));
      if (/^\/tmp(\/|$)/.test(w)) return path.join(os.tmpdir(), w.slice(4)); // whatever TEMP says
      if (/^\/dev\/(null|std(in|out|err)|tty|zero|u?random|fd\/\d+)$/.test(w)) return '';
      if (/^\/(proc|dev|home|root|mnt|cygdrive)(\/|$)/.test(w)) return w;
      if (onDrive(w)) return path.resolve(path.parse(cwd).root, w.slice(1));
      if (/^\//.test(w)) return ''; // inside Git's own folder, or an option such as /Release
      if (/^\\(?!\\)[\w$]/.test(w) && fs.existsSync(path.join(path.parse(cwd).root, w.split(/[\\/]/)[1] || ''))) return path.resolve(cwd, w);
    } else {
      if (/^\/dev\/(null|std(in|out|err)|tty|zero|u?random|fd\/\d+)$/.test(w)) return '';
      if (w.startsWith('/')) return path.resolve(w);
    }
    if (/^~([\\/]|$)/.test(w)) return home ? path.join(home, w.slice(1)) : w;
    if (/^~[\w.-]+([\\/]|$)/.test(w)) return w; // someone's home folder
    if (!w || w.startsWith('-') || w.includes(UNKNOWN)) return null;
    if (/(^|[\\/])\.\.([\\/]|$)/.test(w)) return path.resolve(cwd, w);
    // An ordinary name: it only leads out through a link.
    const full = path.resolve(cwd, w);
    return w.length < 260 && !/[\n*?"<>|]/.test(w) && fs.existsSync(full) ? full : null;
  }
  const bad = (w, cwd, own) => {
    const cut = w.indexOf(UNKNOWN);
    const p = place(cut < 0 ? w : w.slice(0, cut), cwd);
    if (!p) return null;
    if (!path.isAbsolute(p) || /^[\\/]{2}|^\/|^~/.test(p)) return WIN || !path.isAbsolute(p) ? w : inside(p, own) ? null : p;
    return inside(p, own) ? null : p;
  };

  // Paths inside code or text. `sure`: only ones whose first folder exists on this computer, so
  // examples such as C:\path\to\file don't count.
  function scan(text, cwd, sure) {
    text = text.replace(/%(\w+)%|\$env:(\w+)|\$\{env:(\w+)\}/gi, (m, a, b, c) => vars[(a || b || c).toUpperCase()] ?? m);
    const known = KNOWN_FOLDERS.exec(text);
    if (known) return known[0];
    const flat = (s) => s.replace(/[\\/]+/g, '/').toLowerCase();
    const roots = [...mine, ...usable, folder, ...also, ...tools].map(flat);
    const msys = roots.filter((r) => /^[a-z]:\//.test(r)).map((r) => '/' + r[0] + r.slice(2));
    const found = [
      ...text.matchAll(/(?<![A-Za-z0-9_])[A-Za-z]:(?:\\{1,2}|\/)(?=[^\s\\/"'`]|$)/g),
      ...text.matchAll(/(?<![\w.:~/\\)\]}*$-])\/(?:cygdrive\/)?[A-Za-z]\/(?=[\w.$({"'-])/g),
      ...text.matchAll(/(?<=["'`(=,\s]|^)(?:\/|\\{1,2})[A-Za-z][\w .$-]+(?=[\\/"'`])/g),
      ...text.matchAll(/\\\\{1,3}[\w.-]+\\{1,2}[a-z]\$/gi),
      ...text.matchAll(/(?<![\w.])(?:\.\.[\\/]+)+[^\s"'`;,)<>|]*/g),
    ];
    for (const m of found) {
      const rest = text.slice(m.index);
      if (m[0].startsWith('..')) {
        const p = path.resolve(cwd, m[0].replace(/\\\\/g, '\\'));
        if (!inside(p)) return p;
        continue;
      }
      if (/^(\/|\\{1,2})[A-Za-z][\w .$-]+$/.test(m[0]) && !/^\\\\[\w.-]+\\{1,2}[a-z]\$/i.test(rest)) {
        const w = /^[^"'`<>|\r\n;,)]*/.exec(rest)[0].trim().replace(/\\+/g, '/');
        if (WIN && onDrive(w) && !inside(path.resolve(path.parse(cwd).root, w.slice(1)))) return w;
        continue;
      }
      if (/^\\\\/.test(m[0])) return m[0];
      const is = flat(rest.slice(0, 600));
      if ([...roots, ...msys].some((r) => is.startsWith(r) && !/^[\w .-]*[\w-]/.test(is.slice(r.length)) && !/^(\/[^\s"'`;]*)?\/\.\.(\/|$)/.test(is.slice(r.length)))) continue;
      const word = /^[^"'`<>|\r\n;,)]*/.exec(rest)[0].trim();
      const p = place(word.replace(/\\\\/g, '\\'), cwd);
      if (!p) continue;
      const first = path.join(path.parse(p).root, p.slice(path.parse(p).root.length).split(/[\\/]/)[0].split(/\s/)[0]);
      if (sure && !fs.existsSync(first) && !fs.existsSync(path.join(path.parse(p).root, p.slice(path.parse(p).root.length).split(/[\\/]/)[0]))) continue;
      if (!inside(p)) return p;
    }
    return null;
  }

  // Splits a command line into its simple commands, following cd and variables along the way.
  function read(src, ctx, out) {
    let words = [], cur = null, reds = [], red = '', docs = [], i = 0;
    const waiting = []; // here-documents whose text starts on the next line
    const stack = [];
    const add = (s, raw = s) => {
      cur = cur || { text: '', raw: '', quoted: false };
      cur.text += s;
      cur.raw += raw;
    };
    const word = () => {
      if (!cur) return;
      if (red) {
        reds.push({ op: red, ...cur });
        red = '';
      } else words.push(cur);
      cur = null;
    };
    const done = (piped) => {
      word();
      if (words.length || reds.length) {
        const c = { words, reds, docs, piped: !!piped, cwd: ctx.cwd };
        out.push(c);
        follow(c, ctx);
      }
      words = [];
      reds = [];
      docs = [];
    };
    const group = (open, close) => {
      // Text up to the matching bracket.
      let n = 1, j = i, q = '';
      for (; j < src.length && n; j++) {
        const ch = src[j];
        if (q) {
          if (ch === '\\' && q === '"') j++;
          else if (ch === q) q = '';
        } else if (ch === '\\') j++;
        else if (ch === '"' || ch === "'") q = ch;
        else if (ch === open) n++;
        else if (ch === close) n--;
      }
      const text = src.slice(i, n ? j : j - 1);
      i = j;
      return text;
    };
    const dollar = () => {
      // i is after the "$"
      if (src[i] === '(') {
        i++;
        const text = group('(', ')');
        if (!text.startsWith('(')) read(text, { ...ctx, vars: { ...ctx.vars } }, out);
        return add(UNKNOWN);
      }
      let name = '', m;
      if (src[i] === '{') {
        i++;
        const text = group('{', '}');
        m = /^(\w+)$/.exec(text);
        if (!m) return add(UNKNOWN);
        name = m[1];
      } else if ((m = /^env:(\w+)/i.exec(src.slice(i))) || (m = /^(\w+)/.exec(src.slice(i)))) {
        i += m[0].length;
        name = m[1];
      } else if (/[?!#@*$-]/.test(src[i] || '')) {
        i++;
        return add(UNKNOWN);
      } else return add('$');
      const v = ctx.vars[name] ?? vars[name.toUpperCase()];
      add(v === undefined ? UNKNOWN : v, '$' + name);
    };
    const tick = () => {
      const end = src.indexOf('`', i);
      const text = src.slice(i, end < 0 ? src.length : end);
      i = end < 0 ? src.length : end + 1;
      read(text, { ...ctx, vars: { ...ctx.vars } }, out);
      add(UNKNOWN);
    };
    while (i < src.length) {
      const ch = src[i++];
      if (ch === '\\') {
        if (src[i] === '\n') i++;
        else if (src[i] === '\r' && src[i + 1] === '\n') i += 2;
        else {
          add(src[i] ?? '', '\\' + (src[i] ?? ''));
          i++;
        }
      } else if (ch === "'") {
        const end = src.indexOf("'", i);
        add(src.slice(i, end < 0 ? src.length : end));
        cur.quoted = true;
        i = end < 0 ? src.length : end + 1;
      } else if (ch === '"') {
        add('');
        cur.quoted = true;
        while (i < src.length && src[i] !== '"') {
          const c = src[i++];
          if (c === '\\') {
            if (/["\\$`]/.test(src[i] || '')) add(src[i++]);
            else if (src[i] === '\n') i++;
            else add('\\');
          } else if (c === '$') dollar();
          else if (c === '`') tick();
          else add(c);
        }
        i++;
      } else if (ch === '$') dollar();
      else if (ch === '`') tick();
      else if (ch === '#' && !cur) {
        while (i < src.length && src[i] !== '\n') i++;
      } else if (ch === '\n') {
        done();
        for (const w of waiting.splice(0)) {
          const lines = [];
          while (i < src.length) {
            let e = src.indexOf('\n', i);
            if (e < 0) e = src.length;
            const line = src.slice(i, e).replace(/\r$/, '');
            i = e + 1;
            if ((w.dash ? line.replace(/^\t+/, '') : line) === w.end) break;
            lines.push(line);
          }
          w.docs.push(lines.join('\n'));
        }
      } else if (/[ \t\r]/.test(ch)) word();
      else if (ch === ';') done();
      else if (ch === '&') {
        if (src[i] === '&') {
          i++;
          done();
        } else if (src[i] === '>') {
          word();
          i += src[i + 1] === '>' ? 2 : 1;
          red = '>';
        } else if (red) add('&');
        else done();
      } else if (ch === '|') {
        const or = src[i] === '|';
        if (or || src[i] === '&') i++;
        done(!or);
      } else if (ch === '(') {
        if (cur) {
          add(ch); // name() { … } or a pattern
          continue;
        }
        stack.push(ctx.cwd);
      } else if (ch === ')') {
        done();
        if (stack.length) ctx.cwd = stack.pop();
      } else if (ch === '<' || ch === '>') {
        if (src[i] === '(') {
          i++;
          read(group('(', ')'), { ...ctx, vars: { ...ctx.vars } }, out);
          add(UNKNOWN);
          continue;
        }
        if (cur && /^\d+$/.test(cur.text)) cur = null;
        else word();
        if (ch === '<' && src[i] === '<' && src[i + 1] !== '<') {
          i++;
          const m = /^(-?)[ \t]*(?:'([^']*)'|"([^"]*)"|\\?([\w.-]+))/.exec(src.slice(i));
          if (m) {
            i += m[0].length;
            waiting.push({ dash: !!m[1], end: m[2] ?? m[3] ?? m[4], docs });
          }
          continue;
        }
        if (src.startsWith('<<', i) && ch === '<') {
          i += 2;
          continue; // <<< text: an ordinary word
        }
        if (src[i] === '>' || src[i] === '|') i++;
        if (src[i] === '&' && /[\d-]/.test(src[i + 1] || '')) {
          i += 2;
          continue; // 2>&1
        }
        if (src[i] === '&') i++;
        red = ch;
      } else add(ch);
    }
    done();
  }

  // What a command changes for the ones after it: variables and the current folder.
  function follow(c, ctx) {
    const w = c.words;
    let k = 0;
    if (/^(export|declare|local|readonly|set)$/.test(w[0]?.text || '')) k = 1;
    const sets = w.slice(k).map((x) => /^([A-Za-z_]\w*)=([\s\S]*)$/.exec(x.text));
    if (sets.length && sets.every(Boolean)) for (const m of sets) ctx.vars[m[1]] = m[2];
    if (w[0]?.text === 'for' && w[1]) ctx.vars[w[1].text] = UNKNOWN;
    if (/^(cd|pushd|chdir)$/.test(w[0]?.text || '')) {
      const to = w.slice(1).find((x) => !/^(-[LPe]+|--|\/d)$/i.test(x.text));
      if (!to) ctx.cwd = home || ctx.cwd;
      else if (to.text !== '-' && !to.text.includes(UNKNOWN)) {
        const p = place(to.text, ctx.cwd);
        ctx.cwd = p && path.isAbsolute(p) ? p : p === null ? path.resolve(ctx.cwd, to.text) : ctx.cwd;
      }
    }
  }

  // Is there a program of this name in the folder (built there, say)?
  function hasProgram(name) {
    name = String(name || '').toLowerCase();
    if (!name || /[*?]/.test(name) || /^(node|claude|python|explorer|cmd|powershell|bash)\.exe$/.test(name)) return false;
    let left = 20000;
    const look = (dir, depth) => {
      let list = [];
      try {
        list = fs.readdirSync(dir, { withFileTypes: true });
      } catch {}
      return list.some((e) => --left > 0 && e.isFile() && e.name.toLowerCase() === name) || (depth > 0 && list.some((e) => e.isDirectory() && !/^(node_modules|\.git)$/.test(e.name) && look(path.join(dir, e.name), depth - 1)));
    };
    return look(folder, 6);
  }
  function pcWide(t) {
    for (const m of t.matchAll(PC_WIDE_CODE)) {
      const kill = /^taskkill/i.test(m[0]) && /\/IM\s+"?([^\s"&|;)]+)/i.exec(t.slice(m.index));
      if (!kill || !hasProgram(kill[1])) return m[0].trim();
    }
    return null;
  }
  // A program that also starts by its name alone, written with its full path.
  const onPath = new Set((vars.PATH || '').split(path.delimiter).filter((p) => path.isAbsolute(p)).map((p) => real(path.resolve(p)).toLowerCase()));
  function isProgram(w, cwd) {
    const p = /[\\/]/.test(w) && !w.includes(UNKNOWN) && place(w, cwd);
    return !!p && path.isAbsolute(p) && onPath.has(real(path.dirname(p)).toLowerCase()) && ['', '.exe', '.cmd', '.bat'].some((x) => fs.existsSync(p + x) && fs.statSync(p + x).isFile());
  }
  const nameOf = (w) => path.basename(w.replace(/\\/g, '/')).replace(/\.(exe|cmd|bat)$/i, '').toLowerCase();

  function check(c, depth) {
    const { words, reds, docs, cwd, piped } = c;
    for (const r of reds) {
      const b = bad(r.text, cwd, r.op === '>') || (r.raw !== r.text && bad(r.raw, cwd, r.op === '>'));
      if (b) return b;
    }
    let k = 0;
    while (k < words.length && (WRAPPERS.has(words[k].text) || /^[A-Za-z_]\w*=/.test(words[k].text) || (k > 0 && WRAPPERS.has(words[k - 1].text) && /^(-|\d+[smh]?$)/.test(words[k].text)))) k++;
    const name = k < words.length ? nameOf(words[k].text) : '';
    const args = words.slice(k + 1);
    if (PC_WIDE.has(name)) return '!' + name;
    if (AGENTS.has(name) && !(/[\\/]/.test(words[k].text) && inside(path.resolve(cwd, words[k].text), true))) return '!!' + name;
    if (/^(npx|npm|pnpm|yarn|bunx?)$/.test(name) && args.some((a) => AGENT_PACKAGES.test(a.text))) return '!!' + args.find((a) => AGENT_PACKAGES.test(a.text)).text;
    // Stopping programs by name reaches everyone's, so only ones this folder has.
    if (name === 'taskkill') for (const [n, a] of args.entries()) if (/^\/{1,2}im$/i.test(a.text) && !hasProgram(args[n + 1]?.text)) return `!taskkill ${args[n + 1]?.text || ''}`.trim();
    if (name === 'git' && args.some((a) => /^credential/.test(a.text))) return '!git credential';
    if (/^(powershell|pwsh|cmd)$/.test(name)) for (const t of [args.map((a) => a.text).join(' '), ...docs]) {
      const m = pcWide(t);
      if (m) return '!' + m;
    }
    if (/^(powershell|pwsh|cmd)$/.test(name)) for (const t of [...args.map((a) => a.text), ...docs]) {
      for (const m of t.matchAll(/(?:^|[;&|({\n])[\s"']*([\w-]+)(?:\.exe|\.cmd)?(?=[\s"']|$)/gi)) if (AGENTS.has(m[1].toLowerCase())) return '!!' + m[1];
    }
    const says = (name === 'echo' || name === 'printf') && !piped && !reds.some((r) => r.op === '>'); // only shown
    let skip = -1; // an argument that is text, not a file
    if (SEARCHERS.has(name) && !args.some((a) => /^(-e|-f|--regexp|--file)/.test(a.text))) skip = args.findIndex((a) => !/^[-/]/.test(a.text) || (a.quoted && !a.text.startsWith('-')));
    for (let j = 0; j < words.length; j++) {
      const w = words[j], a = j - k - 1, before = words[j - 1]?.text || '';
      if (a >= 0 && (says || a === skip)) continue;
      if (a === -1 ? isProgram(w.text, cwd) : a < -1 && isProgram(w.text.replace(/^\w+=/, ''), cwd)) continue;
      if (/^(git|gh)$/.test(name) && /^(-\w*m|--message|--title|--body|-b|-t)$/.test(before)) continue;
      if (SEARCHERS.has(name) && /^(-e|--regexp)$/.test(before)) continue;
      if (/^\/[A-Za-z]$/.test(w.text)) {
        if (FILE_COMMANDS.has(name) && drive(w.text[1])) return w.text[1].toUpperCase() + ':\\';
        continue;
      }
      if (/^[a-z][a-z0-9+.-]+:\/\/[^\s"']*$/i.test(w.text) && !/^file:/i.test(w.text)) continue; // a web address
      const code = /\s|[()"'`;]/.test(w.text) && !(fs.existsSync(path.resolve(cwd, w.text.split(UNKNOWN)[0] || '.')) && !/\n/.test(w.text));
      const tries = [w.text];
      if (w.raw !== w.text && !w.quoted && /^([A-Za-z]:\\|\\\\|~\\|\.\.\\)/.test(w.raw)) tries.push(w.raw); // C:\x without quotes
      let m;
      if ((m = /^(?:--?[\w-]+|[A-Za-z_]\w*)[=:](.+)$/s.exec(w.text)) && !/^[A-Za-z]:/.test(w.text)) tries.push(m[1]);
      if ((m = /^(?:-[A-Za-z]|@)((?:[\\/~]|[A-Za-z]:|\.\.).*)$/s.exec(w.text))) tries.push(m[1]);
      for (const t of code ? tries.slice(1) : tries) {
        const b = bad(t, cwd, false);
        if (b) return b;
      }
      if (code && /^(["']?)([A-Za-z]:[\\/]|\/[A-Za-z]\/|~[\\/]|\.\.[\\/])/.test(w.text) && !/[\n;|]/.test(w.text)) {
        const b = bad(w.text, cwd, false); // one path with spaces in it
        if (b) return b;
      }
      if (code || w.text.includes('%') || w.text.includes(':')) {
        const b = scan(w.text, cwd, true);
        if (b) return b;
      }
      if (depth < 4 && SHELLS.has(name) && a >= 0 && (name === 'eval' || /^-\w*c$/.test(before))) {
        const b = command(w.text, cwd, depth + 1);
        if (b) return b;
      }
    }
    // Text given to a program that runs it, and scripts in the folder.
    const runs = INTERPRETERS.has(name);
    if (runs || piped) for (const t of docs) {
      const b = scan(t, cwd, true) || (SHELLS.has(name) && depth < 4 ? command(t, cwd, depth + 1) : null);
      if (b) return b;
    }
    const script = runs ? args.find((a) => !a.text.startsWith('-') && /\.(py|m?js|cjs|ts|sh|bash|ps1|bat|cmd|pl|rb|php)$/i.test(a.text)) : k < words.length && /[\\/]/.test(words[k].text) && !isProgram(words[k].text, cwd) ? words[k] : null;
    if (script && !script.text.includes(UNKNOWN)) {
      const f = path.resolve(cwd, script.text);
      try {
        if (fs.statSync(f).size < 1024 * 1024) {
          const t = fs.readFileSync(f, 'utf8');
          if (!t.includes('\0')) {
            const b = scan(t.replace(/(?:\.\.[\\/]+)+/g, (m) => (inside(path.resolve(path.dirname(f), m)) ? '' : m)), path.dirname(f), true);
            if (b) return `${b} (in ${script.text})`;
            const m = /\.(ps1|bat|cmd)$/i.test(f) && pcWide(t);
            if (m) return `!${m} (in ${script.text})`;
          }
        }
      } catch {}
    }
    // Commands kept in a file: npm run, make.
    if (/^(npm|npx|pnpm|yarn|bun|make)$/.test(name)) {
      const at = args.findIndex((a) => /^(--prefix|-C|--cwd|--dir)$/.test(a.text));
      const dir = at < 0 || !args[at + 1] ? cwd : path.resolve(cwd, args[at + 1].text);
      try {
        if (name === 'make') return scan(fs.readFileSync(path.join(dir, 'Makefile'), 'utf8'), dir, true);
        const { scripts } = JSON.parse(fs.readFileSync(path.join(dir, 'package.json'), 'utf8'));
        for (const s of depth < 4 ? Object.values(scripts || {}) : []) {
          const b = command(s, dir, depth + 1);
          if (b) return `${b} (in package.json)`;
        }
      } catch {}
    }
    return null;
  }

  // The first path outside the folder that a command names ("!name" for a program that isn't allowed), or null.
  function command(src, cwd = folder, depth = 0) {
    const out = [];
    read(String(src || ''), { cwd, vars: {} }, out);
    for (const c of out) {
      const b = check(c, depth);
      if (b) return b;
    }
    return null;
  }

  // The same for the tools that take a path themselves.
  function tool(name, input, cwd = folder) {
    if (name === 'Bash') return command(input.command, cwd);
    for (const p of [input.file_path, input.notebook_path, input.path]) if (typeof p === 'string' && p && bad(p, cwd, true)) return bad(p, cwd, true);
    if (typeof input.pattern === 'string' && name === 'Glob') {
      const p = input.pattern.split(/[*?[{]/)[0];
      if (/^([A-Za-z]:|[\\/~])|\.\./.test(p)) return bad(p, input.path || cwd, true);
    }
    return null;
  }
  // What to answer when a tool call isn't allowed, or null. It says what does work, so the model can go on.
  function refuse(name, input, cwd) {
    const b = tool(name, input || {}, cwd);
    if (!b) return null;
    if (b.startsWith('!!')) return `Not allowed here: "${b.slice(2)}" starts another assistant, without this session's limits.`;
    if (b.startsWith('!')) return `Not allowed here: "${b.slice(1)}" affects the whole computer or its saved passwords. This session may only work with the files in ${folder}.`;
    return `Not allowed here: ${b} is outside this session's folder. Only files in ${folder} can be read, changed or run. Use paths in this folder; ~ and $TEMP${temp ? ` (${temp})` : ''} also work and belong to this session (/tmp doesn't). Don't look for another way to that path.`;
  }
  return { command, tool, refuse };
}
