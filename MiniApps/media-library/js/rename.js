// Batch rename: the pure part (templates, numbering, preview, clash detection). No DOM, so it can be tested in Node.
(function (root) {
  'use strict';
  const MAX_NAME = 200;
  const TOKENS = ['name', 'date', 'project', 'n', 'kind', 'app'];
  const ORDERS = [['shown', 'As shown'], ['oldest', 'Oldest first'], ['newest', 'Newest first'], ['name', 'By name']];

  // "cat.final.png" -> { base: "cat.final", ext: ".png" }. Links and names without a short extension keep everything in base.
  function splitName(item) {
    const name = String(item.name || '');
    if (item.kind === 'link') return { base: name, ext: '' };
    const dot = name.lastIndexOf('.');
    if (dot > 0 && name.length - dot <= 9) return { base: name.slice(0, dot), ext: name.slice(dot) };
    return { base: name, ext: '' };
  }

  const pad = (n, w) => String(n).padStart(w, '0');
  function dateOf(ms) {
    const d = new Date(ms);
    return `${d.getFullYear()}-${pad(d.getMonth() + 1, 2)}-${pad(d.getDate(), 2)}`;
  }

  // Characters a file name should not carry; "/" would be cut by the host as a path part.
  const clean = (s) => s.replace(/[\/\\:\u0000-\u001f]+/g, '-').replace(/\s+/g, ' ').trim();
  const trimEdges = (s) => s.replace(/^[\s\-_.]+|[\s\-_.]+$/g, '');

  function order(items, how) {
    const list = items.slice();
    if (how === 'oldest') list.sort((a, b) => a.createdAt - b.createdAt);
    else if (how === 'newest') list.sort((a, b) => b.createdAt - a.createdAt);
    else if (how === 'name') list.sort((a, b) => String(a.name).localeCompare(String(b.name), undefined, { numeric: true }));
    return list;
  }

  // opts: { template, project, start, digits, order }. Returns rows in numbering order:
  // { id, from, to, changed, empty, clash }. `clash` means another row of the batch gets the same new name.
  function plan(items, opts) {
    const template = String(opts.template || '');
    const project = clean(String(opts.project || ''));
    const start = Number.isFinite(+opts.start) ? Math.max(0, Math.floor(+opts.start)) : 1;
    const digits = Math.min(6, Math.max(1, Math.floor(+opts.digits) || 1));
    const rows = order(items, opts.order).map((item, i) => {
      const { base, ext } = splitName(item);
      let out = template.replace(/\{(\w+)\}/g, (all, key) => {
        switch (key.toLowerCase()) {
          case 'name': return base;
          case 'date': return dateOf(item.createdAt);
          case 'project': return project;
          case 'n': return pad(start + i, digits);
          case 'kind': return item.kind;
          case 'app': return item.app || '';
          default: return all;
        }
      });
      out = trimEdges(clean(out));
      const empty = !out;
      if (out && ext && !out.toLowerCase().endsWith(ext.toLowerCase())) out += ext;
      if (out.length > MAX_NAME) out = out.slice(0, MAX_NAME - ext.length) + ext;
      return { id: item.id, from: item.name, to: out, changed: !empty && out !== item.name, empty, clash: false };
    });
    const seen = new Map();
    for (const row of rows) if (!row.empty) seen.set(row.to.toLowerCase(), (seen.get(row.to.toLowerCase()) || 0) + 1);
    for (const row of rows) row.clash = !row.empty && seen.get(row.to.toLowerCase()) > 1;
    return rows;
  }

  // Can the batch be applied? Returns '' or the reason it cannot.
  function problem(rows) {
    if (!rows.length) return 'Select some items first.';
    if (rows.some((r) => r.empty)) return 'The pattern gives an empty name for some items.';
    if (rows.some((r) => r.clash)) return 'Some items would get the same name. Add {n} or {name}.';
    if (!rows.some((r) => r.changed)) return 'Nothing would change.';
    return '';
  }

  const api = { plan, problem, splitName, TOKENS, ORDERS };
  if (typeof module !== 'undefined' && module.exports) module.exports = api;
  else root.LibraryRename = api;
})(typeof window !== 'undefined' ? window : globalThis);
