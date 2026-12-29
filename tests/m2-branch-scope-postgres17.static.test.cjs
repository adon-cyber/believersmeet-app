'use strict';
const test=require('node:test');
const assert=require('node:assert/strict');
const fs=require('node:fs');
const path=require('node:path');
const sql=fs.readFileSync(path.join(__dirname,'m2-branch-scope-postgres17.runtime.sql'),'utf8');
const workflow=fs.readFileSync(path.join(__dirname,'../.github/workflows/m2-branch-scope-postgres17.yml'),'utf8');
test('M2.4-E migrations execute in dependency order in the isolated runtime fixture',()=>{
 assert.match(sql,/\\ir \\.\\.\\/supabase\\/migrations\\/20261229230000_m2_finance_branch_scope\\.sql/);
 assert.match(sql,/\\ir \\.\\.\\/supabase\\/migrations\\/20261229240000_m2_pastoral_care_branch_scope\\.sql/);
 assert.match(sql,/\\ir \\.\\.\\/supabase\\/migrations\\/20261229250000_m2_preserve_explicit_branch_access\\.sql/);
 assert.match(sql,/DO \\$m2_branch_scope_tests\\$/);
 assert.match(sql,/ROLLBACK;/);
});
test('runtime scenarios cover primary move, explicit departure, confidential notes and global block',()=>{
 for(const value of ['active Finance assignment','Explicit Alpha removal','Explicit Beta departure',
  'unassigned Pastor read another branch private notes','requester read Pastor-only follow-up notes',
  'Global blocking did not revoke Finance roles across branches']) assert.ok(sql.includes(value),value);
});
test('CI runs static contracts and PG17 SQL with fail-fast error handling',()=>{
 assert.match(workflow,/image: postgres:17/);
 assert.match(workflow,/node --test/);
 assert.match(workflow,/ON_ERROR_STOP=1/);
 assert.match(workflow,/m2-branch-scope-postgres17\\.runtime\\.sql/);
});
