const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const read = file => fs.readFileSync(
  path.join(__dirname, '..', file),
  'utf8'
).replace(/^\uFEFF/, '').replace(/\r\n/g, '\n');

test('Giving History members can read their own transactions without gaining write access', () => {
  const sql = read('supabase/migrations/20261216172750_giving_history_member_read_policy.sql');

  assert.match(
    sql,
    /CREATE POLICY transactions_member_read_own\s+ON public\.transactions\s+FOR SELECT\s+TO authenticated\s+USING \(user_id = \(SELECT auth\.uid\(\)\)\)/i
  );
  assert.doesNotMatch(sql, /\bFOR\s+(?:INSERT|UPDATE|DELETE|ALL)\b/i);
  assert.doesNotMatch(sql, /\bGRANT\s+(?:ALL|INSERT|UPDATE|DELETE)\b/i);
  assert.doesNotMatch(sql, /DROP POLICY[\s\S]*transactions_church_admin_read/i);

  const history = read('giving-history.html');
  const checkout = read('api/pesapal-checkout.js');

  assert.match(history, /\.from\('transactions'\)[\s\S]*?\.eq\('user_id', state\.user\.id\)/);
  assert.match(history, /auth\.getUser\(\)/);
  assert.match(checkout, /p_user_id:\s*authenticatedUser\?\.id\s*\|\|\s*null/);
  assert.doesNotMatch(read('giving.html'), /\.from\(['"]transactions['"]\)\s*\.insert/);
});
