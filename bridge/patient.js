'use strict';
// Asks a model server on this PC, without a time limit. Node's own fetch gives up when an answer
// doesn't begin within 5 minutes, or pauses that long; a request that waits in line behind a long
// reply takes longer. Like fetch otherwise: resolves to a Response, `signal` ends it.

const http = require('http');
const { Readable } = require('stream');

module.exports = function ask(url, { headers, body, signal } = {}) {
  return new Promise((resolve, reject) => {
    const fail = (e) => reject(signal && signal.aborted ? signal.reason : e);
    if (signal && signal.aborted) return fail();
    const req = http.request(url, { method: 'POST', agent: false, signal, headers: { ...headers, 'Content-Length': Buffer.byteLength(body) } }, (res) => {
      const h = new Headers();
      for (let i = 0; i < res.rawHeaders.length; i += 2) h.append(res.rawHeaders[i], res.rawHeaders[i + 1]);
      if ([204, 205, 304].includes(res.statusCode)) {
        res.resume();
        return resolve(new Response(null, { status: res.statusCode, headers: h }));
      }
      resolve(new Response(Readable.toWeb(res), { status: res.statusCode, headers: h }));
    });
    req.on('error', fail);
    req.end(body);
  });
};
