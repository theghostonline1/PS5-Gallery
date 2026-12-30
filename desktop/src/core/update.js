// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 theghostonline
const repo = 'theghostonline1/PS5-Gallery';

export const newer = (a, b) => {
  const [x, y] = [a, b].map((v) => v.replace(/^v/, '').split('.').map(Number));
  for (let i = 0; i < 3; i++) if ((x[i] ?? 0) !== (y[i] ?? 0)) return (x[i] ?? 0) > (y[i] ?? 0);
  return false;
};

/// The latest release if it is newer than this one, else null. Any trouble counts as "nothing new".
export async function update(current, { api = `https://api.github.com/repos/${repo}/releases/latest`, feed = `https://github.com/${repo}/releases.atom`, get = fetch } = {}) {
  const ask = (u) => get(u, { headers: { 'User-Agent': 'PS5-Gallery', Accept: '*/*' }, signal: AbortSignal.timeout(10000) });
  try {
    let tag;
    const r = await ask(api);
    if (r.ok) tag = (await r.json()).tag_name;
    else tag = /\/releases\/tag\/([^"<]+)"/.exec(await (await ask(feed)).text())?.[1];      // GitHub limits how often one address may ask
    if (!/^v?\d+\.\d+(\.\d+)?$/.test(tag ?? '') || !newer(tag, current)) return null;
    return { version: tag.replace(/^v/, ''), url: `https://github.com/${repo}/releases/tag/${tag}` };
  } catch { return null; }
}
