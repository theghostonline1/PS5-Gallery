// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 theghostonline
import fs from 'node:fs';
import { formats } from './core/library.js';
import { parseAddress, showAddress } from './core/network.js';

/// What the app remembers between runs. A damaged file only means starting over.
export function openSettings(file, defaults) {
  let kept = {};
  try { kept = JSON.parse(fs.readFileSync(file, 'utf8')) ?? {}; } catch { /* first run */ }
  const s = {
    address: kept.address ? parseAddress(kept.address) : null,
    format: formats.includes(kept.format) ? kept.format : 'standard',
    folder: typeof kept.folder === 'string' && kept.folder ? kept.folder : defaults.folder,
    perGame: kept.perGame === true,
    autoSave: kept.autoSave === true,
    autoSaveSince: Number(kept.autoSaveSince) || 0,
    autoSaved: Array.isArray(kept.autoSaved) ? kept.autoSaved : [],
    window: kept.window && Number.isFinite(kept.window.width) ? kept.window : null,
    askedForUpdate: Number(kept.askedForUpdate) || 0,
  };
  Object.defineProperty(s, 'save', { value: () => {
    try {
      fs.writeFileSync(`${file}.new`, JSON.stringify({ ...s, address: s.address && showAddress(s.address) }, null, 1));
      fs.renameSync(`${file}.new`, file);
    } catch { /* it asks again next time */ }
  } });
  return s;
}
