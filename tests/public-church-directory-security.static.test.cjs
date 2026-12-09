'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const read = file => fs.readFileSync(path.join(process.cwd(), file), 'utf8');

test('public directory migration changes both views to security-invoker and preserves security barrier', () => {
  const sql = read('supabase/migrations/20261209094036_secure_public_church_directory_views.sql');
  assert.match(sql, /ALTER VIEW public\.church_directory[\s\S]*?security_invoker = true/);
  assert.match(sql, /ALTER VIEW public\.church_giving_directory[\s\S]*?security_invoker = true/);
  assert.match(sql, /security_barrier = true/);
});

test('public directory policies limit churches to approved rows and giving settings to published approved churches', () => {
  const sql = read('supabase/migrations/20261209094036_secure_public_church_directory_views.sql');
  assert.match(sql, /churches_public_directory_anon_read[\s\S]*?TO anon[\s\S]*?USING \(status = 'approved'\)/);
  assert.match(sql, /church_giving_settings_published_public_read[\s\S]*?TO anon, authenticated[\s\S]*?is_published IS TRUE[\s\S]*?status = 'approved'/);
  assert.match(sql, /public\.is_super_admin\(\)/);
});

test('directory migrations grant only view-required columns, not church credentials or onboarding fields', () => {
  const sql = read('supabase/migrations/20261209094036_secure_public_church_directory_views.sql');
  assert.match(sql, /GRANT SELECT \([\s\S]*?logo_url,\s*live_stream_id,\s*is_live,\s*status\s*\)[\s\S]*?ON public\.churches TO anon, authenticated/);
  assert.match(sql, /GRANT SELECT \([\s\S]*?airtel_number,\s*is_published\s*\)[\s\S]*?ON public\.church_giving_settings TO anon, authenticated/);
  assert.doesNotMatch(sql, /GRANT SELECT \([\s\S]*?pesapal_consumer_secret[\s\S]*?TO anon/);
});

test('read-only SQL contract covers invoker views, RLS, published giving and sensitive-column denial', () => {
  const sql = read('supabase/tests/public_church_directory_invoker_contract.sql');
  assert.match(sql, /security_invoker=true/);
  assert.match(sql, /churches_public_directory_anon_read/);
  assert.match(sql, /church_giving_settings_published_public_read/);
  assert.match(sql, /pesapal_consumer_secret/);
  assert.match(sql, /join_code/);
});
