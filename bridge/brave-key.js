'use strict';
// Saves the key for Brave's search, which finds Reddit threads (reddit.js):
//   node bridge/brave-key.js [path of config.json]
// It asks for the key without showing it, tries it with one search, and only then puts it in
// config.json. Nothing else in that file changes. The bridge reads it at its next start.

const fs = require('fs');
const path = require('path');

const file = path.resolve(process.argv[2] || path.join(__dirname, 'config.json'));

// Typed or pasted; shows a * for each character.
function ask(question) {
  process.stdout.write(question);
  return new Promise((resolve) => {
    const { stdin } = process;
    let text = '';
    if (stdin.isTTY) stdin.setRawMode(true);
    stdin.setEncoding('utf8');
    const done = () => {
      if (stdin.isTTY) stdin.setRawMode(false);
      stdin.pause();
      process.stdout.write('\n');
      resolve(text.replace(/\x1b\[20[01]~/g, '').trim()); // some terminals mark a paste
    };
    stdin.on('data', (chunk) => {
      for (const c of chunk) {
        if (c === '\r' || c === '\n') return done();
        if (c === '\x03') process.exit(1); // Ctrl+C
        if (c === '\x7f' || c === '\b') {
          if (text) process.stdout.write('\b \b');
          text = text.slice(0, -1);
          continue;
        }
        text += c;
        process.stdout.write('*');
      }
    });
    stdin.on('end', done);
  });
}

// The file's text with the key in it, and everything else as it was.
function withKey(text, key) {
  const line = `"braveApiKey": ${JSON.stringify(key)}`;
  if (/"braveApiKey"\s*:\s*"(?:[^"\\]|\\.)*"/.test(text)) return text.replace(/"braveApiKey"\s*:\s*"(?:[^"\\]|\\.)*"/, () => line);
  return text.replace(/\{(\r?\n)?([ \t]*)/, (m, eol = '', indent) => `{${eol}${indent}${line},${eol || ' '}${indent}`);
}

async function main() {
  const text = fs.readFileSync(file, 'utf8');
  const before = JSON.parse(text);
  const key = await ask('Paste your Brave Search API key and press Enter: ');
  if (!/^[\x21-\x7e]{16,}$/.test(key)) throw new Error("That doesn't look like a key. Nothing was changed.");

  console.log('Trying it with one search...');
  const reddit = require('./reddit')({ redditTokens: 2048, ...before, braveApiKey: key });
  const { results } = await reddit.search({ query: 'best local LLM for coding' }).catch((e) => {
    throw new Error(`${e.message}. Nothing was changed.`);
  });
  console.log(results.length ? `It works: ${results.length} Reddit threads found.` : 'The key works, but this search found no Reddit threads.');

  const after = withKey(text, key);
  const { braveApiKey, ...rest } = JSON.parse(after);
  const { braveApiKey: old, ...was } = before;
  if (braveApiKey !== key || JSON.stringify(rest) !== JSON.stringify(was)) throw new Error("Couldn't add the key safely. Nothing was changed.");
  fs.writeFileSync(file + '.tmp', after);
  fs.renameSync(file + '.tmp', file);
  console.log('Saved. The bridge uses it from its next start.');
}

if (require.main === module)
  main().catch((e) => {
    console.log(e.message);
    process.exitCode = 1;
  });
module.exports = { withKey };
