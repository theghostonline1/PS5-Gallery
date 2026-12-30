// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 theghostonline
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import test from 'node:test';
import { DatabaseSync } from 'node:sqlite';
import { folder, library, pick, root, serve } from './help.mjs';
import { folderName, gameName, keyOf, load, niceName, parseDatabase } from '../src/core/catalogue.js';
import { FTP, parseListLine } from '../src/core/ftp.js';
import { Gate } from '../src/core/gate.js';
import { findPS5, neighbours, ownAddresses, parseAddress } from '../src/core/network.js';
import { Store, freeName } from '../src/core/store.js';
import { SMALL, parseInfo, planSmall, visibleSize } from '../src/core/convert.js';
import { Pictures } from '../src/core/pictures.js';

const db = () => fs.readFileSync(path.join(root, 'system_data/priv/mms/av_content.db'));

test('addresses people type', () => {
  assert.deepEqual(parseAddress(' ftp://192.168.0.5:1337/ '), { host: '192.168.0.5', port: 1337 });
  assert.deepEqual(parseAddress('192.168.0.5'), { host: '192.168.0.5', port: 2121 });
  for (const bad of ['', '  ', '1.2.3.4:x', '1.2.3.4:0', '1.2.3.4:70000', '1:2:3', 'my ps5', undefined]) assert.equal(parseAddress(bad), null, bad);
});

test('which networks are searched', () => {
  const v4 = (address, internal = false) => [{ address, family: 'IPv4', internal }];
  const own = ownAddresses({ eth0: v4('192.168.1.20'), wlan0: v4('192.168.1.21'), docker0: v4('172.17.0.1'), tun0: v4('10.8.0.2'), lo: v4('127.0.0.1', true), x: v4('169.254.3.4'), y: v4('84.1.2.3') });
  assert.deepEqual(own, ['192.168.1.20', '192.168.1.21']);
  assert.equal(neighbours(own).length, 252);
});

test('names of games and files', () => {
  assert.equal(gameName('Skyward Isles_20261207171356*', 'PPSA70001'), 'Skyward Isles');
  assert.equal(gameName('20261118053224', 'NPXS40087'), 'PS5 menus');
  assert.equal(gameName('', 'PPSA1'), 'PPSA1');
  assert.equal(gameName(null, null), 'PS5');
  const n = niceName({ game: '../Ember Wastes: Rift/Apart\n', date: new Date(2026, 11, 14, 18, 41, 55).getTime() });
  assert.equal(n, 'Ember Wastes Rift Apart 2026-12-14 18.41.55');
  assert.equal(folderName('CON'), 'CON game');
  assert.equal(folderName('What Remains...'), 'What Remains');
  assert.equal(folderName('??'), 'PS5');
});

test('lines of a folder listing', () => {
  assert.deepEqual(parseListLine('-rwxrwxrwx 1 0 0 412619 Dec 23 16:58 my icon 0.png'), { name: 'my icon 0.png', isDirectory: false, size: 412619 });
  assert.equal(parseListLine('drwxr-xr-x 2 0 0 65536 Nov 18 04:15 .'), null);
  assert.equal(parseListLine('garbage'), null);
});

test('the list as the console keeps it', () => {
  const l = parseDatabase(db());
  assert.equal(l.length, 19);
  assert.deepEqual(l.map((c) => c.date), l.map((c) => c.date).sort((a, b) => b - a));
  assert.equal(new Set(l.map((c) => c.key)).size, l.length);
  assert.ok(l.every((c) => c.size > 0 && c.game && !/\d{14}/.test(c.game)));
  assert.ok(l.filter((c) => c.kind === 'video').every((c) => c.duration > 0));
});

test('lists of other firmwares: columns missing, renamed or extra', (t) => {
  const d = folder(t), full = parseDatabase(db());
  const make = (name, columns, more = '') => {
    const f = path.join(d, name), o = new DatabaseSync(f);
    o.exec(`ATTACH '${path.join(root, 'system_data/priv/mms/av_content.db').replaceAll("'", "''")}' AS s; CREATE TABLE tbl_PhotoVideo AS SELECT ${columns} FROM s.tbl_PhotoVideo; ${more}`);
    o.close();
    return parseDatabase(fs.readFileSync(f));
  };
  const paths = (l) => l.map((c) => c.path);
  const old = make('old.db', 'content_path, appli_title_id, title, created_time, duration_ms / 1000 AS duration, size');
  assert.deepEqual(paths(old), paths(full));
  assert.deepEqual(old.map((c) => c.duration), full.map((c) => c.duration));
  const bare = make('bare.db', 'content_path');
  assert.deepEqual(paths(bare), paths(full), 'the date comes from the file name');
  assert.ok(bare.every((c) => c.size === 0));
  assert.equal(make('other.db', 'title'), null);
  assert.deepEqual(paths(make('new.db', '*, 1 AS width8k, 2 AS size_8k', "INSERT INTO tbl_PhotoVideo (content_path) VALUES ('/av_contents/photo/a/b/c/x.heic'), ('/elsewhere/20260101_000000_1.jxr'), (NULL);")), paths(full));
});

test('rubbish instead of a list', () => {
  assert.equal(parseDatabase(Buffer.alloc(0)), null);
  assert.equal(parseDatabase(Buffer.alloc(9000, 1)), null);
  assert.equal(parseDatabase(db().subarray(0, 5000)), null);
});

test('folders are walked when the list is refused, and the names are kept', async (t) => {
  const a = await serve(t, '--refuse-db'), f = await FTP.open(a.address);
  t.after(() => f.close());
  const fresh = await load(f), full = parseDatabase(db());
  assert.deepEqual(fresh.map((c) => c.path), full.map((c) => c.path));
  assert.ok(fresh.every((c) => c.size > 0));
  assert.deepEqual(new Set(fresh.map((c) => c.game)), new Set(full.map((c) => c.game)));
  assert.deepEqual(await load(f, { known: full }), full);
});

test('a list without sizes gets them from the folders', async (t) => {
  const full = parseDatabase(db()), a = await serve(t), f = await FTP.open(a.address);
  t.after(() => f.close());
  const bytes = db(), d = folder(t), file = path.join(d, 'x.db');
  fs.writeFileSync(file, bytes);
  const o = new DatabaseSync(file);
  o.exec('ALTER TABLE tbl_PhotoVideo DROP COLUMN size');
  o.close();
  const read = f.read.bind(f);
  f.read = (p, n) => (p.endsWith('av_content.db') ? fs.readFileSync(file) : read(p, n));
  assert.deepEqual((await load(f)).map((c) => [c.path, c.size]), full.map((c) => [c.path, c.size]));
});

test('finding the PS5', async (t) => {
  const { address } = await serve(t);
  assert.deepEqual(await findPS5({ hosts: ['127.0.0.1'], ports: [9, address.port] }), address);
  assert.equal(await findPS5({ hosts: ['127.0.0.1'], ports: [9] }), null);
});

test('nobody home, and a console whose storage has locked up', async (t) => {
  await assert.rejects(FTP.open({ host: '127.0.0.1', port: 9 }), { code: 'unreachable' });
  const a = await serve(t, '--stall'), f = await FTP.open(a.address, { timeout: 1500 });
  t.after(() => f.close());
  await assert.rejects(load(f), { code: 'stalled' });
  assert.equal(a.log.split('STALLED').length, 2, 'it must not keep asking');
});

test('one at a time, urgent first, and leaving the line', async () => {
  const g = new Gate(), order = [], stop = new AbortController();
  const first = await g.acquire();
  const a = g.run({}, async () => order.push('a')), b = g.run({ urgent: true }, async () => order.push('b'));
  const c = g.acquire({ signal: stop.signal });
  assert.ok(g.urgentIsWaiting);
  stop.abort();
  await assert.rejects(c, { code: 'cancelled' });
  first(); first();
  await Promise.all([a, b]);
  assert.deepEqual(order, ['b', 'a']);
});

test('old files go, recent ones stay', (t) => {
  const s = new Store(folder(t), 1500), files = [];
  for (let i = 0; i < 3; i++) {
    const tmp = path.join(s.work, `f${i}`), c = { key: keyOf(`k${i}`), kind: 'photo', ext: 'jpg', hdr: false, game: 'G', date: 1.797e12 };
    fs.writeFileSync(tmp, Buffer.alloc(1000));
    files.push(s.adopt(tmp, c, 'standard'));
    const when = new Date(Date.now() - (10 - i) * 3600e3);
    fs.utimesSync(path.dirname(files[i]), when, when);
  }
  s.trim(100 * 3600e3);
  assert.deepEqual(files.map(fs.existsSync), [true, true, true]);
  s.trim();
  assert.deepEqual(files.map(fs.existsSync), [false, false, true]);
  const d = folder(t);
  fs.writeFileSync(path.join(d, 'a.jpg'), '');
  assert.equal(path.basename(freeName(d, 'a.jpg')), 'a 2.jpg');
});

test('clips: real size, and what fits in 10 MB', () => {
  const i = (width, height) => ({ width, height });
  assert.deepEqual(visibleSize(i(1920, 1088), { width: 1920, height: 1080 }), { w: 1920, h: 1080 });
  assert.deepEqual(visibleSize(i(3840, 2176), { width: 0, height: 0 }), { w: 3840, h: 2160 });
  assert.deepEqual(visibleSize(i(1280, 720), { width: 0, height: 0 }), { w: 1280, h: 720 });
  for (const s of [3, 15, 30, 60, 180, 300]) { const p = planSmall(s, 1920, 1080); assert.ok(((p.video + p.sound) * s) / 8 < SMALL && p.width % 2 === 0, `${s} s`); }
  assert.equal(planSmall(1800, 1920, 1080), null);
  assert.deepEqual(parseInfo('Duration: 00:01:02.50, x\n Stream #0:0: Video: vp9 (Profile 2), yuv420p10le(tv, bt2020nc/bt2020/smpte2084), 1920x1088, 59.94 fps\n Audio: opus'),
    { width: 1920, height: 1088, hdr: true, fps: 59.94, duration: 62.5, audio: true });
});

test('damaged screenshots are refused and the next one still works', async (t) => {
  const p = new Pictures();
  t.after(() => p.close());
  const good = fs.readFileSync(path.join(root, parseDatabase(db()).find((c) => c.ext === 'jxr').path));
  const o = { format: 'hdr', date: 0, game: '' };
  for (const bad of [Buffer.alloc(0), Buffer.alloc(5000, 7), Buffer.concat([Buffer.from([0x49, 0x49, 0xbc, 1]), Buffer.alloc(5000, 255)])]) await assert.rejects(p.photo(bad, o), { code: 'unreadable' });
  assert.ok((await p.photo(good, o)).length > 100000);
});

test('every thumbnail, wanted ones first', async (t) => {
  const { address } = await serve(t), { lib } = library(t, address), order = [];
  lib.on('thumb', (k) => order.push(k));
  await lib.refresh();
  assert.equal(lib.phase, 'online');
  const last = lib.captures.at(-1);
  assert.ok(await lib.thumbnail(last.key));
  assert.ok(order.indexOf(last.key) < 3);
  for (const c of lib.captures) assert.ok(fs.statSync(await lib.thumbnail(c.key)).size > 1000, c.path);
  assert.ok(pick(lib, 'webm') && pick(lib, 'mp4') && pick(lib, 'jpg'));
});
