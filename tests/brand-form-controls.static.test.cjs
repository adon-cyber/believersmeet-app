'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const brandCss = fs.readFileSync(
  path.join(__dirname, '..', 'css', 'believersmeet-brand.css'),
  'utf8'
);

test('shared form fields expose a consistent invalid and focus state', () => {
  assert.match(brandCss, /input\[aria-invalid="true"\]/);
  assert.match(brandCss, /select\[aria-invalid="true"\]/);
  assert.match(brandCss, /textarea\[aria-invalid="true"\]/);
  assert.match(brandCss, /--bm-control-danger-ring/);
});

test('choice and file-upload controls remain accessible and usable', () => {
  assert.match(brandCss, /input\[type="checkbox"\][\s\S]*?accent-color/);
  assert.match(brandCss, /input\[type="radio"\][\s\S]*?accent-color/);
  assert.match(brandCss, /::file-selector-button/);
  assert.match(brandCss, /input\[type="checkbox"\]:disabled/);
  assert.match(brandCss, /input\[type="radio"\]:disabled/);
});

test('grouped fields and form-section helpers support structured data entry', () => {
  assert.match(brandCss, /\.bm-input-group\s*\{/);
  assert.match(brandCss, /\.bm-input-addon\s*\{/);
  assert.match(brandCss, /\.bm-form-section\s*\{/);
  assert.match(brandCss, /\.bm-form-section-description\s*\{/);
});

test('refined controls preserve dark mode, mobile layout and reduced motion', () => {
  assert.match(brandCss, /\.dark input\[type="file"\]/);
  assert.match(brandCss, /\.dark \.bm-input-addon/);
  assert.match(brandCss, /@media\s*\(max-width:\s*640px\)/);
  assert.match(brandCss, /@media\s*\(prefers-reduced-motion:\s*reduce\)/);
});

test('the baseline text-field selector continues to exclude non-text controls', () => {
  const start = brandCss.indexOf('Native text-entry controls receive a consistent finish');
  const end = brandCss.indexOf('=== End BelieversMeet System-wide UI Finish v1.2 ===');
  assert.ok(start >= 0 && end > start, 'baseline control styling section exists');
  const baseline = brandCss.slice(start, end);
  assert.doesNotMatch(baseline, /input\[type="checkbox"\]/);
  assert.doesNotMatch(baseline, /input\[type="radio"\]/);
  assert.doesNotMatch(baseline, /input\[type="file"\]/);
});
