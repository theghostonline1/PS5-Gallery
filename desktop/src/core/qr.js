// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 theghostonline

/// A QR code (ISO 18004) for a short piece of text: byte mode, error correction M, versions 1 to 10.
/// Returns rows of booleans, true = dark, without the quiet border.
export function qr(text) {
  const data = new TextEncoder().encode(text);
  // Per version: error correction bytes in each block, then [blocks, data bytes] for the one or two block sizes.
  const table = [null, [10, [1, 16]], [16, [1, 28]], [26, [1, 44]], [18, [2, 32]], [24, [2, 43]], [16, [4, 27]], [18, [4, 31]], [22, [2, 38], [2, 39]], [22, [3, 36], [2, 37]], [26, [4, 43], [1, 44]]];
  const room = (v) => table[v].slice(1).reduce((n, [b, d]) => n + b * d, 0);
  let version = 1;
  while (version <= 10 && data.length + (version > 9 ? 3 : 2) > room(version)) version++;
  if (version > 10) throw new Error('too long for a QR code');

  // The message: mode, length, bytes, end, padding.
  const bits = [], put = (v, n) => { for (let i = n - 1; i >= 0; i--) bits.push((v >> i) & 1); };
  put(4, 4);
  put(data.length, version > 9 ? 16 : 8);
  for (const b of data) put(b, 8);
  const total = room(version);
  put(0, Math.min(4, total * 8 - bits.length));
  while (bits.length % 8) bits.push(0);
  const bytes = [];
  for (let i = 0; i < bits.length; i += 8) bytes.push(parseInt(bits.slice(i, i + 8).join(''), 2));
  for (let i = 0; bytes.length < total; i++) bytes.push(i % 2 ? 0x11 : 0xec);

  // Reed-Solomon over GF(256).
  const exp = [], log = [];
  for (let i = 0, x = 1; i < 255; i++) { exp[i] = x; log[x] = i; x = x & 128 ? (x << 1) ^ 0x11d : x << 1; }
  const times = (a, b) => (a && b ? exp[(log[a] + log[b]) % 255] : 0);
  const [ecc, ...groups] = table[version];
  let gen = [1];
  for (let i = 0; i < ecc; i++) { const next = [...gen, 0]; gen.forEach((g, j) => { next[j + 1] ^= times(g, exp[i]); }); gen = next; }
  const blocks = [];
  let at = 0;
  for (const [n, size] of groups) for (let i = 0; i < n; i++) {
    const d = bytes.slice(at, at += size), r = [...d, ...Array(ecc).fill(0)];
    for (let k = 0; k < size; k++) { const f = r[k]; if (f) gen.forEach((g, j) => { r[k + j] ^= times(g, f); }); }
    blocks.push({ d, e: r.slice(size) });
  }
  const stream = [];
  for (let i = 0; i < Math.max(...blocks.map((b) => b.d.length)); i++) for (const b of blocks) if (i < b.d.length) stream.push(b.d[i]);
  for (let i = 0; i < ecc; i++) for (const b of blocks) stream.push(b.e[i]);

  // The fixed patterns.
  const size = 17 + version * 4, m = Array.from({ length: size }, () => Array(size).fill(null));
  const set = (r, c, v) => { if (r >= 0 && c >= 0 && r < size && c < size) m[r][c] = v; };
  for (const [r, c] of [[3, 3], [3, size - 4], [size - 4, 3]]) for (let y = -4; y <= 4; y++) for (let x = -4; x <= 4; x++) {
    const d = Math.max(Math.abs(x), Math.abs(y));
    set(r + y, c + x, d !== 2 && d !== 4);
  }
  const spots = version === 1 ? [] : version < 7 ? [6, size - 7] : [6, 6 + (size - 13) / 2, size - 7];
  for (const r of spots) for (const c of spots) {
    if (m[r][c] !== null) continue;
    for (let y = -2; y <= 2; y++) for (let x = -2; x <= 2; x++) set(r + y, c + x, Math.max(Math.abs(x), Math.abs(y)) !== 1);
  }
  for (let i = 8; i < size - 8; i++) { m[6][i] ??= i % 2 === 0; m[i][6] ??= i % 2 === 0; }
  const remainder = (v, poly, n) => { let r = v << n; for (let i = 31 - Math.clz32(r); i >= n; i--) if (r >> i & 1) r ^= poly << (i - n); return r; };
  if (version >= 7) {
    const v = (version << 12) | remainder(version, 0x1f25, 12);
    for (let i = 0; i < 18; i++) { const b = !!(v >> i & 1), r = Math.floor(i / 3), c = size - 11 + (i % 3); m[r][c] = b; m[c][r] = b; }
  }
  const format = (mask) => {
    const f = (mask << 10 | remainder(mask, 0x537, 10)) ^ 0x5412;                 // level M is 00
    for (let i = 0; i < 15; i++) {
      const b = !!(f >> i & 1);
      m[i < 6 ? i : i < 8 ? i + 1 : size - 15 + i][8] = b;
      m[8][i < 8 ? size - 1 - i : i === 8 ? 7 : 14 - i] = b;
    }
    m[size - 8][8] = true;
  };
  format(0);

  // The message, in the zigzag it is read in.
  const free = [];
  for (let c = size - 1, up = true; c > 0; c -= 2, up = !up) {
    if (c === 6) c--;
    for (let i = 0; i < size; i++) for (const x of [c, c - 1]) { const r = up ? size - 1 - i : i; if (m[r][x] === null) free.push([r, x]); }
  }
  const masks = [(r, c) => (r + c) % 2, (r) => r % 2, (r, c) => c % 3, (r, c) => (r + c) % 3, (r, c) => (Math.floor(r / 2) + Math.floor(c / 3)) % 2,
    (r, c) => (r * c) % 2 + (r * c) % 3, (r, c) => ((r * c) % 2 + (r * c) % 3) % 2, (r, c) => ((r + c) % 2 + (r * c) % 3) % 2];
  let best = null;
  masks.forEach((f, k) => {
    format(k);
    free.forEach(([r, c], i) => { m[r][c] = !!((stream[i >> 3] ?? 0) >> (7 - i % 8) & 1) !== (f(r, c) === 0); });
    const p = penalty(m);
    if (!best || p < best.p) best = { p, rows: m.map((row) => row.slice()) };
  });
  return best.rows;
}

/// How hard the pattern is to read; the mask with the lowest wins.
function penalty(m) {
  const n = m.length, lines = [...m, ...m.map((_, c) => m.map((r) => r[c]))];
  let p = 0, dark = 0;
  for (const l of lines) {
    for (let i = 0, run = 0; i < n; i++) { run = i && l[i] === l[i - 1] ? run + 1 : 1; if (run === 5) p += 3; else if (run > 5) p++; }
    const s = l.map((v) => (v ? 1 : 0)).join('');
    for (const x of ['10111010000', '00001011101']) for (let i = s.indexOf(x); i >= 0; i = s.indexOf(x, i + 1)) p += 40;
  }
  for (let r = 0; r < n; r++) for (let c = 0; c < n; c++) {
    if (m[r][c]) dark++;
    if (r && c && m[r][c] === m[r - 1][c] && m[r][c] === m[r][c - 1] && m[r][c] === m[r - 1][c - 1]) p += 3;
  }
  return p + Math.floor(Math.abs(dark * 20 / (n * n) - 10)) * 10;
}

/// The same as an SVG path in a square of `size` units, with the border scanners need.
export function qrPath(text) {
  const rows = qr(text), b = 4;
  let d = '';
  rows.forEach((row, y) => row.forEach((v, x) => { if (v) d += `M${x + b} ${y + b}h1v1h-1z`; }));
  return { size: rows.length + b * 2, d };
}
