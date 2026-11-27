// Library: the shared media library (window.orc.media) with groups, links and generation.
// Rename, retag and delete work on every app's files because the manifest declares mediaManage.
(function () {
  'use strict';
  const PAGE = 60;
  const THUMB = 360;
  const MEDIA_TYPE = 'application/x-orc-media';
  const KINDS = [['', 'All'], ['image', 'Images'], ['video', 'Video'], ['audio', 'Audio'], ['link', 'Links'], ['file', 'Files']];
  const TINTS = ['rose', 'amber', 'sage', 'teal', 'sky', 'plum', 'stone'];
  const MAX_JOBS = 2;
  const MAX_QUEUE = 8;
  const MAX_REFS = 4;
  const $ = (s) => document.querySelector(s);
  const NS = 'http://www.w3.org/2000/svg';

  // ---- Generators: one entry per kind of media Create can make. ----
  // run(req) returns { dataURL, tags } (saved with orc.media.put), or { relativePath, tags } (a file in the app's data
  // folder, saved with orc.media.importFile), or { item } when the generator already saved it. `unavailable` is the
  // text shown while available() is false.
  const GENERATORS = {
    image: {
      label: 'Image', placeholder: 'Describe the picture. Pick reference pictures to keep a character or a style.',
      aspects: ['1:1', '4:5', '16:9', '9:16'], supports: { refs: true, transparent: true },
      available: () => !!(window.orc && window.orc.ai && window.orc.ai.generateImage),
      hint: 'Takes 20 to 90 seconds. You can keep working meanwhile.',
      async run(req) {
        const result = await window.orc.ai.generateImage({ prompt: req.prompt, aspect: req.aspect, transparent: req.transparent, images: req.refs });
        return { dataURL: result.dataURL, tags: ['generated', 'image'] };
      },
    },
    video: {
      label: 'Video', placeholder: 'Describe the shot: what moves, how the camera moves, the light and the mood.',
      aspects: ['16:9', '9:16', '1:1'], durations: [5, 10], modes: [['text', 'From text'], ['image', 'From a picture']],
      supports: { refs: true }, maxRefs: 1,
      // Needs window.orc.ai.generateVideo({ prompt, image?, aspect, duration }) in the host. It is not in Orc yet.
      available: () => !!(window.orc && window.orc.ai && window.orc.ai.generateVideo),
      unavailable: 'No video provider is connected to Orc yet. You can write the prompt and pick a picture now; Generate switches on when a provider is connected.',
      hint: 'A clip takes 1 to 5 minutes. It queues and you can keep working.',
      async run(req) {
        const result = await window.orc.ai.generateVideo({ prompt: req.prompt, aspect: req.aspect, duration: req.duration, image: req.mode === 'image' ? req.refs[0] : undefined });
        return Object.assign({ tags: ['generated', 'video'] }, result);
      },
    },
  };

  const ICONS = {
    plus: '<path d="M12 5v14M5 12h14"/>',
    search: '<circle cx="11" cy="11" r="6.5"/><path d="m20 20-4-4"/>',
    link: '<path d="M10 14a4 4 0 0 0 5.7 0l3-3a4 4 0 0 0-5.7-5.7l-1 1"/><path d="M14 10a4 4 0 0 0-5.7 0l-3 3A4 4 0 0 0 11 18.7l1-1"/>',
    upload: '<path d="M12 16V4m0 0-4 4m4-4 4 4M5 15v3a2 2 0 0 0 2 2h10a2 2 0 0 0 2-2v-3"/>',
    spark: '<path d="M12 3.5 13.8 9l5.7 1.8-5.7 1.8L12 18l-1.8-5.4L4.5 10.8 10.2 9z"/><path d="M19 3v3M20.5 4.5h-3"/>',
    refresh: '<path d="M20 11a8 8 0 0 0-14-4.5L4 9M4 4v5h5M4 13a8 8 0 0 0 14 4.5L20 15M20 20v-5h-5"/>',
    more: '<circle cx="5.5" cy="12" r="1.2"/><circle cx="12" cy="12" r="1.2"/><circle cx="18.5" cy="12" r="1.2"/>',
    check: '<path d="m5 12.5 4.5 4.5L19 7"/>',
    all: '<rect x="4" y="4" width="7" height="7" rx="2"/><rect x="13" y="4" width="7" height="7" rx="2"/><rect x="4" y="13" width="7" height="7" rx="2"/><rect x="13" y="13" width="7" height="7" rx="2"/>',
    image: '<rect x="4" y="5" width="16" height="14" rx="3"/><circle cx="9" cy="10" r="1.5"/><path d="m5 17 5-5 4 4 2-2 3 3"/>',
    video: '<rect x="3.5" y="6" width="12" height="12" rx="3"/><path d="m15.5 11 5-3v8l-5-3"/>',
    audio: '<path d="M9 18V6l10-2v12"/><circle cx="6.5" cy="18" r="2.5"/><circle cx="16.5" cy="16" r="2.5"/>',
    file: '<path d="M7 3.5h7l4 4V19a1.5 1.5 0 0 1-1.5 1.5h-9A1.5 1.5 0 0 1 6 19V5A1.5 1.5 0 0 1 7.5 3.5z"/><path d="M14 3.5V8h4.5"/>',
    x: '<path d="M6 6l12 12M18 6 6 18"/>',
    external: '<path d="M14 5h5v5M19 5l-8 8M18 14v4a1.5 1.5 0 0 1-1.5 1.5h-10A1.5 1.5 0 0 1 5 18V8a1.5 1.5 0 0 1 1.5-1.5H10"/>',
    download: '<path d="M12 4v11m0 0-4-4m4 4 4-4M5 19h14"/>',
    undo: '<path d="M9 14 4 9l5-5"/><path d="M4 9h10a6 6 0 0 1 0 12h-3"/>',
    edit: '<path d="M4 20h4L19 9a2.1 2.1 0 0 0-4-4L4 16z"/>',
    trash: '<path d="M5 7h14M10 7V5h4v2M7 7l1 12h8l1-12"/>',
  };

  function icon(name) {
    const svg = document.createElementNS(NS, 'svg');
    svg.setAttribute('viewBox', '0 0 24 24');
    svg.setAttribute('class', 'i');
    svg.setAttribute('aria-hidden', 'true');
    svg.innerHTML = ICONS[name] || '';
    return svg;
  }

  const state = {
    collection: '', collections: [], kind: '', app: '', query: '', items: [], total: 0,
    selected: null, picked: new Set(), loading: true, overview: null,
    jobs: [], createOpen: false, fresh: new Set(),
    gen: { type: 'image', prompt: '', aspect: '1:1', transparent: false, mode: 'text', duration: 5, refs: [], group: '' },
  };
  let loadToken = 0;
  let collectionsToken = 0;
  let toastTimer = null;
  let jobSeq = 0;
  let deleteItem = null;

  const orc = () => window.orc && window.orc.media;
  const mediaThumbnail = (id, fetchLink = false) => window.orc.invoke('mediaThumbnail', { id, fetchLink });

  function el(tag, props, ...children) {
    const node = document.createElement(tag);
    for (const [key, value] of Object.entries(props || {})) {
      if (key === 'class') node.className = value;
      else if (key === 'text') node.textContent = value;
      else if (key.startsWith('on')) node.addEventListener(key.slice(2), value);
      else if (value === true) node.setAttribute(key, '');
      else if (value !== false && value != null) node.setAttribute(key, value);
    }
    for (const child of children) if (child != null) node.append(child);
    return node;
  }

  function fill(node, ...children) { node.replaceChildren(...children.filter((c) => c != null)); }

  function setText(node, text) { if (node.textContent !== text) node.textContent = text; }

  function toast(text) {
    const t = $('#toast');
    t.textContent = text;
    t.classList.add('show');
    clearTimeout(toastTimer);
    toastTimer = setTimeout(() => t.classList.remove('show'), 2800);
  }

  const fail = (e) => toast((e && e.message) || String(e));

  function bytes(n) {
    if (n < 1024) return n + ' B';
    if (n < 1048576) return (n / 1024).toFixed(1) + ' KB';
    if (n < 1073741824) return (n / 1048576).toFixed(1) + ' MB';
    return (n / 1073741824).toFixed(2) + ' GB';
  }

  const when = (ms) => new Date(ms).toLocaleString([], { dateStyle: 'medium', timeStyle: 'short' });
  const plural = (n, one, many) => `${n} ${n === 1 ? one : many}`;
  const host = (url) => { try { return new URL(url).hostname.replace(/^www\./, ''); } catch (e) { return url || ''; } };
  const group = (id) => state.collections.find((c) => c.id === id);
  const itemTint = (item) => {
    // Links take the tint of the first group they sit in; otherwise a stable pick from their host.
    const h = host(item.url);
    let n = 0;
    for (let i = 0; i < h.length; i++) n = (n * 31 + h.charCodeAt(i)) >>> 0;
    return TINTS[n % (TINTS.length - 1)];
  };
  const glyph = (item) => item.kind === 'file' ? (item.name.split('.').pop() || 'FILE').slice(0, 4).toUpperCase() : item.kind.toUpperCase();

  // ---- Thumbnails: shrunk once, cached, loaded only for tiles on screen ----

  const thumbs = new Map(); // id -> object or data URL, or null when there is no picture
  const pending = new Map();
  const waiting = [];
  let active = 0;

  function shrink(dataURL, max, quality) {
    return new Promise((resolve) => {
      const img = new Image();
      img.onload = () => {
        try {
          const longest = Math.max(img.naturalWidth, img.naturalHeight);
          if (!longest) return resolve(dataURL);
          const scale = Math.min(1, max / longest);
          if (scale >= 1 && dataURL.length < 160000) return resolve(dataURL);
          const canvas = document.createElement('canvas');
          canvas.width = Math.max(1, Math.round(img.naturalWidth * scale));
          canvas.height = Math.max(1, Math.round(img.naturalHeight * scale));
          canvas.getContext('2d').drawImage(img, 0, 0, canvas.width, canvas.height);
          const keepAlpha = /^data:image\/(png|gif|webp|svg)/.test(dataURL);
          canvas.toBlob((blob) => resolve(blob ? URL.createObjectURL(blob) : dataURL), keepAlpha ? 'image/png' : 'image/jpeg', quality);
        } catch (e) { resolve(dataURL); }
      };
      img.onerror = () => resolve(null);
      img.src = dataURL;
    });
  }

  function thumbFor(id) {
    if (thumbs.has(id)) return Promise.resolve(thumbs.get(id));
    if (pending.has(id)) return pending.get(id);
    const promise = new Promise((resolve) => { waiting.push(() => runThumb(id, resolve)); pumpThumbnails(); });
    pending.set(id, promise);
    return promise;
  }

  function pumpThumbnails() {
    while (active < 3 && waiting.length) { active++; waiting.shift()(); }
  }

  async function runThumb(id, resolve) {
    let url = null;
    try {
      const item = state.items.find((entry) => entry.id === id);
      if (item?.kind !== 'video' && !(item?.kind === 'image' && item.bytes > 24 * 1024 * 1024)) {
        const r = await orc().get(id);
        if (r.dataURL) url = await shrink(r.dataURL, THUMB, 0.85);
      }
      if (!url && (item?.kind === 'video' || item?.kind === 'image')) {
        url = (await mediaThumbnail(id)).dataURL || null;
      }
    } catch (e) { url = null; }
    thumbs.set(id, url);
    pending.delete(id);
    active--;
    resolve(url);
    pumpThumbnails();
  }

  const observer = 'IntersectionObserver' in window ? new IntersectionObserver((entries) => {
    for (const entry of entries) {
      if (!entry.isIntersecting) continue;
      observer.unobserve(entry.target);
      paintTile(entry.target);
    }
  }, { root: $('#gridwrap'), rootMargin: '240px' }) : null;

  function paintTile(tile) {
    const item = state.items.find((i) => i.id === tile.dataset.id);
    if (!item || !hasPicture(item)) return;
    thumbFor(item.id).then((url) => {
      const face = tile.querySelector('.face');
      if (url && face && tile.isConnected && tile.dataset.id === item.id) face.replaceChildren(el('img', { src: url, alt: '', draggable: 'false' }));
    });
  }

  function hasPicture(item) {
    return item.kind === 'image' || item.kind === 'video' || (item.kind === 'link' && item.hasThumbnail);
  }

  // ---- Loading ----

  async function load(append) {
    if (!orc()) { render(); return; }
    const token = ++loadToken;
    state.loading = true;
    try {
      const params = { limit: PAGE, offset: append ? state.items.length : 0 };
      if (state.collection) params.collectionId = state.collection;
      if (state.kind) params.kind = state.kind;
      if (state.app) params.app = state.app;
      if (state.query) params.query = state.query;
      const r = await window.orc.media.list(params);
      if (token !== loadToken) return;
      state.items = append ? state.items.concat(r.items) : r.items;
      state.total = r.total;
      if (state.selected) {
        const still = state.items.find((i) => i.id === state.selected.id);
        if (still) state.selected = still;
      }
      for (const id of Array.from(state.picked)) if (!state.items.some((i) => i.id === id)) state.picked.delete(id);
    } catch (e) { if (token === loadToken) fail(e); }
    if (token !== loadToken) return;
    state.loading = false;
    render();
  }

  // Everything, to fill the "Added by" list and the totals (the list call is paged, so walk the pages).
  async function loadOverview() {
    if (!orc()) return;
    const apps = new Map();
    let size = 0, offset = 0, count = 0;
    try {
      for (;;) {
        const r = await window.orc.media.list({ limit: 500, offset });
        for (const item of r.items) { apps.set(item.app, (apps.get(item.app) || 0) + 1); size += item.bytes; }
        count = r.total;
        offset += r.items.length;
        if (!r.items.length || offset >= r.total) break;
      }
    } catch (e) { return; }
    state.overview = { apps, total: count, size };
    renderBar();
    renderNav();
  }

  function renderBar() {
    const select = $('#apps');
    const apps = (state.overview && state.overview.apps) || new Map();
    const wanted = ['', ...Array.from(apps.keys()).sort((a, b) => a.localeCompare(b))];
    const current = Array.from(select.options).map((o) => o.value);
    if (wanted.join('|') !== current.join('|')) {
      select.replaceChildren(...wanted.map((id) => el('option', { value: id, text: id ? id : 'All apps' })));
    }
    Array.from(select.options).forEach((o) => setText(o, o.value ? `${o.value} (${apps.get(o.value) || 0})` : 'All apps'));
    select.value = apps.has(state.app) ? state.app : '';
    const o = state.overview;
    setText($('#summary'), o ? `${plural(o.total, 'item', 'items')} · ${bytes(o.size)}` : '');
    const chips = $('#kinds');
    if (!chips.children.length) {
      chips.replaceChildren(...KINDS.map(([value, label]) =>
        el('button', { type: 'button', class: 'chip', 'data-kind': value, text: label, onclick: () => { state.kind = value; renderBar(); load(false); } })));
    }
    for (const chip of chips.children) chip.setAttribute('aria-pressed', String(state.kind === chip.dataset.kind));
  }

  // ---- Keyed lists: update in place so nothing flickers under the pointer ----

  function reconcile(parent, cache, entries) {
    const seen = new Set();
    let ref = parent.firstChild;
    entries.forEach((entry, index) => {
      let node = cache.get(entry.key);
      const created = !node;
      if (created) { node = entry.make(); cache.set(entry.key, node); }
      entry.update(node, index, created);
      seen.add(entry.key);
      if (node === ref) ref = ref.nextSibling;
      else parent.insertBefore(node, ref);
    });
    for (const [key, node] of Array.from(cache)) if (!seen.has(key)) { node.remove(); cache.delete(key); }
  }

  // ---- Sidebar ----

  const navCache = new Map();

  function navEntry(key, id, label, tint, count, covers, editable) {
    return {
      key,
      make() {
        const swatch = el('span', { class: 'swatch' });
        const node = el('div', { class: 'group', role: 'button', tabindex: '0', 'data-id': id },
          swatch, el('span', { class: 'gname' }), el('span', { class: 'gcount' }),
          editable ? el('button', { type: 'button', class: 'gedit', 'aria-label': 'Edit group', title: 'Rename, recolour or delete', 'data-edit': id }, icon('more')) : null);
        return node;
      },
      update(node) {
        node.dataset.id = id;
        if (tint) node.dataset.tint = tint; else node.removeAttribute('data-tint');
        node.setAttribute('aria-current', String(state.collection === id));
        setText(node.querySelector('.gname'), label);
        const countNode = node.querySelector('.gcount');
        if (countNode.textContent !== String(count)) {
          const first = countNode.textContent === '';
          setText(countNode, String(count));
          if (!first) { node.classList.remove('bump'); void node.offsetWidth; node.classList.add('bump'); }
        }
        const swatch = node.querySelector('.swatch');
        const cover = covers && covers[0];
        if (id === '') { if (!swatch.firstChild) swatch.append(icon('all')); return; }
        if (cover) {
          if (swatch.dataset.cover !== cover) {
            swatch.dataset.cover = cover;
            thumbFor(cover).then((url) => { if (url && swatch.dataset.cover === cover) swatch.replaceChildren(el('img', { src: url, alt: '' })); });
          }
        } else {
          delete swatch.dataset.cover;
          const initial = label.trim().charAt(0).toUpperCase() || '?';
          if (swatch.textContent !== initial || swatch.firstElementChild) swatch.replaceChildren(document.createTextNode(initial));
        }
      },
    };
  }

  function renderNav() {
    const nav = $('#nav');
    const total = state.overview ? state.overview.total : state.total;
    const entries = [navEntry('all', '', 'Everything', null, total, null, false)];
    entries.push({ key: 'label', make: () => el('div', { class: 'nav-label', text: 'Groups' }), update() {} });
    for (const g of state.collections) entries.push(navEntry('g:' + g.id, g.id, g.name, g.tint || 'stone', g.count, g.covers, true));
    if (!state.collections.length) {
      entries.push({ key: 'hint', make: () => el('p', { class: 'muted', style: 'padding: 4px 8px 0; font-size: 12px', text: 'Make groups for characters, references or a set of links. Drag anything onto one.' }), update() {} });
    }
    reconcile(nav, navCache, entries);
  }

  function openGroupView(id) {
    state.collection = id;
    state.selected = null;
    state.picked.clear();
    if (state.createOpen) state.gen.group = id;
    renderNav();
    load(false);
  }

  // ---- Grid ----

  const tileCache = new Map();

  function makeTile() {
    const face = el('div', { class: 'face' });
    const check = el('button', { type: 'button', class: 'check', 'aria-label': 'Select', title: 'Select' }, icon('check'));
    const badge = el('div', { class: 'badge', hidden: true });
    const thumb = el('div', { class: 'thumb' }, face, check, badge);
    return el('div', { class: 'tile', role: 'button', tabindex: '0', draggable: 'true' }, thumb,
      el('div', { class: 'name' }), el('div', { class: 'meta' }));
  }

  function updateTile(tile, item, index, created) {
    tile.dataset.id = item.id;
    const linkish = item.kind === 'link';
    tile.classList.toggle('linkish', linkish);
    if (linkish) tile.dataset.tint = itemTint(item); else tile.removeAttribute('data-tint');
    tile.setAttribute('aria-selected', String(!!state.selected && state.selected.id === item.id));
    tile.classList.toggle('picked', state.picked.has(item.id));
    tile.classList.toggle('fresh', state.fresh.has(item.id));
    tile.title = linkish ? `${item.name}\n${item.url}` : item.name;
    setText(tile.querySelector('.name'), item.name);
    setText(tile.querySelector('.meta'), linkish ? host(item.url) : `${bytes(item.bytes)} · ${item.app}`);
    const face = tile.querySelector('.face');
    const badge = tile.querySelector('.badge');
    const label = linkish ? host(item.url) : item.kind === 'video' || item.kind === 'audio' ? item.kind : '';
    badge.hidden = !label;
    if (label && !badge.firstChild) badge.append(icon(linkish ? 'link' : item.kind), el('span'));
    if (label) setText(badge.querySelector('span'), label);
    if (created) {
      face.replaceChildren(linkish ? el('span', { class: 'host', text: host(item.url) }) : document.createTextNode(glyph(item)));
      if (index < 12) {
        tile.style.setProperty('--i', String(Math.min(index, 6)));
        tile.classList.add('enter');
        tile.addEventListener('animationend', () => tile.classList.remove('enter'), { once: true });
      }
    }
  }

  const clock = (ms) => { const t = Math.floor(ms / 1000); return Math.floor(t / 60) + ':' + String(t % 60).padStart(2, '0'); };
  setInterval(() => { if (state.jobs.some((j) => j.status === 'running' && j.type === 'video')) render(); }, 1000);
  const jobCache = new Map();
  function jobEntry(job) {
    return {
      key: 'job:' + job.id,
      make() {
        const face = el('div', { class: 'face' });
        const node = el('div', { class: 'tile job', 'data-job': String(job.id) }, el('div', { class: 'thumb' }, face), el('div', { class: 'name' }), el('div', { class: 'row' }));
        return node;
      },
      update(node) {
        node.classList.toggle('failed', job.status === 'failed');
        const face = node.querySelector('.face');
        const text = job.status === 'failed' ? job.error : job.prompt;
        let t = face.querySelector('.jobtext');
        if (!t) { t = el('div', { class: 'jobtext' }); face.replaceChildren(t); }
        setText(t, text);
        node.classList.toggle('queued', job.status === 'queued');
        setText(node.querySelector('.name'), job.status === 'failed' ? 'Could not generate' : job.status === 'queued' ? 'Waiting in line' : 'Generating' + (job.type === 'video' && job.startedAt ? ' · ' + clock(Date.now() - job.startedAt) : '…'));
        const row = node.querySelector('.row');
        const signature = job.status;
        if (row.dataset.s !== signature) {
          row.dataset.s = signature;
          row.replaceChildren(...(job.status === 'failed'
            ? [el('button', { type: 'button', text: 'Try again', onclick: () => retryJob(job) }), el('button', { type: 'button', class: 'ghost', text: 'Dismiss', onclick: () => dismissJob(job) })]
            : job.status === 'queued' ? [el('button', { type: 'button', class: 'ghost', text: 'Cancel', onclick: () => dismissJob(job) })] : []));
        }
      },
    };
  }

  const gridCache = new Map();
  function render() {
    const grid = $('#grid');
    const entries = [];
    for (const job of state.jobs) entries.push(jobEntry(job));
    for (const item of state.items) entries.push({ key: item.id, make: makeTile, update: (node, i, created) => updateTile(node, item, i - state.jobs.length, created) });
    // One cache for tiles and jobs.
    reconcile(grid, gridCache, entries);
    state.items.forEach((item, index) => {
      const tile = gridCache.get(item.id);
      if (!hasPicture(item) || tile.dataset.thumbnailQueued) return;
      tile.dataset.thumbnailQueued = 'true';
      if (index < 12 || !observer) paintTile(tile);
      else observer.observe(tile);
    });
    $('#more').hidden = state.items.length >= state.total;
    setText($('#more'), `Show more (${state.total - state.items.length})`);
    renderHeading();
    renderEmpty();
    renderDetail();
    renderBulk();
  }

  function renderHeading() {
    const g = group(state.collection);
    const title = $('#title');
    title.replaceChildren(...(g ? [el('span', { class: 'dot', 'data-tint': g.tint || 'stone' }), document.createTextNode(g.name)] : [document.createTextNode('Everything')]));
    const filters = [state.kind && KINDS.find((k) => k[0] === state.kind)[1].toLowerCase(), state.app && `from ${state.app}`, state.query && `matching “${state.query}”`].filter(Boolean);
    setText($('#subtitle'), `${plural(state.total, 'item', 'items')}${filters.length ? ' · ' + filters.join(' · ') : ''}`);
  }

  function renderEmpty() {
    const box = $('#empty');
    const filtered = state.kind || state.app || state.query;
    const show = !state.items.length && !state.jobs.length && !state.loading;
    box.hidden = !show;
    if (!show) return;
    box.replaceChildren();
    if (!orc()) {
      box.append(el('h3', { text: 'The library is not available here' }), el('p', { text: 'Open this app in Orc on your Mac.' }));
    } else if (filtered) {
      box.append(el('h3', { text: 'Nothing matches' }), el('p', { text: 'Try another word, or clear the type and app filters.' }));
    } else if (state.collection) {
      box.append(el('div', { class: 'art' }, icon('all')), el('h3', { text: 'This group is empty' }),
        el('p', { text: 'Drag pictures and links here from Everything, drop files onto the window, or create something straight into it.' }),
        el('div', { class: 'row' }, el('button', { type: 'button', class: 'primary', text: 'Create here', onclick: () => toggleCreate(true) })));
    } else {
      box.append(el('div', { class: 'art' }, icon('image')), el('h3', { text: 'Your library is empty' }),
        el('p', { text: 'Everything your apps save lands here. Add files and links, or create a picture.' }),
        el('div', { class: 'row' },
          el('button', { type: 'button', class: 'primary', text: 'Create a picture', onclick: () => toggleCreate(true) }),
          el('button', { type: 'button', text: 'Add a link', onclick: () => openLink() })));
    }
  }

  // ---- Selection, details ----

  function select(item) {
    state.selected = item;
    render();
  }

  function closeDetail() {
    if (!state.selected) return;
    state.selected = null;
    render();
  }

  function togglePick(id) {
    if (state.picked.has(id)) state.picked.delete(id); else state.picked.add(id);
    if (state.picked.size) state.selected = null;
    render();
  }

  let detailKey = '';
  const requestedLinkPreviews = new Map();

  function forgetDeleted(id) {
    const thumb = thumbs.get(id);
    if (thumb?.startsWith('blob:')) URL.revokeObjectURL(thumb);
    thumbs.delete(id);
    requestedLinkPreviews.delete(id);
    state.picked.delete(id);
    if (state.selected?.id === id) closeDetail();
  }

  function confirmDelete(item) {
    deleteItem = item;
    $('#delete-description').textContent = `“${item.name}” will be removed from Library and every group it belongs to.`;
    $('#delete-dialog').showModal();
  }

  $('#keep-item').addEventListener('click', () => $('#delete-dialog').close());
  $('#delete-dialog').addEventListener('close', () => { deleteItem = null; });
  $('#delete-form').addEventListener('submit', async (e) => {
    e.preventDefault();
    const item = deleteItem;
    const button = $('#delete-item');
    if (!item || button.disabled) return;
    button.disabled = true;
    try {
      await orc().delete(item.id);
      $('#delete-dialog').close();
      forgetDeleted(item.id);
      toast(`Deleted ${item.name}.`);
      await refresh();
    } catch (error) { fail(error); }
    finally { button.disabled = false; }
  });

  function previewLinkItem(item, preview) {
    const address = item.url;
    let request = item.hasThumbnail ? thumbFor(item.id) : null;
    if (!request) {
      const previous = requestedLinkPreviews.get(item.id);
      if (previous?.url === address) request = previous.request;
      else {
        request = mediaThumbnail(item.id, true).then((result) => {
          const live = state.items.find((entry) => entry.id === item.id);
          if (!live || live.url !== address || !result.dataURL) return null;
          live.hasThumbnail = true;
          thumbs.set(item.id, result.dataURL);
          const tile = gridCache.get(item.id);
          if (tile) paintTile(tile);
          return result.dataURL;
        }).catch(() => null);
        requestedLinkPreviews.set(item.id, { url: address, request });
      }
    }
    request.then((src) => {
      if (src && preview.isConnected) preview.replaceChildren(el('img', { src, alt: '' }));
    });
  }

  async function previewFile(item, preview) {
    const nativeOpen = () => window.orc.invoke('mediaOpenFile', { id: item.id }).catch(fail);
    const poster = ['image', 'video'].includes(item.kind) ? thumbFor(item.id) : Promise.resolve(null);
    const fallback = async () => {
      const src = await poster;
      if (!preview.isConnected) return;
      fill(preview, src ? el('img', { src, alt: item.name }) : null,
        el('button', { type: 'button', class: 'open-preview', onclick: nativeOpen }, icon('external'), 'Open file'));
    };
    if (item.bytes > 64 * 1024 * 1024) { await fallback(); return; }
    try {
      const { dataURL } = await orc().get(item.id);
      if (!preview.isConnected) return;
      if (!dataURL) { await fallback(); return; }
      const kind = item.kind === 'image' ? 'img' : item.kind;
      const media = el(kind, { onerror: fallback });
      if (kind === 'img') media.alt = item.name;
      else {
        media.controls = true;
        media.preload = 'metadata';
        if (kind === 'video') {
          media.playsInline = true;
          poster.then((src) => { if (src && media.isConnected) media.poster = src; });
        }
      }
      fill(preview, media);
      media.src = dataURL;
    } catch (error) { await fallback(); }
  }

  async function renderDetail() {
    const panel = $('#detail');
    const stage = $('#stage');
    const item = state.selected;
    stage.classList.toggle('has-detail', !!item);
    panel.setAttribute('aria-hidden', String(!item));
    if (!item) { if (detailKey) fill(panel); detailKey = ''; return; }
    const key = item.id + '|' + state.collections.map((c) => c.id + c.name).join(',') + '|' + item.name + '|' + (item.url || '') + '|' + (item.note || '') + '|' + item.tags.join(',');
    if (key === detailKey) return;
    detailKey = key;
    const isLink = item.kind === 'link';
    const preview = el('div', { class: 'media-preview' + (isLink ? ' link-preview' : '') }, el('span', { text: isLink ? host(item.url) : glyph(item) }));
    const name = el('input', { type: 'text', value: item.name, id: 'name', maxlength: '120' });
    const url = isLink ? el('input', { type: 'text', value: item.url || '', id: 'url', spellcheck: 'false' }) : null;
    const tags = el('input', { type: 'text', value: item.tags.join(', '), id: 'tags', placeholder: 'comma separated' });
    const note = el('textarea', { id: 'note', rows: '3', placeholder: isLink ? 'Why you saved it' : 'A prompt, a credit, anything to remember', text: item.note || '' });
    const save = async () => {
      try {
        const changes = { name: name.value, tags: tags.value.split(',').map((t) => t.trim()).filter(Boolean), note: note.value };
        if (isLink) changes.url = url.value.trim();
        const next = await window.orc.media.update(item.id, changes);
        const live = state.items.find((i) => i.id === item.id) || item;
        Object.assign(live, next);
        state.selected = live;
        detailKey = '';
        toast('Saved.');
        render();
        loadOverview();
      } catch (e) { fail(e); }
    };
    const download = async () => {
      try {
        const { dataURL } = await window.orc.media.get(item.id);
        const a = el('a', { href: dataURL, download: item.name });
        document.body.append(a);
        a.click();
        a.remove();
      } catch (e) { fail(e); }
    };
    const deleteAction = el('button', { type: 'button', class: 'danger ghost', onclick: () => confirmDelete(item) }, icon('trash'), 'Delete…');
    const actions = el('div', { class: 'detail-actions' },
      el('button', { type: 'button', class: 'primary', text: 'Save', onclick: save }),
      isLink ? el('button', { type: 'button', onclick: () => window.orc.openURL({ url: item.url }).catch(fail) }, icon('external'), 'Open link')
        : el('button', { type: 'button', onclick: download }, icon('download'), 'Download'),
      item.kind === 'image' ? el('button', { type: 'button', onclick: () => addReference(item) }, icon('spark'), 'Use as reference') : null,
      item.kind === 'image' ? el('button', { type: 'button', onclick: () => { state.gen.refs = []; switchType('video'); addReference(item); } }, icon('video'), 'Make a video') : null,
      el('button', { type: 'button', class: 'ghost', text: 'Close', onclick: closeDetail }));
    fill(panel,
      preview,
      el('label', { class: 'field' }, 'Title', name),
      url ? el('label', { class: 'field' }, 'Address', url) : null,
      el('label', { class: 'field' }, 'Tags', tags),
      el('label', { class: 'field' }, 'Notes', note),
      groupPills(item),
      actions,
      el('dl', {},
        el('dt', { text: 'Type' }), el('dd', { text: isLink ? 'Link' : item.mime }),
        isLink ? null : el('dt', { text: 'Size' }), isLink ? null : el('dd', { text: bytes(item.bytes) }),
        el('dt', { text: 'Added' }), el('dd', { text: when(item.createdAt) }),
        el('dt', { text: 'By' }), el('dd', { text: item.app })),
      deleteAction);
    [name, tags, url].forEach((input) => input && input.addEventListener('keydown', (e) => { if (e.key === 'Enter') save(); }));
    if (isLink) previewLinkItem(item, preview);
    else if (['image', 'video', 'audio'].includes(item.kind)) previewFile(item, preview);
  }

  function groupPills(item) {
    const wrap = el('div', { class: 'field' }, el('h3', { text: 'Groups' }));
    if (!state.collections.length) {
      wrap.append(el('span', { class: 'hint', text: 'No groups yet. Make one in the sidebar.' }));
      return wrap;
    }
    const pills = el('div', { class: 'pills' });
    wrap.append(pills);
    orc().listCollections({ itemId: item.id }).then((current) => {
      if (!pills.isConnected) return;
      const ids = new Set(current.map((c) => c.id));
      for (const g of state.collections) {
        const pill = el('button', { type: 'button', class: 'pill', 'data-tint': g.tint || 'stone', 'aria-pressed': String(ids.has(g.id)), text: g.name });
        pill.addEventListener('click', async () => {
          const on = pill.getAttribute('aria-pressed') !== 'true';
          pill.disabled = true;
          try {
            await orc().setMembership(g.id, item.id, on);
            pill.setAttribute('aria-pressed', String(on));
            if (!on && state.collection === g.id) { state.selected = null; }
            await loadCollections();
            await load(false);
          } catch (e) { fail(e); } finally { pill.disabled = false; }
        });
        pills.append(pill);
      }
    }).catch(fail);
    return wrap;
  }

  // ---- Bulk actions for picked items ----

  const bulk = el('div', { id: 'bulk', hidden: true });
  $('#content').append(bulk);
  let bulkKey = '';
  let bulkConfirm = false;

  function renderBulk() {
    const n = state.picked.size;
    bulk.hidden = !n;
    if (!n) { bulkKey = ''; bulkConfirm = false; return; }
    const key = n + '|' + state.collection + '|' + bulkConfirm + '|' + state.collections.map((c) => c.id + c.name).join(',');
    if (key === bulkKey) return;
    bulkKey = key;
    const ids = () => Array.from(state.picked);
    const add = el('select', { 'aria-label': 'Add to group' }, el('option', { value: '', text: 'Add to group…' }), ...state.collections.map((c) => el('option', { value: c.id, text: c.name })));
    add.addEventListener('change', () => { if (add.value) putInGroup(add.value, ids()); });
    fill(bulk,
      el('strong', { text: `${n} selected` }),
      state.collections.length ? add : null,
      el('button', { type: 'button', text: 'Rename…', onclick: () => openRename() }),
      state.collection ? el('button', { type: 'button', text: 'Remove from group', onclick: async () => { await takeOut(state.collection, ids()); } }) : null,
      bulkConfirm
        ? el('span', { class: 'confirm' }, `Delete ${plural(n, 'item', 'items')} for every app?`,
          el('button', { type: 'button', class: 'danger solid', text: 'Delete', onclick: async () => {
            const gone = ids();
            bulkConfirm = false;
            for (const id of gone) { try { await window.orc.media.delete(id); thumbs.delete(id); } catch (e) { fail(e); } }
            state.picked.clear();
            toast(`Deleted ${plural(gone.length, 'item', 'items')}.`);
            refresh();
          } }),
          el('button', { type: 'button', text: 'Keep', onclick: () => { bulkConfirm = false; bulkKey = ''; renderBulk(); } }))
        : el('button', { type: 'button', class: 'danger ghost', text: 'Delete…', onclick: () => { bulkConfirm = true; bulkKey = ''; renderBulk(); } }),
      el('button', { type: 'button', class: 'ghost', text: 'Clear', onclick: () => { state.picked.clear(); render(); } }));
  }

  async function putInGroup(groupId, ids) {
    const g = group(groupId);
    try {
      await orc().setMembership(groupId, ids, true);
      toast(`Added ${plural(ids.length, 'item', 'items')} to ${g ? g.name : 'the group'}.`);
      state.picked.clear();
      pulseGroup(groupId);
      await loadCollections();
      await load(false);
    } catch (e) { fail(e); }
  }

  async function takeOut(groupId, ids) {
    try {
      await orc().setMembership(groupId, ids, false);
      toast(`Removed ${plural(ids.length, 'item', 'items')} from the group. They stay in the library.`);
      state.picked.clear();
      if (state.selected && ids.includes(state.selected.id)) state.selected = null;
      await loadCollections();
      await load(false);
    } catch (e) { fail(e); }
  }

  function pulseGroup(id) {
    const node = navCache.get('g:' + id);
    if (node) { node.classList.remove('bump'); void node.offsetWidth; node.classList.add('bump'); }
  }

  // ---- Grid events ----

  const grid = $('#grid');
  const itemMenu = $('#item-menu');
  let menuTile = null;

  function closeItemMenu(restoreFocus = false) {
    if (itemMenu.hidden) return;
    itemMenu.hidden = true;
    if (restoreFocus) menuTile?.focus({ preventScroll: true });
    menuTile = null;
  }

  function openItemMenu(tile, x, y) {
    menuTile = tile;
    itemMenu.hidden = false;
    itemMenu.style.left = Math.max(8, Math.min(x, innerWidth - itemMenu.offsetWidth - 8)) + 'px';
    itemMenu.style.top = Math.max(8, Math.min(y, innerHeight - itemMenu.offsetHeight - 8)) + 'px';
    $('#item-menu-delete').focus({ preventScroll: true });
  }

  $('#item-menu-delete').addEventListener('click', () => {
    const item = state.items.find((entry) => entry.id === menuTile?.dataset.id);
    closeItemMenu(true);
    if (item) confirmDelete(item);
  });
  document.addEventListener('pointerdown', (e) => { if (!itemMenu.contains(e.target)) closeItemMenu(); });
  document.addEventListener('scroll', () => closeItemMenu(), true);
  window.addEventListener('resize', () => closeItemMenu());
  itemMenu.addEventListener('keydown', (e) => {
    if (e.key === 'Escape') { e.stopPropagation(); closeItemMenu(true); }
    else if (e.key === 'Tab') closeItemMenu(true);
  });
  grid.addEventListener('contextmenu', (e) => {
    const tile = e.target.closest('.tile[data-id]');
    if (!tile) return;
    e.preventDefault();
    openItemMenu(tile, e.clientX, e.clientY);
  });
  grid.addEventListener('click', (e) => {
    const tile = e.target.closest('.tile');
    if (!tile || !tile.dataset.id) return;
    const item = state.items.find((i) => i.id === tile.dataset.id);
    if (!item) return;
    if (e.target.closest('.check') || e.metaKey || e.ctrlKey || e.shiftKey) { togglePick(item.id); return; }
    if (state.picked.size) { state.picked.clear(); }
    select(item);
  });
  grid.addEventListener('keydown', (e) => {
    const tile = e.target.closest && e.target.closest('.tile');
    if (!tile || e.target.closest('.check') || !tile.dataset.id) return;
    if (e.key === 'ContextMenu' || (e.shiftKey && e.key === 'F10')) {
      e.preventDefault();
      const rect = tile.getBoundingClientRect();
      openItemMenu(tile, rect.left + 8, rect.top + 8);
      return;
    }
    if (e.key !== 'Enter' && e.key !== ' ') return;
    e.preventDefault();
    const item = state.items.find((i) => i.id === tile.dataset.id);
    if (item) select(item);
  });
  grid.addEventListener('dragstart', (e) => {
    const tile = e.target.closest && e.target.closest('.tile');
    if (!tile || !tile.dataset.id) { e.preventDefault(); return; }
    const ids = state.picked.has(tile.dataset.id) ? Array.from(state.picked) : [tile.dataset.id];
    e.dataTransfer.setData(MEDIA_TYPE, JSON.stringify(ids));
    e.dataTransfer.setData('text/plain', ids.length === 1 ? tile.title.split('\n')[0] : `${ids.length} items`);
    e.dataTransfer.effectAllowed = 'copyMove';
    dragIds = ids;
    for (const id of ids) { const node = gridCache.get(id); if (node) node.classList.add('dragging'); }
  });
  grid.addEventListener('dragend', () => {
    for (const node of gridCache.values()) node.classList.remove('dragging');
    dragIds = [];
    clearDropMarks();
  });
  let dragIds = [];
  const isMediaDrag = (e) => !!e.dataTransfer && Array.from(e.dataTransfer.types || []).includes(MEDIA_TYPE);
  function clearDropMarks() {
    for (const node of document.querySelectorAll('.drop-over')) node.classList.remove('drop-over');
  }

  const nav = $('#nav');
  nav.addEventListener('click', (e) => {
    const edit = e.target.closest('[data-edit]');
    if (edit) { e.stopPropagation(); openGroup(group(edit.dataset.edit)); return; }
    const row = e.target.closest('.group');
    if (row) openGroupView(row.dataset.id);
  });
  nav.addEventListener('dblclick', (e) => {
    const row = e.target.closest('.group');
    if (row && row.dataset.id) openGroup(group(row.dataset.id));
  });
  nav.addEventListener('keydown', (e) => {
    if ((e.key === 'Enter' || e.key === ' ') && e.target.classList && e.target.classList.contains('group')) { e.preventDefault(); openGroupView(e.target.dataset.id); }
  });
  nav.addEventListener('dragover', (e) => {
    if (!isMediaDrag(e)) return;
    const row = e.target.closest('.group');
    // Dropping on Everything only means something while a group is open: it takes the items out of that group.
    const ok = row && (row.dataset.id ? row.dataset.id !== '' : !!state.collection);
    clearDropMarks();
    if (!ok) return;
    e.preventDefault();
    e.dataTransfer.dropEffect = row.dataset.id ? 'copy' : 'move';
    row.classList.add('drop-over');
  });
  nav.addEventListener('dragleave', (e) => {
    const row = e.target.closest('.group');
    if (row && !row.contains(e.relatedTarget)) row.classList.remove('drop-over');
  });
  nav.addEventListener('drop', (e) => {
    if (!isMediaDrag(e)) return;
    const row = e.target.closest('.group');
    clearDropMarks();
    if (!row) return;
    e.preventDefault();
    let ids = [];
    try { ids = JSON.parse(e.dataTransfer.getData(MEDIA_TYPE)); } catch (err) { ids = dragIds; }
    if (!ids.length) return;
    if (row.dataset.id) putInGroup(row.dataset.id, ids);
    else if (state.collection) takeOut(state.collection, ids);
  });

  // ---- Adding files ----

  const toDataURL = (file) => new Promise((resolve, reject) => {
    const r = new FileReader();
    r.onload = () => resolve(r.result);
    r.onerror = () => reject(new Error(`Could not read ${file.name}.`));
    r.readAsDataURL(file);
  });

  async function addFiles(files) {
    const list = Array.from(files || []);
    if (!list.length) return;
    const destination = state.collection;
    let added = 0, same = 0;
    const errors = [];
    for (const file of list) {
      try {
        const r = await window.orc.invoke('mediaPut', { data: await toDataURL(file), name: file.name || 'pasted', mime: file.type || undefined, tags: ['library'] });
        r.duplicate ? same++ : added++;
        state.fresh.add(r.item.id);
        if (destination) await orc().setMembership(destination, r.item.id, true);
      } catch (e) { errors.push(file.name + ': ' + (e.message || String(e))); }
    }
    toast(`Added ${added}${same ? `, ${same} already there` : ''}.` + (errors.length ? ` ${errors.join('; ')}` : ''));
    await refresh();
  }

  // ---- Groups ----

  async function loadCollections() {
    if (!orc()) return;
    const token = ++collectionsToken;
    try {
      const all = await orc().listCollections();
      if (token !== collectionsToken) return;
      state.collections = all;
      if (state.collection && !all.some((c) => c.id === state.collection)) state.collection = '';
      if (state.gen.group && !all.some((c) => c.id === state.gen.group)) state.gen.group = '';
      renderNav();
      renderCreateGroups();
    } catch (e) { fail(e); }
  }

  const groupDialog = $('#group-dialog');
  let editing = null;
  let removalArmed = false;
  let groupBusy = false;
  let tintChoice = 'teal';

  function renderTints() {
    $('#group-tints').replaceChildren(...TINTS.map((t) => el('button', {
      type: 'button', class: 'swatch-btn', role: 'radio', 'aria-label': t, title: t, 'data-tint': t, 'aria-checked': String(tintChoice === t),
      onclick: () => { tintChoice = t; renderTints(); },
    })));
  }

  function openGroup(g) {
    editing = g || null;
    removalArmed = false;
    tintChoice = (g && g.tint) || TINTS[state.collections.length % (TINTS.length - 1)];
    $('#group-title').textContent = g ? 'Edit group' : 'New group';
    $('#group-error').hidden = true;
    $('#group-name').value = g ? g.name : '';
    $('#delete-group').hidden = !g;
    $('#delete-group').textContent = 'Delete group…';
    renderTints();
    groupDialog.showModal();
    $('#group-name').focus();
    $('#group-name').select();
  }

  async function changeGroup(action) {
    if (groupBusy) return;
    groupBusy = true;
    const error = $('#group-error');
    error.hidden = true;
    try {
      const next = await action();
      if (next && next.id && !editing) state.collection = next.id;
      if (!next && editing && state.collection === editing.id) state.collection = '';
      state.selected = null;
      groupDialog.close();
      await loadCollections();
      await load(false);
    } catch (e) {
      error.textContent = e.message || String(e);
      error.hidden = false;
    } finally { groupBusy = false; }
  }

  $('#new-group').addEventListener('click', () => openGroup(null));
  $('#cancel-group').addEventListener('click', () => { if (!groupBusy) groupDialog.close(); });
  groupDialog.addEventListener('cancel', (e) => { if (groupBusy) e.preventDefault(); });
  $('#group-form').addEventListener('submit', (e) => {
    e.preventDefault();
    const name = $('#group-name').value;
    changeGroup(() => editing ? orc().updateCollection(editing.id, { name, tint: tintChoice }) : orc().createCollection(name, { tint: tintChoice }));
  });
  $('#delete-group').addEventListener('click', () => {
    if (!removalArmed) {
      removalArmed = true;
      $('#delete-group').textContent = 'Confirm delete';
      $('#group-error').textContent = 'Delete this group? Its pictures and links stay in the library.';
      $('#group-error').hidden = false;
      return;
    }
    changeGroup(async () => { await orc().deleteCollection(editing.id); return null; });
  });

  // ---- Batch rename: pattern, live preview, undo of the last batch ----

  const renameDialog = $('#rename-dialog');
  const RN = window.LibraryRename;
  const RN_KEY = 'library.rename';
  const rn = { template: '{project}-{n}', project: '', start: 1, digits: 2, order: 'oldest', items: [], busy: false, last: null };
  const TOKEN_HINTS = { name: 'Current name', date: 'Date added', project: 'Project field', n: 'Number', kind: 'Type', app: 'Added by' };

  function remember() {
    try { localStorage.setItem(RN_KEY, JSON.stringify({ template: rn.template, project: rn.project, start: rn.start, digits: rn.digits, order: rn.order, last: rn.last })); } catch (e) { /* storage may be off */ }
  }
  (function recall() {
    try {
      const saved = JSON.parse(localStorage.getItem(RN_KEY) || 'null');
      if (!saved) return;
      for (const k of ['template', 'project', 'start', 'digits', 'order']) if (saved[k] != null) rn[k] = saved[k];
      if (saved.last && Array.isArray(saved.last.rows) && saved.last.rows.length) rn.last = saved.last;
    } catch (e) { /* ignore */ }
  })();

  function renderUndo() {
    const btn = $('#undo-rename');
    btn.hidden = !rn.last;
    if (rn.last) setText($('#undo-label'), `Undo rename (${rn.last.rows.length})`);
  }

  function rnRows() {
    return RN.plan(rn.items, { template: rn.template, project: rn.project, start: rn.start, digits: rn.digits, order: rn.order });
  }

  function renderRenamePreview() {
    const rows = rnRows();
    const preview = $('#rename-preview');
    const reason = RN.problem(rows);
    const shown = rows.slice(0, 80);
    fill(preview, ...shown.map((r) => el('div', { class: 'pv' + (r.clash || r.empty ? ' bad' : r.changed ? '' : ' same'), title: `${r.from} → ${r.to || '(empty)'}` },
      el('span', { class: 'from', text: r.from }),
      el('span', { class: 'arrow', text: '→' }),
      el('span', { class: 'to', text: r.to || '(empty)' }))));
    if (rows.length > shown.length) preview.append(el('div', { class: 'pv more muted', text: `and ${rows.length - shown.length} more` }));
    const changed = rows.filter((r) => r.changed).length;
    setText($('#rename-note'), reason || `${plural(changed, 'item', 'items')} will be renamed. Extensions stay as they are.`);
    $('#rename-note').classList.toggle('warn', !!reason);
    $('#rename-apply').disabled = !!reason || rn.busy;
    return rows;
  }

  function openRename() {
    rn.items = state.items.filter((i) => state.picked.has(i.id));
    if (!rn.items.length) return;
    const tokens = $('#rename-tokens');
    fill(tokens, ...RN.TOKENS.map((t) => el('button', { type: 'button', class: 'token', text: `{${t}}`, title: TOKEN_HINTS[t], onclick: () => {
      const input = $('#rename-template');
      const a = input.selectionStart == null ? input.value.length : input.selectionStart;
      const b = input.selectionEnd == null ? a : input.selectionEnd;
      input.value = input.value.slice(0, a) + `{${t}}` + input.value.slice(b);
      input.focus();
      input.setSelectionRange(a + t.length + 2, a + t.length + 2);
      rn.template = input.value;
      renderRenamePreview();
    } })));
    fill($('#rename-digits'), ...[1, 2, 3, 4].map((d) => el('option', { value: String(d), text: d === 1 ? '1 (1, 2, 3)' : `${d} (${'0'.repeat(d - 1)}1)` })));
    fill($('#rename-order'), ...RN.ORDERS.map(([v, t]) => el('option', { value: v, text: t })));
    $('#rename-title').textContent = `Rename ${plural(rn.items.length, 'item', 'items')}`;
    $('#rename-template').value = rn.template;
    $('#rename-project').value = rn.project;
    $('#rename-start').value = String(rn.start);
    $('#rename-digits').value = String(rn.digits);
    $('#rename-order').value = rn.order;
    renderRenamePreview();
    renameDialog.showModal();
    $('#rename-template').focus();
  }

  function readRename() {
    rn.template = $('#rename-template').value;
    rn.project = $('#rename-project').value;
    rn.start = Math.max(0, parseInt($('#rename-start').value, 10) || 0);
    rn.digits = parseInt($('#rename-digits').value, 10) || 1;
    rn.order = $('#rename-order').value;
    renderRenamePreview();
  }
  for (const id of ['#rename-template', '#rename-project', '#rename-start']) $(id).addEventListener('input', readRename);
  for (const id of ['#rename-digits', '#rename-order']) $(id).addEventListener('change', readRename);
  $('#rename-cancel').addEventListener('click', () => { if (!rn.busy) renameDialog.close(); });
  renameDialog.addEventListener('cancel', (e) => { if (rn.busy) e.preventDefault(); });

  // Runs the updates one by one and returns what changed, so a failure halfway leaves a correct undo record.
  async function applyNames(pairs) {
    const done = [], failed = [];
    for (const p of pairs) {
      try { await window.orc.media.update(p.id, { name: p.name }); done.push(p); }
      catch (e) { failed.push({ id: p.id, message: (e && e.message) || String(e) }); }
    }
    return { done, failed };
  }

  $('#rename-form').addEventListener('submit', async (e) => {
    e.preventDefault();
    if (rn.busy) return;
    readRename();
    const rows = rnRows();
    if (RN.problem(rows)) return;
    const todo = rows.filter((r) => r.changed);
    rn.busy = true;
    $('#rename-apply').disabled = true;
    setText($('#rename-note'), `Renaming ${plural(todo.length, 'item', 'items')}…`);
    const { done, failed } = await applyNames(todo.map((r) => ({ id: r.id, name: r.to, from: r.from })));
    rn.busy = false;
    if (done.length) rn.last = { at: Date.now(), rows: done.map((p) => ({ id: p.id, from: p.from, to: p.name })) };
    remember();
    renderUndo();
    renameDialog.close();
    state.picked.clear();
    toast(failed.length ? `Renamed ${done.length}, ${failed.length} failed: ${failed[0].message}` : `Renamed ${plural(done.length, 'item', 'items')}. Undo is in the header.`);
    await load(false);
    loadOverview();
  });

  let undoing = false;
  $('#undo-rename').addEventListener('click', async () => {
    if (undoing || !rn.last) return;
    undoing = true;
    const batch = rn.last;
    const { done, failed } = await applyNames(batch.rows.map((r) => ({ id: r.id, name: r.from })));
    const left = batch.rows.filter((r) => failed.some((f) => f.id === r.id));
    rn.last = left.length ? { at: batch.at, rows: left } : null;
    remember();
    renderUndo();
    undoing = false;
    toast(failed.length ? `Restored ${done.length}, ${failed.length} could not be restored (deleted?).` : `Restored ${plural(done.length, 'name', 'names')}.`);
    await load(false);
    loadOverview();
  });
  renderUndo();

  // ---- Links ----

  const linkDialog = $('#link-dialog');
  const link = { url: '', title: '', thumb: '', loading: false, token: 0, touched: false };
  let linkTimer = null;

  function openLink(prefill) {
    Object.assign(link, { url: '', title: '', thumb: '', loading: false, touched: false });
    link.token++;
    $('#link-url').value = prefill || '';
    $('#link-name').value = '';
    $('#link-error').hidden = true;
    $('#link-card').hidden = true;
    $('#link-thumb').replaceChildren();
    const select = $('#link-group');
    select.replaceChildren(el('option', { value: '', text: 'No group' }), ...state.collections.map((c) => el('option', { value: c.id, text: c.name })));
    select.value = state.collection || '';
    $('#link-group-label').hidden = select.hidden = !state.collections.length;
    linkDialog.showModal();
    $('#link-url').focus();
    if (prefill) previewLink();
  }

  function paintLinkCard() {
    $('#link-card').hidden = !link.url;
    if (link.thumb) $('#link-thumb').replaceChildren(el('img', { src: link.thumb, alt: '' }));
    else $('#link-thumb').replaceChildren(document.createTextNode(link.loading ? '' : host(link.url).slice(0, 14)));
    $('#link-thumb').classList.toggle('loading', link.loading);
    if (!link.touched) $('#link-name').value = link.title;
  }

  async function previewLink() {
    const value = $('#link-url').value.trim();
    let valid = false;
    try { valid = /^https?:$/.test(new URL(value).protocol); } catch (e) { valid = false; }
    if (!valid) return;
    const token = ++link.token;
    link.url = value;
    link.loading = true;
    link.thumb = '';
    link.title = '';
    $('#link-error').hidden = true;
    paintLinkCard();
    try {
      const r = await orc().linkPreview(value);
      if (token !== link.token) return;
      link.title = r.title || host(value);
      link.thumb = r.thumbnail || '';
    } catch (e) {
      if (token !== link.token) return;
      link.title = host(value);
      $('#link-error').textContent = 'Could not read the page, so there is no picture. You can still add the link.';
      $('#link-error').hidden = false;
    }
    link.loading = false;
    paintLinkCard();
  }

  $('#add-link').addEventListener('click', () => openLink());
  $('#cancel-link').addEventListener('click', () => linkDialog.close());
  $('#link-url').addEventListener('input', () => { clearTimeout(linkTimer); linkTimer = setTimeout(previewLink, 500); });
  $('#link-url').addEventListener('paste', () => setTimeout(previewLink, 0));
  $('#link-name').addEventListener('input', () => { link.touched = true; });
  $('#link-image').addEventListener('change', async (e) => {
    const file = (e.target.files || [])[0];
    e.target.value = '';
    if (!file) return;
    try {
      link.thumb = await shrink(await toDataURL(file), 640, 0.85);
      if (link.thumb.startsWith('blob:')) link.thumb = await blobToDataURL(link.thumb);
      link.url = link.url || $('#link-url').value.trim();
      paintLinkCard();
    } catch (err) { fail(err); }
  });
  const blobToDataURL = (url) => fetch(url).then((r) => r.blob()).then((b) => new Promise((res) => { const r = new FileReader(); r.onload = () => res(r.result); r.readAsDataURL(b); }));
  $('#link-form').addEventListener('submit', async (e) => {
    e.preventDefault();
    const url = $('#link-url').value.trim();
    const button = $('#save-link');
    button.disabled = true;
    try {
      let thumbnail = link.thumb;
      if (thumbnail && thumbnail.startsWith('blob:')) thumbnail = await blobToDataURL(thumbnail);
      const options = { title: $('#link-name').value.trim() || link.title, tags: ['link'] };
      if (thumbnail) options.thumbnail = thumbnail;
      const item = await orc().addLink(url, options);
      state.fresh.add(item.id);
      const target = $('#link-group').value;
      if (target) await orc().setMembership(target, item.id, true);
      linkDialog.close();
      toast(`Saved ${item.name}.`);
      await refresh();
    } catch (err) {
      $('#link-error').textContent = err.message || String(err);
      $('#link-error').hidden = false;
    } finally { button.disabled = false; }
  });

  // ---- Create (generation) ----

  const createBox = $('#create');
  let createBuilt = false;
  const refCache = new Map();

  function toggleCreate(force) {
    const open = typeof force === 'boolean' ? force : !state.createOpen;
    state.createOpen = open;
    if (open && !createBuilt) buildCreate();
    if (open) { state.gen.group = state.collection; renderCreateGroups(); }
    createBox.hidden = false;
    $('#create-wrap').classList.toggle('open', open);
    $('#create-toggle').setAttribute('aria-expanded', String(open));
    if (open) setTimeout(() => { const p = $('#prompt'); if (p) p.focus(); }, 120);
  }

  function switchType(id) {
    state.gen.type = id;
    const gen = GENERATORS[id];
    if (gen.aspects && !gen.aspects.includes(state.gen.aspect)) state.gen.aspect = gen.aspects[0];
    const cap = gen.maxRefs || MAX_REFS;
    if (state.gen.refs.length > cap) state.gen.refs = state.gen.refs.slice(0, cap);
    renderCreate();
  }

  function buildCreate() {
    createBuilt = true;
    const tabs = el('div', { class: 'tabs', role: 'tablist' });
    for (const [id, gen] of Object.entries(GENERATORS)) {
      tabs.append(el('button', {
        type: 'button', class: 'tab', role: 'tab', 'data-type': id, 'aria-selected': String(state.gen.type === id), onclick: () => switchType(id),
      }, gen.label, gen.available && !gen.available() ? el('span', { class: 'soon', text: 'not connected' }) : null));
    }
    const prompt = el('textarea', { id: 'prompt', rows: '3', maxlength: '4000', 'aria-label': 'Prompt' });
    prompt.addEventListener('input', () => { state.gen.prompt = prompt.value; syncCreateButton(); });
    prompt.addEventListener('keydown', (e) => { if (e.key === 'Enter' && (e.metaKey || e.ctrlKey)) { e.preventDefault(); generate(); } });
    const refs = el('div', { class: 'refs', id: 'refs' });
    refs.addEventListener('dragover', (e) => { if (isMediaDrag(e)) { e.preventDefault(); e.dataTransfer.dropEffect = 'copy'; refs.classList.add('drop-over'); } });
    refs.addEventListener('dragleave', () => refs.classList.remove('drop-over'));
    refs.addEventListener('drop', (e) => {
      if (!isMediaDrag(e)) return;
      e.preventDefault();
      refs.classList.remove('drop-over');
      let ids = [];
      try { ids = JSON.parse(e.dataTransfer.getData(MEDIA_TYPE)); } catch (err) { ids = dragIds; }
      for (const id of ids) { const item = state.items.find((i) => i.id === id); if (item && item.kind === 'image') addReference(item, true); }
      renderRefs();
    });
    createBox.replaceChildren(
      tabs,
      el('div', { class: 'create-grid' },
        el('div', { style: 'display:grid;gap:10px;min-width:0' }, prompt, el('div', { class: 'opts', id: 'opts' })),
        el('div', { style: 'display:grid;gap:6px;max-width:260px' }, el('span', { class: 'hint', text: 'Reference pictures' }), refs)),
      el('div', { class: 'notice', id: 'create-notice', role: 'status', hidden: true }),
      el('div', { class: 'create-foot' },
        el('button', { type: 'button', class: 'primary', id: 'generate', onclick: generate }, icon('spark'), 'Generate'),
        el('label', { class: 'hint', for: 'save-to' }, 'Save to'),
        el('select', { id: 'save-to', 'aria-label': 'Save to group', onchange: (e) => { state.gen.group = e.target.value; } }),
        el('span', { class: 'hint', id: 'create-hint' }),
        el('span', { class: 'spacer' }),
        el('button', { type: 'button', class: 'ghost', text: 'Close', onclick: () => toggleCreate(false) })));
    renderCreate();
  }

  function renderCreate() {
    if (!createBuilt) return;
    const gen = GENERATORS[state.gen.type];
    for (const tab of createBox.querySelectorAll('.tab')) tab.setAttribute('aria-selected', String(tab.dataset.type === state.gen.type));
    const prompt = $('#prompt');
    prompt.placeholder = gen.placeholder || '';
    if (prompt.value !== state.gen.prompt) prompt.value = state.gen.prompt;
    const opts = $('#opts');
    opts.replaceChildren();
    if (gen.aspects) {
      const seg = el('div', { class: 'seg', role: 'group', 'aria-label': 'Shape' });
      for (const a of gen.aspects) seg.append(el('button', { type: 'button', text: a, 'aria-pressed': String(state.gen.aspect === a), onclick: () => { state.gen.aspect = a; renderCreate(); } }));
      opts.append(seg);
    }
    if (gen.modes) {
      const seg = el('div', { class: 'seg', role: 'group', 'aria-label': 'Start from' });
      for (const [id, label] of gen.modes) seg.append(el('button', { type: 'button', text: label, 'aria-pressed': String(state.gen.mode === id), onclick: () => { state.gen.mode = id; renderCreate(); } }));
      opts.prepend(seg);
    }
    if (gen.durations) {
      const seg = el('div', { class: 'seg', role: 'group', 'aria-label': 'Length' });
      for (const d of gen.durations) seg.append(el('button', { type: 'button', text: d + ' s', 'aria-pressed': String(state.gen.duration === d), onclick: () => { state.gen.duration = d; renderCreate(); } }));
      opts.append(seg);
    }
    if (gen.supports && gen.supports.transparent) {
      const box = el('input', { type: 'checkbox', id: 'transparent' });
      box.checked = state.gen.transparent;
      box.addEventListener('change', () => { state.gen.transparent = box.checked; });
      opts.append(el('label', { class: 'switch' }, box, 'Transparent background'));
    }
    $('#refs').closest('div').hidden = !(gen.supports && gen.supports.refs) || (state.gen.type === 'video' && state.gen.mode !== 'image');
    const notice = $('#create-notice');
    const off = !!(gen.available && !gen.available());
    notice.hidden = !off;
    setText(notice, off ? (gen.unavailable || 'This generator is not available in this build of Orc.') : '');
    setText($('#create-hint'), gen.hint || '');
    renderRefs();
    renderCreateGroups();
    syncCreateButton();
  }

  function renderRefs() {
    const box = $('#refs');
    if (!box) return;
    box.replaceChildren();
    if (!state.gen.refs.length) box.append(el('span', { class: 'hint', text: 'Drag pictures here, or choose Use as reference on one.' }));
    for (const ref of state.gen.refs) {
      const thumb = el('div', { class: 'ref', title: ref.name });
      thumb.append(el('button', { type: 'button', 'aria-label': `Remove ${ref.name}`, onclick: () => { state.gen.refs = state.gen.refs.filter((r) => r.id !== ref.id); renderRefs(); } }, icon('x')));
      thumbFor(ref.id).then((url) => { if (url && thumb.isConnected) thumb.prepend(el('img', { src: url, alt: '' })); });
      box.append(thumb);
    }
  }

  function renderCreateGroups() {
    const select = $('#save-to');
    if (!select) return;
    select.replaceChildren(el('option', { value: '', text: 'Library only' }), ...state.collections.map((c) => el('option', { value: c.id, text: c.name })));
    select.value = state.gen.group || '';
  }

  function syncCreateButton() {
    const button = $('#generate');
    if (!button) return;
    const gen = GENERATORS[state.gen.type];
    const needsPicture = state.gen.type === 'video' && state.gen.mode === 'image' && !state.gen.refs.length;
    button.disabled = !state.gen.prompt.trim() || !gen.available || !gen.available() || state.jobs.length >= MAX_QUEUE || needsPicture;
    button.title = gen.available && !gen.available() ? (gen.unavailable || 'Not available in this build of Orc.') : needsPicture ? 'Choose a picture to animate.' : state.jobs.length >= MAX_QUEUE ? 'The queue is full. Wait for one to finish.' : '';
  }

  function addReference(item, silent) {
    if (state.gen.refs.some((r) => r.id === item.id)) return;
    const cap = GENERATORS[state.gen.type].maxRefs || MAX_REFS;
    if (state.gen.refs.length >= cap && cap === 1) state.gen.refs = [];
    if (state.gen.refs.length >= cap) { toast(`Up to ${cap} reference pictures.`); return; }
    state.gen.refs.push({ id: item.id, name: item.name });
    if (state.gen.type === 'video') state.gen.mode = 'image';
    if (!state.createOpen) toggleCreate(true);
    if (!silent) { renderCreate(); toast(state.gen.type === 'video' ? `Animating ${item.name}.` : `Using ${item.name} as a reference.`); }
  }

  const slug = (text) => {
    const words = text.replace(/[\\/:*?"<>|\n\r]+/g, ' ').trim().split(/\s+/).slice(0, 7).join(' ');
    return words ? words.charAt(0).toUpperCase() + words.slice(1, 60) : 'Generated';
  };

  function generate() {
    const gen = GENERATORS[state.gen.type];
    const prompt = state.gen.prompt.trim();
    if (!prompt || !gen.available || !gen.available()) return;
    if (state.jobs.length >= MAX_QUEUE) { toast('The queue is full. Wait for one to finish.'); return; }
    const video = state.gen.type === 'video';
    if (video && state.gen.mode === 'image' && !state.gen.refs.length) { toast('Choose a picture to animate.'); return; }
    state.jobs.unshift({
      id: ++jobSeq, type: state.gen.type, prompt, status: 'queued', error: '',
      req: { prompt, aspect: state.gen.aspect, transparent: state.gen.transparent, mode: video ? state.gen.mode : 'text', duration: state.gen.duration, refIds: (video && state.gen.mode !== 'image' ? [] : state.gen.refs).map((r) => r.id) },
      group: state.gen.group,
    });
    pump();
  }

  function pump() {
    // Oldest queued job first.
    for (const job of state.jobs.slice().reverse()) {
      if (state.jobs.filter((j) => j.status === 'running').length >= MAX_JOBS) break;
      if (job.status === 'queued') runJob(job);
    }
    render();
    syncCreateButton();
  }

  const EXT = { 'image/png': 'png', 'image/jpeg': 'jpg', 'image/webp': 'webp', 'video/mp4': 'mp4', 'video/webm': 'webm', 'video/quicktime': 'mov' };

  async function runJob(job) {
    const gen = GENERATORS[job.type];
    job.status = 'running';
    job.error = '';
    job.startedAt = Date.now();
    try {
      if (!gen.available || !gen.available()) throw new Error(gen.unavailable || 'This generator is not available.');
      const refs = [];
      for (const id of job.req.refIds) { try { refs.push((await window.orc.media.get(id)).dataURL); } catch (e) { /* a reference that is gone is skipped */ } }
      if (job.type === 'video' && job.req.mode === 'image' && !refs.length) throw new Error('The picture to animate is no longer in the library.');
      const out = await gen.run(Object.assign({}, job.req, { refs }));
      let item = out.item;
      if (!item) {
        const fallback = job.type === 'video' ? 'video/mp4' : 'image/png';
        const mime = out.dataURL ? ((/^data:([^;,]+)/.exec(out.dataURL) || [])[1] || fallback) : fallback;
        const ext = EXT[mime] || (out.relativePath && (/\.(\w{2,4})$/.exec(out.relativePath) || [])[1]) || (job.type === 'video' ? 'mp4' : 'png');
        const meta = { name: `${slug(job.prompt)}.${ext}`, tags: out.tags || ['generated'], note: job.prompt };
        if (out.dataURL) item = await orc().put(out.dataURL, meta);
        else if (out.relativePath) item = await orc().importFile(out.relativePath, meta);
        else throw new Error('The generator returned no file.');
      }
      if (job.group) { try { await orc().setMembership(job.group, item.id, true); } catch (e) { /* the group may be gone */ } }
      state.jobs = state.jobs.filter((j) => j !== job);
      state.fresh.add(item.id);
      toast(`Saved ${item.name} to the library.`);
      await refresh();
    } catch (e) {
      job.status = 'failed';
      job.error = (e && e.message) || String(e);
    }
    pump();
  }

  const retryJob = (job) => { job.status = 'queued'; job.error = ''; render(); pump(); };
  function dismissJob(job) { state.jobs = state.jobs.filter((j) => j !== job); pump(); }

  $('#create-toggle').addEventListener('click', () => toggleCreate());

  // ---- Wiring ----

  let searchTimer = null;
  $('#search').addEventListener('input', (e) => {
    clearTimeout(searchTimer);
    searchTimer = setTimeout(() => { state.query = e.target.value.trim(); load(false); }, 200);
  });
  $('#apps').addEventListener('change', (e) => { state.app = e.target.value; load(false); });
  $('#refresh').addEventListener('click', () => { thumbs.clear(); refresh(); });
  $('#more').addEventListener('click', () => load(true));
  $('#upload').addEventListener('change', (e) => { const files = Array.from(e.target.files || []); e.target.value = ''; addFiles(files); });
  const typing = (e) => /input|textarea|select/i.test((e.target || {}).tagName || '');
  window.addEventListener('keydown', (e) => {
    if ((e.metaKey || e.ctrlKey) && e.key.toLowerCase() === 'f') { e.preventDefault(); $('#search').focus(); $('#search').select(); return; }
    if (e.key !== 'Escape' || typing(e) || document.querySelector('dialog[open]')) return;
    if (state.picked.size) { state.picked.clear(); render(); }
    else if (state.selected) closeDetail();
    else if (state.createOpen) toggleCreate(false);
  });
  document.addEventListener('paste', (e) => {
    if (typing(e) || document.querySelector('dialog[open]') || !e.clipboardData) return;
    const files = Array.from(e.clipboardData.files || []);
    if (files.length) { e.preventDefault(); addFiles(files); return; }
    const text = (e.clipboardData.getData('text/plain') || '').trim();
    if (/^https?:\/\/\S+$/.test(text)) { e.preventDefault(); openLink(text); }
  });

  // Files and addresses dragged in from outside.
  let dragDepth = 0;
  const types = (e) => Array.from((e.dataTransfer && e.dataTransfer.types) || []);
  const external = (e) => !isMediaDrag(e) && (types(e).includes('Files') || types(e).includes('text/uri-list'));
  window.addEventListener('dragenter', (e) => { if (external(e)) { dragDepth++; $('#drop').hidden = false; } });
  window.addEventListener('dragleave', (e) => { if (external(e) && --dragDepth <= 0) { dragDepth = 0; $('#drop').hidden = true; } });
  window.addEventListener('dragover', (e) => { if (external(e)) e.preventDefault(); });
  window.addEventListener('drop', (e) => {
    if (!external(e)) return;
    e.preventDefault();
    dragDepth = 0;
    $('#drop').hidden = true;
    if (types(e).includes('Files') && e.dataTransfer.files.length) { addFiles(e.dataTransfer.files); return; }
    const text = (e.dataTransfer.getData('text/uri-list') || e.dataTransfer.getData('text/plain') || '').split('\n').find((l) => /^https?:\/\//.test(l.trim()));
    if (text) openLink(text.trim());
  });

  // Other apps add files while this one is in the background.
  async function refresh() {
    await loadCollections();
    await load(false);
    loadOverview();
    setTimeout(() => { state.fresh.clear(); for (const node of gridCache.values()) node.classList && node.classList.remove('fresh'); }, 3200);
  }
  document.addEventListener('visibilitychange', () => { if (!document.hidden) refresh(); });
  window.orc?.surfaces?.on(({ type, data }) => {
    if (type === 'media-deleted') { forgetDeleted(data.id); refresh(); }
    if (type === 'media-parked') refresh();
  });

  for (const holder of document.querySelectorAll('[data-icon]')) holder.replaceWith(icon(holder.dataset.icon));
  renderBar();
  renderNav();
  render();
  refresh();
})();
