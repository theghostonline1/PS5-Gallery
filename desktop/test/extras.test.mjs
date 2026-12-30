// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 theghostonline
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import test from 'node:test';
import { folder } from './help.mjs';
import { Phone, range } from '../src/core/phone.js';
import { qr } from '../src/core/qr.js';
import { newer, update } from '../src/core/update.js';

test('a phone gets the files and nothing else', async (t) => {
  const q = process.platform === 'win32' ? "'" : '"', d = folder(t), a = path.join(d, `Skyward & ${q}Isles${q}.jpg`), b = path.join(d, 'clip.mp4'), p = new Phone();
  fs.writeFileSync(a, 'picture');
  fs.writeFileSync(b, '0123456789');
  const url = await p.open([a, b], '127.0.0.1');
  t.after(() => p.close());
  const page = await (await fetch(url)).text();
  assert.ok(page.includes(`Skyward &#38; ${q === '"' ? '&#34;Isles&#34;' : "'Isles'"}.jpg`) && page.includes('<video src="1"'));
  const save = await fetch(`${url}0?save`);
  assert.equal(await save.text(), 'picture');
  assert.match(save.headers.get('content-disposition'), /Skyward%20%26%20(%22|')Isles(%22|')\.jpg/);
  const part = await fetch(`${url}1`, { headers: { Range: 'bytes=3-5' } });
  assert.deepEqual([part.status, await part.text(), part.headers.get('content-range'), part.headers.get('content-type')], [206, '345', 'bytes 3-5/10', 'video/mp4']);
  assert.equal((await fetch(`${url}1`, { headers: { Range: 'bytes=99-' } })).status, 416);
  for (const bad of [new URL('/', url), new URL('/guess/0', url), `${url}2`, `${url}../0`, `${url}__proto__`, `${url}%2e%2e%2f`]) assert.equal((await fetch(bad)).status, 404, String(bad));
  assert.equal((await fetch(url, { method: 'POST' })).status, 404);
  assert.deepEqual([range('bytes=-4', 10), range('bytes=2-', 10), range(undefined, 10)].map((r) => [r.from, r.to]), [[6, 9], [2, 9], [0, 9]]);
});

test('QR codes have the size and corners they should', () => {
  for (const [n, size] of [[14, 21], [26, 25], [42, 29], [62, 33], [84, 37], [106, 41], [122, 45], [152, 49], [180, 53], [213, 57]]) {
    const m = qr('x'.repeat(n));
    assert.equal(m.length, size);
    for (const [r, c] of [[0, 0], [0, size - 7], [size - 7, 0]]) assert.deepEqual(m[r + 1].slice(c, c + 7), [true, false, false, false, false, false, true]);
  }
  assert.throws(() => qr('x'.repeat(214)));
});

test('a newer version is noticed, anything odd is not', async () => {
  assert.ok(newer('v1.2.0', '1.1.9') && newer('1.10', '1.9.3') && !newer('1.1.0', '1.1.0') && !newer('1.0.9', '1.1.0'));
  const say = (api, feed = '') => async (u) => (u.includes('api.') ? { ok: api !== null, json: async () => api } : { ok: true, text: async () => feed });
  assert.equal((await update('1.1.0', { get: say({ tag_name: 'v1.2.0' }) })).version, '1.2.0');
  assert.equal((await update('1.1.0', { get: say(null, '<link href="https://github.com/a/b/releases/tag/v1.3.0"/>') })).version, '1.3.0');
  for (const g of [say({ tag_name: 'v1.1.0' }), say({ tag_name: 'nightly' }), say({}), say(null, 'rubbish'), async () => { throw new Error('offline'); }]) assert.equal(await update('1.1.0', { get: g }), null);
});
