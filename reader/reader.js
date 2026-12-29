'use strict';
// Reads PDF, Word, Excel, PowerPoint and EPUB files as text, for a model that only takes text and
// pictures: files attached to a chat (bridge/documents.js), and the read_document tool Codepad sessions
// get (host/claude-remote.mjs). The work is done by read_document.py with MarkItDown, in the Python
// environment that setup.ps1 makes; without that, ready() is false and nothing offers it.
const { execFile } = require('child_process');
const fs = require('fs');
const path = require('path');

const PYTHON = path.join(__dirname, '.venv', ...(process.platform === 'win32' ? ['Scripts', 'python.exe'] : ['bin', 'python3']));
const KINDS = ['.pdf', '.docx', '.pptx', '.xlsx', '.xls', '.epub'];
const TIMEOUT = 90000;

const ready = () => fs.existsSync(PYTHON);
const isDocument = (name) => KINDS.includes(path.extname(String(name || '')).toLowerCase());

// One at a time: a file takes about 2 seconds and 150 MB of memory, a huge one much more.
let last = Promise.resolve();
function readDocument(file, ext = path.extname(file).toLowerCase()) {
  const next = last.then(() => run(file, ext));
  last = next.catch(() => {});
  return next;
}

function run(file, ext) {
  return new Promise((resolve, reject) => {
    const env = { SystemRoot: process.env.SystemRoot, TEMP: process.env.TEMP, TMP: process.env.TMP, TMPDIR: process.env.TMPDIR, PATH: '', PYTHONIOENCODING: 'utf-8' };
    for (const k of Object.keys(env)) if (env[k] === undefined) delete env[k];
    execFile(PYTHON, ['-I', path.join(__dirname, 'read_document.py'), file, ext], { env, timeout: TIMEOUT, killSignal: 'SIGKILL', maxBuffer: 256 * 1024 * 1024, windowsHide: true, encoding: 'utf8' }, (e, out) => {
      if (e && e.killed) return reject(new Error('it takes too long to read'));
      let r = null;
      try {
        r = JSON.parse(out);
      } catch {}
      if (!r || typeof r.text !== 'string') return reject(new Error((r && r.error) || 'the document reader stopped with an error'));
      resolve(r.text);
    });
  });
}

module.exports = { ready, isDocument, readDocument, KINDS };
