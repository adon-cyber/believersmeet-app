'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const read = relative => fs.readFileSync(path.join(__dirname, '..', relative), 'utf8');

test('How It Works separates attendance, visitor follow-up and pastoral care', () => {
  const page = read('system-flow.html');
  assert.match(page, /id="attendance-and-care"/);
  assert.match(page, /Attendance &amp; Check-In/);
  assert.match(page, /Visitors &amp; Follow-Up/);
  assert.match(page, /Pastoral Care/);
  assert.match(page, /free-text case narrative/);
  assert.match(page, /retention and access safeguards/);
  assert.match(page, /first-time manual attendance mark/);
  assert.match(page, /not synced/);
});

test('How It Works describes Benevolence and AI as gated capabilities with explicit limits', () => {
  const page = read('system-flow.html');
  assert.match(page, /Benevolence and community welfare/);
  assert.match(page, /not enabled in the current general Preview/);
  assert.match(page, /BelieversMeet AI Help/);
  assert.match(page, /matches questions locally against reviewed BelieversMeet help content/);
  assert.match(page, /does not send questions to an external AI provider/);
  assert.match(page, /does not send questions to an external AI provider, inspect private church or member records/);
  assert.match(page, /spending controls/);
});

test('Terms of Use cover attendance, Pastoral Care, welfare and Help Preview', () => {
  const terms = read('terms-of-use.html');
  for (const id of ['attendance', 'pastoral-care', 'welfare', 'believersmeet-ai']) {
    assert.match(terms, new RegExp('id="' + id + '"'));
    assert.match(terms, new RegExp('href="#' + id + '"'));
  }
  assert.match(terms, /not yet part of the church's authoritative attendance record/);
  assert.match(terms, /not an emergency service, medical service, professional counselling service/);
  assert.match(terms, /not enabled in the current general Preview/);
  assert.match(terms, /does not call an external AI model/);
  assert.match(terms, /spending controls/);
  assert.match(terms, /Proposed effective date: 19 December 2026/);
});

test('Privacy Notice describes feature-specific data, access and retention boundaries', () => {
  const notice = read('privacy-notice.html');
  assert.match(notice, /Pastoral Care workflow information/);
  assert.match(notice, /Benevolence and welfare information \(planned; not currently enabled in the general Preview\)/);
  assert.match(notice, /Help questions \(where the Help Preview is offered\)/);
  assert.match(notice, /Pastoral Care request metadata \(only where enabled\)/);
  assert.match(notice, /Benevolence and welfare case information \(planned; only if enabled\)/);
  assert.match(notice, /does not send questions to an external AI provider/);
  assert.match(notice, /before that processing is enabled/);
});

test('Terms and privacy document internal section links resolve', () => {
  for (const file of ['terms-of-use.html', 'privacy-notice.html']) {
    const page = read(file);
    const ids = new Set([...page.matchAll(/\bid="([^"]+)"/g)].map(match => match[1]));
    const anchors = [...page.matchAll(/href="#([^"]+)"/g)].map(match => match[1]);
    for (const anchor of anchors) {
      assert.ok(ids.has(anchor), file + ' has a broken internal link #' + anchor);
    }
  }
});
