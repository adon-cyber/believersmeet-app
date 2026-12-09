'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const read = relative => fs.readFileSync(path.join(__dirname, '..', relative), 'utf8');

test('Super Admin trial and billing date helpers use Kampala time and distinguish a trial from an active billing period', () => {
  const billing = read('js/super-admin-billing.js');
  assert.match(billing, /timeZone:\s*"Africa\/Kampala"/);
  assert.match(billing, /const formatPeriodEnd = \(row\) =>/);
  assert.match(billing, /if \(row\.current_period_end\)\s*\{\s*return formatDate\(row\.current_period_end\);/);
  assert.match(billing, /subscription_status[\s\S]{0,140}===\s*"trial"[\s\S]{0,120}return "Not started \(trial\)";/);
  assert.match(billing, /return "Not recorded";/);
});

test('Super Admin billing table displays trial_ends_at and current_period_end in separate columns', () => {
  const billing = read('js/super-admin-billing.js');
  assert.match(billing, /formatDate\(row\.trial_ends_at\)/);
  assert.match(billing, /formatPeriodEnd\(row\)/);
  assert.match(billing, /super_admin_list_subscription_dashboard/);
});

test('Church Admin trial banner formats expiry with Africa/Kampala timezone and does not call an invalid date expired', () => {
  const admin = read('admin.html');
  assert.match(admin, /new Intl\.DateTimeFormat\('en-UG',[\s\S]{0,180}timeZone: 'Africa\/Kampala'/);
  assert.match(admin, /const trialDateIsValid = !Number\.isNaN\(trialEnd\.getTime\(\)\)/);
  assert.match(admin, /const diffDays = trialDateIsValid \? Math\.ceil\([\s\S]{0,100}: null;/);
  assert.match(admin, /Review Required/);
});
