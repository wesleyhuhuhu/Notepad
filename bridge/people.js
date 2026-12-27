// people.js - what each person may reach on this PC.
//
//   full  everything the owner can: every project, every connected computer. Commands that touch
//         files outside the session's folder ask for approval first.
//   own   Codepad on this PC, only in projects this person made. Files outside the session's folder
//         are refused, not asked about (host/folder-guard.mjs). They don't see other projects or
//         computers, and have general notes, a home folder and a temp folder of their own.
//   off   ordinary chats only.
//
// The owner and admins have "full". Anyone else in config.json has "own" until the owner picks
// something else (website: Settings, Codepad access).
//
// People can also sign in with just a name (signIn), on a browser that has opened the owner's invite
// link. The first to use a name has it: typing it again only works on a browser that has been that
// person, or with their token (linkOf). Anyone else reads that it's in use, as with the names in
// config.json. There is no password, so they can't have "full". They have "own" until the owner picks
// something else, or "off" when new people don't get Codepad. "blocked" keeps a name from signing in.
//
// Kept in bridge/people.json: access, the projects each person made, and the people with just a name.
const fs = require('fs');
const path = require('path');
const crypto = require('crypto');

const LEVELS = ['full', 'own', 'off'];
const GUEST_LEVELS = ['own', 'off', 'blocked'];
const NAME = /^[\p{L}\p{N}][\p{L}\p{M}\p{N} ._'’-]{1,29}$/u;
const MAX_GUESTS = 50;
const NEW_PER_DAY = 20; // from one address
const TRIES = 30; // from one address in 15 minutes
const WRONG_EACH = 10; // wrong invite codes in an hour from one address,
const WRONG_ALL = 40; // and from everywhere together

module.exports = function createPeople({ file, keyFile, users, projectsRoot, log, httpError }) {
  let saved = {};
  try {
    saved = JSON.parse(fs.readFileSync(file, 'utf8'));
  } catch (e) {
    if (e.code !== 'ENOENT') {
      log(`${path.basename(file)} can't be read (${e.message}), so it starts empty; the old one is kept as ${path.basename(file)}.old`);
      try {
        fs.copyFileSync(file, file + '.old');
      } catch {}
    }
  }
  const save = () => {
    fs.writeFileSync(file + '.tmp', JSON.stringify(saved, null, 2));
    fs.renameSync(file + '.tmp', file);
  };
  const same = (a, b) => a.toLowerCase() === b.toLowerCase();

  // What tokens made here are signed with. Not the owner's access token: others get to see what's
  // signed, and could try guesses at it for as long as they like.
  let secret = '';
  try {
    secret = fs.readFileSync(keyFile, 'utf8').trim();
  } catch {}
  if (secret.length < 32) {
    secret = crypto.randomBytes(32).toString('base64url');
    fs.writeFileSync(keyFile, secret, { mode: 0o600 });
  }
  const sign = (what) => crypto.createHmac('sha256', secret).update(what).digest('base64url');

  // ---- people with just a name
  const addGuest = (id) => users.push({ id, name: saved[id].name, admin: false, guest: true, token: `name-${id}-${sign('name ' + id)}` });
  for (const id of Object.keys(saved)) if (/^n[0-9a-f]{12}$/.test(id) && saved[id] && typeof saved[id].name === 'string') addGuest(id);
  const newNames = () => saved.newNames !== false;
  function setNewNames(on) {
    saved.newNames = !!on;
    save();
    log(`New people can${on ? '' : "'t"} sign in with a name now`);
  }
  // Codepad for everyone with just a name whose access the owner hasn't picked. Returns who that is.
  const newCodepad = () => saved.newCodepad !== false;
  function setNewCodepad(on) {
    saved.newCodepad = !!on;
    save();
    log(`People with just a name ${on ? 'can' : "can't"} use Codepad now, unless set otherwise`);
    return users.filter((u) => u.guest && !saved[u.id].codepad).map((u) => u.id);
  }
  // The invite link's code. Without it nobody new gets in, and nobody can try names. Short, without
  // letters that look alike. 31^4 is only 923,521, so WRONG_EACH and WRONG_ALL keep it from being guessed:
  // trying them all would take years.
  const LETTERS = 'abcdefghjkmnpqrstuvwxyz23456789';
  const newInvite = () => Array.from({ length: 4 }, () => LETTERS[crypto.randomInt(LETTERS.length)]).join('');
  if (typeof saved.invite !== 'string' || !/^[a-z2-9]{4}$/.test(saved.invite)) {
    // The longer ones from the first day work until the link is replaced: they may have been sent already.
    saved.oldInvites = [saved.oldInvite, saved.invite].filter((s) => typeof s === 'string' && s.length >= 8);
    delete saved.oldInvite;
    saved.invite = newInvite();
    save();
  }
  const invite = () => saved.invite;
  function replaceInvite() {
    saved.invite = newInvite();
    delete saved.oldInvites;
    save();
    log('The invite link was replaced');
  }
  let wrong = []; // times of wrong codes, from any address
  function invited(code, r, now) {
    if (!code) return false;
    const hash = (s) => crypto.createHash('sha256').update(String(s)).digest();
    const is = (s) => crypto.timingSafeEqual(hash(code), hash(s));
    if ((saved.oldInvites || []).some(is)) return true;
    const lately = (times) => times.filter((t) => now - t < 3600000);
    r.wrong = lately(r.wrong);
    wrong = lately(wrong);
    // Past the limit the right code isn't confirmed either. Whoever is signed in doesn't notice.
    if (r.wrong.length >= WRONG_EACH || wrong.length >= WRONG_ALL) throw httpError(429, 'Too many wrong invite links were tried. Try again in an hour.');
    if (is(saved.invite)) return true;
    r.wrong.push(now);
    wrong.push(now);
    if (wrong.length === WRONG_ALL) log(`${WRONG_ALL} wrong invite links in an hour: nobody new can sign in for a while`);
    return false;
  }
  const recent = new Map(); // address -> { tries: [times], made: [times], wrong: [times] }
  // keys: the tokens this browser got before, from signing in with a name.
  function signIn(given, code, addr, keys) {
    const now = Date.now();
    const r = recent.get(addr) || { tries: [], made: [], wrong: [] };
    r.tries = [...r.tries.filter((t) => now - t < 15 * 60000), now].slice(-TRIES - 1);
    r.made = r.made.filter((t) => now - t < 24 * 3600000);
    recent.set(addr, r);
    if (recent.size > 5000) recent.delete(recent.keys().next().value);
    if (r.tries.length > TRIES) throw httpError(429, 'That was a lot of names. Try again in 15 minutes.');
    const name = String(given || '').slice(0, 200).normalize('NFKC').replace(/\s+/g, ' ').trim();
    if (!NAME.test(name)) throw httpError(400, 'Use 2 to 30 letters or numbers. Spaces, dots and dashes work too.');
    const known = users.find((u) => same(u.name.normalize('NFKC'), name));
    // "needsToken": whoever it belongs to can go on with their token.
    const inUse = () => ({ inUse: true, needsToken: true, name: known.name, error: `“${known.name}” is already in use. Try ${/\s/.test(known.name) ? 'a different name' : 'adding your last name'}.` });
    if (known && !known.guest) return inUse();
    const digest = (s) => crypto.createHash('sha256').update(String(s)).digest();
    if (known && Array.isArray(keys) && keys.slice(0, 10).some((k) => crypto.timingSafeEqual(digest(k), digest(known.token)))) {
      if (level(known) === 'blocked') throw httpError(403, `${known.name} can't sign in here anymore.`);
      return { token: known.token, name: known.name, isNew: false };
    }
    if (!invited(code, r, now)) return { needsInvite: true };
    if (known) return inUse();
    if (!newNames()) throw httpError(403, "New people can't sign in right now.");
    if (users.filter((u) => u.guest).length >= MAX_GUESTS || r.made.length >= NEW_PER_DAY) throw httpError(429, 'No new names can be added right now. Try again tomorrow.');
    r.made.push(now);
    const id = 'n' + crypto.randomBytes(6).toString('hex');
    saved[id] = { name, since: new Date(now).toISOString() };
    save();
    addGuest(id);
    log(`${name} signed in for the first time`);
    return { token: users[users.length - 1].token, name, isNew: true };
  }

  // What signs a browser in as this person: their sign-in link ends in it.
  function linkOf(id) {
    const u = users.find((x) => x.id === id);
    if (!u || !u.guest) throw httpError(404, 'There is no such person.');
    return u.token;
  }

  // By user or by user id. Someone who was removed from config.json has the least.
  function level(who) {
    const u = typeof who === 'string' ? users.find((x) => x.id === who) : who;
    if (!u) return 'off';
    if (u.id === 'owner' || u.admin) return 'full';
    const l = saved[u.id] && saved[u.id].codepad;
    if (u.guest) return GUEST_LEVELS.includes(l) ? l : newCodepad() ? 'own' : 'off';
    return LEVELS.includes(l) ? l : 'own';
  }
  const limited = (who) => level(who) !== 'full';
  const mayUse = (who, project) => !limited(who) || ((saved[typeof who === 'string' ? who : who.id] || {}).projects || []).some((p) => same(p, project));
  // Someone else's project looks like one that doesn't exist.
  function need(who, project) {
    if (project && !mayUse(who, project)) throw httpError(404, `Project "${project}" does not exist.`);
  }
  function made(who, project) {
    if (!limited(who)) return;
    const p = (saved[who.id] = saved[who.id] || {});
    p.projects = [...(p.projects || []).filter((x) => !same(x, project)), project];
    save();
  }
  function set(id, l) {
    const u = users.find((x) => x.id === id);
    if (!u) throw httpError(404, 'There is no such person.');
    const levels = u.guest ? GUEST_LEVELS : LEVELS;
    if (u.guest && l === 'full') throw httpError(400, `${u.name} signs in with just a name. Full access needs an access token.`);
    if (!levels.includes(l)) throw httpError(400, `Pick one of: ${levels.join(', ')}.`);
    if (u.id === 'owner' || u.admin) throw httpError(400, `${u.name} is an admin and always has full access.`);
    saved[id] = { ...saved[id], codepad: l };
    save();
    log(`${u.name}: Codepad access is now "${l}"`);
  }
  // Their own general notes and home folder. A name starting with "." is never a project.
  const place = (id) => path.join(projectsRoot, '.guests', id);

  // What a session's own requests to the bridge carry instead of someone's token: it only reaches the
  // model, and only while the session exists. Commands can print it, so it must be worth nothing else.
  const sessionToken = (id) => `session-${id}-${sign('session ' + id)}`;
  function sessionOf(token) {
    const m = /^session-([a-z0-9]+)-([\w-]{43})$/.exec(token);
    return m && crypto.timingSafeEqual(Buffer.from(m[2]), Buffer.from(sign('session ' + m[1]))) ? m[1] : null;
  }
  return { signIn, linkOf, invite, replaceInvite, newNames, setNewNames, newCodepad, setNewCodepad, level, limited, mayUse, need, made, set, place, sessionToken, sessionOf };
};
