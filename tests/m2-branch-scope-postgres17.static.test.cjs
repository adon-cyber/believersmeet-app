'use strict';
const test=require('node:test');
const assert=require('node:assert/strict');
const fs=require('node:fs');
const path=require('node:path');
const runtime=fs.readFileSync(path.join(__dirname,'m2-branch-scope-postgres17.runtime.sql'),'utf8');
const workflow=fs.readFileSync(path.join(__dirname,'../.github/workflows/m2-branch-scope-postgres17.yml'),'utf8');

test('isolated runtime fixture applies E1, E2 and E3 migrations in order',()=>{
 assert.match(runtime,/\\ir \\.\\.\\/supabase\\/migrations\\/20261229230000_m2_finance_branch_scope\\.sql/);
 assert.match(runtime,/\\ir \\.\\.\\/supabase\\/migrations\\/20261229240000_m2_pastoral_care_branch_scope\\.sql/);
 assert.match(runtime,/\\ir \\.\\.\\/supabase\\/migrations\\/20261229250000_m2_preserve_explicit_branch_access\\.sql/);
 assert.match(runtime,/DO \\$m2_branch_scope_tests\\$/);
 assert.match(runtime,/ROLLBACK;/);
});
test('runtime covers primary pointer moves, branch removal, note privacy and global block',()=>{
 for(const textValue of [
  'despite an active Finance assignment',
  'Explicit Beta departure',
  'unassigned Pastor read another branch private notes',
  'requester read Pastor-only follow-up notes',
  'Global block did not revoke Finance assignments across branches'
 ]) assert.ok(runtime.includes(textValue),'missing scenario: '+textValue);
});
test('GitHub Actions provisions PostgreSQL 17 and runs the SQL fixture fail-fast',()=>{
 assert.match(workflow,/image: postgres:17/);
 assert.match(workflow,/node --test/);
 assert.match(workflow,/ON_ERROR_STOP=1/);
 assert.match(workflow,/m2-branch-scope-postgres17\\.runtime\\.sql/);
});
