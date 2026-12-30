// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 theghostonline
const { ask, on } = window.gallery;
const $ = (s, from = document) => from.querySelector(s);
const el = (tag, set = {}, ...inside) => { const e = Object.assign(document.createElement(tag), set); e.append(...inside); return e; };
const icon = (name) => { const s = document.createElementNS('http://www.w3.org/2000/svg', 'svg'), u = document.createElementNS('http://www.w3.org/2000/svg', 'use'); u.setAttribute('href', `#i-${name}`); s.append(u); return s; };

let state = { captures: [] }, shown = [], byKey = new Map(), tiles = new Map(), picked = new Set(), at = null, anchor = null, viewing = null, batch = null, notice = null, canShare = false;
const filter = { kind: 'all', game: '', text: '' };
const grid = $('#grid'), viewer = $('#viewer'), bubble = $('#bubble'), sheet = $('#sheet'), phone = $('#phone');
const formats = {
  hdr: ['HDR', 'best on HDR screens and newer phones'], standard: ['Standard', 'plays and looks right anywhere'],
  small: ['Small', 'clips under 10 MB, for Discord'], original: ['Original', 'exactly as on the PS5'],
};

// Words

const say = (d, o) => new Intl.DateTimeFormat(state.locale, o).format(d);
const midnight = (d) => new Date(d).setHours(0, 0, 0, 0);
function dayName(day) {
  const today = midnight(Date.now());
  if (day === today) return 'Today';
  if (day === midnight(today - 43200e3)) return 'Yesterday';
  return say(day, new Date(day).getFullYear() === new Date().getFullYear() ? { weekday: 'long', day: 'numeric', month: 'long' } : { day: 'numeric', month: 'long', year: 'numeric' });
}
const clock = (s) => { s = Math.round(s); const two = (n) => String(n).padStart(2, '0'); return !s ? 'Video' : s >= 3600 ? `${Math.floor(s / 3600)}:${two(Math.floor(s / 60) % 60)}:${two(s % 60)}` : `${Math.floor(s / 60)}:${two(s % 60)}`; };
const plain = (s) => s.normalize('NFKD').replace(/[\u0300-\u036f™®©]/g, '').toLowerCase();

// The grid

const watcher = new IntersectionObserver((list) => { for (const e of list) if (e.isIntersecting) { watcher.unobserve(e.target); load(e.target); } }, { root: grid, rootMargin: '500px' });
function load(tile, again = false) {
  const img = $('img', tile);
  img.onload = () => img.classList.add('on');
  img.onerror = () => { tile.wanting = true; };                                // it comes with a 'thumb' message once the console has sent it
  img.src = `gallery://media/thumb/${tile.dataset.key}${again ? `?${Date.now()}` : ''}`;
}

function makeTile(c) {
  const t = el('div', { className: 'tile', draggable: true });
  t.dataset.key = c.key;
  t.setAttribute('role', 'option');
  t.setAttribute('aria-label', `${c.kind === 'video' ? 'Video' : 'Photo'}, ${c.game}, ${say(c.date, { dateStyle: 'long', timeStyle: 'short' })}`);
  const pic = el('div', { className: 'pic' }, el('img', { alt: '', draggable: false }), el('span', { className: 'check' }, icon('check')));
  if (c.kind === 'video') pic.append(el('span', { className: 'length' }, icon('play'), clock(c.duration)));
  t.append(pic, el('div', { className: 'what' }, el('b', { textContent: c.game, title: c.game }), el('time', { textContent: say(c.date, { timeStyle: 'short' }) })));
  watcher.observe(t);
  return t;
}

function rebuild() {
  const kinds = state.captures.filter((c) => filter.kind === 'all' || c.kind === filter.kind), text = plain(filter.text).split(/\s+/).filter(Boolean);
  if (filter.game && !kinds.some((c) => c.game === filter.game)) filter.game = '';
  shown = kinds.filter((c) => (!filter.game || c.game === filter.game) && text.every((w) => plain(c.game).includes(w)));
  byKey = new Map(state.captures.map((c) => [c.key, c]));
  for (const k of tiles.keys()) if (!byKey.has(k)) tiles.delete(k);
  const keep = new Set(shown.map((c) => c.key));
  picked = new Set([...picked].filter((k) => keep.has(k)));
  if (!keep.has(at)) at = null;
  const days = new Map();
  for (const c of shown) { const d = midnight(c.date); if (!days.has(d)) days.set(d, []); days.get(d).push(c); }
  const top = grid.scrollTop;
  grid.replaceChildren(...[...days].map(([day, list]) => {
    const all = el('button', { textContent: 'Select', tabIndex: -1 });
    all.onclick = () => { const keys = list.map((c) => c.key), every = keys.every((k) => picked.has(k)); for (const k of keys) if (every) picked.delete(k); else picked.add(k); mark(); };
    const holder = el('div', { className: 'tiles' });
    for (const c of list) {
      let t = tiles.get(c.key);
      if (!t || t.duration !== c.duration || t.game !== c.game) { t = makeTile(c); Object.assign(t, { duration: c.duration, game: c.game }); tiles.set(c.key, t); }
      holder.append(t);
    }
    return el('section', { className: 'day' }, el('h2', {}, dayName(day), el('small', { textContent: list.length }), all), holder);
  }));
  if (!shown.length) grid.append(el('p', { className: 'nothing', textContent: 'Nothing here' }));
  grid.scrollTop = top;
  mark();
}

function mark() {
  for (const [k, t] of tiles) { t.setAttribute('aria-selected', picked.has(k)); t.classList.toggle('at', k === at); }
  head();
}

function head() {
  const c = viewing && byKey.get(viewing), n = shown.length, busy = ['loading', 'searching'].includes(state.phase), acting = targets();
  $('#title h1').textContent = c ? c.game : 'PS5 Gallery';
  $('#title p').textContent = c ? say(c.date, { dateStyle: 'long', timeStyle: 'short' })
    : !state.captures.length ? '' : `${n === 1 ? '1 item' : `${n} items`}${picked.size ? `, ${picked.size} selected` : ''}${busy ? ' · updating' : ''}`;
  document.title = c ? `${c.game} · PS5 Gallery` : 'PS5 Gallery';
  $('#back').hidden = !c;
  for (const id of ['#kinds', '#game', '#find']) $(id).hidden = !!c || !state.captures.length;
  for (const id of ['#save', '#share']) $(id).disabled = !acting.length || !!batch;
  $('#share').hidden = !canShare;
  for (const b of document.querySelectorAll('#kinds button')) b.setAttribute('aria-checked', b.dataset.kind === filter.kind);
  $('#game span').textContent = filter.game || 'All games';
  $('#format span').textContent = formats[state.format]?.[0] ?? '';
}

const targets = () => (viewing ? [viewing] : shown.filter((c) => picked.has(c.key)).map((c) => c.key));
function columns() { const t = tiles.get(at)?.parentElement; return t ? getComputedStyle(t).gridTemplateColumns.split(' ').length : 1; }
function go(key, extend) {
  at = key;
  if (extend) {
    const [a, b] = [anchor ?? key, key].map((k) => shown.findIndex((c) => c.key === k)).sort((x, y) => x - y);
    picked = new Set(shown.slice(Math.max(0, a), b + 1).map((c) => c.key));
  } else { picked = new Set([key]); anchor = key; }
  mark();
  tiles.get(key)?.scrollIntoView({ block: 'nearest' });
}
/// Up and down keep to the column, from one day to the next.
function move(dx, dy, extend) {
  if (!shown.length) return;
  const i = shown.findIndex((c) => c.key === at);
  if (i < 0) return go(shown[0].key, false);
  if (dx) return shown[i + dx] && go(shown[i + dx].key, extend);
  const from = tiles.get(at), n = columns(), row = [...from.parentElement.children], k = row.indexOf(from), col = k % n;
  if (row[k + dy * n]) return go(row[k + dy * n].dataset.key, extend);
  if (dy > 0 && Math.floor(k / n) < Math.floor((row.length - 1) / n)) return go(row.at(-1).dataset.key, extend);
  const next = (dy > 0 ? from.closest('.day').nextElementSibling : from.closest('.day').previousElementSibling)?.querySelector('.tiles');
  if (!next) return;
  const list = [...next.children], start = dy > 0 ? 0 : Math.floor((list.length - 1) / n) * n;
  go(list[Math.min(start + col, list.length - 1)].dataset.key, extend);
}

grid.addEventListener('mousedown', (e) => {
  const t = e.target.closest('.tile');
  if (!t) { if (!e.target.closest('button') && picked.size) { picked.clear(); mark(); } return; }
  const k = t.dataset.key;
  if (e.button === 2) { if (!picked.has(k)) go(k, false); return; }
  if (e.button) return;
  if (e.shiftKey) { anchor ??= k; go(k, true); } else if (e.ctrlKey || e.metaKey || e.target.closest('.check')) {
    if (picked.has(k)) picked.delete(k); else { picked.add(k); anchor = k; }
    at = k;
    mark();
  } else if (!picked.has(k)) go(k, false); else at = k;
});
grid.addEventListener('click', (e) => { const t = e.target.closest('.tile'); if (t && !e.shiftKey && !e.ctrlKey && !e.metaKey && !e.target.closest('.check') && picked.size > 1) go(t.dataset.key, false); });
grid.addEventListener('dblclick', (e) => { const t = e.target.closest('.tile'); if (t && !e.target.closest('.check')) view(t.dataset.key); });
grid.addEventListener('dragstart', (e) => { e.preventDefault(); const t = e.target.closest?.('.tile'); if (t && !batch) ask('drag', picked.has(t.dataset.key) ? targets() : [t.dataset.key]); });
grid.addEventListener('contextmenu', (e) => {
  const t = e.target.closest('.tile');
  if (!t) return;
  e.preventDefault();
  const c = byKey.get(t.dataset.key), many = picked.size > 1 ? ` ${picked.size} items` : '';
  popup({ x: e.clientX, y: e.clientY }, [
    { name: c.kind === 'video' ? 'Play' : 'Open', run: () => view(c.key) }, null,
    ...(canShare ? [{ name: many ? `Share${many}…` : 'Share…', run: () => shareMenu({ x: e.clientX, y: e.clientY }) }] : []),
    { name: `Copy${many}`, run: () => start('copy') }, { name: `Save${many}`, run: () => start('save') },
  ], true);
});

// Menus

function popup(where, items, bare = false) {
  $('.popup')?.remove();
  const box = el('div', { className: `popup${bare ? ' plain' : ''}`, popover: 'auto' }), before = document.activeElement;
  box.setAttribute('role', 'menu');
  for (const i of items) {
    if (!i) { box.append(el('hr')); continue; }
    const b = el('button', { onclick: () => { box.hidePopover(); i.run(); } }, icon('check'), i.name);
    b.setAttribute('role', bare ? 'menuitem' : 'menuitemradio');
    if (!bare) b.setAttribute('aria-checked', !!i.on);
    if (i.note !== undefined) b.append(el('small', { textContent: i.note }));
    box.append(b);
  }
  box.addEventListener('keydown', (e) => {
    const all = [...box.querySelectorAll('button')], n = all.indexOf(document.activeElement), by = { ArrowDown: 1, ArrowUp: -1 }[e.key];
    if (by) { e.preventDefault(); all.at((n + by) % all.length).focus(); }
    e.stopPropagation();
  });
  box.addEventListener('toggle', (e) => { if (e.newState === 'closed') { box.remove(); if (document.activeElement === document.body) before?.focus(); } });
  document.body.append(box);
  box.showPopover();
  const r = where.getBoundingClientRect?.() ?? { left: where.x, right: where.x, bottom: where.y }, w = box.offsetWidth, h = box.offsetHeight;
  box.style.left = `${Math.max(8, Math.min(r.left, innerWidth - w - 8))}px`;
  box.style.top = `${Math.max(8, Math.min(r.bottom + 4, innerHeight - h - 8))}px`;
  ($('[aria-checked=true]', box) ?? $('button', box))?.focus();
}

$('#game').onclick = (e) => {
  const count = new Map();
  for (const c of state.captures) if (filter.kind === 'all' || c.kind === filter.kind) count.set(c.game, (count.get(c.game) ?? 0) + 1);
  const total = [...count.values()].reduce((a, b) => a + b, 0), pick = (g) => () => { filter.game = g; grid.scrollTop = 0; rebuild(); };
  popup(e.currentTarget, [{ name: 'All games', note: total, on: !filter.game, run: pick('') }, null,
    ...[...count].sort((a, b) => b[1] - a[1] || a[0].localeCompare(b[0])).map(([g, n]) => ({ name: g, note: n, on: g === filter.game, run: pick(g) }))]);
};
$('#format').onclick = (e) => popup(e.currentTarget, Object.entries(formats).map(([id, [name, note]]) => ({ name, note, on: id === state.format, run: () => { state.format = id; ask('format', id); head(); } })));
async function shareMenu(where) {
  const keys = targets(), list = await ask('targets');
  if (keys.length) popup(where, [...list.map((t) => ({ name: t.name, run: () => start('share', t.id, keys) })), { name: 'Send to a phone…', run: () => start('share', 'phone', keys) }], true);
}
$('#share').onclick = (e) => shareMenu(e.currentTarget);
$('#save').onclick = () => start('save');
$('#back').onclick = () => view(null);
for (const b of document.querySelectorAll('#kinds button')) b.onclick = () => { filter.kind = b.dataset.kind; grid.scrollTop = 0; rebuild(); };
$('#find input').oninput = (e) => { filter.text = e.target.value; grid.scrollTop = 0; rebuild(); };
const start = (purpose, target, keys = targets()) => { if (keys.length && !batch) ask('start', { purpose, target, keys }); };

// One capture, large

let closing = () => {};
function view(key) {
  closing();
  closing = () => {};
  const c = key && byKey.get(key);
  if (!c) {
    if (viewing) { const k = viewing; viewing = null; ask('view', null); viewer.hidden = true; viewer.replaceChildren(); document.body.classList.remove('viewing'); grid.focus({ focusVisible: false }); if (tiles.has(k)) go(k, false); head(); }
    return;
  }
  viewing = key;
  document.body.classList.add('viewing');
  viewer.hidden = false;
  const i = shown.findIndex((x) => x.key === key), stage = el('div', { className: 'stage' }), first = el('img', { alt: '', src: `gallery://media/thumb/${key}` });
  const text = el('p'), wait = el('div', { className: 'wait' }, el('div', { className: 'spin' }), text), arriving = el('div', { className: 'arriving', hidden: true });
  first.onerror = () => first.remove();
  stage.append(first, wait, arriving);
  const trouble = async (url) => {
    let why = 'This one could not be shown.';
    try { const r = await fetch(url); if (!r.ok) why = await r.text() || why; } catch { /* the words above do */ }
    if (viewing !== key) return;
    wait.remove();
    stage.append(el('p', { className: 'problem', textContent: why }));
  };
  if (c.kind === 'photo') {
    const url = `gallery://media/photo/${key}`, img = el('img', { alt: `${c.game}, ${$('#title p').textContent}` });
    img.onload = () => { first.remove(); wait.remove(); };
    img.onerror = () => trouble(url);
    img.src = url;
    stage.append(img);
    ask('view', key);
    closing = () => { img.onload = img.onerror = null; img.src = ''; };
  } else {
    const v = el('video', { controls: true, autoplay: true, playsInline: true, controlsList: 'nodownload noremoteplayback', disablePictureInPicture: true });
    v.style.visibility = 'hidden';
    // The console pads 1080 lines to 1088, and the player would show the rubbish in the extra ones.
    v.onloadedmetadata = () => { const extra = v.videoHeight - ((c.height > 0 ? c.height : [1080, 2160].find((h) => v.videoHeight - h > 0 && v.videoHeight - h < 64)) ?? v.videoHeight); if (extra > 0 && extra < 64) v.style.objectViewBox = `inset(0 0 ${extra}px 0)`; };
    v.onloadeddata = () => { v.style.visibility = ''; first.remove(); wait.remove(); };
    v.onerror = () => { if (v.getAttribute('src')) trouble(v.src); };
    stage.append(v);
    const tick = setInterval(async () => {
      const a = await ask('arriving');
      if (viewing !== key || !a) return;
      const p = `${Math.floor(a.fraction * 100)}%`;
      text.textContent = a.fraction ? p : '';
      arriving.hidden = a.fraction >= 1 || wait.isConnected;
      arriving.textContent = `Still arriving, ${p}`;
    }, 400);
    ask('view', key).then((hdr) => {
      if (viewing !== key) return;
      if (hdr) { stage.append(converter(hdr)); v.style.filter = 'url(#hdr)'; }
      v.src = `gallery://media/clip/${key}`;
    });
    closing = () => { clearInterval(tick); v.pause(); v.removeAttribute('src'); v.load(); };
  }
  const step = (by, cls, name, title) => { if (shown[i + by]) { const b = el('button', { className: `step ${cls}`, title, onclick: () => view(shown[i + by].key) }, icon(name)); b.setAttribute('aria-label', title); stage.append(b); } };
  step(-1, 'newer', 'left', 'Newer');
  step(1, 'older', 'right', 'Older');
  viewer.replaceChildren(stage);
  head();
}

// Keys

document.addEventListener('keydown', (e) => {
  if (sheet.open || phone.open || $('.popup:popover-open')) return;
  const typing = e.target.matches('input'), mod = e.ctrlKey || e.metaKey, k = e.key;
  const done = (f) => { e.preventDefault(); e.stopPropagation(); f(); };
  if (mod && !e.altKey) {
    const key = k.toLowerCase();
    if (key === 's') done(() => start('save'));
    else if (key === 'r') done(() => ask('refresh'));
    else if (key === ',') done(openSheet);
    else if (key === 'f') done(() => { if (viewing) view(null); $('#find input').select(); });
    else if (key === 'q') done(() => window.close());
    else if (key === 'c' && !typing) done(() => start('copy'));
    else if (key === 'a' && !typing && !viewing) done(() => { picked = new Set(shown.map((c) => c.key)); mark(); });
    return;
  }
  if (k === 'F5') return done(() => ask('refresh'));
  if (typing) { if (k === 'Escape') done(() => { e.target.value = filter.text = ''; rebuild(); grid.focus(); }); else if (k === 'ArrowDown' || k === 'Enter') done(() => { grid.focus(); if (!at) move(1, 0); }); return; }
  if (viewing) {
    const i = shown.findIndex((c) => c.key === viewing), video = $('video', viewer);
    if (k === 'ArrowLeft') done(() => shown[i - 1] && view(shown[i - 1].key));
    else if (k === 'ArrowRight') done(() => shown[i + 1] && view(shown[i + 1].key));
    else if (k === 'Escape') { if (!document.fullscreenElement) done(() => view(null)); }
    else if (k === ' ' && !e.target.matches('button')) done(() => { if (!video) view(null); else if (video.paused) video.play(); else video.pause(); });
    return;
  }
  const by = { ArrowLeft: [-1, 0], ArrowRight: [1, 0], ArrowUp: [0, -1], ArrowDown: [0, 1] }[k];
  if (by) done(() => { grid.focus(); move(...by, e.shiftKey); });
  else if ((k === 'Enter' || k === ' ') && !e.target.matches('button') && (at || picked.size)) done(() => view(at ?? targets()[0]));
  else if (k === 'Escape') done(() => { picked.clear(); mark(); });
  else if (k === 'Home' || k === 'End') done(() => { grid.focus(); if (shown.length) go(shown.at(k === 'Home' ? 0 : -1).key, e.shiftKey); });
}, true);

// Settings, phone, messages

function openSheet() {
  $('#address').value = state.address;
  $('.hint').classList.remove('bad');
  fillSheet();
  if (!sheet.open) sheet.showModal();
}
function fillSheet() {
  $('#folder').textContent = `\u200e${state.folder}`;
  $('#folder').title = state.folder;
  $('#perGame').checked = state.perGame;
  $('#autoSave').checked = state.autoSave;
  $('#version').textContent = `Version ${state.version}`;
}
/// The PS5's own HDR to SDR conversion as a picture filter: its curve, then BT.2020 to BT.709 in linear light.
function converter({ curve, to709 }) {
  const box = document.createElement('div'), table = curve.join(' ');
  box.innerHTML = `<svg width="0" height="0"><filter id="hdr" x="0" y="0" width="1" height="1">
    <feComponentTransfer color-interpolation-filters="sRGB">${['R', 'G', 'B'].map((c) => `<feFunc${c} type="table" tableValues="${table}"/>`).join('')}</feComponentTransfer>
    <feColorMatrix color-interpolation-filters="linearRGB" values="${to709.map((m) => `${m.join(' ')} 0 0`).join(' ')} 0 0 0 1 0"/></filter></svg>`;
  return box.firstChild;
}

async function connect() { if (await ask('use', $('#address').value)) sheet.close(); else $('.hint').classList.add('bad'); }
$('#settings').onclick = openSheet;
$('#connect').onclick = connect;
$('#address').onkeydown = (e) => { if (e.key === 'Enter') { e.preventDefault(); connect(); } };
$('#choose').onclick = () => ask('folder');
$('#perGame').onchange = (e) => ask('set', { perGame: e.target.checked });
$('#autoSave').onchange = (e) => ask('set', { autoSave: e.target.checked });
phone.onclose = () => ask('closePhone');
document.addEventListener('click', (e) => { const d = e.target.dataset?.do; if (d === 'settings') openSheet(); else if (d) ask(d); });

function strips() {
  const has = state.captures.length > 0, off = state.phase === 'offline';
  $('#offline').hidden = !(off && has);
  $('#offline span').textContent = state.why;
  $('#news').hidden = !state.news;
  $('#news span').textContent = state.news ? `PS5 Gallery ${state.news.version} is out.` : '';
  grid.hidden = !has;
  const empty = $('#empty');
  empty.hidden = has;
  if (has) return;
  const b = (textContent, d, main) => { const x = el('button', { textContent, className: main ? 'main' : '' }); x.dataset.do = d; return x; };
  if (off) empty.replaceChildren(el('h2', { textContent: "Can't reach your PS5" }), el('p', { textContent: state.why }), el('div', {}, b('Enter address…', 'settings'), b('Try again', 'refresh', true)));
  else if (state.phase === 'online') empty.replaceChildren(el('h2', { textContent: 'No screenshots or clips yet' }), el('p', { textContent: 'Press Create on your controller, then refresh.' }), el('div', {}, b('Refresh', 'refresh')));
  else empty.replaceChildren(el('div', { className: 'spin' }), el('p', { textContent: state.phase === 'searching' ? 'Looking for your PS5…' : 'Reading your captures…' }));
}

let fade;
function showBubble() {
  clearTimeout(fade);
  bubble.hidden = !batch && !notice;
  bubble.classList.toggle('problem', !batch && !!notice?.problem);
  if (batch) {
    if (!$('.job', bubble)) {
      bubble.replaceChildren(el('div', { className: 'job' }, el('div'), el('progress', { max: 1 }), el('small')), el('button', { textContent: 'Cancel', onclick: () => ask('cancel') }));
      $('progress', bubble).setAttribute('aria-label', 'Progress');
    }
    const s = batch.bytesPerSecond, left = batch.left / s, size = s >= 1e6 ? `${(s / 1e6).toFixed(1)} MB` : `${Math.ceil(s / 1e3)} kB`;
    $('.job div', bubble).textContent = batch.count === 1 ? 'Getting it ready' : `Getting ${batch.index + 1} of ${batch.count} ready`;
    $('progress', bubble).value = batch.fraction;
    $('small', bubble).textContent = `${Math.floor(batch.fraction * 100)}%${s > 0 ? `, ${size}/s, about ${left < 60 ? `${Math.max(1, Math.round(left))} s` : `${Math.ceil(left / 60)} min`} left` : ''}`;
  } else if (notice) {
    bubble.replaceChildren(el('span', { textContent: notice.text }));
    if (notice.ready) bubble.append(el('button', { textContent: 'Share', className: 'main', onclick: () => ask('ready', true) }), el('button', { textContent: 'Dismiss', onclick: () => { ask('ready', false); notice = null; showBubble(); } }));
    else {
      if (notice.show) bubble.append(el('button', { textContent: 'Show in folder', onclick: () => { ask('show'); notice = null; showBubble(); } }));
      fade = setTimeout(() => { notice = null; showBubble(); }, notice.problem ? 12000 : 6000);
    }
  }
}

function take(s) {
  const same = JSON.stringify(s.captures) === JSON.stringify(state.captures) && s.locale === state.locale, back = s.phase === 'online' && state.phase !== 'online';
  state = s;
  document.body.className = `${s.platform}${viewing ? ' viewing' : ''}`;
  if (!same) rebuild(); else head();
  strips();
  if (sheet.open) fillSheet();
  if (back) for (const t of tiles.values()) if (t.wanting) { t.wanting = false; load(t, true); }
}
on((what, v) => {
  if (what === 'state') take(v);
  else if (what === 'batch') { batch = v; showBubble(); head(); }
  else if (what === 'notice') { notice = v; showBubble(); }
  else if (what === 'ready') { if (notice) { notice.ready = true; showBubble(); } }
  else if (what === 'thumb') { const t = tiles.get(v); if (t?.wanting) { t.wanting = false; load(t, true); } }
  else if (what === 'phone') {
    $('#code').innerHTML = `<svg viewBox="0 0 ${v.code.size} ${v.code.size}" shape-rendering="crispEdges" role="img" aria-label="QR code"><path d="${v.code.d}"/></svg>`;
    $('#link').textContent = v.url;
    if (!phone.open) phone.showModal();
  }
});
canShare = true;
take(await ask('state'));
grid.focus({ focusVisible: false });
