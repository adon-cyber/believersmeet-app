'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const read = relative => fs.readFileSync(path.join(__dirname, '..', relative), 'utf8');

test('Privacy Notice retains required sections and clearly marks the proposed revision for review', () => {
  const notice = read('privacy-notice.html');
  assert.match(notice, /<title>Privacy Notice \| BelieversMeet<\/title>/);
  assert.match(notice, /Proposed update: 21 December 2026 · Version 1\.1 \(publish after review\)/);
  assert.match(notice, /BelieversMeet is built for churches and users worldwide/);
  assert.match(notice, /Jinja, Uganda/);
  assert.match(notice, /Kasango Adonia/);
  assert.match(notice, /Mandatory privacy and consumer-protection laws in other countries may also apply/);
  assert.doesNotMatch(notice, /\bDraft\b|Completion required before Production|\[INSERT|\[SET |\[CONFIRM|placeholder/i);
  for (const phrase of [
    'Who is responsible for your information?',
    'Information we collect or receive',
    'Sensitive and special personal data',
    'Why we use information and the legal basis',
    'Who we share information with',
    'Processing or storage outside Uganda',
    'How long information is kept',
    'Your privacy rights and choices',
    'Children and young people',
    'Security and data incidents',
    'Personal Data Protection Office'
  ]) assert.ok(notice.includes(phrase), 'missing Privacy Notice section: ' + phrase);
  assert.match(notice, /Data Protection and Privacy Act, 2019/);
  assert.match(notice, /Data Protection and Privacy Regulations, 2021/);
  assert.match(notice, /complaints@pdpo\.go\.ug/);
  assert.match(notice, /adoniakasango@gmail\.com/);
});

test('Privacy Notice uses the same BelieversMeet logo in its header and footer', () => {
  const notice = read('privacy-notice.html');
  const logoMarkup = notice.match(/<img[^>]+src="images\/BELIEVERS\.LOGO\.png"[^>]*>/g) || [];
  assert.equal(logoMarkup.length, 2, 'header and footer each use the canonical logo asset');
  assert.match(notice, /class="bm-platform-logo"/);
  assert.match(notice, /class="bm-site-footer__logo"/);
});

test('shared platform branding uses one circular logo treatment across headers and workspace navigation', () => {
  const css = read('css/believersmeet-brand.css');
  const nav = read('js/workspace-nav.js');
  assert.match(css, /\.bm-platform-logo[\s\S]*?width: 2\.75rem !important/);
  assert.match(css, /height: 2\.75rem !important/);
  assert.match(css, /object-fit: cover/);
  assert.match(css, /border-radius: 9999px/);
  assert.match(nav, /class="bm-platform-logo" src="images\/BELIEVERS\.LOGO\.png"/);
  assert.doesNotMatch(nav, /data-bm-church-logo/);
});

test('Privacy Notice links to the correct legal and support destinations', () => {
  const notice = read('privacy-notice.html');
  assert.match(notice, /href="terms-of-use\.html"/);
  assert.match(notice, /href="https:\/\/ulii\.org\/en\/akn\/ug\/act\/2019\/9/);
  assert.match(notice, /href="https:\/\/www\.pdpo\.go\.ug\/complaint\//);
  assert.match(notice, /href="tel:\+256774288710"/);
  assert.match(notice, /href="https:\/\/wa\.me\/256777778843"/);
  assert.doesNotMatch(notice, /256777778443|256751522766/);
});
