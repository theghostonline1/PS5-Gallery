// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 theghostonline
import { randomUUID } from 'node:crypto';
import fs from 'node:fs';
import path from 'node:path';
import { GalleryError } from './errors.js';
import { niceName } from './catalogue.js';

const list = (d) => { try { return fs.readdirSync(d); } catch { return []; } };
const remove = (p) => fs.rmSync(p, { recursive: true, force: true, maxRetries: 3, retryDelay: 100 });

/// SDR captures are the same file in both, so they are kept once.
export const effective = (format, c) => (format === 'hdr' && !c.hdr ? 'standard' : format);

export const fileExtension = (c, format) => (format === 'original' ? c.ext : c.kind === 'video' ? 'mp4' : c.ext === 'png' && format !== 'small' ? 'png' : 'jpg');

/// Files kept on this computer: thumbnails, captures that are ready to share, and the last list seen.
/// Everything in it can be thrown away; it is only ever a copy of what is on the PS5.
export class Store {
  constructor(root, limit = 4 * 2 ** 30) {
    this.root = root;
    this.limit = limit;
    this.thumbs = path.join(root, 'thumbs');
    this.ready = path.join(root, 'ready');
    this.originals = path.join(root, 'originals');
    this.work = path.join(root, 'work');
    for (const d of [this.thumbs, this.ready, this.originals, this.work]) fs.mkdirSync(d, { recursive: true });
  }

  saveList(l) {
    const f = path.join(this.root, 'list.json');
    fs.writeFileSync(`${f}.new`, JSON.stringify(l));
    fs.renameSync(`${f}.new`, f);
  }
  loadList() { try { const l = JSON.parse(fs.readFileSync(path.join(this.root, 'list.json'), 'utf8')); return Array.isArray(l) ? l : []; } catch { return []; } }

  thumbnail(c) { return path.join(this.thumbs, `${c.key}.jpg`); }
  /// The console's own file, once all of it is here.
  original(c) { return path.join(this.originals, `${c.key}.${c.ext}`); }

  #folder(c, format) { return path.join(this.ready, c.key, effective(format, c)); }

  readyFile(c, format) {
    const dir = this.#folder(c, format), name = list(dir)[0];
    if (!name) return null;
    try { const now = new Date(); fs.utimesSync(dir, now, now); } catch { /* only a note of when it was last used */ }
    return path.join(dir, name);
  }

  /// Moves a finished file into place under its shareable name.
  adopt(tmp, c, format, { copy = false } = {}) {
    const dir = this.#folder(c, format), to = path.join(dir, `${niceName(c)}.${fileExtension(c, format)}`);
    remove(dir);
    fs.mkdirSync(dir, { recursive: true });
    if (!copy) fs.renameSync(tmp, to); else try { fs.linkSync(tmp, to); } catch { fs.copyFileSync(tmp, to); }
    if (!copy) try { const d = new Date(c.date); fs.utimesSync(to, d, d); } catch { /* the date is a nicety */ }
    return to;
  }

  newWork() {
    const d = path.join(this.work, randomUUID());
    fs.mkdirSync(d);
    return d;
  }
  drop(p) { try { remove(p); } catch { /* still open somewhere; cleared at the next start */ } }

  /// Leftovers from a run that was cut short.
  clearWork() {
    for (const n of list(this.work)) this.drop(path.join(this.work, n));
    for (const n of list(this.originals)) if (n.endsWith('.part')) this.drop(path.join(this.originals, n));
  }

  /// Drops the longest-unused files once they pass the limit. Anything used in the last hour stays:
  /// a mail or a phone may still be reading it.
  trim(keep = 3600e3) {
    const all = [];
    for (const k of list(this.ready)) for (const f of list(path.join(this.ready, k))) {
      const dir = path.join(this.ready, k, f);
      let size = 0;
      for (const n of list(dir)) size += fs.statSync(path.join(dir, n)).size;
      all.push({ p: dir, used: fs.statSync(dir).mtimeMs, size, parent: path.dirname(dir) });
    }
    for (const n of list(this.originals)) if (!n.endsWith('.part')) {
      const p = path.join(this.originals, n), s = fs.statSync(p);
      all.push({ p, used: Math.max(s.mtimeMs, s.atimeMs), size: s.size });
    }
    let total = all.reduce((n, e) => n + e.size, 0);
    for (const e of all.sort((a, b) => a.used - b.used)) {
      if (total <= this.limit || Date.now() - e.used <= keep) continue;
      this.drop(e.p);
      total -= e.size;
      if (e.parent && !list(e.parent).length) this.drop(e.parent);
    }
  }

  needSpace(bytes) {
    const s = fs.statfsSync(this.root), need = bytes + 2 ** 30;
    if (s.bavail * s.bsize < need) throw new GalleryError('nospace', need);
  }
}

/// "Name.mp4", then "Name 2.mp4": never writes over something that is already there.
export function freeName(dir, name) {
  const { name: stem, ext } = path.parse(name);
  let p = path.join(dir, name);
  for (let n = 2; fs.existsSync(p); n++) p = path.join(dir, `${stem} ${n}${ext}`);
  return p;
}
