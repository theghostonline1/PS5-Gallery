// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 theghostonline
import { Worker } from 'node:worker_threads';
import { GalleryError } from './errors.js';

/// Turns the console's JPEG XR screenshots into JPEGs, away from the window's own thread.
export class Pictures {
  #worker = null; #waiting = new Map(); #last = 0;

  #ask(op, data, options) {
    if (!this.#worker) {
      const w = this.#worker = new Worker(new URL('./pictures-worker.js', import.meta.url));
      w.unref();
      w.on('message', ({ id, out, error }) => this.#answer(id, out, error));
      const lost = () => { if (this.#worker === w) this.#worker = null; for (const id of [...this.#waiting.keys()]) this.#answer(id, null, 'stopped'); };
      w.on('error', lost);
      w.on('exit', lost);
    }
    return new Promise((resolve, reject) => {
      const id = ++this.#last;
      this.#waiting.set(id, { resolve, reject, what: op === 'thumb' ? 'the thumbnail' : 'the screenshot' });
      this.#worker.ref();
      this.#worker.postMessage({ id, op, data, options });
    });
  }

  #answer(id, out, error) {
    const w = this.#waiting.get(id);
    this.#waiting.delete(id);
    if (!this.#waiting.size) this.#worker?.unref();
    if (out) w?.resolve(Buffer.from(out.buffer, out.byteOffset, out.byteLength)); else w?.reject(new GalleryError('unreadable', w.what));
  }

  static isJXR(data) { return data.length > 64 && data[0] === 0x49 && data[1] === 0x49 && data[2] === 0xbc; }
  photo(data, { format, date, game }) { return this.#ask('photo', data, { format, date, game }); }
  thumb(data, width) { return this.#ask('thumb', data, { width }); }
  close() { this.#worker?.terminate(); }
}
