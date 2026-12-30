// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 theghostonline
import fs from 'node:fs';
import { FTP } from './ftp.js';
import { GalleryError, cancelled, check } from './errors.js';

export const BLOCK = 1 << 20;
const AHEAD = 1;                       // blocks: closer than this it is quicker to wait than to ask again
class StepAside extends Error {}

/// One of the console's files, arriving. Anyone can read any part of it at any time: what is needed first is fetched first,
/// so a clip plays and skips before it is all here, and nothing is fetched twice.
export class Source {
  #handle = null; #have; #needs = new Set(); #running = false; #left; #bytes = 0; #ms = 0; #since = 0;

  /// `address` is a function: the console may move while this waits.
  constructor({ capture, store, gate, address }) {
    Object.assign(this, { capture, store, gate, address });
    this.size = capture.size;
    this.file = store.original(capture);
    this.whole = fs.existsSync(this.file) && fs.statSync(this.file).size === this.size;
    /// Where it is right now. It gets its final name when everybody has let go of it: Windows won't rename an open file.
    this.path = this.whole ? this.file : `${this.file}.part`;
    this.#have = new Uint8Array(Math.ceil(this.size / BLOCK)).fill(this.whole ? 1 : 0);
    this.#left = this.whole ? 0 : this.#have.length;
  }

  get fraction() { return this.#have.length ? 1 - this.#left / this.#have.length : 1; }
  get bytesPerSecond() {
    const ms = this.#ms + (this.#since && Date.now() - this.#since);
    return this.whole || ms < 200 ? 0 : (this.#bytes / ms) * 1000;
  }

  /// Resolves once everything is on this computer, with the file's path.
  async complete({ signal, urgent = false } = {}) {
    if (!this.whole) await this.#wait({ from: 0, to: this.#have.length, urgent }, signal);
    return this.path;
  }

  /// Keeps the rest coming in the background until `signal` says otherwise.
  keepComing(signal) { this.complete({ signal, urgent: true }).catch(() => {}); }

  /// Up to `length` bytes from `offset`: whatever is there once the first byte is.
  async read(offset, length, { signal, urgent = true } = {}) {
    if (offset >= this.size) return Buffer.alloc(0);
    const from = Math.floor(offset / BLOCK);
    if (!this.#have[from]) await this.#wait({ from, to: from + 1, urgent }, signal);
    check(signal);
    let to = from + 1;
    while (to < this.#have.length && this.#have[to] && to * BLOCK < offset + length) to++;
    const n = Math.min(length, Math.min(to * BLOCK, this.size) - offset), b = Buffer.allocUnsafe(n);
    const { bytesRead } = await (await this.#open()).read(b, 0, n, offset);
    if (bytesRead !== n) throw new GalleryError('unreadable', 'the file');
    return b;
  }

  /// Everything in order, for a converter that takes it as it comes.
  async *stream({ signal, urgent = false } = {}) {
    for (let at = 0; at < this.size;) {
      const b = await this.read(at, BLOCK, { signal, urgent });
      at += b.length;
      yield b;
    }
  }

  async close() {
    for (const n of [...this.#needs]) n.fail(cancelled());
    const h = await this.#handle?.catch(() => null);
    this.#handle = null;
    await h?.close().catch(() => {});
    if (!this.whole) this.store.drop(this.path); else if (this.path !== this.file) {
      try { await fs.promises.rename(this.path, this.file); this.path = this.file; } catch { /* it is fetched again next time */ }
    }
  }

  #open() { return (this.#handle ??= fs.promises.open(this.path, this.whole ? 'r' : 'w+')); }

  #missing(from, to) { for (let i = from; i < to; i++) if (!this.#have[i]) return i; return -1; }

  #wait(need, signal) {
    check(signal);
    return new Promise((resolve, reject) => {
      const end = (f, v) => { this.#needs.delete(need); signal?.removeEventListener('abort', stop); f(v); };
      const stop = () => end(reject, cancelled());
      need.done = () => end(resolve);
      need.fail = (e) => end(reject, e);
      signal?.addEventListener('abort', stop, { once: true });
      this.#needs.add(need);
      this.#run();
    });
  }

  /// A reader stuck on one block comes before somebody who wants the whole file.
  #next() {
    let best = null;
    for (const n of this.#needs) {
      const at = this.#missing(n.from, n.to);
      if (at < 0) { n.done(); continue; }
      const rank = (n.to - n.from === 1 ? 2 : 0) + (n.urgent ? 1 : 0);
      if (!best || rank > best.rank) best = { at, rank, urgent: n.urgent };
    }
    return best;
  }

  async #run() {
    if (this.#running) return;
    this.#running = true;
    let tries = 0;
    try {
      for (let next; (next = this.#next());) {
        const before = this.#left;
        try { await this.#fetch(); tries = 0; } catch (e) {
          if (e instanceof StepAside) { tries = 0; continue; }
          const again = e.code === 'dropped' || e.code === 'unreachable';
          tries = this.#left < before ? 1 : tries + 1;
          if (!again || tries > 3) { for (const n of [...this.#needs]) n.fail(e); return; }
          await new Promise((r) => setTimeout(r, tries * 500));
        }
      }
    } finally {
      this.#running = false;
      if (this.#needs.size) this.#run();
    }
  }

  async #fetch() {
    const release = await this.gate.acquire({ urgent: () => [...this.#needs].some((n) => n.urgent) });
    const at = this.#next()?.at;                         // things may have changed while it stood in line
    if (at === undefined) return release();
    this.#since = Date.now();
    let ftp, index = at, filled = 0, block = Buffer.allocUnsafe(BLOCK);
    try {
      ftp = await FTP.open(this.address());
      const file = await this.#open();
      const lengthOf = (i) => Math.min(BLOCK, this.size - i * BLOCK);
      await ftp.retrieve(this.capture.path, at * BLOCK, async (chunk) => {
        this.#bytes += chunk.length;
        while (chunk.length) {
          const n = Math.min(chunk.length, lengthOf(index) - filled);
          if (n <= 0) throw new StepAside();              // the file has grown since it was listed
          chunk.copy(block, filled, 0, n);
          chunk = chunk.subarray(n);
          filled += n;
          if (filled < lengthOf(index)) continue;
          await file.write(block, 0, filled, index * BLOCK);
          this.#have[index] = 1;
          this.#left--;
          filled = 0;
          index++;
          if (!this.#left) this.whole = true;
          if (index >= this.#have.length || this.#have[index]) throw new StepAside();
          const next = this.#next();
          if (!next || (next.rank >= 2 && (next.at < index || next.at > index + AHEAD))) throw new StepAside();
          if (!next.urgent && this.gate.urgentIsWaiting) throw new StepAside();
        }
      });
      throw new GalleryError('dropped');                  // ended early without saying so
    } catch (e) {
      if (e instanceof StepAside) await ftp.leave();
      throw e;
    } finally {
      this.#ms += Date.now() - this.#since;
      this.#since = 0;
      ftp?.close();
      release();
    }
  }
}
