// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 theghostonline
import { createHash, randomUUID } from 'node:crypto';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { DatabaseSync } from 'node:sqlite';
import { check } from './errors.js';
import { capturesRoot } from './network.js';

const database = '/system_data/priv/mms/av_content.db';
export const keyOf = (p) => createHash('sha256').update(p).digest('hex').slice(0, 20);
export const extOf = (p) => /\.([A-Za-z0-9]+)$/.exec(p)?.[1].toLowerCase() ?? '';

/// { path, key, kind, ext, hdr, titleID, game, date (ms), duration (s), size, width, height }
function capture(o) {
  const ext = extOf(o.path);
  return { ...o, key: keyOf(o.path), ext, kind: ext === 'webm' || ext === 'mp4' ? 'video' : 'photo', hdr: ext === 'jxr' || ext === 'webm' };
}
const usable = (p) => /\.(jxr|jpe?g|png|webm|mp4)$/i.test(p);

/// Where the console keeps its own small pictures, best first. SDR ones need no conversion.
export function thumbnailPaths(c) {
  const root = `${capturesRoot}/`;
  if (!c.path.startsWith(root)) return [];
  const rel = c.path.slice(root.length), stem = rel.replace(/\.[^.]+$/, '');
  if (c.ext === 'jxr') return [`${root}thumbnails/sdr/${stem}.jpg.jpg`, `${root}thumbnails/${rel}.jxr`];
  if (c.ext === 'webm') return [`${root}thumbnails/sdr/${rel}.jpg`, `${root}thumbnails/${rel}.jxr`];
  return [`${root}thumbnails/${rel}.jpeg`, `${root}thumbnails/${rel}.jpg`];
}

const two = (n) => String(n).padStart(2, '0');

/// What a shared file is called, without its extension: "Grand Theft Auto VI 2026-12-14 18.41.55".
export function niceName(c) {
  const d = new Date(c.date);
  return `${folderName(c.game)} ${d.getFullYear()}-${two(d.getMonth() + 1)}-${two(d.getDate())} ${two(d.getHours())}.${two(d.getMinutes())}.${two(d.getSeconds())}`;
}

/// A game's name as a file or folder name that Windows, Linux and phones all take.
export function folderName(game) {
  const s = game.replace(/[/\\:?%*|"<>\u0000-\u001f\u007f]/g, ' ').replace(/\s+/g, ' ').replace(/^[. ]+/, '').slice(0, 80).replace(/[. ]+$/, '');
  return !s ? 'PS5' : /^(con|prn|aux|nul|com\d|lpt\d)$/i.test(s) ? `${s} game` : s;
}

/// The console writes local time without a zone; it is taken as this computer's.
export function parseTime(s) {
  const m = /^(\d{4})-?(\d\d)-?(\d\d)[ T_]?(\d\d):?(\d\d):?(\d\d)/.exec(s ?? '');
  if (!m) return null;
  const t = new Date(+m[1], +m[2] - 1, +m[3], +m[4], +m[5], +m[6]).getTime();
  return Number.isNaN(t) ? null : t;
}
const timeInPath = (p) => parseTime(p.split('/').pop());

/// The console titles a capture "<game>_<yyyymmddhhmmss>", sometimes with a trailing "*".
export function gameName(title, titleID) {
  if (titleID === 'NPXS40087') return 'PS5 menus';
  return (title ?? '').replace(/_?\d{14}\*?$/, '').trim() || titleID || 'PS5';
}

const newestFirst = (l) => l.sort((a, b) => b.date - a.date || (a.path < b.path ? 1 : -1));

/// null when the bytes aren't a sound copy of the console's list. Only the path is a must: firmwares differ in the rest.
export function parseDatabase(data, dir = os.tmpdir()) {
  const file = path.join(dir, `ps5gallery-${randomUUID()}.db`);
  let db;
  try {
    // The console keeps a journal beside it that we don't have; as a rollback file the copy stands on its own.
    const own = Buffer.from(data);
    if (own.length < 512 || own.toString('latin1', 0, 15) !== 'SQLite format 3') return null;
    own[18] = own[19] = 1;
    fs.writeFileSync(file, own);
    db = new DatabaseSync(file, { readOnly: true });
    if (Object.values(db.prepare('PRAGMA quick_check(1)').get())[0] !== 'ok') return null;
    const has = new Set(db.prepare('PRAGMA table_info(tbl_PhotoVideo)').all().map((c) => c.name));
    if (!has.has('content_path')) return null;
    const col = (name, other = "''") => (has.has(name) ? name : other);
    const length = has.has('duration_ms') ? 'duration_ms / 1000.0' : col('duration', '0');
    const rows = db.prepare(`SELECT content_path p, ${col('appli_title_id')} t, ${col('title')} n, ${col('created_time')} c,
      ${length} d, ${col('size', '0')} s, ${col('width', '0')} w, ${col('height', '0')} h FROM tbl_PhotoVideo`).all();
    const out = [];
    for (const r of rows) {
      const p = String(r.p ?? '');
      if (!p.startsWith('/av_contents/') || !usable(p)) continue;
      const date = parseTime(r.c) ?? timeInPath(p);
      if (date === null) continue;
      out.push(capture({ path: `/user${p}`, titleID: r.t ?? '', game: gameName(r.n, r.t), date, duration: r.d ?? 0, size: r.s ?? 0, width: r.w ?? 0, height: r.h ?? 0 }));
    }
    return newestFirst(out);
  } catch { return null; } finally {
    try { db?.close(); } catch { /* it never opened */ }
    for (const f of [file, `${file}-journal`]) fs.rmSync(f, { force: true });
  }
}

/// Reads the console's own list of captures. If that can't be used, walks the folders instead (slower, no lengths).
export async function load(ftp, { known = [], signal, dir } = {}) {
  for (let attempt = 0; attempt < 2; attempt++) {
    check(signal);
    if (attempt) await new Promise((r) => setTimeout(r, 700));      // the console may have been writing to it
    try {
      const list = parseDatabase(await ftp.read(database), dir);
      if (list?.every((c) => c.size > 0)) return list;
      if (list?.length) return withSizes(ftp, list, signal);
      if (list) return list;
    } catch (e) { if (e.code === 'missing' || e.code === 'refused') break; throw e; }
  }
  return walk(ftp, known, signal);
}

/// A firmware whose list has no sizes: the folders have them.
async function withSizes(ftp, list, signal) {
  const sizes = new Map();
  for (const d of new Set(list.map((c) => path.posix.dirname(c.path)))) {
    check(signal);
    try { for (const f of await ftp.list(d)) sizes.set(`${d}/${f.name}`, f.size); } catch (e) { if (e.code !== 'missing') throw e; }
  }
  return list.filter((c) => sizes.get(c.path)).map((c) => ({ ...c, size: sizes.get(c.path) }));
}

async function walk(ftp, known, signal) {
  const old = new Map(known.map((c) => [c.path, c])), names = new Map(known.map((c) => [c.titleID, c.game])), out = [];
  const list = async (p) => { check(signal); try { return await ftp.list(p); } catch (e) { if (e.code === 'missing') return []; throw e; } };
  // photo/<app that took it>/<game>/<number>/<file>, but the depth is not relied on.
  const visit = async (dir, depth, id) => {
    for (const e of await list(dir)) {
      const p = `${dir}/${e.name}`;
      if (e.isDirectory) { if (depth < 6) await visit(p, depth + 1, /^[A-Z]{4}\d{5}$/.test(e.name) ? e.name : id); continue; }
      const date = timeInPath(p);
      if (!usable(p) || date === null || !e.size) continue;
      if (old.has(p)) { out.push(old.get(p)); continue; }
      if (!names.has(id)) names.set(id, await lookUpName(ftp, id));
      out.push(capture({ path: p, titleID: id, game: names.get(id), date, duration: 0, size: e.size, width: 0, height: 0 }));
    }
  };
  for (const type of ['photo', 'video']) await visit(`${capturesRoot}/${type}`, 0, '');
  return newestFirst(out);
}

async function lookUpName(ftp, id) {
  if (id === 'NPXS40087') return 'PS5 menus';
  try {
    const p = JSON.parse((await ftp.read(`/user/appmeta/${id}/param.json`, 4 << 20)).toString('utf8')).localizedParameters;
    const name = p?.[p.defaultLanguage]?.titleName;
    if (name) return name;
  } catch (e) { if (e.code && e.code !== 'missing' && e.code !== 'refused') throw e; }
  return id || 'PS5';
}
