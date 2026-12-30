// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 theghostonline
// Runs the real app against the stand-in PS5 and uses it the way a person would.
//   PS5_ROOT=FOLDER node test/window.mjs OUT [APP [ARGUMENT…]]     APP = the packaged app, or electron with this folder
import assert from 'node:assert/strict';
import { execFileSync, spawn } from 'node:child_process';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';

const [out, app = 'electron', ...args] = process.argv.slice(2), root = process.env.PS5_ROOT, ffprobe = process.env.FFPROBE ?? 'ffprobe';
const wait = (ms) => new Promise((r) => setTimeout(r, ms));
const until = async (what, f, ms = 15000) => { for (const t = Date.now(); ;) { const v = await f(); if (v) return v; if (Date.now() - t > ms) throw new Error(`waited too long for: ${what}`); await wait(60); } };
fs.mkdirSync(out, { recursive: true });
const home = fs.mkdtempSync(path.join(os.tmpdir(), 'gallery-app-')), saved = path.join(home, 'saved'), children = [];
const python = process.env.PYTHON ?? (process.platform === 'win32' ? 'python' : 'python3');
let server = '';
function ps5(port, ...more) {
  const p = spawn(python, ['-I', path.resolve(import.meta.dirname, '../../tools/fake_ps5.py'), root, '--port', String(port), '--log', ...more], { stdio: ['ignore', 'pipe', 'inherit'] });
  p.stdout.setEncoding('utf8').on('data', (d) => { server += d; });
  children.push(p);
  return p;
}
const port = 20000 + Math.floor(Math.random() * 20000);
fs.writeFileSync(path.join(home, 'settings.json'), JSON.stringify({ address: `127.0.0.1:${port}`, window: { width: 1240, height: 820 } }));

let page, said = '';
function launch() {
  const p = spawn(app, [...args, '--remote-debugging-port=0', '--force-device-scale-factor=1'], { stdio: ['ignore', 'pipe', 'pipe'], env: { ...process.env, PS5GALLERY_HOME: home, PS5GALLERY_DOWNLOADS: saved } });
  said = '';
  for (const s of [p.stdout, p.stderr]) s.setEncoding('utf8').on('data', (d) => { said += d; });
  children.push(p);
  return p;
}
async function attach() {
  const base = `http://127.0.0.1:${await until('the app to start', () => /DevTools listening on ws:\/\/127\.0\.0\.1:(\d+)/.exec(said)?.[1], 30000)}`;
  const t = await until('its window', async () => { try { return (await (await fetch(`${base}/json/list`)).json()).find((x) => x.type === 'page' && x.url.startsWith('gallery:')); } catch { return null; } });
  const ws = new WebSocket(t.webSocketDebuggerUrl), open = new Map();
  let n = 0;
  await new Promise((r) => { ws.onopen = r; });
  const problems = [];
  ws.onmessage = (m) => {
    const d = JSON.parse(m.data);
    if (d.id) { open.get(d.id)(d); open.delete(d.id); } else if (d.method === 'Runtime.exceptionThrown') problems.push(d.params.exceptionDetails.exception?.description ?? d.params.exceptionDetails.text);
  };
  const cdp = (method, params = {}) => new Promise((r) => { open.set(++n, r); ws.send(JSON.stringify({ id: n, method, params })); });
  await cdp('Runtime.enable');
  await cdp('Page.enable');
  const js = async (expression) => { const r = await cdp('Runtime.evaluate', { expression, awaitPromise: true, returnByValue: true }); if (r.result.exceptionDetails) throw new Error(`${expression}: ${r.result.exceptionDetails.exception?.description}`); return r.result.result.value; };
  const codes = { ArrowLeft: 37, ArrowUp: 38, ArrowRight: 39, ArrowDown: 40, Escape: 27, Enter: 13, ' ': 32, Home: 36, End: 35 };
  const key = async (k, modifiers = 0) => { for (const type of ['rawKeyDown', 'keyUp']) await cdp('Input.dispatchKeyEvent', { type, key: k, modifiers, windowsVirtualKeyCode: codes[k] ?? k.toUpperCase().charCodeAt(0) }); await wait(40); };
  const click = async (selector, { count = 1, button = 'left', modifiers = 0 } = {}) => {
    const p = await js(`(() => { const e = document.querySelector(${JSON.stringify(selector)}); if (!e) return null; e.scrollIntoView({ block: 'nearest' }); const r = e.getBoundingClientRect(); return { x: r.x + r.width / 2, y: r.y + r.height / 2 }; })()`);
    assert.ok(p, `nothing to click: ${selector}`);
    for (let i = 1; i <= count; i++) for (const type of ['mousePressed', 'mouseReleased']) await cdp('Input.dispatchMouseEvent', { type, ...p, button, clickCount: i, modifiers });
    await wait(60);
  };
  const shot = async (name) => { const r = await cdp('Page.captureScreenshot', { format: 'png' }); fs.writeFileSync(path.join(out, `${name}.png`), Buffer.from(r.result.data, 'base64')); };
  const type = (text) => cdp('Input.insertText', { text });
  return { js, key, click, shot, type, cdp, problems, text: (s) => js(`document.querySelector(${JSON.stringify(s)})?.innerText ?? ''`), gone: (s) => js(`!document.querySelector(${JSON.stringify(s)}) || document.querySelector(${JSON.stringify(s)}).hidden`) };
}
const tile = (n) => `.tile[data-key="${n}"]`;
const video = (f) => JSON.parse(execFileSync(ffprobe, ['-v', 'error', '-show_streams', '-show_format', '-of', 'json', f], { encoding: 'utf8' }));
const step = (name) => console.log(`${((Date.now() - t0) / 1000).toFixed(1)}s  ${name}`);
const t0 = Date.now(), ctrl = process.platform === 'darwin' ? 4 : 2, shift = 8;

try {
  // Nothing there yet, then the console comes on.
  let gallery = launch();
  page = await attach();
  await until('the message', async () => (await page.text('#empty')).includes("Can't reach your PS5"), 20000);
  await page.shot('1-no-console');
  let console5 = ps5(port);
  await until('the stand-in', () => server.includes('ready'));
  await page.click('#empty .main');
  await until('the list', async () => (await page.js("document.querySelectorAll('.tile').length")) === 19);
  await until('every small picture', async () => (await page.js("[...document.querySelectorAll('.tile img')].filter((i) => i.classList.contains('on')).length")) >= 12, 20000);
  await wait(300);
  await page.shot('2-grid');
  assert.match(await page.text('#title p'), /^19 items/);
  step('list and small pictures');

  // Finding things.
  const list = await page.js("window.gallery.ask('state').then((s) => s.captures)"), clips = list.filter((c) => c.kind === 'video'), photos = list.filter((c) => c.kind === 'photo');
  await page.click('[data-kind=video]');
  assert.equal(await page.js("document.querySelectorAll('.tile').length"), clips.length);
  await page.click('[data-kind=all]');
  await page.key('f', ctrl);
  await page.type('harbour');
  assert.ok(await page.js("[...document.querySelectorAll('.tile')].every((t) => t.game.startsWith('Neon Harbour')) && document.querySelectorAll('.tile').length > 0"));
  await page.key('Escape');
  await page.click('#game');
  await page.shot('3-games');
  await page.key('ArrowDown');
  await page.key('Escape');
  assert.equal(await page.js("document.querySelectorAll('.tile').length"), 19);
  step('kind, search, game');

  // Picking.
  await page.key('Home');
  await page.key('ArrowRight', shift);
  await page.key('ArrowRight', shift);
  assert.match(await page.text('#title p'), /3 selected/);
  await page.key('a', ctrl);
  assert.match(await page.text('#title p'), /19 selected/);
  await page.key('Escape');
  await page.click(`${tile(photos[0].key)} .check`);
  await page.click(`${tile(photos[2].key)} .check`);
  assert.match(await page.text('#title p'), /2 selected/);
  step('keyboard and mouse selection');

  // Looking at a photo and a clip.
  await page.key('Escape');
  await page.click(tile(photos[0].key), { count: 2 });
  await until('the photo', () => page.js("document.querySelector('#viewer img')?.naturalWidth === 3840 && !document.querySelector('.wait')"));
  await page.shot('4-photo');
  await page.key('Escape');
  const clip = clips.filter((c) => c.hdr).sort((a, b) => b.duration - a.duration)[0];
  await page.click(tile(clip.key), { count: 2 });
  await until('the clip to play', () => page.js("document.querySelector('video')?.currentTime > 0.5"));
  assert.deepEqual(await page.js("(() => { const v = document.querySelector('video'); return [v.videoWidth, v.videoHeight, v.style.objectViewBox, Math.round(v.duration)]; })()"), [1920, 1088, 'inset(0px 0px 8px)', Math.round(clip.duration)]);
  await page.shot('5-clip');
  await page.js(`new Promise((r) => { const v = document.querySelector('video'); v.onseeked = () => r(); v.currentTime = ${clip.duration - 1.5}; })`);
  await until('playing on after a jump', () => page.js(`document.querySelector('video').currentTime > ${clip.duration - 1.2}`));
  await page.key(' ');
  assert.ok(await page.js("document.querySelector('video').paused || document.querySelector('video').ended"));
  await page.key('ArrowRight');
  await until('the next one', () => page.js(`!document.querySelector('#viewer .wait') && document.title !== 'PS5 Gallery'`));
  await page.key('Escape');
  assert.ok(await page.gone('#viewer'));
  step('viewer');

  // Saving in each format, one of them into a folder of its own.
  const press = async (keys, format) => {
    await page.key('Escape');
    for (const k of keys) await page.click(`${tile(k)} .check`);
    await page.click('#format');
    await page.js(`[...document.querySelectorAll('.popup button')].find((b) => b.innerText.startsWith('${format}')).click()`);
    const before = fs.existsSync(saved) ? fs.readdirSync(saved, { recursive: true }).length : 0;
    await page.key('s', ctrl);
    await until(`${format} to be saved`, async () => (await page.text('#bubble')).startsWith('Saved') && fs.readdirSync(saved, { recursive: true }).length > before, 120000);
    return fs.readdirSync(saved, { recursive: true }).map((f) => path.join(saved, f)).filter((f) => fs.statSync(f).isFile());
  };
  const small = clips.filter((c) => c.hdr).sort((a, b) => a.duration - b.duration)[0];
  let files = await press([small.key, photos[0].key], 'Standard');
  await page.shot('6-saved');
  const mp4 = files.find((f) => f.endsWith('.mp4')), v = video(mp4).streams.find((s) => s.codec_type === 'video');
  assert.deepEqual([v.codec_name, v.height, v.color_transfer, v.color_range, files.filter((f) => f.endsWith('.jpg')).length], ['h264', 1080, 'bt709', 'tv', 1]);
  await page.key(',', ctrl);
  await page.shot('7-settings');
  await page.click('#perGame');
  await page.js("document.querySelector('#sheet .main').click()");
  files = await press([small.key], 'HDR');
  const deep = files.find((f) => path.dirname(f) !== saved);
  assert.equal(video(deep).streams.find((s) => s.codec_type === 'video').codec_name, 'hevc');
  files = await press([small.key], 'Small');
  assert.ok(files.every((f) => !f.endsWith('.mp4') || fs.statSync(f).size <= 1e7 || f === deep || f === mp4));
  files = await press([photos[0].key], 'Original');
  assert.ok(files.some((f) => f.endsWith('.jxr')));
  step('saving: Standard, HDR, Small, Original, folder per game');

  // The phone.
  await page.click('#share');
  await until('the share menu', () => page.js("!!document.querySelector('.popup')"));
  await page.shot('8-share');
  await page.js("[...document.querySelectorAll('.popup button')].at(-1).click()");
  const url = await until('the code', () => page.text('#link'), 20000);
  await page.shot('9-phone');
  if (/^http/.test(url)) { const r = await fetch(url); assert.equal(r.status, 200); assert.ok(!(await r.text()).includes('.jxr')); assert.ok((await (await fetch(`${url}0`)).arrayBuffer()).byteLength > 1e5); }
  await page.js("document.querySelector('#phone .main').click()");
  await wait(300);
  await assert.rejects(fetch(url));
  step('send to a phone');

  // The clipboard. Not on a Mac: that is somebody's own clipboard, and the Mac has its own app.
  if (process.platform !== 'darwin') {
    await page.key('c', ctrl);
    await until('the copy', async () => { const said = await page.text('#bubble'); assert.ok(!said.startsWith("That didn't"), said); return said.startsWith('Copied'); }, 20000);
    if (process.env.AFTER_COPY) execFileSync(process.env.AFTER_COPY, { stdio: 'inherit', shell: true });
    step('copy');
  }

  // The console goes away and comes back.
  console5.kill();
  await wait(300);
  await page.key('r', ctrl);
  await until('the strip', async () => !(await page.gone('#offline')), 20000);
  await page.shot('a-gone');
  console5 = ps5(port);
  await wait(700);
  await page.click('#offline [data-do=refresh]');
  await until('the strip to go', () => page.gone('#offline'));
  step('console gone and back');

  // The other colours, then closing and opening again.
  await page.cdp('Emulation.setEmulatedMedia', { features: [{ name: 'prefers-color-scheme', value: 'light' }] });
  await page.shot('b-light');
  await page.cdp('Emulation.setEmulatedMedia', { features: [{ name: 'prefers-color-scheme', value: 'dark' }] });
  await page.shot('c-dark');
  assert.deepEqual(page.problems, []);
  const ended = new Promise((r) => gallery.on('exit', r));
  page.js('window.close()').catch(() => {});                                   // it goes before it can answer
  await Promise.race([ended, wait(8000).then(() => { throw new Error("it didn't close"); })]);
  const kept = JSON.parse(fs.readFileSync(path.join(home, 'settings.json')));
  assert.ok(kept.perGame && kept.address === `127.0.0.1:${port}` && !fs.readdirSync(path.join(home, 'files/work')).length);
  gallery = launch();
  page = await attach();
  await until('the list from last time', async () => (await page.js("document.querySelectorAll('.tile img.on').length")) > 5);
  page.js('window.close()').catch(() => {});                                   // it goes before it can answer
  await Promise.race([new Promise((r) => gallery.on('exit', r)), wait(8000)]);
  assert.ok(!/WRITE|CONCURRENT/.test(server), server.match(/.*(WRITE|CONCURRENT).*/)?.[0]);
  step('closed and opened again');
  console.log('OK');
} catch (e) {
  console.error(e, '\n', page?.problems, '\n', said.slice(-3000));
  await page?.shot('failed').catch(() => {});
  process.exitCode = 1;
} finally {
  for (const c of children) c.kill();
  await wait(500);
  try { fs.rmSync(home, { recursive: true, force: true, maxRetries: 5, retryDelay: 300 }); } catch { /* a temporary folder */ }
  process.exit();
}
