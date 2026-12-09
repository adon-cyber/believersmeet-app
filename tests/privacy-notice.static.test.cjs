'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const read = relative => fs.readFileSync(path.join(__dirname, '..', relative), 'utf8');

test('Privacy Notice is a standalone, clearly marked draft with unresolved legal data shown as placeholders', () => {
  const notice = read('privacy-notice.html');
  assert.match(notice, /<title>Privacy Notice \| BelieversMeet<\/title>/);
  assert.match(notice, /Draft — not ready for Production publication/);
  for (const phrase of [
    'Who is responsible for your information?',
    'Data protection contact',
    'Information we may handle',
    'Why information is used',
    'Sharing and recipients',
    'Processing outside Uganda',
    'How long information is kept',
    'Your choices and data rights',
    'Children and young people',
    'Security',
    'Completion required before Production'
  ]) assert.ok(notice.includes(phrase), 'missing Privacy Notice section: ' + phrase);
  for (const placeholder of [
    '[INSERT THE FULL REGISTERED LEGAL NAME',
    '[INSERT VERIFIED PHYSICAL/POSTAL ADDRESS]',
    '[INSERT A MONITORED PRIVACY EMAIL ADDRESS]',
    '[SET PERIOD OR EVENT-BASED RULE]',
    '[INSERT APPROVED EFFECTIVE DATE]'
  ]) assert.ok(notice.includes(placeholder), 'missing legal completion placeholder: ' + placeholder);
  assert.match(notice, /Uganda Data Protection and Privacy Act, 2019/);
});

test('public and onboarding surfaces link the Privacy Notice beside the relevant legal or consent information', () => {
  for (const relative of [
    'js/footer.js',
    'index.html',
    'login.html',
    'signup.html',
    'register-church.html',
    'join-church.html',
    'giving.html',
    'public-church.html',
    'terms-of-use.html'
  ]) {
    assert.match(read(relative), /href="privacy-notice\.html"/, relative + ' must link the Privacy Notice');
  }
  assert.match(read('public-church.html'), /Privacy &amp; Informed Consent|Privacy & Informed Consent/);
  assert.match(read('giving.html'), /donation receipt\. See the <a href="privacy-notice\.html"/);
  assert.match(read('register-church.html'), /Privacy Notice/);
  assert.match(read('join-church.html'), /Privacy Notice/);
});

test('Privacy Notice does not invent an operator identity, retention duration, or effective date', () => {
  const notice = read('privacy-notice.html');
  assert.match(notice, /\[INSERT THE FULL REGISTERED LEGAL NAME OF THE BELIEVERSMEET OPERATOR\]/);
  assert.match(notice, /\[SET SECURITY LOG RETENTION PERIOD\]/);
  assert.match(notice, /\[INSERT APPROVED EFFECTIVE DATE\]/);
  assert.doesNotMatch(notice, /Effective date:<\/strong>\s*9 December 2026/);
});
