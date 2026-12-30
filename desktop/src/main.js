// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 theghostonline
import { BrowserWindow, Menu, Notification, app, dialog, ipcMain, nativeImage, nativeTheme, protocol, shell } from 'electron';
import fs from 'node:fs';
import path from 'node:path';
import { curve, to709 } from './core/convert.js';
import { Library, formats } from './core/library.js';
import { ownAddresses, parseAddress, showAddress } from './core/network.js';
import { Phone } from './core/phone.js';
import { qrPath } from './core/qr.js';
import { Store } from './core/store.js';
import { update } from './core/update.js';
import { Media } from './media.js';
import { openSettings } from './settings.js';
import * as share from './share.js';

const here = import.meta.dirname, env = process.env, win = process.platform === 'win32';
const home = env.PS5GALLERY_HOME;                                              // tests keep apart from the real thing
app.setName('PS5 Gallery');
if (home) app.setPath('userData', home);
else app.setPath('userData', path.join(app.getPath('appData'), 'PS5 Gallery'));
if (win) app.setAppUserModelId('dev.theghostonline.ps5gallery');
protocol.registerSchemesAsPrivileged([{ scheme: 'gallery', privileges: { standard: true, secure: true, stream: true, supportFetchAPI: true } }]);

let window = null, library, media, settings, phone = null, notice = null, news = null, timer = null, last = 0, quitting = false;

if (!app.requestSingleInstanceLock()) app.quit(); else {
  app.on('second-instance', () => { if (window) { if (window.isMinimized()) window.restore(); window.focus(); } });
  app.whenReady().then(begin);
}

function begin() {
  const data = app.getPath('userData'), exe = win ? 'ffmpeg.exe' : 'ffmpeg';
  fs.mkdirSync(data, { recursive: true });
  settings = openSettings(path.join(data, 'settings.json'), { folder: env.PS5GALLERY_DOWNLOADS ?? path.join(app.getPath('downloads'), 'PS5 Gallery') });
  const tool = env.PS5GALLERY_FFMPEG ?? (app.isPackaged ? path.join(process.resourcesPath, exe) : path.join(here, '../build', process.platform, exe));
  const shrink = (jpeg, width) => {
    const i = nativeImage.createFromBuffer(jpeg);
    return i.isEmpty() || i.getSize().width <= width ? jpeg : i.resize({ width, quality: 'good' }).toJPEG(84);
  };
  library = new Library({ store: new Store(path.join(data, 'files')), tool, settings, shrink, ...(home ? { find: async () => null } : {}) });
  media = new Media(library, path.join(here, 'ui'));
  protocol.handle('gallery', (r) => media.answer(r));
  library.on('state', () => tell('state', state()));
  library.on('batch', () => tell('batch', batch()));
  library.on('thumb', (k) => tell('thumb', k));
  library.on('notice', say);
  library.on('soon', () => setTimeout(refreshQuietly, 15000));
  library.on('saved', (n) => {
    const text = n === 1 ? 'Saved a new capture.' : `Saved ${n} new captures.`;
    say({ text, show: [settings.folder] });
    if (!window?.isFocused() && Notification.isSupported()) new Notification({ title: 'PS5 Gallery', body: text, icon: win ? undefined : path.join(here, 'ui/icon.png') }).show();
  });
  open();
  refresh();
  schedule();
  setTimeout(() => { try { library.store.trim(); } catch { /* next time */ } }, 5000);
  lookForNews();
}

// The window

const colors = () => (nativeTheme.shouldUseDarkColors ? { back: '#1c1d21', text: '#f2f2f4' } : { back: '#f6f7f9', text: '#1b1c1f' });

function open() {
  const w = settings.window ?? { width: 1240, height: 820 };
  window = new BrowserWindow({
    ...w, minWidth: 820, minHeight: 520, title: 'PS5 Gallery', backgroundColor: colors().back, show: false, autoHideMenuBar: true,
    icon: win ? undefined : path.join(here, 'ui/icon.png'),
    ...(win ? { titleBarStyle: 'hidden', titleBarOverlay: overlay() } : {}),
    webPreferences: { preload: path.join(here, 'preload.cjs'), contextIsolation: true, sandbox: true, nodeIntegration: false, spellcheck: false },
  });
  if (process.platform !== 'darwin') Menu.setApplicationMenu(null);
  window.once('ready-to-show', () => window.show());
  window.webContents.setWindowOpenHandler(() => ({ action: 'deny' }));
  window.webContents.on('will-navigate', (e) => e.preventDefault());
  window.webContents.session.setPermissionRequestHandler((_, what, answer) => answer(what === 'fullscreen'));
  window.on('focus', () => { if (Date.now() - last > 15000) refresh(); });
  window.on('close', () => { settings.window = { ...window.getNormalBounds() }; settings.save(); });
  window.on('closed', () => { window = null; });
  nativeTheme.on('updated', () => { if (!window) return; window.setBackgroundColor(colors().back); if (win) window.setTitleBarOverlay(overlay()); });
  window.loadURL('gallery://app/index.html');
}
const overlay = () => ({ color: '#00000000', symbolColor: media?.arriving !== undefined && viewing ? '#ffffff' : colors().text, height: 56 });
let viewing = null;

app.on('window-all-closed', () => app.quit());
app.on('before-quit', (e) => {
  if (quitting || !library) return;
  quitting = true;
  e.preventDefault();
  phone?.close();
  Promise.race([library.close(), new Promise((r) => setTimeout(r, 3000))]).finally(() => app.exit());
});

const tell = (what, value) => { if (window && !window.webContents.isDestroyed()) window.webContents.send('tell', what, value); };

function say(n) {
  notice = n && { ...n, id: Date.now() };
  tell('notice', notice && { text: notice.text, problem: !!notice.problem, show: !!notice.show, id: notice.id });
}

function state() {
  return {
    phase: library.phase, why: library.why, address: settings.address ? showAddress(settings.address) : '', platform: process.platform, version: app.getVersion(), news,
    locale: locale(), format: settings.format, folder: settings.folder, perGame: settings.perGame, autoSave: settings.autoSave,
    captures: library.captures.map(({ key, kind, game, date, duration, hdr, width, height }) => ({ key, kind, game, date, duration, hdr, width, height })),
  };
}

/// A system without a language set says something like "en-US@posix", which isn't one.
function locale() {
  for (const l of [app.getSystemLocale(), app.getLocale()]) try { if (l) return Intl.getCanonicalLocales(l.split('@')[0])[0]; } catch { /* the next one */ }
  return 'en-GB';
}

const batch = () => { const b = library.batch; return b && { purpose: b.purpose, count: b.count, index: b.index, fraction: b.fraction, bytesPerSecond: b.bytesPerSecond, left: b.left }; };

// The list

function refresh() { last = Date.now(); return library.refresh(); }
function refreshQuietly() { if (library.phase === 'online' && !library.batch) { last = Date.now(); library.refresh({ quiet: true }); } }
/// While new captures are saved by themselves, look for them every two minutes.
function schedule() {
  clearInterval(timer);
  timer = settings.autoSave ? setInterval(() => (library.phase === 'online' ? refreshQuietly() : library.phase === 'offline' && refresh()), 120000) : null;
}

async function lookForNews() {
  if (!app.isPackaged || env.PS5GALLERY_HOME || Date.now() - settings.askedForUpdate < 86400e3) return;
  settings.askedForUpdate = Date.now();
  settings.save();
  news = await update(app.getVersion());
  if (news) tell('state', state());
}

// Share, save, copy, drag

let ready = null;                                                              // finished while the window was in the background

async function start(purpose, keys, target) {
  say(null);
  ready = null;
  // A phone can't open the console's own files.
  const got = await library.gather(purpose, keys, target === 'phone' && settings.format === 'original' ? 'standard' : settings.format);
  if (!got) return;
  const { files, items, clean } = got, n = files.length;
  try {
    if (purpose === 'save') {
      const saved = await library.save(files, items);
      if (clean) say({ text: n === 1 ? 'Saved.' : `Saved ${n} items.`, show: saved });
    } else if (purpose === 'copy') {
      await share.copy(files);
      if (clean) say({ text: n === 1 ? 'Copied. Paste it anywhere.' : `Copied ${n} items. Paste them anywhere.` });
    } else if (purpose === 'drag') {
      if (clean) say({ text: n === 1 ? 'Ready. Drag it again.' : 'Ready. Drag them again.' });
    } else if (target === 'phone') await showPhone(files);
    else if (window?.isFocused() || env.PS5GALLERY_HOME) await hand(target, files);
    else { ready = { target, files }; window?.flashFrame(true); say({ text: n === 1 ? 'Ready to share.' : `${n} items ready to share.`, show: null }); tell('ready', true); }
  } catch (e) { say({ text: purpose === 'save' ? `Couldn't save to ${settings.folder}. ${e.message}` : `That didn't work. ${e.message}`, problem: true }); }
}

async function hand(target, files) {
  const why = await share.send(target, files, window);
  if (why) say({ text: why, problem: true });
}

async function showPhone(files) {
  phone?.close();
  phone = new Phone();
  // The address in the same network as the PS5 is the one a phone at home can reach.
  const own = ownAddresses(), net = settings.address?.host.replace(/\d+$/, ''), host = own.find((a) => a.startsWith(net)) ?? own[0];
  if (!host) throw new Error("This computer isn't on a home network.");
  const url = await phone.open(files, host);
  tell('phone', { url, code: qrPath(url), count: files.length });
}

function drag(keys) {
  const files = keys.map((k) => library.get(k)).filter(Boolean).map((c) => library.store.readyFile(c, settings.format));
  if (!files.length) return false;
  if (files.includes(null)) { start('drag', keys); return false; }
  const thumb = library.store.thumbnail(library.get(keys[0]));
  let icon = nativeImage.createFromPath(thumb);
  icon = (icon.isEmpty() ? nativeImage.createFromPath(path.join(here, 'ui/icon.png')) : icon).resize({ width: 128 });
  window.webContents.startDrag({ file: files[0], files, icon });
  return true;
}

// What the window may ask for

const words = (v) => (Array.isArray(v) ? v.filter((x) => typeof x === 'string').slice(0, 5000) : []);
const actions = {
  state,
  refresh: () => { refresh(); },
  use: (typed) => { const a = parseAddress(typed); if (a) library.use(a); return !!a; },
  view: (key) => {
    viewing = typeof key === 'string' ? key : null;
    media.view(viewing);
    if (win) window.setTitleBarOverlay(overlay());
    // Without a graphics chip the player shows HDR values as they are, so the page has to convert them.
    return app.getGPUFeatureStatus().gpu_compositing === 'enabled' ? null : media.hdrClip().then((hdr) => (hdr ? { curve, to709 } : null));
  },
  arriving: () => media.arriving,
  targets: () => share.targets(),
  start: ({ purpose, keys, target }) => { if (['save', 'copy', 'share'].includes(purpose)) start(purpose, words(keys), String(target ?? '')); },
  drag: (keys) => drag(words(keys)),
  cancel: () => library.cancel(),
  ready: (go) => { const r = ready; ready = null; if (go && r) { say(null); hand(r.target, r.files); } },
  closePhone: () => { phone?.close(); phone = null; },
  show: () => { const f = notice?.show?.[0]; if (f) { if (f === settings.folder) shell.openPath(f); else shell.showItemInFolder(f); } },
  news: () => { if (news) shell.openExternal(news.url); },
  format: (f) => { if (formats.includes(f)) { settings.format = f; settings.save(); } },
  set: ({ perGame, autoSave }) => {
    if (typeof perGame === 'boolean') settings.perGame = perGame;
    if (typeof autoSave === 'boolean' && autoSave !== settings.autoSave) { settings.autoSave = autoSave; settings.autoSaveSince = Date.now(); schedule(); }
    settings.save();
    tell('state', state());
  },
  folder: async () => {
    const r = await dialog.showOpenDialog(window, { title: 'Save to', defaultPath: settings.folder, properties: ['openDirectory', 'createDirectory'] });
    if (!r.canceled && r.filePaths[0]) { settings.folder = r.filePaths[0]; settings.save(); tell('state', state()); }
  },
};
ipcMain.handle('ask', (e, what, value) => {
  if (e.senderFrame?.url.startsWith('gallery://app/') && Object.hasOwn(actions, what)) return actions[what](value);
  return undefined;
});
