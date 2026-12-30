// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 theghostonline
// Handing files to the rest of the system: the Windows share panel, what a Linux desktop has, and the clipboard.
import { execFile, spawn } from 'node:child_process';
import fs from 'node:fs';
import { createRequire } from 'node:module';
import path from 'node:path';
import { pathToFileURL } from 'node:url';
import { ClipboardItem, clipboard } from 'electron';

/// The small native part for Windows (native/windows.cc): the share panel, and files on the clipboard.
let windows = null;
if (process.platform === 'win32') try { windows = createRequire(import.meta.url)('./windows.node'); } catch { /* the menu then does without */ }

const run = (tool, args, ms = 4000) => new Promise((r) => { execFile(tool, args, { timeout: ms, windowsHide: true }, (e, out) => r(e ? null : out)); });
const start = (tool, args) => new Promise((r) => {
  const p = spawn(tool, args, { detached: true, stdio: 'ignore' });
  p.on('error', () => r(false));
  p.on('spawn', () => { p.unref(); r(true); });
});
const found = (tool) => (process.env.PATH ?? '').split(':').some((d) => { try { fs.accessSync(path.join(d, tool), fs.constants.X_OK); return true; } catch { return false; } });

/// What this computer can send files to, as { id, name }.
export async function targets() {
  if (process.platform === 'win32') return windows?.canShare() ? [{ id: 'windows', name: 'Share with Windows…' }] : [];
  if (process.platform !== 'linux') return [];
  const out = [];
  if (found('kdeconnect-cli')) {
    for (const l of (await run('kdeconnect-cli', ['-a', '--id-name-only']) ?? '').split('\n')) {
      const m = /^([\w-]+) (.+)$/.exec(l.trim());
      if (m) out.push({ id: `kde:${m[1]}`, name: `${m[2]} (KDE Connect)` });
    }
  }
  if (found('xdg-email')) out.push({ id: 'email', name: 'Email…' });
  if (found('bluetooth-sendto') || found('blueman-sendto')) out.push({ id: 'bluetooth', name: 'Bluetooth…' });
  return out;
}

/// Resolves to null, or to words about what went wrong.
export async function send(id, files, window) {
  if (id === 'windows') { try { windows.share(window.getNativeWindowHandle(), files, files.length === 1 ? path.parse(files[0]).name : `${files.length} PS5 captures`); return null; } catch (e) { return `Windows couldn't open its share panel (${e.message}).`; } }
  if (id.startsWith('kde:')) {
    for (const f of files) if (await run('kdeconnect-cli', ['-d', id.slice(4), '--share', f], 15000) === null) return "KDE Connect couldn't send it.";
    return null;
  }
  if (id === 'email') return await start('xdg-email', files.flatMap((f) => ['--attach', f])) ? null : "The mail app didn't open.";
  if (id === 'bluetooth') return await start(found('bluetooth-sendto') ? 'bluetooth-sendto' : 'blueman-sendto', files) ? null : "Bluetooth sharing didn't open.";
  return null;
}

export async function copy(files) {
  if (process.platform === 'win32') {
    if (windows) return windows.copy(files);
    const list = files.map((f) => `'${f.replaceAll("'", "''")}'`).join(',');
    if (await run('powershell.exe', ['-NoProfile', '-NonInteractive', '-Command', `Set-Clipboard -LiteralPath ${list}`], 20000) === null) throw new Error('the clipboard is busy');
    return;
  }
  // As the system's own file formats: Nautilus and its relatives want the second one.
  const raw = (type, text) => [`electron application/osclipboard;format="${type}"`, new Blob([text])], urls = files.map((f) => pathToFileURL(f).href);
  await clipboard.write([new ClipboardItem(Object.fromEntries(process.platform === 'darwin' ? [raw('public.file-url', urls[0])]
    : [raw('text/uri-list', urls.map((u) => `${u}\r\n`).join('')), raw('x-special/gnome-copied-files', `copy\n${urls.join('\n')}`)]))]);
}
