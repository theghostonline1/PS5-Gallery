// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 theghostonline
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import test from 'node:test';
import { library, luma, pick, probe, root, serve } from './help.mjs';
import { SMALL } from '../src/core/convert.js';

const video = (p) => p.streams.find((s) => s.codec_type === 'video');
function check(f, c, codec, hdr) {
  const p = probe(f), v = video(p);
  assert.equal(v.codec_name, codec);
  assert.ok(p.streams.some((s) => s.codec_name === 'aac'));
  assert.ok(Math.abs(p.format.duration - c.duration) < 0.3, p.format.duration);
  assert.equal(v.color_transfer, hdr ? 'smpte2084' : 'bt709');
  assert.equal(v.color_range, 'tv');
  assert.equal(new Date(p.format.tags.creation_time).getTime(), c.date);
  assert.equal(p.format.tags.title, c.game);
  const b = fs.readFileSync(f);
  assert.ok(b.indexOf('moov') < b.indexOf('mdat'), 'index at the front');
  return v;
}
test('a clip in HDR, converted while it arrives', async (t) => {
  const s = await serve(t), { lib } = library(t, s.address);
  await lib.refresh();
  const c = pick(lib, 'webm'), seen = [], f = await lib.file(c, 'hdr', { progress: (p) => seen.push(p.fraction) });
  const v = check(f, c, 'hevc', true);
  assert.deepEqual([v.width, v.height, v.pix_fmt, v.codec_tag_string], [1920, 1080, 'yuv420p10le', 'hvc1']);
  assert.deepEqual(seen, [...seen].sort((a, b) => a - b));
  const a = luma(path.join(root, c.path), 10), b = luma(f, 10);
  assert.ok(Math.abs(a.mean - b.mean) < 2 && Math.abs(a.low - b.low) < 3, `brightness ${JSON.stringify([a, b])}`);
  assert.equal(await lib.file(c, 'hdr'), f, 'made once');
});

test('a clip for everything, as the console would show it in SDR', async (t) => {
  const s = await serve(t), { lib } = library(t, s.address);
  await lib.refresh();
  const c = pick(lib, 'webm'), f = await lib.file(c, 'standard'), v = check(f, c, 'h264', false);
  assert.deepEqual([v.width, v.height, v.pix_fmt], [1920, 1080, 'yuv420p']);
  // The still of the same scene went through the other converter. Both must agree on how bright it is.
  const jpg = path.join(lib.store.work, 'still.jpg');
  fs.writeFileSync(jpg, await lib.pictures.photo(fs.readFileSync(path.join(root, 'user/av_contents/thumbnails', `${c.path.replace('/user/av_contents/', '')}.jxr`)), { format: 'standard', date: c.date, game: c.game }));
  const a = luma(f, 8), still = luma(jpg, 8);
  assert.ok(Math.abs((a.mean - 16) / 219 - still.mean / 255) < 0.05, `clip ${a.mean}, still ${still.mean}`);
});

test('a clip under 10 MB', async (t) => {
  const s = await serve(t), { lib } = library(t, s.address);
  await lib.refresh();
  const c = pick(lib, 'webm'), f = await lib.file(c, 'small');
  check(f, c, 'h264', false);
  assert.ok(fs.statSync(f).size <= SMALL);
  await assert.rejects(lib.file({ ...c, duration: 2000, key: 'long' }, 'small'), { code: 'toolong' });
});

test('an SDR clip only gets a new wrapper', async (t) => {
  const s = await serve(t, '--cut', '100000'), { lib } = library(t, s.address);
  await lib.refresh();
  const c = pick(lib, 'mp4'), f = await lib.file(c, 'hdr');
  assert.deepEqual([video(probe(f)).codec_name, video(probe(f)).color_range], ['h264', 'tv']);
  check(f, c, 'h264', false);
  assert.equal(lib.store.readyFile(c, 'standard'), f);
});
