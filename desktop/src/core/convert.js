// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 theghostonline
import { spawn } from 'node:child_process';
import fs from 'node:fs';
import path from 'node:path';
import { GalleryError, cancelled, check } from './errors.js';

/// Small enough for a Discord upload without Nitro, with room for the file's own bookkeeping.
export const SMALL = 10 * 1000 * 1000;

/// The console's curve from HDR to SDR (Sources/CJXR/picture.c), sRGB code values at 65 even steps of the PQ code value.
export const curve = [0.0, 0.00662, 0.01363, 0.02099, 0.02867, 0.03674, 0.04531, 0.05448, 0.06432, 0.07484, 0.08611, 0.09832, 0.11137, 0.12509, 0.13954,
  0.15486, 0.1712, 0.1887, 0.20745, 0.22745, 0.24888, 0.27192, 0.29632, 0.3219, 0.34891, 0.37748, 0.40773, 0.43999, 0.47409, 0.50977, 0.54763,
  0.58726, 0.6277, 0.66931, 0.71197, 0.75401, 0.79834, 0.8455, 0.88084, 0.89469, 0.90191, 0.90776, 0.9153, 0.92407, 0.93316, 0.94209, 0.95215,
  0.96321, 0.97416, 0.98386, 0.9912, 0.99505, 0.9959, 0.9966, 0.99722, 0.99777, 0.99826, 0.99868, 0.99904, 0.99934, 0.99958, 0.99977, 0.9999,
  0.99997, 1.0];
export const to709 = [[1.660491, -0.587641, -0.07285], [-0.12455, 1.1329, -0.008349], [-0.018151, -0.100579, 1.11873]];

/// The same conversion the photos get, as a table for the video converter.
export function lookupTable() {
  const linear = curve.map((v) => (v <= 0.04045 ? v / 12.92 : ((v + 0.055) / 1.055) ** 2.4));
  const code = (l) => (l <= 0 ? 0 : l >= 1 ? 1 : l <= 0.0031308 ? l * 12.92 : 1.055 * l ** (1 / 2.4) - 0.055);
  const out = ['LUT_3D_SIZE 65'];
  for (const b of linear) for (const g of linear) for (const r of linear) out.push(to709.map((m) => code(m[0] * r + m[1] * g + m[2] * b).toFixed(6)).join(' '));
  return `${out.join('\n')}\n`;
}

/// What ffmpeg says about a clip.
export function parseInfo(text) {
  const line = text.split('\n').find((l) => l.includes('Video:')), m = /\b(\d{3,5})x(\d{3,5})\b/.exec(line ?? '');
  if (!m) return null;
  const t = /Duration: (\d+):(\d\d):([\d.]+)/.exec(text);
  return { width: +m[1], height: +m[2], hdr: /smpte2084|arib-std-b67/.test(line), fps: Number(/([\d.]+) fps/.exec(line)?.[1] ?? 60),
    duration: t ? +t[1] * 3600 + +t[2] * 60 + +t[3] : 0, audio: text.includes('Audio:') };
}

/// The PS5 pads a 1080-line clip to 1088 lines (the codec works in blocks of 16) and the extra lines are rubbish.
export function visibleSize(info, c) {
  const fit = (coded, listed, usual) => (listed > 0 && coded >= listed && coded - listed < 64 ? listed : usual.find((u) => coded > u && coded - u < 64) ?? coded);
  return { w: fit(info.width, c.width, []), h: fit(info.height, c.height, [1080, 2160]) };
}

/// Bitrate and size for a clip that has to fit. Null when even the smallest wouldn't be worth watching.
export function planSmall(duration, w, h, limit = SMALL, audio = true) {
  const sound = !audio ? 0 : duration > 90 ? 64e3 : 96e3;
  const video = (limit * 0.94 * 8) / Math.max(1, duration) - sound;
  if (video < 150e3) return null;
  const height = Math.min(h, video > 4.5e6 ? 1080 : video > 1.2e6 ? 720 : video > 500e3 ? 480 : 360);
  return { video: Math.min(Math.round(video), 12e6), sound, height, width: Math.round((w * height) / h / 2) * 2, fps: video > 1.8e6 ? 60 : 30 };
}

export class Converter {
  constructor(tool) { this.tool = tool; }

  async inspect(input) {
    const said = await this.run(['-hide_banner', '-nostdin', '-i', input], { info: true });
    const info = parseInfo(said);
    if (!info) throw new GalleryError('unreadable', 'the video');
    return info;
  }

  /// `input` is a file, or null when `feed` hands the bytes over as they arrive. The result is out.mp4 in `dir`.
  async convert({ input = null, feed = null, info, capture: c, format, dir, signal, progress = () => {} }) {
    const { w, h } = visibleSize(info, c), length = c.duration || info.duration;
    const from = ['-hide_banner', '-loglevel', 'error', '-nostdin', '-y', '-progress', 'pipe:1', '-i', input ?? 'pipe:0', '-map', '0:v:0'];
    const say = (part, of) => (s) => { if (length) progress(Math.min(1, (part + s / length) / of)); };
    const filters = [];
    // The clip's own header says limited range and that is what is in it, but its frames are marked as full. Believed, blacks turn grey.
    if (info.hdr) filters.push('setparams=range=tv');
    if (w !== info.width || h !== info.height) filters.push(`crop=${w}:${h}:0:0`);
    if (format !== 'hdr' && info.hdr) {
      fs.writeFileSync(path.join(dir, 'ps5.cube'), lookupTable());
      filters.push('scale=in_range=tv:in_color_matrix=bt2020nc:out_range=pc:flags=bicubic', 'format=gbrp10le', 'lut3d=file=ps5.cube:interp=tetrahedral');
      filters.push('scale=out_range=tv:out_color_matrix=bt709:flags=bicubic', 'format=yuv420p', 'setparams=range=tv:color_primaries=bt709:color_trc=bt709:colorspace=bt709');
    }
    const tail = [...this.#tags(c), '-movflags', '+faststart', 'out.mp4'], audio = (rate) => ['-map', '0:a:0?', '-c:a', 'aac', '-b:a', String(rate)];
    if (format === 'small') {
      const plan = planSmall(length, w, h, SMALL, info.audio);
      if (!plan) throw new GalleryError('toolong');
      if (info.fps > plan.fps + 1) filters.push(`fps=${plan.fps}`);
      if (plan.height < h) filters.push(`scale=${plan.width}:${plan.height}:flags=lanczos`);
      for (let rate = plan.video, turn = 0; ; turn++, rate = Math.round(rate * 0.85)) {
        const video = ['-vf', [...filters, 'format=yuv420p'].join(','), '-c:v', 'libx264', '-preset', 'fast', '-b:v', String(rate), '-passlogfile', 'pass'];
        await this.run([...from, ...video, '-pass', '1', '-an', '-f', 'null', '-'], { dir, signal, progress: say(0, 2) });
        await this.run([...from, ...video, '-pass', '2', '-maxrate', String(rate * 2), '-bufsize', String(rate * 4), ...(info.audio ? audio(plan.sound) : []), ...tail], { dir, signal, progress: say(1, 2) });
        if (fs.statSync(path.join(dir, 'out.mp4')).size <= SMALL) return;
        if (turn === 3) throw new GalleryError('toolong');
      }
    }
    const video = format === 'hdr'
      ? ['-c:v', 'libx265', '-preset', 'veryfast', '-crf', '17', '-pix_fmt', 'yuv420p10le', '-tag:v', 'hvc1', '-x265-params',
        'log-level=none:repeat-headers=1:hdr10-opt=1:colorprim=bt2020:transfer=smpte2084:colormatrix=bt2020nc:range=limited:keyint=120', '-color_range', 'tv']
      : ['-c:v', 'libx264', '-preset', 'veryfast', '-crf', '19', '-profile:v', 'high', '-pix_fmt', 'yuv420p', '-g', '120', '-color_range', 'tv'];
    await this.run([...from, ...(filters.length ? ['-vf', filters.join(',')] : []), '-fps_mode', 'passthrough', ...video, ...audio(192e3), ...tail], { dir, signal, feed, progress: say(0, 1) });
  }

  /// Same video, new wrapper: index at the front so it starts at once when streamed, and the right date inside.
  rewrap(input, c, dir, signal) {
    return this.run(['-hide_banner', '-loglevel', 'error', '-nostdin', '-y', '-i', input, '-map', '0:v:0', '-map', '0:a:0?', '-c', 'copy', ...this.#tags(c), '-movflags', '+faststart', 'out.mp4'], { dir, signal });
  }

  #tags(c) { return ['-map_metadata', '-1', '-metadata', `title=${c.game}`, '-metadata', `creation_time=${new Date(c.date).toISOString()}`]; }

  run(args, { dir, signal, feed, progress, info = false } = {}) {
    check(signal);
    return new Promise((resolve, reject) => {
      const p = spawn(this.tool, args, { cwd: dir, stdio: [feed ? 'pipe' : 'ignore', 'pipe', 'pipe'], windowsHide: true });
      let said = '', tail = '', broken = null;
      const stop = () => p.kill('SIGKILL');
      signal?.addEventListener('abort', stop, { once: true });
      p.stderr.setEncoding('utf8').on('data', (d) => { said = (said + d).slice(-65536); });
      p.stdout.setEncoding('utf8').on('data', (d) => {
        const lines = (tail + d).split('\n');
        tail = lines.pop();
        for (const l of lines) { const m = /^out_time_us=(\d+)/.exec(l); if (m) progress?.(m[1] / 1e6); }
      });
      if (feed) {
        p.stdin.on('error', () => {});                   // it stopped reading: its own last words say why
        (async () => {
          for await (const b of feed) {
            if (p.stdin.destroyed || p.exitCode !== null) return;
            if (!p.stdin.write(b)) await new Promise((r) => { const go = () => { p.stdin.off('drain', go); p.off('close', go); r(); }; p.stdin.on('drain', go); p.on('close', go); });
          }
          p.stdin.end();
        })().catch((e) => { broken = e; stop(); });
      }
      p.on('error', () => { signal?.removeEventListener('abort', stop); reject(new GalleryError('convert', "the converter didn't start")); });
      p.on('close', (code) => {
        signal?.removeEventListener('abort', stop);
        if (signal?.aborted) reject(cancelled());
        else if (broken) reject(broken);
        else if (code === 0 || info) resolve(said);
        else reject(new GalleryError('convert', said.trim().split('\n').pop() || `code ${code}`));
      });
    });
  }
}
