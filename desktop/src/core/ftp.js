// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 theghostonline
import net from 'node:net';
import { GalleryError, cancelled } from './errors.js';

/// A read-only FTP client. It only ever sends LIST and RETR, so nothing on the console can change.
export class FTP {
  #control; #data = null; #buffer = ''; #lines = []; #waiter = null; #gone = null; #timeout; #host; #stop = null;

  static async open({ host, port }, { connectTimeout = 5000, timeout = 20000, signal } = {}) {
    const f = new FTP();
    f.#host = host;
    f.#timeout = timeout;
    f.#control = await connect(host, port, connectTimeout, signal);
    const c = f.#control;
    c.setEncoding('latin1');
    c.on('data', (d) => f.#take(d));
    c.on('error', () => f.#end());
    c.on('close', () => f.#end());
    if (signal) {
      f.#stop = () => f.close();
      signal.addEventListener('abort', f.#stop, { once: true });
      f.signal = signal;
    }
    try {
      if ((await f.#reply()).code !== 220) throw new GalleryError('refused', 'no greeting');
      let r = await f.#command('USER anonymous');
      if (r.code === 331) r = await f.#command('PASS ps5gallery');
      if (r.code !== 230 && r.code !== 202) throw new GalleryError('refused', r.text);
      await f.#command('TYPE I');
      return f;
    } catch (e) { f.close(); throw signal?.aborted ? cancelled() : e; }
  }

  get closed() { return this.#gone !== null || this.#control.destroyed; }

  close() {
    this.signal?.removeEventListener('abort', this.#stop);
    this.#data?.destroy();
    this.#control?.destroy();
    this.#end();
  }

  /// Lets go of a transfer half way. The console may still be sending; the next one should wait until it has noticed.
  async leave(patience = 700) {
    this.#data?.destroy();
    let timer;
    try { await Promise.race([this.#line(), new Promise((r) => { timer = setTimeout(r, patience); })]); } catch { /* it hung up first */ }
    clearTimeout(timer);
    this.close();
  }

  async list(path) {
    const parts = [];
    await this.retrieve(path, 0, (b) => { parts.push(b); }, 'LIST');
    return Buffer.concat(parts).toString('utf8').split(/\r?\n/).map(parseListLine).filter(Boolean);
  }

  async read(path, limit = 64 << 20) {
    const parts = [];
    let n = 0;
    await this.retrieve(path, 0, (b) => {
      n += b.length;
      if (n > limit) throw new GalleryError('unreadable', 'a file that is too large');
      parts.push(b);
    });
    return Buffer.concat(parts);
  }

  /// Hands over the file in order from `offset`. `take` may return a promise; the console waits for it.
  async retrieve(path, offset, take, verb = 'RETR') {
    const pasv = await this.#command('PASV');
    const port = pasv.code === 227 && passivePort(pasv.text);
    if (!port) throw new GalleryError('refused', pasv.text);
    // The address in the reply is ignored on purpose: it is the same machine we are already talking to.
    const d = this.#data = await connect(this.#host, port, 5000, this.signal);
    let failed = null, idle = false;
    d.on('error', () => { failed ??= new GalleryError('dropped'); });
    d.setTimeout(this.#timeout, () => { idle = true; d.destroy(); });
    try {
      if (offset > 0) {
        const r = await this.#command(`REST ${offset}`);
        if (r.code !== 350) throw new GalleryError('refused', r.text);
      }
      const start = await this.#command(`${verb} ${path}`);
      if (start.code === 550) throw new GalleryError('missing');
      if (![125, 150, 226].includes(start.code)) throw new GalleryError('refused', start.text);
      try { for await (const chunk of d) { const p = take(chunk); if (p) await p; } } catch (e) {
        if (e instanceof GalleryError || !failed && !idle && !this.signal?.aborted) throw e;
      }
      if (this.signal?.aborted) throw cancelled();
      if (failed || idle) throw new GalleryError('dropped');
      if (start.code !== 226) {
        const end = await this.#reply();
        if (end.code !== 226 && end.code !== 250) throw new GalleryError('dropped');
      }
    } finally { d.destroy(); this.#data = null; }
  }

  async #command(line) {
    if (/[\r\n]/.test(line)) throw new GalleryError('refused', 'bad name');
    if (this.closed) throw this.#over();
    this.#control.write(Buffer.from(`${line}\r\n`, 'utf8'));
    return this.#reply();
  }

  async #reply() {
    for (;;) {
      const line = await this.#line();
      // "211-Features" starts a longer answer; the line that ends it has a space after the code.
      const m = /^(\d{3})(?!-)\s?(.*)$/.exec(line);
      if (m) return { code: Number(m[1]), text: m[2] };
    }
  }

  #line() {
    if (this.#lines.length) return Promise.resolve(this.#lines.shift());
    if (this.closed) return Promise.reject(this.#over());
    return new Promise((resolve, reject) => {
      // Connected, but no answer to a request: asking again would only leave another request stuck on the console.
      const timer = setTimeout(() => { this.#waiter = null; reject(new GalleryError('stalled')); }, this.#timeout);
      this.#waiter = { resolve: (l) => { clearTimeout(timer); resolve(l); }, reject: (e) => { clearTimeout(timer); reject(e); } };
    });
  }

  #take(text) {
    this.#buffer += text;
    const parts = this.#buffer.split('\n');
    this.#buffer = parts.pop();
    if (this.#buffer.length > 65536) return this.#control.destroy();
    for (const p of parts) {
      const line = p.replace(/\r$/, '');
      if (this.#waiter) { const w = this.#waiter; this.#waiter = null; w.resolve(line); } else this.#lines.push(line);
    }
  }

  #over() { return this.signal?.aborted ? cancelled() : new GalleryError('dropped'); }

  #end() {
    this.#gone ??= true;
    const w = this.#waiter;
    this.#waiter = null;
    w?.reject(this.#over());
  }
}

export function parseListLine(line) {
  // -rw-rw-rw- 2 0 0 65536 Dec 26 23:22 name with spaces
  const m = /^([-dl])\S*\s+\S+\s+\S+\s+\S+\s+(\d+)\s+\S+\s+\S+\s+\S+ (.+)$/.exec(line);
  if (!m || m[3] === '.' || m[3] === '..') return null;
  return { name: m[3], isDirectory: m[1] === 'd', size: Number(m[2]) };
}

function passivePort(text) {
  const n = /\(([\d, ]+)\)/.exec(text)?.[1].split(',').map(Number);
  return n?.length === 6 && n[4] < 256 && n[5] < 256 ? n[4] * 256 + n[5] : 0;
}

export function connect(host, port, timeout, signal) {
  return new Promise((resolve, reject) => {
    if (signal?.aborted) return reject(cancelled());
    const s = net.connect({ host, port, family: 4, noDelay: true });
    const finish = (e) => {
      clearTimeout(timer);
      signal?.removeEventListener('abort', stop);
      s.removeListener('error', fail);
      if (!e) return resolve(s);
      s.on('error', () => {});
      s.destroy();
      reject(e);
    };
    const fail = () => finish(new GalleryError('unreachable', host));
    const stop = () => finish(cancelled());
    const timer = setTimeout(fail, timeout);
    signal?.addEventListener('abort', stop, { once: true });
    s.once('error', fail);
    s.once('connect', () => finish(null));
  });
}
