// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 theghostonline
import os from 'node:os';
import { FTP, connect } from './ftp.js';

export const capturesRoot = '/user/av_contents';

/// ftpsrv, etaHEN's own server, zftpd, and a server on the standard port.
export const usualPorts = [2121, 1337, 2122, 21];

/// Accepts "192.168.0.10", "192.168.0.10:2121" and "ftp://192.168.0.10:2121/".
export function parseAddress(typed) {
  const s = String(typed ?? '').trim().replace(/^[a-z]+:\/\//i, '').split('/')[0];
  const m = /^([A-Za-z0-9.-]+)(?::(\d{1,5}))?$/.exec(s);
  const port = Number(m?.[2] ?? 2121);
  return m && port > 0 && port < 65536 ? { host: m[1], port } : null;
}

export const showAddress = (a) => (a.port === 2121 ? a.host : `${a.host}:${a.port}`);

/// This computer's own addresses on home networks.
export function ownAddresses(all = os.networkInterfaces()) {
  const skip = /^(docker|br-|veth|virbr|vmnet|vboxnet|utun|tun|tap|wg|zt|tailscale|vEthernet)/i;
  return Object.entries(all).filter(([name]) => !skip.test(name)).flatMap(([, list]) => list)
    .filter((a) => a.family === 'IPv4' && !a.internal && /^(10\.|192\.168\.|172\.(1[6-9]|2\d|3[01])\.)/.test(a.address))
    .map((a) => a.address);
}

export function neighbours(own = ownAddresses()) {
  const nets = [...new Set(own.map((ip) => ip.replace(/\d+$/, '')))];
  return nets.flatMap((n) => Array.from({ length: 254 }, (_, i) => n + (i + 1))).filter((ip) => !own.includes(ip));
}

async function answers(host, port, wait) {
  try { (await connect(host, port, wait)).destroy(); return true; } catch { return false; }
}

async function isPS5(host, port) {
  let f;
  try {
    f = await FTP.open({ host, port }, { connectTimeout: 2000, timeout: 5000 });
    return (await f.list(capturesRoot)).some((e) => e.name === 'photo' || e.name === 'video');
  } catch { return false; } finally { f?.close(); }
}

/// Looks through the home network for a machine that answers FTP and has the PS5's captures folder.
export async function findPS5({ hosts = neighbours(), ports = usualPorts } = {}) {
  for (const port of ports) {
    const open = (await Promise.all(hosts.map(async (h) => (await answers(h, port, 1200)) && h))).filter(Boolean);
    for (const host of open) if (await isPS5(host, port)) return { host, port };
  }
  return null;
}
