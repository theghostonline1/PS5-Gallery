// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 theghostonline
import { cancelled, check } from './errors.js';

/// Lets one transfer at a time through to the console: several at once are no faster over Wi-Fi.
/// Something the person is waiting to look at is urgent: longer jobs step aside for it and carry on afterwards.
export class Gate {
  #busy = false;
  #line = [];

  get urgentIsWaiting() { return this.#line.some((w) => w.urgent); }

  /// Resolves to a function that lets the next one through.
  /// `urgent` may be a function, for a wait whose importance can change.
  acquire({ urgent = false, signal } = {}) {
    check(signal);
    return new Promise((resolve, reject) => {
      const w = { get urgent() { return typeof urgent === 'function' ? urgent() : urgent; }, go: () => { signal?.removeEventListener('abort', w.stop); resolve(this.#ticket()); } };
      w.stop = () => { this.#line = this.#line.filter((x) => x !== w); reject(cancelled()); };
      signal?.addEventListener('abort', w.stop, { once: true });
      this.#line.push(w);
      this.#next();
    });
  }

  async run(options, f) {
    const release = await this.acquire(options);
    try { return await f(); } finally { release(); }
  }

  #ticket() {
    let done = false;
    return () => { if (!done) { done = true; this.#busy = false; this.#next(); } };
  }

  #next() {
    if (this.#busy || !this.#line.length) return;
    const i = Math.max(0, this.#line.findIndex((w) => w.urgent));
    this.#busy = true;
    this.#line.splice(i, 1)[0].go();
  }
}
