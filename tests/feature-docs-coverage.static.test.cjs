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
  assert.match(page, /BelieversMeet AI/);
  assert.match(page, /configured AI provider/);
  assert.match(page, /cannot read private church\/member records or perform account actions/);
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
  assert.match(terms, /server-side AI provider/);
  assert.match(terms, /limited number of recent turns/);
  assert.match(terms, /daily fair-use limit/);
  assert.match(terms, /Proposed effective date: 21 December 2026/);
});

test('Privacy Notice describes feature-specific data, access and retention boundaries', () => {
  const notice = read('privacy-notice.html');
  assert.match(notice, /Pastoral Care workflow information/);
  assert.match(notice, /Benevolence and welfare information \(planned; not currently enabled in the general Preview\)/);
  assert.match(notice, /BelieversMeet AI questions/);
  assert.match(notice, /BelieversMeet AI provider processing/);
  assert.match(notice, /limited number of recent turns/);
  assert.match(notice, /Pastoral Care request metadata \(only where enabled\)/);
  assert.match(notice, /Benevolence and welfare case information \(planned; only if enabled\)/);
  assert.match(notice, /server-to-server API request/);
  assert.match(notice, /does not store AI conversations/);
  assert.match(notice, /provider-side processing or retention/);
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
