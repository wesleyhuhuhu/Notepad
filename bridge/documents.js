'use strict';
// What a chat's model gets of an attached file: text files (code, .txt, .html, .csv, …) as they are, PDF
// and Office files through the reader (../reader). Codepad sessions get the file itself instead.
const fs = require('fs');
const os = require('os');
const path = require('path');
const crypto = require('crypto');

let reader = { ready: () => false };
try {
  reader = require('../reader/reader.js');
} catch {}

const DOCUMENT = /\.(pdf|docx|pptx|xlsx|xls|epub)$/i;
const MAX_CHARS = 600000; // of all files in one message, in weigh()'s characters: roughly 150k to 200k tokens

// The length of a text the way the model sees it: a digit is often a token of its own, and so is a
// Chinese or Japanese character, while a token of ordinary text or code is 3 to 4 characters. Without
// this, a table of numbers takes up to three times the room it seems to.
const weightOf = (c) => ((c >= 48 && c <= 57) || c >= 0x2e80 ? 3.5 : 1);
function weigh(text) {
  let n = 0;
  for (let i = 0; i < text.length; i++) n += weightOf(text.charCodeAt(i));
  return Math.round(n);
}
// The beginning of a text that weighs no more than `room`.
function fit(text, room) {
  let i = 0;
  for (let n = 0; i < text.length; i++) if ((n += weightOf(text.charCodeAt(i))) > room) break;
  if (i > 0 && i < text.length && (text.charCodeAt(i - 1) & 0xfc00) === 0xd800) i--; // not half an emoji
  return text.slice(0, i);
}

// The text in a file, or null if it isn't text.
function plain(buf) {
  if (buf[0] === 0xff && buf[1] === 0xfe) return new TextDecoder('utf-16le').decode(buf);
  if (buf[0] === 0xfe && buf[1] === 0xff) return new TextDecoder('utf-16be').decode(buf);
  if (buf.includes(0)) return null;
  try {
    return new TextDecoder('utf-8', { fatal: true }).decode(buf);
  } catch {}
  // Older Windows files. Binary ones have control characters, too.
  for (const c of buf.subarray(0, 65536)) if (c < 32 && !(c >= 9 && c <= 13) && c !== 27) return null;
  return new TextDecoder('windows-1252').decode(buf);
}

// Throws with a reason that can be shown, about a file called `name`.
async function textOf(name, buf) {
  if (!DOCUMENT.test(name)) {
    const text = plain(buf);
    if (text === null) throw new Error(`"${name}" isn't text or a document the model can read (PDF, Word .docx, Excel, PowerPoint .pptx, EPUB).`);
    return text.replace(/\r\n/g, '\n');
  }
  if (!reader.ready()) throw new Error(`"${name}" can't be read: the document reader isn't set up on this PC (reader/setup.ps1).`);
  const file = path.join(os.tmpdir(), `llm-${crypto.randomBytes(8).toString('hex')}${path.extname(name).toLowerCase()}`);
  try {
    await fs.promises.writeFile(file, buf);
    return await reader.readDocument(file);
  } catch (e) {
    throw new Error(`"${name}" can't be read: ${e.message}.`);
  } finally {
    fs.promises.unlink(file).catch(() => {});
  }
}

module.exports = { textOf, weigh, fit, MAX_CHARS };
