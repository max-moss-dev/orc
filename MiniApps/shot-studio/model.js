'use strict';

window.ShotModel = (() => {
  const groups = [
    { key: 'characters', label: 'Characters', singular: 'character', mark: 'C' },
    { key: 'products', label: 'Products', singular: 'product', mark: 'P' },
    { key: 'locations', label: 'Locations', singular: 'location', mark: 'L' }
  ];
  const ratios = ['9:16', '4:5', '1:1', '16:9'];
  const framings = ['Open', 'Close-up', 'Medium', 'Wide'];
  const queueLimit = 500;
  const assetLimit = 40;
  const actionLimit = 24;
  const storageKey = 'orc.shot-studio.project.v1';
  const makeId = () => globalThis.crypto.randomUUID?.() || `shot-${Date.now().toString(36)}-${Math.random().toString(36).slice(2)}`;
  const cleanText = (value, limit) => typeof value === 'string' ? value.slice(0, limit) : '';

  function emptyProject() {
    return { name: '', references: [], actions: '', prompt: '', ratio: ratios[0], framing: framings[0], queue: [] };
  }

  function load(saved) {
    const defaults = emptyProject();
    if (!saved || typeof saved !== 'object') return defaults;
    const references = Array.isArray(saved.references) ? saved.references.filter(reference =>
      reference && typeof reference.id === 'string' && typeof reference.name === 'string' &&
      groups.some(group => group.key === reference.group)
    ).slice(0, groups.length * assetLimit) : [];
    const queue = Array.isArray(saved.queue) ? saved.queue.filter(shot =>
      shot && typeof shot.id === 'string' && typeof shot.key === 'string' && Array.isArray(shot.references)
    ).slice(0, queueLimit) : [];
    return {
      name: cleanText(saved.name, 80), references, queue,
      actions: cleanText(saved.actions, 2400), prompt: cleanText(saved.prompt, 3000),
      ratio: ratios.includes(saved.ratio) ? saved.ratio : defaults.ratio,
      framing: framings.includes(saved.framing) ? saved.framing : defaults.framing
    };
  }

  function actionsFrom(text) {
    return [...new Set(text.split(/\r?\n/).map(line => line.trim()).filter(Boolean))];
  }

  function prepare(project) {
    const actions = actionsFrom(project.actions);
    const selected = project.references.filter(reference => reference.selected);
    const choices = groups.map(group => {
      const inGroup = selected.filter(reference => reference.group === group.key);
      return inGroup.length ? inGroup : [null];
    });
    const count = selected.length ? choices.reduce((total, choicesInGroup) => total * choicesInGroup.length, actions.length) : 0;
    return { actions, choices, count };
  }

  function* combinations(project, plan) {
    if (!plan.count) return;
    for (const character of plan.choices[0]) {
      for (const product of plan.choices[1]) {
        for (const location of plan.choices[2]) {
          const references = [character, product, location].filter(Boolean).map(({ id, group, name, mediaId }) => ({ id, group, name, mediaId: mediaId || '' }));
          for (const action of plan.actions) {
            const prompt = project.prompt.trim();
            const key = JSON.stringify([references.map(({ id, name, mediaId }) => [id, name, mediaId]), action, prompt, project.ratio, project.framing]);
            yield { key, references, action, prompt, ratio: project.ratio, framing: project.framing };
          }
        }
      }
    }
  }

  function draftFor(project, limit = 8) {
    const plan = prepare(project);
    if (plan.actions.length > actionLimit) return { error: `Use up to ${actionLimit} different actions.`, count: plan.count, preview: [] };
    if (plan.count > queueLimit) return { error: `Reduce the selection to ${queueLimit} combinations or fewer.`, count: plan.count, preview: [] };
    const keys = new Set(project.queue.map(shot => shot.key));
    const combinationsForDraft = Array.from(combinations(project, plan));
    const pending = combinationsForDraft.filter(shot => !keys.has(shot.key));
    return { count: plan.count, preview: combinationsForDraft.slice(0, limit), pending };
  }

  function append(project, plan) {
    if (plan.error || !plan.pending?.length || project.queue.length + plan.pending.length > queueLimit) return 0;
    const createdAt = new Date().toISOString();
    project.queue.push(...plan.pending.map(shot => ({ ...shot, id: makeId(), createdAt })));
    return plan.pending.length;
  }

  function exportRows(project) {
    return project.queue.map(({ key, ...shot }) => ({ ...shot, status: 'queued' }));
  }

  function csvCell(value) {
    let string = String(value ?? '');
    if (/^[\t\r\n]|^[\s\uFEFF]*[=+\-@]/.test(string)) string = "'" + string;
    return '"' + string.replace(/"/g, '""') + '"';
  }

  function csv(project) {
    const headings = ['project', 'shot_id', 'status', 'character', 'product', 'location', 'action', 'prompt', 'aspect_ratio', 'framing', 'reference_media_ids', 'queued_at'];
    const rows = exportRows(project).map(shot => [
      project.name.trim() || 'Untitled project', shot.id, shot.status,
      ...groups.map(group => shot.references.find(reference => reference.group === group.key)?.name || ''),
      shot.action, shot.prompt, shot.ratio, shot.framing, shot.references.map(reference => reference.mediaId).filter(Boolean).join(';'), shot.createdAt
    ]);
    return [headings, ...rows].map(row => row.map(csvCell).join(',')).join('\r\n') + '\r\n';
  }

  function json(project) {
    return JSON.stringify({ schemaVersion: 1, project: project.name.trim() || 'Untitled project', shots: exportRows(project) }, null, 2);
  }

  return { groups, queueLimit, assetLimit, storageKey, makeId, emptyProject, load, actionsFrom, draftFor, append, csv, json };
})();
