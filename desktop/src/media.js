// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 theghostonline
import fs from 'node:fs';
import path from 'node:path';
import { range, typeOf } from './core/phone.js';

const pages = { '/index.html': 'text/html', '/app.js': 'text/javascript', '/style.css': 'text/css', '/icon.png': 'image/png' };
const none = () => new Response(null, { status: 404 });

/// gallery://app/…            the window's own files
/// gallery://media/thumb/KEY  the small picture, once it has come from the console
/// gallery://media/photo/KEY  the finished JPEG
/// gallery://media/clip/KEY   the console's own file, playable while it is still arriving
export class Media {
  #open = null;
  constructor(library, ui) { this.library = library; this.ui = ui; }

  /// The capture on screen in large. Its clip keeps arriving until another takes its place, so it can be skipped through.
  view(key) {
    if (this.#open?.key === key) return;
    const old = this.#open, c = key && this.library.get(key);
    this.#open = c ? { key, stop: new AbortController(), source: c.kind === 'video' ? this.library.source(c) : null } : null;
    this.#open?.source?.keepComing(this.#open.stop.signal);
    old?.stop.abort();
    if (old?.source) this.library.release(old.source);
  }
  get arriving() { const s = this.#open?.source; return s ? { fraction: s.fraction, bytesPerSecond: s.bytesPerSecond } : null; }

  /// Whether the clip on screen says it's HDR10 (its header names the PQ curve).
  async hdrClip() {
    const v = this.#open;
    if (!v?.source) return false;
    try { return (await v.source.read(0, Math.min(4096, v.source.size), { signal: v.stop.signal })).includes(Buffer.from([0x55, 0xba, 0x81, 16])); } catch { return false; }
  }

  async answer(request) {
    const u = new URL(request.url), [, what, key] = u.pathname.split('/');
    try {
      if (u.host === 'app') return pages[u.pathname] ? new Response(await fs.promises.readFile(path.join(this.ui, u.pathname)), { headers: { 'Content-Type': pages[u.pathname], 'Cache-Control': 'no-store' } }) : none();
      if (u.host !== 'media') return none();
      if (what === 'thumb') return this.#whole(await this.library.thumbnail(key, request.signal), 'image/jpeg');
      if (what === 'photo') { const c = this.library.get(key); return c ? this.#whole(await this.library.file(c, 'hdr', { urgent: true, signal: request.signal })) : none(); }
      if (what === 'clip') return this.#clip(key, request);
    } catch (e) { return new Response(e.message, { status: e.code === 'missing' ? 404 : 502 }); }
    return none();
  }

  async #whole(file, type = typeOf(file ?? '')) {
    return file ? new Response(await fs.promises.readFile(file), { headers: { 'Content-Type': type, 'Cache-Control': 'no-store' } }) : none();
  }

  #clip(key, request) {
    const v = this.#open;
    if (v?.key !== key || !v.source) return none();
    const s = v.source, r = range(request.headers.get('range'), s.size), signal = AbortSignal.any([v.stop.signal, request.signal]);
    if (!r) return new Response(null, { status: 416, headers: { 'Content-Range': `bytes */${s.size}` } });
    let at = r.from;
    const body = new ReadableStream({
      async pull(c) {
        try {
          const b = await s.read(at, Math.min(1 << 18, r.to + 1 - at), { signal });
          at += b.length;
          c.enqueue(new Uint8Array(b.buffer, b.byteOffset, b.length));
          if (at > r.to) c.close();
        } catch (e) { c.error(e); }
      },
    }, { highWaterMark: 1 });
    const headers = { 'Content-Type': typeOf(s.file), 'Content-Length': String(r.to - r.from + 1), 'Accept-Ranges': 'bytes', 'Cache-Control': 'no-store' };
    if (r.part) headers['Content-Range'] = `bytes ${r.from}-${r.to}/${s.size}`;
    return new Response(body, { status: r.part ? 206 : 200, headers });
  }
}
