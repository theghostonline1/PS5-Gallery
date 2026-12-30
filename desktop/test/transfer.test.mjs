// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 theghostonline
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import test from 'node:test';
import { library, pick, root, serve } from './help.mjs';
import { load, parseDatabase } from '../src/core/catalogue.js';

const same = (f, c) => fs.readFileSync(f).equals(fs.readFileSync(path.join(root, c.path)));
const big = (lib) => lib.captures.filter((x) => x.ext === 'webm').sort((a, b) => b.size - a.size)[0];
const wait = (ms) => new Promise((r) => setTimeout(r, ms));
/// What was asked of the console, without the list and the thumbnails.
const asked = (s) => s.log.split('\n').filter((l) => l.startsWith('RETR') && !/\.db |thumbnails/.test(l)).map((l) => l.split(' ')).map(([, p, at]) => ({ p, at: Number(at) }));
/// A library that has the list but isn't busy with thumbnails.
async function quiet(t, s, settings) {
  const l = library(t, s.address, settings), list = parseDatabase(fs.readFileSync(path.join(root, 'system_data/priv/mms/av_content.db')));
  l.lib.store.saveList(list);
  const { Library } = await import('../src/core/library.js');
  await l.lib.close();
  const lib = new Library({ store: l.lib.store, tool: process.env.FFMPEG ?? 'ffmpeg', settings: l.settings, find: async () => null });
  lib.on('notice', (n) => l.notices.push(n));
  t.after(() => lib.close());
  return { ...l, lib };
}

test('the untouched file, with the connection dropping twice', async (t) => {
  const s = await serve(t, '--cut', '1500000', '--cuts', '2'), { lib } = await quiet(t, s), c = big(lib);
  const f = await lib.file(c, 'original');
  assert.ok(same(f, c));
  assert.equal(path.extname(f), '.webm');
  assert.ok(asked(s).length >= 3 && asked(s)[1].at > 0, 'it carries on where it was');
});

test('a player can jump ahead before the rest is here, and nothing comes twice', async (t) => {
  const s = await serve(t, '--rate', '3000000'), { lib } = await quiet(t, s), c = big(lib);
  const whole = fs.readFileSync(path.join(root, c.path)), src = lib.source(c), stop = new AbortController();
  src.keepComing(stop.signal);
  assert.ok((await src.read(0, 5000)).equals(whole.subarray(0, 5000)));
  const t0 = Date.now(), at = c.size - 70000;
  assert.ok((await src.read(at, 70000)).equals(whole.subarray(at)));
  assert.ok(Date.now() - t0 < 1500, `${Date.now() - t0} ms`);
  assert.ok(!src.whole);
  await src.complete();
  assert.ok(same(src.path, c));
  assert.ok(asked(s).length <= 4, JSON.stringify(asked(s)));
  assert.equal((await src.read(c.size, 10)).length, 0);
  lib.release(src);
  await wait(50);
  assert.ok(same(lib.store.original(c), c), 'kept under its final name');
});

test('something urgent goes first and the long job still ends up whole', async (t) => {
  const s = await serve(t, '--rate', '4000000'), { lib } = await quiet(t, s), clip = big(lib), photo = pick(lib, 'jxr');
  const slow = lib.file(clip, 'original');
  await wait(400);
  await lib.file(photo, 'original', { urgent: true });
  assert.ok(same(await slow, clip));
  const a = asked(s);
  assert.deepEqual(a.map((x) => x.p), [clip.path, photo.path, clip.path]);
  assert.ok(a[0].at === 0 && a[2].at > 0);
});

test('calling it off is quick and leaves nothing', async (t) => {
  const s = await serve(t, '--rate', '1000000'), { lib } = await quiet(t, s), c = pick(lib, 'webm'), stop = new AbortController();
  const j = lib.file(c, 'hdr', { signal: stop.signal });
  await wait(600);
  const t0 = Date.now();
  stop.abort();
  await assert.rejects(j, { code: 'cancelled' });
  assert.ok(Date.now() - t0 < 200);
  await wait(1800);
  assert.deepEqual(fs.readdirSync(lib.store.work), []);
  assert.deepEqual(fs.readdirSync(lib.store.originals), []);
  assert.equal(lib.store.readyFile(c, 'hdr'), null);
});

test('two people asking for one file fetch it once; one leaving does not stop the other', async (t) => {
  const s = await serve(t, '--rate', '4000000'), { lib } = await quiet(t, s), c = pick(lib, 'webm'), stop = new AbortController();
  const a = lib.file(c, 'original', { signal: stop.signal }), b = lib.file(c, 'original');
  await wait(300);
  stop.abort();
  await assert.rejects(a, { code: 'cancelled' });
  assert.ok(same(await b, c));
  assert.equal(asked(s).length, 1);
});

test('gone from the console', async (t) => {
  const s = await serve(t), { lib } = await quiet(t, s);
  await assert.rejects(lib.file({ ...pick(lib, 'jxr'), path: '/user/av_contents/photo/a/b/c/gone.jxr', key: 'x' }, 'hdr'), { code: 'missing' });
});

test('several files: progress, saving into game folders, and what went wrong', async (t) => {
  const s = await serve(t), { lib, settings, notices } = await quiet(t, s, { perGame: true, format: 'original' });
  const some = lib.captures.filter((c) => c.kind === 'photo').slice(0, 4);
  let last = 0;
  lib.on('batch', () => { if (lib.batch) { assert.ok(lib.batch.fraction >= last - 1e-9); last = lib.batch.fraction; } });
  const g = await lib.gather('save', some.map((c) => c.key));
  assert.ok(g.clean && g.files.length === 4);
  const saved = await lib.save(g.files, g.items), again = await lib.save(g.files.slice(0, 1), g.items);
  for (const [i, f] of saved.entries()) { assert.ok(same(f, some[i])); assert.equal(path.dirname(path.dirname(f)), settings.folder); }
  assert.match(again[0], / 2\.jxr$/);
  s.stop();
  lib.store.drop(lib.store.ready); lib.store.drop(lib.store.originals); fs.mkdirSync(lib.store.originals);
  assert.equal(await lib.gather('save', [some[0].key]), null);
  assert.equal(lib.batch, null);
  assert.ok(notices.length === 1 && notices[0].problem);
});

test('new captures save themselves once they have stopped growing, and only once', async (t) => {
  const s = await serve(t), all = parseDatabase(fs.readFileSync(path.join(root, 'system_data/priv/mms/av_content.db')));
  const { lib, settings } = library(t, s.address, { autoSave: true, autoSaveSince: all[2].date, format: 'original' });
  let saved = 0;
  lib.on('saved', (n) => { saved += n; });
  await lib.refresh();
  assert.equal(saved, 0, 'seen for the first time');
  await lib.refresh({ quiet: true });
  assert.equal(saved, 2);
  assert.equal(fs.readdirSync(settings.folder).length, 2);
  for (const f of fs.readdirSync(settings.folder)) fs.rmSync(path.join(settings.folder, f));
  await lib.refresh({ quiet: true });
  assert.equal(saved, 2, 'deleted here means not wanted');
});

test('the console goes away and comes back', async (t) => {
  const s = await serve(t), { lib } = library(t, s.address);
  await lib.refresh();
  const n = lib.captures.length;
  s.stop();
  await wait(300);
  await lib.refresh();
  assert.equal(lib.phase, 'offline');
  assert.match(lib.why, /isn't answering/);
  assert.equal(lib.captures.length, n, 'the last list stays');
  assert.equal(lib.store.loadList().length, n);
});
