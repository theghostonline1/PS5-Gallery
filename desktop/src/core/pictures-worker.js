// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 theghostonline
import fs from 'node:fs';
import { parentPort } from 'node:worker_threads';
import { finish } from './jpeg.js';

const code = fs.readFileSync(new URL('./pictures.wasm', import.meta.url));
let w;

async function start() {
  // The decoder's C library would like files and a console; it gets neither.
  const none = new Proxy({}, { get: (_, name) => (name === 'proc_exit' ? () => { throw new Error('exit'); } : () => 52), has: () => true });
  const module = await WebAssembly.compile(code), imports = {};
  for (const i of WebAssembly.Module.imports(module)) (imports[i.module] ??= {})[i.name] = none[i.name];
  w = (await WebAssembly.instantiate(module, imports)).exports;
  w._initialize();
}

const taken = () => Buffer.from(new Uint8Array(w.memory.buffer, w.out_ptr(), w.out_len()));
const must = (rc) => { if (rc < 0) throw new Error(`code ${rc}`); return rc; };

function photo({ format, date, game }) {
  const wide = format === 'hdr' && w.hdr() === 1;
  must(w.jpeg(wide ? 1 : 0, format === 'small' ? 85 : 93));
  const main = taken();
  const map = wide && must(w.gain_map(1, 90)) === 1 ? { jpeg: taken(), top: w.map_max() } : null;
  return finish(main, { date, game, wide }, map);
}

parentPort.on('message', async ({ id, op, data, options }) => {
  try {
    if (!w) await start();
    const p = w.alloc(data.length);
    if (!p) throw new Error('memory');
    new Uint8Array(w.memory.buffer, p, data.length).set(data);
    let rc;
    try { rc = w.open(p, data.length); } finally { w.dealloc(p); }
    must(rc);
    let out;
    if (op === 'thumb') { must(w.thumb(options.width, 80)); out = taken(); } else out = photo(options);
    w.close();
    const own = new Uint8Array(out);             // Electron won't hand over a Buffer's memory
    parentPort.postMessage({ id, out: own }, [own.buffer]);
  } catch (e) {
    w = null;                                    // a damaged picture may leave the decoder in any state: start afresh
    parentPort.postMessage({ id, error: String(e.message ?? e) });
  }
});
