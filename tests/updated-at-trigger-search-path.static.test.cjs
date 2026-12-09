'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const read = file => fs.readFileSync(path.join(process.cwd(), file), 'utf8');

test('updated_at trigger search path is pinned without changing trigger behavior', () => {
  const migration = read('supabase/migrations/20261209094840_lock_updated_at_trigger_search_path.sql');
  const contract = read('supabase/tests/updated_at_trigger_search_path_contract.sql');
  assert.match(migration, /ALTER FUNCTION public\.update_updated_at_column\(\) SET search_path = ''/);
  assert.match(contract, /v_is_security_definer IS TRUE/);
  assert.match(contract, /search_path=""/);
  assert.match(contract, /NEW\.updated_at = NOW\(\)/);
  assert.match(contract, /RETURN NEW/);
});
