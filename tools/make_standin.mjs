#!/usr/bin/env node
// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 theghostonline
// tools/make_standin.mjs FOLDER : fills a folder with made-up captures, laid out as on a PS5, for fake_ps5.py to serve.
// Needs a C compiler (CC) and an ffmpeg with libvpx-vp9, libopus and libx264 (FFMPEG).
import { execFile, execFileSync } from 'node:child_process';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { DatabaseSync } from 'node:sqlite';
import { promisify } from 'node:util';

const root = path.resolve(process.argv[2]), repo = path.resolve(import.meta.dirname, '..'), tmp = fs.mkdtempSync(path.join(os.tmpdir(), 'standin-'));
const run = promisify(execFile), ffmpeg = process.env.FFMPEG ?? 'ffmpeg', av = path.join(root, 'user/av_contents');
const at = (...p) => { const f = path.join(...p); fs.mkdirSync(path.dirname(f), { recursive: true }); return f; };

const J = path.join(repo, 'Sources/CJXR/jxrlib'), maker = path.join(tmp, 'jxr_make');
const sources = fs.readdirSync(J, { recursive: true }).filter((f) => f.endsWith('.c') && !f.endsWith('_x86.c')).map((f) => path.join(J, f));
execFileSync(process.env.CC ?? 'cc', ['-O2', '-w', '-Wno-error=implicit-function-declaration', '-Wno-error=int-conversion', '-Wno-error=incompatible-pointer-types',
  '-fno-strict-aliasing', '-D__ANSI__', '-DDISABLE_PERF_MEASUREMENT', ...['', 'common/include', 'image/sys', 'jxrgluelib'].map((d) => `-I${path.join(J, d)}`),
  path.join(repo, 'tools/jxr_make.c'), ...sources, '-lm', '-o', maker], { stdio: ['ignore', 'ignore', 'inherit'] });

// Pictures: a sky with a sun, hills behind hills, and something each made-up game has of its own. Light is in nits.
const oetf = (n) => { const p = Math.max(0, n / 10000) ** 0.1593017578125; return ((0.8359375 + 18.8515625 * p) / (1 + 18.6875 * p)) ** 78.84375; };
const pq = Float32Array.from({ length: 65536 }, (_, i) => oetf((i / 65535) ** 3 * 4000));
const code = (n) => pq[Math.min(65535, Math.max(0, Math.round((n / 4000) ** (1 / 3) * 65535)))];
const hash = (n) => { const s = Math.sin(n * 127.1) * 43758.5453; return s - Math.floor(s); };
const noise = (x) => { const i = Math.floor(x), f = x - i, u = f * f * (3 - 2 * f); return hash(i) * (1 - u) + hash(i + 1) * u; };
const ridge = (x, s) => noise(x * 3 + s) * 0.55 + noise(x * 7 + s * 2) * 0.28 + noise(x * 19 + s * 3) * 0.12 + noise(x * 61 + s) * 0.05;

/// The PS5 says in the file that 8 of the 1088 lines are padding; ffmpeg can't write that, so it is put in afterwards.
/// The room comes out of the padding before it, which keeps every position in the index right.
function addCrop(file) {
  const b = fs.readFileSync(file), at = (hex, from = 0) => { const i = b.indexOf(Buffer.from(hex, 'hex'), from); if (i < 0) throw new Error(`no ${hex} in the clip`); return i; };
  const extra = Buffer.from('54aa810854b082078054ba820438', 'hex'), n = extra.length, voided = at('ec01000000'), tracks = at('1654ae6b', voided);
  const entry = at('ae', tracks + 4), v = b.indexOf(Buffer.from('b0820780ba820440', 'hex')) - 2;
  const grow = (i, bytes, by) => (bytes === 8 ? b.writeUInt32BE(b.readUInt32BE(i + 4) + by, i + 4) : b.writeUIntBE(b.readUIntBE(i, bytes) + by, i, bytes));
  grow(voided + 1, 8, -n);
  grow(tracks + 4, 2, n);
  grow(entry + 1, 8, n);
  grow(v + 1, 1, n);
  for (const id of ['53ab841549a96653ac81', '53ab841654ae6b53ac81']) { const i = at(id) + 10; b[i] -= n; }
  const end = v + 2 + b[v + 1] - 0x80 - n, gap = voided + 9;                       // where the new fields go, and where room is taken
  fs.writeFileSync(file, Buffer.concat([b.subarray(0, gap), b.subarray(gap + n, end), extra, b.subarray(end)]));
}

function scene(g, seed, w, h) {
  const out = new Float32Array(w * h * 3), sx = 0.2 + hash(seed) * 0.6, sy = 0.2 + hash(seed + 1) * 0.22, layers = 5, aspect = w / h;
  const tops = Array.from({ length: layers }, (_, l) => Float32Array.from({ length: w }, (_, x) => 0.42 + l * 0.115 - ridge(x / w + seed * 0.37 + l, seed + l * 9) * (0.3 - l * 0.035)));
  for (let y = 0; y < h; y++) for (let x = 0; x < w; x++) {
    const u = x / w, v = y / h, d = Math.hypot((u - sx) * aspect, v - sy);
    let l = layers - 1;
    while (l >= 0 && v < tops[l][x]) l--;
    const glow = Math.exp(-d * 4.5), i = (y * w + x) * 3;
    for (let c = 0; c < 3; c++) {
      let n = g.top[c] + (g.low[c] - g.top[c]) * Math.min(1, v * 1.9) + g.sun[c] * glow * 0.32;
      if (l < 0) { if (d < g.size) n = g.sun[c] * 4; else if (g.stars && hash(x * 0.913 + y * 71.7) > 0.9993) n = 260; } else {
        const near = (l + 1) / layers, depth = Math.min(1, (v - tops[l][x]) * 5);
        n = n * (1 - near) * 0.55 + g.land[c] * near * (1.05 - depth * 0.6) + g.sun[c] * glow * 0.1 * (1 - near);
        if (g.lights && hash(Math.floor(x / (w / 320)) * 3.7 + Math.floor(y / (h / 180)) * 17.3 + l) > 0.985 && depth > 0.03) n = g.lights[c];
      }
      out[i + c] = n;
    }
  }
  return out;
}

/// `times` 2 writes every pixel twice in both directions: a 4K file from a picture drawn at 1080p.
async function photo(px, w, h, hdr, file, times = 1) {
  const raw = path.join(tmp, `${path.basename(file)}.raw`), size = hdr ? 4 : 3, line = w * times * size, b = Buffer.alloc(line * h * times);
  for (let y = 0, i = 0; y < h; y++) {
    let o = y * times * line;
    for (let x = 0; x < w; x++, i += 3) for (let t = 0; t < times; t++, o += size) {
      if (hdr) b.writeUInt32LE(((Math.round(code(px[i]) * 1023) << 20) | (Math.round(code(px[i + 1]) * 1023) << 10) | Math.round(code(px[i + 2]) * 1023)) >>> 0, o);
      else for (let c = 0; c < 3; c++) b[o + c] = Math.min(255, (px[i + 2 - c] / 250) ** (1 / 2.2) * 255);
    }
    for (let t = 1; t < times; t++) b.copyWithin((y * times + t) * line, y * times * line, y * times * line + line);
  }
  fs.writeFileSync(raw, b);
  await run(maker, [String(w * times), String(h * times), hdr ? 'hdr' : 'sdr', raw, at(file)]);
  fs.rmSync(raw);
}
const shrink = (px, w, h, k) => { const o = new Float32Array((w / k) * (h / k) * 3); for (let y = 0; y < h / k; y++) for (let x = 0; x < w / k; x++) for (let c = 0; c < 3; c++) o[(y * (w / k) + x) * 3 + c] = px[(y * k * w + x * k) * 3 + c]; return o; };

const games = [
  { id: 'PPSA70001', name: 'Skyward Isles', top: [6, 22, 70], low: [70, 60, 62], sun: [255, 190, 110], land: [10, 26, 14], size: 0.045 },
  { id: 'PPSA70002', name: 'Neon Harbour™', top: [3, 3, 16], low: [44, 10, 58], sun: [210, 60, 190], land: [5, 5, 14], size: 0.07, stars: true, lights: [40, 330, 420] },
  { id: 'PPSA70003', name: 'Ember Wastes: Rift/Apart', top: [40, 16, 8], low: [120, 50, 16], sun: [255, 120, 40], land: [26, 9, 5], size: 0.06, lights: [600, 160, 20] },
  { id: 'CUSA70004', name: 'Frostline 4', top: [20, 34, 52], low: [110, 130, 150], sun: [230, 235, 250], land: [60, 80, 100], size: 0.03 },
  { id: 'NPXS40087', name: '', top: [2, 5, 20], low: [8, 24, 80], sun: [60, 110, 255], land: [3, 8, 30], size: 0.02, stars: true },
];
const rows = [], two = (n) => String(n).padStart(2, '0');
const stampOf = (d) => `${d.getFullYear()}${two(d.getMonth() + 1)}${two(d.getDate())}${two(d.getHours())}${two(d.getMinutes())}${two(d.getSeconds())}`;
const add = (type, g, i, daysAgo, ext) => {
  const d = new Date(Date.now() - daysAgo * 864e5 - i * 5230e3), s = stampOf(d), dir = `${type}/NPXS40087/${g.id}/${(i * 37 % 4096).toString(16).padStart(3, '0')}`;
  return { d, s, rel: `${dir}/${s.slice(0, 8)}_${s.slice(8)}_00${(100000 + i * 911) % 1000000}.${ext}`, g, type, ext };
};
const note = (e, w, h, ms) => {
  const f = path.join(av, e.rel), t = `${e.s.slice(0, 4)}-${e.s.slice(4, 6)}-${e.s.slice(6, 8)} ${e.s.slice(8, 10)}:${e.s.slice(10, 12)}:${e.s.slice(12)}`;
  rows.push([`/av_contents/${e.rel}`, e.type === 'photo' ? 1 : 2, e.g.id, `${e.g.name}${e.g.name && '_'}${e.s}${rows.length % 7 === 3 ? '*' : ''}`, t, ms, fs.statSync(f).size, w, h]);
};

// Photos: HDR and SDR JPEG XR, and one plain JPEG as the console writes with HDR off.
const jobs = [];
const W = 1920, H = 1080;
for (let i = 0; i < 14; i++) jobs.push(async () => {
  const g = games[i % 5], hdr = i !== 5 && i !== 9, e = add('photo', g, i, [0, 0, 0, 0, 1, 1, 1, 2, 2, 5, 5, 5, 5, 400][i], 'jxr'), px = scene(g, i * 3 + 1, W, H);
  await photo(px, W, H, hdr, path.join(av, e.rel), 2);
  await photo(shrink(px, W, H, 3), W / 3, H / 3, hdr, path.join(av, 'thumbnails', `${e.rel}.jxr`));
  note(e, W * 2, H * 2, 0);
});
jobs.push(async () => {
  const g = games[0], e = add('photo', g, 20, 6, 'jpg'), raw = path.join(tmp, 'plain.jxr.raw'), px = scene(g, 77, 1920, 1080), b = Buffer.alloc(1920 * 1080 * 3);
  for (let i = 0; i < b.length; i++) b[i] = Math.min(255, (px[i] / 250) ** (1 / 2.2) * 255);
  fs.writeFileSync(raw, b);
  const from = ['-v', 'error', '-y', '-f', 'rawvideo', '-pix_fmt', 'rgb24', '-s', '1920x1080', '-i', raw];
  await run(ffmpeg, [...from, '-q:v', '3', at(av, e.rel)]);
  await run(ffmpeg, [...from, '-vf', 'scale=440:248', at(av, 'thumbnails', `${e.rel}.jpeg`)]);
  note(e, 1920, 1080, 0);
});
// Clips: VP9 in PQ, padded to 1088 lines, and H.264 with its index at the end.
const clip = (i, days, g, seconds, hdr) => async () => {
  const e = add('video', g, i, days, hdr ? 'webm' : 'mp4'), w = 2240, h = 1088, px = scene(g, i * 5, w, h), raw = path.join(tmp, `clip${i}.raw`), out = at(av, e.rel);
  const b = Buffer.alloc(w * h * 6), v = new Uint16Array(b.buffer);
  for (let k = 0; k < w * h; k++) [1, 2, 0].forEach((c, plane) => { const n = px[k * 3 + c]; v[plane * w * h + k] = Math.round((hdr ? code(n) : Math.min(1, (n / 250) ** (1 / 2.2))) * 1023); });
  fs.writeFileSync(raw, b);
  const from = ['-v', 'error', '-y', '-f', 'rawvideo', '-pix_fmt', 'gbrp10le', '-s', `${w}x${h}`, '-framerate', '60000/1001', '-stream_loop', '-1', '-i', raw,
    '-f', 'lavfi', '-i', 'sine=frequency=330:beep_factor=4:sample_rate=48000', '-t', String(seconds), '-ac', '2'];
  const pan = `crop=1920:${hdr ? 1088 : 1080}:'(iw-ow)*t/${seconds}':0`;
  if (hdr) {
    await run(ffmpeg, [...from, '-vf', `${pan},scale=out_color_matrix=bt2020nc:out_range=tv,format=yuv420p10le,setparams=range=pc:color_primaries=bt2020:color_trc=smpte2084:colorspace=bt2020nc`,
      '-c:v', 'libvpx-vp9', '-profile:v', '2', '-b:v', '6M', '-deadline', 'realtime', '-cpu-used', '8', '-row-mt', '1', '-g', '60', '-c:a', 'libopus', '-b:a', '128k', '-cues_to_front', '1', '-reserve_index_space', '65536', out]);
    // The console's own: the frames claim full range, the file says limited, and limited is what is in them.
    const f = fs.readFileSync(out), k = f.indexOf(Buffer.from([0x55, 0xb9, 0x81, 0x02]));
    if (k < 0) throw new Error('no range in the WebM header');
    f[k + 3] = 1;
    fs.writeFileSync(out, f);
    addCrop(out);
  } else await run(ffmpeg, [...from, '-vf', `${pan},scale=out_color_matrix=bt709,format=yuv420p,setparams=range=tv:color_primaries=bt709:color_trc=bt709:colorspace=bt709`, '-c:v', 'libx264', '-preset', 'veryfast', '-c:a', 'aac', out]);
  fs.rmSync(raw);
  if (hdr) await photo(shrink(px.subarray(0, w * 1080 * 3), w, 1080, 2), w / 2, 540, true, path.join(av, 'thumbnails', `${e.rel}.jxr`));
  else await run(ffmpeg, ['-v', 'error', '-y', '-i', out, '-frames:v', '1', '-vf', 'scale=440:248', at(av, 'thumbnails', `${e.rel}.jpeg`)]);
  note(e, 1920, 1080, seconds * 1000);
};
jobs.push(clip(30, 0, games[1], 6, true), clip(31, 1, games[2], 9, true), clip(32, 2, games[0], 4, true), clip(33, 2, games[3], 5, false));

const lanes = Math.min(4, os.availableParallelism());
await Promise.all(Array.from({ length: lanes }, async () => { for (let j; (j = jobs.shift());) await j(); }));

const file = at(root, 'system_data/priv/mms/av_content.db');
fs.rmSync(file, { force: true });
const db = new DatabaseSync(file);
db.exec(`CREATE TABLE tbl_PhotoVideo (mrid INTEGER PRIMARY KEY AUTOINCREMENT, content_path TEXT, content_type INTEGER, appli_title_id TEXT, title TEXT COLLATE NOCASE,
  created_time TEXT, duration_ms INTEGER, size INTEGER, width INTEGER, height INTEGER, attributes BLOB NOT NULL DEFAULT x'')`);
const put = db.prepare('INSERT INTO tbl_PhotoVideo (content_path, content_type, appli_title_id, title, created_time, duration_ms, size, width, height) VALUES (?,?,?,?,?,?,?,?,?)');
for (const r of rows.sort((a, b) => (a[4] < b[4] ? -1 : 1))) put.run(...r);
db.close();
for (const g of games) if (g.name) fs.writeFileSync(at(root, 'user/appmeta', g.id, 'param.json'), JSON.stringify({ localizedParameters: { defaultLanguage: 'en-US', 'en-US': { titleName: g.name } } }));
fs.rmSync(tmp, { recursive: true });
console.log(`${rows.length} captures in ${root}`);
