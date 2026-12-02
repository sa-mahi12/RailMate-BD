// `assets/styles.css` is a build artifact: the Pages workflow runs
// `npm run build:css` (Sass) before deploying, so editing the compiled file
// changes nothing on the live site.
//
// That is exactly what happened on 2026-12-01: the timetable and media fixes
// were written into `styles.css`, the deploy rebuilt it from the unchanged
// `styles.scss`, and the live page kept the old rules (27 061 px timetable,
// 1269 px portrait video) while the local copy looked fixed. This test compiles
// the Sass source and fails when the committed CSS does not match it, so the
// next edit cannot ship silently nowhere.

import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import { dirname, join } from 'node:path';
import * as sass from 'sass';

const here = dirname(fileURLToPath(import.meta.url));

test('styles.css matches the Sass source it is built from', () => {
  const compiled = sass.compile(join(here, 'styles.scss'), {
    style: 'compressed',
    sourceMap: false,
  });
  const committed = readFileSync(join(here, 'styles.css'), 'utf8');
  assert.equal(
    committed.trim(),
    compiled.css.trim(),
    'assets/styles.css is stale: run `npm run build:css` in site/ and commit the result',
  );
});

test('the media cap and the compact timetable rules survive the build', () => {
  const css = readFileSync(join(here, 'styles.css'), 'utf8');
  assert.match(css, /\.attachments video\{[^}]*max-height:min\(62vh,440px\)/);
  assert.match(css, /\.attachments video\{[^}]*object-fit:contain/);
  assert.match(css, /\.timetable-card \.timetable-facts\{display:block/);
  assert.match(css, /\.timetable-card \.timetable-station\{/);
  assert.doesNotMatch(
    css,
    /\.timetable-card \.timetable-source\{/,
    'the per-card source line moved into the single meta line',
  );
});
