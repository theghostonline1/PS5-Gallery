// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 theghostonline
import { randomBytes } from 'node:crypto';
import fs from 'node:fs';
import http from 'node:http';
import path from 'node:path';

const types = { '.jpg': 'image/jpeg', '.jpeg': 'image/jpeg', '.png': 'image/png', '.mp4': 'video/mp4', '.webm': 'video/webm', '.jxr': 'image/jxr' };
export const typeOf = (f) => types[path.extname(f).toLowerCase()] ?? 'application/octet-stream';
const escape = (s) => s.replace(/[&<>"]/g, (c) => `&#${c.charCodeAt(0)};`);

/// Part of a file, as asked for in a Range header. Null when it can't be met.
export function range(header, size) {
  const m = /^bytes=(\d*)-(\d*)$/.exec(header ?? '');
  if (!m || (!m[1] && !m[2])) return { from: 0, to: size - 1, part: false };
  const from = m[1] ? +m[1] : Math.max(0, size - +m[2]), to = Math.min(m[1] && m[2] ? +m[2] : size - 1, size - 1);
  return from > to ? null : { from, to, part: true };
}

/// Shows a few files to a phone on the same network. The address holds a long random word, so only whoever sees the code can open it,
/// and nothing but these files is there.
export class Phone {
  #server; #secret = randomBytes(12).toString('base64url');
  seen = 0;

  async open(files, host) {
    this.files = files;
    this.#server = http.createServer((q, a) => this.#answer(q, a));
    await new Promise((ok, no) => this.#server.once('error', no).listen(0, '0.0.0.0', ok));
    return `http://${host}:${this.#server.address().port}/${this.#secret}/`;
  }
  close() { this.#server?.close(); this.#server?.closeAllConnections(); }

  #answer(q, a) {
    const url = new URL(q.url, 'http://x'), [, word, n] = url.pathname.split('/'), file = this.files[n];
    a.setHeader('Cache-Control', 'no-store');
    a.setHeader('X-Content-Type-Options', 'nosniff');
    a.setHeader('Referrer-Policy', 'no-referrer');
    if (word !== this.#secret || !['GET', 'HEAD'].includes(q.method) || (n && !file)) { a.statusCode = 404; return a.end(); }
    this.seen++;
    if (!n) {
      a.setHeader('Content-Type', 'text/html; charset=utf-8');
      return a.end(this.#page());
    }
    let size;
    try { size = fs.statSync(file).size; } catch { a.statusCode = 404; return a.end(); }
    const r = range(q.headers.range, size);
    if (!r) { a.statusCode = 416; a.setHeader('Content-Range', `bytes */${size}`); return a.end(); }
    if (r.part) { a.statusCode = 206; a.setHeader('Content-Range', `bytes ${r.from}-${r.to}/${size}`); }
    a.setHeader('Accept-Ranges', 'bytes');
    a.setHeader('Content-Type', typeOf(file));
    a.setHeader('Content-Length', r.to - r.from + 1);
    if (url.searchParams.has('save')) a.setHeader('Content-Disposition', `attachment; filename*=UTF-8''${encodeURIComponent(path.basename(file))}`);
    if (q.method === 'HEAD') return a.end();
    fs.createReadStream(file, { start: r.from, end: r.to }).on('error', () => a.destroy()).pipe(a);
  }

  #page() {
    const items = this.files.map((f, i) => {
      const t = typeOf(f), name = escape(path.basename(f));
      const show = t.startsWith('video/') ? `<video src="${i}" controls playsinline preload="metadata"></video>` : t === 'image/jxr' ? '' : `<img src="${i}" alt="${name}">`;
      return `<li>${show}<p>${name}</p><a href="${i}?save">Save</a></li>`;
    });
    return `<!doctype html><html lang="en"><meta charset="utf-8"><meta name="viewport" content="width=device-width"><title>PS5 Gallery</title>
<style>:root{color-scheme:light dark}body{margin:0 auto;max-width:640px;padding:16px;font:17px system-ui,sans-serif}ul{list-style:none;margin:0;padding:0}li{margin:0 0 28px}
img,video{display:block;width:100%;border-radius:10px;background:#0002}p{margin:10px 0;overflow-wrap:anywhere}a{display:block;padding:13px;border-radius:10px;background:#1769e0;color:#fff;text-align:center;text-decoration:none;font-weight:600}</style>
<ul>${items.join('')}</ul></html>`;
  }
}
