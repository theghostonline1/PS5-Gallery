// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 theghostonline
import { EventEmitter } from 'node:events';
import fs from 'node:fs';
import path from 'node:path';
import { FTP } from './ftp.js';
import { Gate } from './gate.js';
import { Source } from './source.js';
import { Pictures } from './pictures.js';
import { Converter } from './convert.js';
import { GalleryError, cancelled, check } from './errors.js';
import { effective, fileExtension, freeName } from './store.js';
import { folderName, load, niceName, thumbnailPaths } from './catalogue.js';
import { findPS5 } from './network.js';

export const formats = ['hdr', 'standard', 'small', 'original'];

/// Everything the window shows and does, without the window.
/// Emits: state, batch, notice, thumb(key), saved(count).
export class Library extends EventEmitter {
  phase = 'searching'; why = ''; captures = []; batch = null;
  #byKey = new Map(); #sources = new Map(); #jobs = new Map(); #refreshing = null; #find; #settings; #thumbs; #seen = new Map(); #saving = false;

  /// `settings` = { address, format, folder, perGame, autoSave, autoSaveSince } and a save() of its own.
  constructor({ store, tool, settings, find = findPS5, shrink = null }) {
    super();
    this.store = store;
    this.gate = new Gate();
    this.pictures = new Pictures();
    this.converter = new Converter(tool);
    this.#settings = settings;
    this.#find = find;
    this.#thumbs = new Thumbnails(this, shrink);
    store.clearWork();
    this.#show(store.loadList());
  }

  get address() { return this.#settings.address; }
  get(key) { return this.#byKey.get(key); }
  #show(list) { this.captures = list; this.#byKey = new Map(list.map((c) => [c.key, c])); }
  #phase(p, why = '') { this.phase = p; this.why = why; this.emit('state'); }

  // The list

  refresh({ quiet = false } = {}) {
    this.#refreshing ??= this.#refresh(quiet).finally(() => { this.#refreshing = null; });
    return this.#refreshing;
  }

  async #refresh(quiet) {
    if (!quiet) this.#phase(this.address ? 'loading' : 'searching');
    const get = (a) => this.gate.run({ urgent: true }, async () => {
      const f = await FTP.open(a);
      try { return await load(f, { known: this.captures, dir: this.store.work }); } finally { f.close(); }
    });
    try {
      let at = this.address, list;
      if (at) try { list = await get(at); } catch (e) {
        // The router may have given it another address since last time.
        if (e.code !== 'unreachable' || quiet) throw e;
        const found = await this.#find();
        if (!found || (found.host === at.host && found.port === at.port)) throw e;
        list = await get(at = found);
      } else {
        at = await this.#find();
        if (!at) throw new GalleryError('notfound');
        list = await get(at);
      }
      this.#settings.address = at;
      this.#settings.save();
      this.#show(list);
      this.store.saveList(list);
      this.#phase('online');
      this.#thumbs.start();
      await this.#autoSave();
    } catch (e) {
      this.#thumbs.stop();
      this.#phase('offline', e.message);
    }
  }

  async use(address) {
    await this.#refreshing?.catch(() => {});
    this.#settings.address = address;
    this.#settings.save();
    return this.refresh();
  }

  // Getting files

  /// Resolves to the small picture's file, or null when there is none to be had.
  thumbnail(key, signal) { const c = this.get(key); return c ? this.#thumbs.want(c, signal) : Promise.resolve(null); }

  /// Hold on to a capture's bytes; let go with release().
  source(c) {
    let s = this.#sources.get(c.path);
    if (!s) this.#sources.set(c.path, s = { users: 0, source: new Source({ capture: c, store: this.store, gate: this.gate, address: () => this.address }) });
    s.users++;
    return s.source;
  }
  release(source) {
    const s = this.#sources.get(source.capture.path);
    if (s?.source !== source || --s.users > 0) return;
    this.#sources.delete(source.capture.path);
    this.#closing = this.#closing.then(() => source.close());
  }
  #closing = Promise.resolve();

  /// One finished file. Whoever asks for the same one shares the work; it stops when the last of them gives up.
  async file(c, format, { signal, progress = () => {}, urgent = false } = {}) {
    check(signal);
    await this.#closing;                                    // a file that is being put away can't be opened again yet
    const f = effective(format, c), done = this.store.readyFile(c, f);
    if (done) return done;
    const key = `${c.path}|${f}`;
    let j = this.#jobs.get(key);
    if (!j) {
      const stop = new AbortController();
      j = { users: 0, stop, listeners: new Set(), urgent };
      j.done = this.#make(c, f, stop.signal, (p) => j.listeners.forEach((l) => l(p)), () => j.urgent).finally(() => { if (this.#jobs.get(key) === j) this.#jobs.delete(key); });
      j.done.catch(() => {});
      this.#jobs.set(key, j);
    }
    j.users++;
    j.listeners.add(progress);
    let quit;
    try {
      return await Promise.race([j.done, new Promise((_, no) => { quit = () => no(cancelled()); signal?.addEventListener('abort', quit, { once: true }); })]);
    } finally {
      signal?.removeEventListener('abort', quit);
      j.listeners.delete(progress);
      if (--j.users <= 0) { j.stop.abort(); if (this.#jobs.get(key) === j) this.#jobs.delete(key); }
    }
  }

  async #make(c, format, signal, progress, urgent) {
    const src = this.source(c), dir = this.store.newWork(), options = { signal, urgent: urgent() };
    let made = 0;
    const heavy = c.ext === 'webm' && format !== 'original' || c.kind === 'video' && format === 'small';
    const tick = setInterval(() => progress({ fraction: Math.min(0.99, heavy ? (src.fraction + made) / 2 : src.fraction), bytesPerSecond: src.bytesPerSecond }), 100);
    try {
      this.store.needSpace(c.size * (c.kind === 'video' ? 2 : 1));
      const out = path.join(dir, 'out');
      if (format === 'original') return this.store.adopt(await src.complete(options), c, format, { copy: true });
      if (c.kind === 'photo') {
        const data = await fs.promises.readFile(await src.complete(options));
        if (Pictures.isJXR(data)) await fs.promises.writeFile(out, await this.pictures.photo(data, { format, date: c.date, game: c.game }));
        else await fs.promises.writeFile(out, data);
        check(signal);
        return this.store.adopt(out, c, format);
      }
      const say = (f) => { made = f; };
      if (c.ext === 'mp4' && format !== 'small') await this.converter.rewrap(await src.complete(options), c, dir, signal);
      else if (c.ext === 'mp4' || format === 'small' || src.whole) {
        const input = await src.complete(options);
        await this.converter.convert({ input, info: await this.converter.inspect(input), capture: c, format, dir, signal, progress: say });
      } else {
        // The front of a WebM says all there is to know, so it can be converted while it arrives.
        const head = path.join(dir, 'head.webm');
        await fs.promises.writeFile(head, await src.read(0, 1 << 20, options));
        const info = await this.converter.inspect(head);
        await this.converter.convert({ feed: src.stream(options), info, capture: c, format, dir, signal, progress: say });
      }
      check(signal);
      return this.store.adopt(path.join(dir, 'out.mp4'), c, format);
    } finally {
      clearInterval(tick);
      this.release(src);
      this.store.drop(dir);
    }
  }

  // Share, save, copy: several files, one after the other

  /// Resolves to the files and the captures they came from, or null when it was called off or came to nothing. Trouble is told through `notice`.
  async gather(purpose, keys, format = this.#settings.format) {
    const items = keys.map((k) => this.get(k)).filter(Boolean);
    if (!items.length || this.batch) return null;
    const total = items.reduce((n, c) => n + c.size, 0) || 1, stop = new AbortController(), files = [], done = [], failed = [];
    const b = this.batch = { purpose, count: items.length, index: 0, fraction: 0, bytesPerSecond: 0, left: total, stop };
    this.emit('batch');
    let before = 0;
    for (const [i, c] of items.entries()) {
      b.index = i;
      const progress = ({ fraction, bytesPerSecond }) => {
        b.fraction = (before + fraction * c.size) / total;
        b.bytesPerSecond = bytesPerSecond;
        b.left = total * (1 - b.fraction);
        this.emit('batch');
      };
      try { files.push(await this.file(c, format, { signal: stop.signal, progress })); done.push(c); } catch (e) {
        if (stop.signal.aborted) break;
        failed.push(e.message ?? String(e));
      }
      before += c.size;
    }
    if (this.batch === b) this.batch = null;
    this.emit('batch');
    if (stop.signal.aborted) return null;
    if (failed.length) this.emit('notice', { text: files.length ? `${failed.length} of ${items.length} didn't come across. ${failed[0]}` : failed[0], problem: true });
    setImmediate(() => { try { this.store.trim(); } catch { /* next time */ } });
    return files.length ? { files, items: done, clean: !failed.length } : null;
  }

  cancel() { const b = this.batch; this.batch = null; b?.stop.abort(); this.emit('batch'); }

  /// Copies finished files to the folder from the settings. Returns where they went.
  async save(files, items = []) {
    const out = [];
    for (const [i, f] of files.entries()) {
      const dir = this.#folderFor(items[i]);
      await fs.promises.mkdir(dir, { recursive: true });
      const to = freeName(dir, path.basename(f));
      await fs.promises.copyFile(f, to, fs.constants.COPYFILE_EXCL);
      out.push(to);
    }
    return out;
  }
  #folderFor(c) { return this.#settings.perGame && c ? path.join(this.#settings.folder, folderName(c.game)) : this.#settings.folder; }

  // New captures, saved by themselves

  /// Only what was taken after it was switched on, and only once a file has stopped growing.
  async #autoSave() {
    const s = this.#settings;
    if (!s.autoSave || this.#saving) return;
    const fresh = this.captures.filter((c) => c.date > (s.autoSaveSince ?? Infinity) && !s.autoSaved?.includes(c.key));
    const steady = fresh.filter((c) => this.#seen.get(c.key) === c.size);
    this.#seen = new Map(fresh.map((c) => [c.key, c.size]));
    if (fresh.length > steady.length) this.emit('soon');
    if (!steady.length) return;
    this.#saving = true;
    let n = 0;
    try {
      for (const c of steady.reverse()) {
        if (!s.autoSave) break;
        const name = `${niceName(c)}.${fileExtension(c, s.format)}`;
        if (!fs.existsSync(path.join(this.#folderFor(c), name))) { await this.save([await this.file(c, s.format)], [c]); n++; }
        s.autoSaved = [...(s.autoSaved ?? []), c.key].slice(-500);
        s.save();
      }
    } catch (e) {
      if (!['dropped', 'unreachable', 'cancelled'].includes(e.code)) this.emit('notice', { text: `New captures aren't being saved. ${e.message}`, problem: true });
    } finally { this.#saving = false; if (n) this.emit('saved', n); }
  }

  async close() {
    this.cancel();
    this.#thumbs.stop();
    for (const j of this.#jobs.values()) j.stop.abort();
    for (const s of this.#sources.values()) await s.source.close();
    await this.#closing;
    this.pictures.close();
    this.store.clearWork();
  }
}

/// Fills the thumbnail folder from the console, one picture at a time: what is on screen first, then the rest.
class Thumbnails {
  #lib; #shrink; #wanted = []; #rest = []; #none = new Set(); #on = false; #running = false;
  constructor(lib, shrink) { this.#lib = lib; this.#shrink = shrink; }

  start() {
    this.#on = true;
    this.#none.clear();
    this.#rest = this.#lib.captures.filter((c) => !fs.existsSync(this.#lib.store.thumbnail(c)));
    this.#run();
  }
  /// The console went away. Whoever is waiting is told so, and asks again when it is back.
  stop() { this.#on = false; this.#rest = []; for (const w of this.#wanted.splice(0)) w.done(null); }

  want(c, signal) {
    const file = this.#lib.store.thumbnail(c);
    if (fs.existsSync(file)) return Promise.resolve(file);
    if (!this.#on || this.#none.has(c.key)) return Promise.resolve(null);
    return new Promise((done) => {
      const w = { c, done };
      signal?.addEventListener('abort', () => { this.#wanted = this.#wanted.filter((x) => x !== w); done(null); }, { once: true });
      this.#wanted.push(w);
      this.#run();
    });
  }

  async #run() {
    if (this.#running) return;
    this.#running = true;
    let ftp = null;
    try {
      while (this.#on && (this.#wanted.length || this.#rest.length)) {
        const c = this.#wanted.at(-1)?.c ?? this.#rest.shift(), file = this.#lib.store.thumbnail(c);
        let ok = fs.existsSync(file);
        if (!ok && !this.#none.has(c.key)) try {
          const raw = await this.#lib.gate.run({ urgent: false }, async () => {
            if (!ftp || ftp.closed) ftp = await FTP.open(this.#lib.address);
            for (const p of thumbnailPaths(c)) try { return await ftp.read(p, 8 << 20); } catch (e) { if (e.code !== 'missing') throw e; }
            throw new GalleryError('missing');
          });
          const small = Pictures.isJXR(raw) ? await this.#lib.pictures.thumb(raw, 600) : await (this.#shrink?.(raw, 600) ?? raw);
          fs.writeFileSync(`${file}.new`, small);
          fs.renameSync(`${file}.new`, file);
          ok = true;
          this.#lib.emit('thumb', c.key);
        } catch (e) {
          if (!['missing', 'unreadable', 'refused'].includes(e.code)) { this.stop(); break; }      // don't knock on the door for every picture
          this.#none.add(c.key);
        }
        const mine = this.#wanted.filter((w) => w.c.key === c.key);
        this.#wanted = this.#wanted.filter((w) => w.c.key !== c.key);
        for (const w of mine) w.done(ok ? file : null);
      }
    } finally { ftp?.close(); this.#running = false; }
  }
}
