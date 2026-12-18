'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const read = relative => fs.readFileSync(path.join(__dirname, '..', relative), 'utf8');

test('Privacy Notice is published without draft warnings or unfinished placeholders', () => {
  const notice = read('privacy-notice.html');
  assert.match(notice, /<title>Privacy Notice \| BelieversMeet<\/title>/);
  assert.match(notice, /Effective 11 December 2026/);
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
  assert.match(notice, /href="tel:\+256751522766"/);
});


test('planned Benevolence privacy scope remains disabled and separate from Finance narratives and AI', () => {
  const notice = read('privacy-notice.html');
  assert.match(notice, /Benevolence and welfare \(planned; not currently enabled\)/i);
  assert.match(notice, /The feature will remain unavailable until its access, retention and notice controls are approved and tested/i);
  assert.match(notice, /Financial approvers are intended to receive only the minimum amount, currency/i);
  assert.match(notice, /not intended for public church pages, general member search, group messages or BelieversMeet AI/i);
  assert.match(notice, /Benevolence and welfare case information \(only if enabled\)/i);
  assert.match(notice, /workflow will not be enabled until the schedule and a tested retention process are in place/i);
  assert.match(notice, /Welfare request details must not be entered into the help assistant/i);
});
