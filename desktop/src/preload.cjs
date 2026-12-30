// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 theghostonline
const { contextBridge, ipcRenderer } = require('electron');
contextBridge.exposeInMainWorld('gallery', {
  ask: (what, value) => ipcRenderer.invoke('ask', what, value),
  on: (f) => { ipcRenderer.on('tell', (_, what, value) => f(what, value)); },
});
