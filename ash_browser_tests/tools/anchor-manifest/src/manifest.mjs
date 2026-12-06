// Turn scan results into the manifest (AshJourneys.Anchors.Dom's format 1) and
// the report. Pure and deterministic: everything is sorted, nothing is dated.

export const GENERATOR = 'anchor-manifest';
export const REPORT_FORMAT = 1;

const ID_CHARS = /[^A-Za-z0-9_.:-]+/g;

export function slug(text) {
  const s = String(text).replace(ID_CHARS, '-').replace(/^[^A-Za-z0-9_]+/, '').replace(/-+$/, '');
  return s || 'anchor';
}

const cmp = (a, b) => (a < b ? -1 : a > b ? 1 : 0);
const uniqSorted = (xs) => [...new Set(xs)].sort(cmp);

function baseId(a) {
  return a.testid ? slug(a.testid) : `${a.role}.${slug(a.key ?? a.literal)}`;
}

/**
 * Build one surface's anchors. The same testid under two different enclosing
 * scopes is two controls a journey must tell apart, so each gets its scope in
 * its id; the scope is also recorded in the anchor's description.
 */
function buildAnchors(scanned, locale) {
  const byBase = new Map();
  for (const a of scanned) {
    const id = baseId(a);
    if (!byBase.has(id)) byBase.set(id, []);
    byBase.get(id).push(a);
  }

  const merged = new Map();
  for (const [id, group] of byBase) {
    const scopes = uniqSorted(group.map((a) => a.scope ?? ''));
    for (const a of group) {
      const finalId = scopes.length > 1 && a.scope ? `${slug(a.scope)}.${id}` : id;
      if (!merged.has(finalId)) merged.set(finalId, { id: finalId, items: [] });
      merged.get(finalId).items.push(a);
    }
  }

  return [...merged.values()]
    .map(({ id, items }) => {
      const first = items[0];
      const anchor = { id };
      if (first.testid) anchor.testid = first.testid;
      else {
        anchor.role = first.role;
        const withKey = items.find((i) => i.key);
        if (withKey) anchor.name_key = withKey.key;
        const lit = items.find((i) => i.literal);
        if (lit) anchor.names = { [locale]: lit.literal };
      }
      anchor.steps = uniqSorted(items.flatMap((i) => i.steps));
      const keyAttr = items.map((i) => i.keyAttribute).find(Boolean);
      if (keyAttr) anchor.key_attribute = keyAttr;
      const scopes = uniqSorted(items.map((i) => i.scope).filter(Boolean));
      const notes = [];
      if (scopes.length) notes.push(`inside ${scopes.map((s) => `data-testid ${s}`).join(' or ')}`);
      if (items.some((i) => i.in_list && !i.row)) notes.push('rendered once per list row');
      if (notes.length) anchor.description = notes.join('; ');
      anchor.sources = uniqSorted(items.map((i) => `${i.file}:${i.line}`));
      return anchor;
    })
    .sort((a, b) => cmp(a.id, b.id));
}

/**
 * @param {{file: string, surface: string|null, anchors: object[], weak: object[], gaps: object[]}[]} files
 */
export function buildOutputs(files, config, version) {
  const globalScan = [];
  const bySurface = new Map();
  for (const f of files) {
    if (f.surface === null) globalScan.push(...f.anchors);
    else {
      if (!bySurface.has(f.surface)) bySurface.set(f.surface, []);
      bySurface.get(f.surface).push(...f.anchors);
    }
  }

  const manifest = {
    format: 1,
    source: { ...config.source, generator: GENERATOR, version, files: files.length },
    anchors: buildAnchors(globalScan, config.defaultLocale),
  };
  const surfaces = {};
  for (const id of [...bySurface.keys()].sort(cmp)) {
    surfaces[id] = { anchors: buildAnchors(bySurface.get(id), config.defaultLocale) };
  }
  // An id is unique within its surface and the global anchors. A surface anchor
  // that repeats a global one is dropped; one that reuses the id for a different
  // element gets its surface in its id.
  const globalById = new Map(manifest.anchors.map((a) => [a.id, a]));
  for (const [surface, { anchors }] of Object.entries(surfaces)) {
    surfaces[surface].anchors = anchors
      .filter((a) => !(globalById.has(a.id) && sameLocator(globalById.get(a.id), a)))
      .map((a) => (globalById.has(a.id) ? { ...a, id: `${slug(surface)}.${a.id}` } : a))
      .sort((a, b) => cmp(a.id, b.id));
  }
  if (Object.keys(surfaces).length) manifest.surfaces = surfaces;

  const order = (a, b) => cmp(a.file, b.file) || a.line - b.line || cmp(a.element, b.element) || cmp(a.reason ?? a.source ?? '', b.reason ?? b.source ?? '') || cmp(a.prop ?? '', b.prop ?? '');
  const weak = files.flatMap((f) => f.weak.map((w) => withSurface(w, f.surface))).sort(order);
  const gaps = files.flatMap((f) => f.gaps.map((g) => withSurface(g, f.surface))).sort(order);

  const report = {
    format: REPORT_FORMAT,
    generator: GENERATOR,
    version,
    counts: {
      files: files.length,
      anchors: countAnchors(manifest),
      weak: weak.length,
      gaps: gaps.length,
    },
    weak,
    gaps,
  };
  return { manifest, report };
}

function sameLocator(a, b) {
  return a.testid === b.testid && a.role === b.role && a.name_key === b.name_key && JSON.stringify(a.names) === JSON.stringify(b.names);
}

function withSurface(entry, surface) {
  const out = {};
  for (const k of Object.keys(entry).sort(cmp)) if (entry[k] !== null && entry[k] !== undefined) out[k] = entry[k];
  if (surface) out.surface = surface;
  return out;
}

function countAnchors(manifest) {
  return manifest.anchors.length + Object.values(manifest.surfaces ?? {}).reduce((n, s) => n + s.anchors.length, 0);
}

export const stringify = (value) => `${JSON.stringify(value, null, 2)}\n`;
