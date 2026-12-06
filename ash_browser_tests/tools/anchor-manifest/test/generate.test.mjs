import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { spawnSync } from 'node:child_process';
import { test } from 'node:test';

import { generate } from '../src/generate.mjs';
import { buildOutputs, stringify } from '../src/manifest.mjs';
import { assertValid, fixtureConfig, fixtureRoot, toolDir, validators } from './helpers.mjs';

const run = () => generate({ root: fixtureRoot, config: fixtureConfig() });
const ids = (anchors) => anchors.map((a) => a.id);

test('the manifest and the report validate against their schemas', async () => {
  const v = validators();
  const { manifest, report } = await run();
  assertValid(v.manifest, manifest);
  assertValid(v.report, report);
});

test('the vendored manifest schema matches the one ash_journeys publishes, when it is checked out', () => {
  const published = path.resolve(toolDir, '../../deps/ash_journeys/priv/schemas/dom-anchors.schema.json');
  if (!fs.existsSync(published)) return;
  assert.deepEqual(JSON.parse(fs.readFileSync(published, 'utf8')), JSON.parse(fs.readFileSync(path.join(toolDir, 'schema/dom-anchors.schema.json'), 'utf8')));
});

test('output is byte-identical across runs and independent of config key order', async () => {
  const a = await run();
  const b = await run();
  assert.equal(stringify(a.manifest), stringify(b.manifest));
  assert.equal(stringify(a.report), stringify(b.report));

  const config = fixtureConfig();
  const reordered = { ...config, surfaces: Object.fromEntries(Object.entries(config.surfaces).reverse()), include: [...config.include].reverse() };
  const c = await generate({ root: fixtureRoot, config: reordered });
  assert.equal(stringify(a.manifest), stringify(c.manifest));
  assert.equal(stringify(a.report), stringify(c.report));
});

test('anchors and ids are sorted, and ids are unique within a surface and the global anchors', async () => {
  const { manifest } = await run();
  const sorted = (xs) => [...xs].sort((x, y) => (x < y ? -1 : x > y ? 1 : 0));
  assert.deepEqual(ids(manifest.anchors), sorted(ids(manifest.anchors)));
  assert.deepEqual(Object.keys(manifest.surfaces), sorted(Object.keys(manifest.surfaces)));
  const global = new Set(ids(manifest.anchors));
  for (const { anchors } of Object.values(manifest.surfaces)) {
    assert.deepEqual(ids(anchors), sorted(ids(anchors)));
    assert.equal(new Set(ids(anchors)).size, anchors.length);
    for (const id of ids(anchors)) assert.ok(!global.has(id), `${id} repeats a global anchor`);
  }
});

test('files outside every surface give global anchors; the rest go to their surface', async () => {
  const { manifest } = await run();
  assert.deepEqual(ids(manifest.anchors), ['link.Help', 'link.NAV.ITEMS', 'link.NAV.WIDGETS']);
  assert.deepEqual(Object.keys(manifest.surfaces), ['items', 'widgets']);
  assert.deepEqual(manifest.source, { app: 'fixture', generator: 'anchor-manifest', version: '0.1.0', files: 4 });
});

test('rows, key attributes and scoped ids', async () => {
  const { manifest } = await run();
  const items = Object.fromEntries(manifest.surfaces.items.anchors.map((a) => [a.id, a]));
  assert.deepEqual(items['item-row'].steps, ['row']);
  assert.equal(items['item-row'].key_attribute, 'data-key');
  assert.equal(items['maybe-row'].key_attribute, 'data-id'); // found through ?.map
  assert.equal(items['group-row'].testid, 'group-row'); // found through ?.flatMap
  // The same test id under two scopes is two anchors, told apart by scope.
  assert.equal(items['item-confirm.confirm-cancel'].testid, 'confirm-cancel');
  assert.equal(items['item-discard.confirm-cancel'].testid, 'confirm-cancel');
  assert.match(items['item-discard.confirm-cancel'].description, /item-discard/);
  assert.ok(!('confirm-cancel' in items));
  // A testid is an anchor of its own: no role or name rides along.
  for (const a of manifest.surfaces.items.anchors.filter((x) => x.testid)) {
    assert.deepEqual(Object.keys(a).filter((k) => ['role', 'name_key', 'names'].includes(k)), []);
  }
  const widgets = Object.fromEntries(manifest.surfaces.widgets.anchors.map((a) => [a.id, a]));
  assert.equal(widgets['widget-add'].testid, 'widget-add'); // testId prop, via config
  assert.equal(widgets['widget-row'].key_attribute, 'data-row-id');
  assert.equal(widgets['button.WIDGETS.REFRESH'].name_key, 'WIDGETS.REFRESH');
});

test('weak anchors and gaps are reported, not put in the manifest', async () => {
  const { manifest, report } = await run();
  const all = JSON.stringify(manifest);
  assert.ok(!all.includes('item-delete-'));
  assert.deepEqual(report.weak.map((w) => [w.file.split('/').pop(), w.source, w.pattern ?? null]), [
    ['ItemList.tsx', 'testid', 'item-delete-'],
    ['ItemList.tsx', 'name_key', null],
    ['WidgetPanel.tsx', 'testid', null],
  ]);
  assert.deepEqual(report.gaps.map((g) => [g.element, g.reason]), [
    ['textarea', 'no-anchor'],
    ['li', 'list-row-without-anchor'],
    ['button', 'weak-anchor-only'],
    ['button', 'weak-anchor-only'],
    ['div', 'no-anchor'],
    ['Button', 'no-anchor'],
  ]);
  assert.deepEqual(report.counts, { files: 4, anchors: 27, weak: 3, gaps: 6 });
});

test('a surface anchor that repeats a global one is dropped; one that reuses its id is prefixed', () => {
  const file = (surface, anchors) => ({ file: `${surface ?? 'g'}.tsx`, surface, anchors, weak: [], gaps: [] });
  const a = (testid, extra = {}) => ({ file: 'x.tsx', line: 1, testid, steps: ['click'], row: false, keyAttribute: null, scope: null, in_list: false, ...extra });
  const config = { defaultLocale: 'en', source: {} };
  const { manifest } = buildOutputs([
    file(null, [a('shared')]),
    file('s', [a('shared'), a('only-s')]),
    file('t', [{ ...a('x'), testid: undefined, role: 'link', key: 'shared', literal: null }]),
  ], config, '0');
  assert.deepEqual(ids(manifest.surfaces.s.anchors), ['only-s']);
  assert.deepEqual(ids(manifest.surfaces.t.anchors), ['link.shared']);
});

test('the CLI writes the manifest and report, and --fail-on-gaps fails on a gap', () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'anchor-manifest-'));
  try {
    const out = path.join(dir, 'out', 'anchors.json');
    const cli = path.join(toolDir, 'bin/anchor-manifest.mjs');
    const config = path.join(fixtureRoot, 'anchor-manifest.config.json');
    const ok = spawnSync('node', [cli, '--config', config, '--out', out], { encoding: 'utf8' });
    assert.equal(ok.status, 0, ok.stderr);
    assertValid(validators().manifest, JSON.parse(fs.readFileSync(out, 'utf8')));
    assertValid(validators().report, JSON.parse(fs.readFileSync(path.join(dir, 'out', 'anchors.report.json'), 'utf8')));
    const strict = spawnSync('node', [cli, '--config', config, '--out', out, '--fail-on-gaps'], { encoding: 'utf8' });
    assert.equal(strict.status, 1);
    const bad = spawnSync('node', [cli, '--config', path.join(dir, 'missing.json')], { encoding: 'utf8' });
    assert.equal(bad.status, 2);
  } finally {
    fs.rmSync(dir, { recursive: true, force: true });
  }
});

test('an unknown config key is refused', async () => {
  await assert.rejects(generate({ root: fixtureRoot, config: { globs: [] } }), /unknown config key/);
});
