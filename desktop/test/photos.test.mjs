// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 theghostonline
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import test from 'node:test';
import { library, pick, probe, root, serve } from './help.mjs';

const video = (p) => p.streams.find((s) => s.codec_type === 'video');
/// Segments of a JPEG by marker, up to the picture data.
function segments(b) {
  const out = [];
  for (let i = 2; b[i] === 0xff && b[i + 1] !== 0xda; i += 2 + b.readUInt16BE(i + 2)) out.push({ marker: b[i + 1], data: b.subarray(i + 4, i + 2 + b.readUInt16BE(i + 2)), at: i });
  return out;
}

test('photos: size, date, name, colours, and the bright second picture', async (t) => {
  const s = await serve(t), { lib } = library(t, s.address);
  await lib.refresh();
  for (const c of lib.captures.filter((x) => x.kind === 'photo').slice(0, 12)) {
    for (const format of ['hdr', 'standard', 'small']) {
      const f = await lib.file(c, format), b = fs.readFileSync(f), v = video(probe(f)), seg = segments(b);
      assert.deepEqual([v.width, v.height], [c.width, c.height]);
      const exif = seg.find((x) => x.data.subarray(0, 4).toString() === 'Exif');
      const two = (n) => String(n).padStart(2, '0'), d = new Date(c.date);
      assert.ok(exif.data.includes(`${d.getFullYear()}:${two(d.getMonth() + 1)}:${two(d.getDate())} ${two(d.getHours())}:${two(d.getMinutes())}`));
      const mpf = seg.find((x) => x.data.subarray(0, 4).toString('latin1') === 'MPF\0');
      if (format !== 'hdr') { assert.ok(!mpf); continue; }
      if (!mpf) continue;                                           // an SDR screenshot
      const base = mpf.at + 8, n = mpf.data.length, size = mpf.data.readUInt32BE(n - 28), second = mpf.data.readUInt32BE(n - 12), at = mpf.data.readUInt32BE(n - 8);
      assert.equal(size + second, b.length);
      assert.equal(base + at, size);
      assert.deepEqual([...b.subarray(size, size + 3)], [0xff, 0xd8, 0xff]);
      assert.ok(b.subarray(size).includes('hdrgm:GainMapMax') && seg.some((x) => x.data.includes(`Item:Length="${second}"`)));
      c.map = true;
    }
  }
  assert.ok(lib.captures.filter((c) => c.map).length >= 6);
  const plain = pick(lib, 'jpg');
  assert.ok(fs.readFileSync(await lib.file(plain, 'hdr')).equals(fs.readFileSync(path.join(root, plain.path))));
});
