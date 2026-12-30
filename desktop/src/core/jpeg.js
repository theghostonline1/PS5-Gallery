// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 theghostonline
// Puts what a photo needs around plain JPEG data: when and in which game it was taken, its colours, and for HDR
// the second picture that says how far the highlights go (both as Ultra HDR and as ISO 21496-1).

const u16 = (n) => { const b = Buffer.alloc(2); b.writeUInt16BE(n); return b; };
const u32 = (n) => { const b = Buffer.alloc(4); b.writeUInt32BE(n >>> 0); return b; };
const s32 = (n) => { const b = Buffer.alloc(4); b.writeInt32BE(n); return b; };
const segment = (marker, ...parts) => { const body = Buffer.concat(parts); return Buffer.concat([Buffer.from([0xff, marker]), u16(body.length + 2), body]); };
const two = (n) => String(n).padStart(2, '0');

function exif({ date, game, wide }) {
  const d = new Date(date);
  const stamp = Buffer.from(`${d.getFullYear()}:${two(d.getMonth() + 1)}:${two(d.getDate())} ${two(d.getHours())}:${two(d.getMinutes())}:${two(d.getSeconds())}\0`);
  const name = Buffer.from(`${game.replace(/[\u2122\u00ae\u00a9]/g, '')}\0`, 'utf8');      // most readers want plain letters here
  // Two small tables; anything over four bytes goes behind them.
  const first = [[0x010e, 2, name], [0x0132, 2, stamp], [0x8769, 4, null]], second = [[0x9003, 2, stamp], [0x9004, 2, stamp], [0xa001, 3, u16(wide ? 0xffff : 1)]];
  const table = (n) => 2 + n * 12 + 4, at2 = 8 + table(first.length);
  let free = at2 + table(second.length);
  const extra = [];
  const write = (entries) => Buffer.concat([u16(entries.length), ...entries.map(([tag, type, v]) => {
    if (v === null) return Buffer.concat([u16(tag), u16(type), u32(1), u32(at2)]);
    const count = type === 3 ? v.length / 2 : v.length, head = [u16(tag), u16(type), u32(count)];
    if (v.length <= 4) return Buffer.concat([...head, v, Buffer.alloc(4 - v.length)]);
    const at = free, pad = v.length % 2;
    extra.push(v, Buffer.alloc(pad));
    free += v.length + pad;
    return Buffer.concat([...head, u32(at)]);
  }), u32(0)]);
  const a = write(first), b = write(second);
  return segment(0xe1, Buffer.from('Exif\0\0MM\0*'), u32(8), a, b, ...extra);
}

/// A colour profile for Display P3, small enough to write by hand.
function displayP3() {
  const f = (n) => s32(Math.round(n * 65536)), zero = u32(0);
  const text = (s) => { const t = Buffer.from(s, 'utf16le').swap16(); return Buffer.concat([Buffer.from('mluc'), zero, u32(1), u32(12), Buffer.from('enUS'), u32(t.length), u32(28), t]); };
  const xyz = (x, y, z) => Buffer.concat([Buffer.from('XYZ '), zero, f(x), f(y), f(z)]);
  const curve = Buffer.concat([Buffer.from('para'), zero, u16(3), u16(0), f(2.4), f(1 / 1.055), f(0.055 / 1.055), f(1 / 12.92), f(0.04045)]);
  const bradford = Buffer.concat([Buffer.from('sf32'), zero, ...[1.04788, 0.02292, -0.05022, 0.02959, 0.99048, -0.01707, -0.00925, 0.01508, 0.75168].map(f)]);
  const tags = [['desc', text('Display P3')], ['cprt', text('CC0')], ['wtpt', xyz(0.9642, 1, 0.82491)], ['chad', bradford],
    ['rXYZ', xyz(0.51512, 0.2412, -0.00105)], ['gXYZ', xyz(0.29198, 0.69225, 0.04189)], ['bXYZ', xyz(0.1571, 0.06657, 0.78407)],
    ['rTRC', curve], ['gTRC', curve], ['bTRC', curve]];
  let at = 128 + 4 + tags.length * 12;
  const index = [], data = [], seen = new Map();
  for (const [name, d] of tags) {
    if (!seen.has(d)) { seen.set(d, at); const pad = (4 - (d.length % 4)) % 4; data.push(d, Buffer.alloc(pad)); at += d.length + pad; }
    index.push(Buffer.from(name), u32(seen.get(d)), u32(d.length));
  }
  const head = Buffer.alloc(128);
  head.writeUInt32BE(at, 0);
  head.writeUInt32BE(0x04000000, 8);
  head.write('mntrRGB XYZ ', 12, 'latin1');
  [2026, 1, 1, 0, 0, 0].forEach((v, i) => head.writeUInt16BE(v, 24 + i * 2));
  head.write('acsp', 36, 'latin1');
  [0.9642, 1, 0.82491].forEach((v, i) => f(v).copy(head, 68 + i * 4));
  return Buffer.concat([head, u32(tags.length), ...index, ...data]);
}
const p3 = displayP3();

const isoName = Buffer.from('urn:iso:std:iso:ts:21496:-1\0');
const xmpName = Buffer.from('http://ns.adobe.com/xap/1.0/\0');
const xmp = (attributes, inside = '') => segment(0xe1, xmpName, Buffer.from(
  `<x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#"><rdf:Description rdf:about="" xmlns:hdrgm="http://ns.adobe.com/hdr-gain-map/1.0/" ${attributes}>${inside}</rdf:Description></rdf:RDF></x:xmpmeta>`));

const OFFSET = 1 / 64;

/// `top` is the brightest spot in stops over the plain picture.
function gainMap(jpeg, top) {
  const ratio = (n) => [s32(Math.round(n * 1e6)), u32(1e6)];
  const iso = segment(0xe2, isoName, u16(0), u16(0), Buffer.from([0x40]), ...ratio(0), ...ratio(top), ...ratio(0), ...ratio(top), ...ratio(1), ...ratio(OFFSET), ...ratio(OFFSET));
  const t = top.toFixed(6);
  const x = xmp(`hdrgm:Version="1.0" hdrgm:GainMapMin="0" hdrgm:GainMapMax="${t}" hdrgm:Gamma="1" hdrgm:OffsetSDR="${OFFSET}" hdrgm:OffsetHDR="${OFFSET}" hdrgm:HDRCapacityMin="0" hdrgm:HDRCapacityMax="${t}" hdrgm:BaseRenditionIsHDR="False"`);
  return Buffer.concat([jpeg.subarray(0, 2), x, iso, jpeg.subarray(2)]);
}

/// `jpeg` starts with the usual two bytes and a JFIF header. `map` = { jpeg, top } or nothing.
export function finish(jpeg, { date, game, wide = false }, map) {
  const parts = [exif({ date, game, wide })];
  if (wide) parts.push(segment(0xe2, Buffer.from('ICC_PROFILE\0\u0001\u0001', 'latin1'), p3));
  if (!map) return Buffer.concat([jpeg.subarray(0, 2), ...parts, jpeg.subarray(2)]);
  const second = gainMap(map.jpeg, map.top);
  parts.push(xmp('xmlns:Container="http://ns.google.com/photos/1.0/container/" xmlns:Item="http://ns.google.com/photos/1.0/container/item/" hdrgm:Version="1.0"',
    '<Container:Directory><rdf:Seq><rdf:li rdf:parseType="Resource"><Container:Item Item:Semantic="Primary" Item:Mime="image/jpeg"/></rdf:li>'
    + `<rdf:li rdf:parseType="Resource"><Container:Item Item:Semantic="GainMap" Item:Mime="image/jpeg" Item:Length="${second.length}"/></rdf:li></rdf:Seq></Container:Directory>`));
  parts.push(segment(0xe2, isoName, u16(0), u16(0)));
  const before = Buffer.concat([jpeg.subarray(0, 2), ...parts]);
  const body = Buffer.concat([u16(3), u16(0xb000), u16(7), u32(4), Buffer.from('0100'), u16(0xb001), u16(4), u32(1), u32(2), u16(0xb002), u16(7), u32(32), u32(50), u32(0)]);
  const total = before.length + 4 + 4 + 8 + body.length + 32 + jpeg.length - 2, header = before.length + 8;     // where "MM" is
  const mpf = segment(0xe2, Buffer.from('MPF\0MM\0*', 'latin1'), u32(8), body,
    u32(0x00030000), u32(total), u32(0), u32(0), u32(0), u32(second.length), u32(total - header), u32(0));
  return Buffer.concat([before, mpf, jpeg.subarray(2), second]);
}
