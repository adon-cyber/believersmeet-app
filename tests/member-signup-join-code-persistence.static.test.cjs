'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const joinPage = fs.readFileSync(path.join(__dirname, '..', 'join-church.html'), 'utf8');

test('member signup retains the church join code for the OTP hand-off', () => {
  assert.match(joinPage, /PENDING_MEMBER_JOIN_STORAGE_KEY/);
  assert.match(joinPage, /PENDING_MEMBER_JOIN_TTL_MS/);
  assert.match(joinPage, /function savePendingMemberJoin\(email, joinCode\)/);
  assert.match(joinPage, /savePendingMemberJoin\(email, joinCode\)/);
});

test('OTP verification recovers the original code before falling back to the input', () => {
  assert.match(joinPage, /const savedJoin = readPendingMemberJoin\(\)/);
  assert.match(joinPage, /savedJoin\?\.email === email \? savedJoin\.joinCode/);
  assert.match(joinPage, /if \(joinCode\) churchCodeInput\.value = joinCode/);
});

test('the pending code is cleared only after the church-link RPC succeeds', () => {
  const joinChurch = joinPage.match(/async function joinChurch\(client, churchCode\) \{[\s\S]*?\n        \}/)?.[0] || '';
  assert.match(joinChurch, /join_church_by_code/);
  assert.match(joinChurch, /clearPendingMemberJoin\(\)/);
  assert.ok(joinChurch.indexOf('clearPendingMemberJoin()') > joinChurch.indexOf('join_church_by_code'));
  const verifyHandler = joinPage.match(/memberVerifyButton\.addEventListener\('click',[\s\S]*?\n        \}\);/)?.[0] || '';
  assert.doesNotMatch(verifyHandler, /pendingMemberJoinCode\s*=\s*''/);
});

test('a reload restores the pending OTP screen or completes the church link for the verified member', () => {
  const initialize = joinPage.match(/\(async function initializePage\(\)[\s\S]*?\n        \}\)\(\);/)?.[0] || '';
  assert.match(initialize, /const pendingJoin = readPendingMemberJoin\(\)/);
  assert.match(initialize, /showMemberEmailVerification\(pendingJoin\.email, pendingJoin\.joinCode\)/);
  assert.match(initialize, /await joinChurch\(client, pendingJoin\.joinCode\)/);
});

test('member email OTP verification remains mandatory', () => {
  assert.match(joinPage, /client\.auth\.verifyOtp\(/);
  assert.match(joinPage, /type:\s*'email'/);
  assert.match(joinPage, /Verify email and join church/);
});