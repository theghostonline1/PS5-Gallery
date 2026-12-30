// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 theghostonline
// Shared by the tests. PS5_ROOT = a folder made by tools/make_standin.mjs, TOOL = the converter that goes with the app,
// FFMPEG and FFPROBE = complete ones, to look at results.
import { execFileSync, spawn } from 'node:child_process';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { Library } from '../src/core/library.js';
import { Store } from '../src/core/store.js';

export const root = process.env.PS5_ROOT, ffmpeg = process.env.FFMPEG ?? 'ffmpeg', tool = process.env.TOOL ?? ffmpeg, ffprobe = process.env.FFPROBE ?? 'ffprobe';
if (!root) throw new Error('PS5_ROOT is not set');
const python = process.env.PYTHON ?? (process.platform === 'win32' ? 'python' : 'python3');

/// Starts the stand-in. \`log\` collects what it says.
export async function serve(t, ...extra) {
  const port = 20000 + Math.floor(Math.random() * 30000);
  const p = spawn(python, ['-I', path.resolve(import.meta.dirname, '../../tools/fake_ps5.py'), root, '--port', String(port), '--log', ...extra], { stdio: ['ignore', 'pipe', 'inherit'] });
  const s = { address: { host: '127.0.0.1', port }, log: '', stop: () => p.kill() };
  await new Promise((r, no) => { p.stdout.setEncoding('utf8').on('data', (d) => { s.log += d; if (s.log.includes('ready')) r(); }); p.on('exit', () => no(new Error('the stand-in did not start'))); });
  t.after(() => {
    p.kill();
    if (/WRITE/.test(s.log)) throw new Error(`it tried to change something: ${s.log}`);
    if (/CONCURRENT/.test(s.log)) throw new Error('two transfers at once');
  });
  return s;
}

export function folder(t) {
  const d = fs.mkdtempSync(path.join(os.tmpdir(), 'gallery-test-'));
  t.after(() => fs.rmSync(d, { recursive: true, force: true, maxRetries: 5, retryDelay: 200 }));
  return d;
}

export function library(t, address, settings = {}) {
  const dir = folder(t), notices = [];
  const s = { address, format: 'hdr', folder: path.join(dir, 'saved'), perGame: false, autoSave: false, ...settings, save() {} };
  const lib = new Library({ store: new Store(path.join(dir, 'cache')), tool, settings: s, find: async () => null });
  lib.on('notice', (n) => notices.push(n));
  t.after(() => lib.close());
  return { lib, dir, settings: s, notices };
}

export const pick = (lib, ext) => lib.captures.filter((c) => c.ext === ext).sort((a, b) => a.size - b.size)[0];
export const probe = (f) => JSON.parse(execFileSync(ffprobe, ['-v', 'error', '-show_streams', '-show_format', '-of', 'json', f], { encoding: 'utf8' }));

/// Mean and lowest brightness of the first frame, as the numbers in the file (0...1023 or 0...255).
export function luma(f, bits) {
  const b = execFileSync(ffmpeg, ['-v', 'error', '-i', f, '-frames:v', '1', '-vf', 'extractplanes=y', '-f', 'rawvideo', '-pix_fmt', bits > 8 ? 'gray10le' : 'gray', '-'], { maxBuffer: 1 << 28 });
  const v = bits > 8 ? new Uint16Array(b.buffer, b.byteOffset, b.length / 2) : b, sorted = Float64Array.from(v).sort();
  return { mean: v.reduce((n, x) => n + x, 0) / v.length, low: sorted[Math.floor(v.length / 200)] };
}
