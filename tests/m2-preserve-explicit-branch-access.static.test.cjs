'use strict';
const test=require('node:test');
const assert=require('node:assert/strict');
const fs=require('node:fs');
const path=require('node:path');
const migration=fs.readFileSync(path.join(__dirname,'../supabase/migrations/20261229250000_m2_preserve_explicit_branch_access.sql'),'utf8');
const start=migration.indexOf('CREATE OR REPLACE FUNCTION private.m2_sync_profile_membership_lifecycle');
const marker=migration.indexOf('AS $function$',start);
const end=migration.indexOf('$function$;',marker);
assert.ok(start>=0&&marker>start&&end>marker,'membership lifecycle definition is present');
const fn=migration.slice(marker+13,end);

test('primary-branch pointer move retires only legacy-link rows',()=>{
 assert.match(fn,/v_pointer_changed AND OLD\.church_id IS NOT NULL/);
 assert.match(fn,/bm\.membership_source = 'legacy_profile_link'/);
 assert.match(fn,/bm\.membership_status NOT IN \('left', 'revoked', 'removed'\)/);
});
test('a separately granted branch role preserves the existing branch membership',()=>{
 assert.match(fn,/public\.branch_role_assignments AS bra/);
 assert.match(fn,/bra\.assignment_source IN \(\s*'branch_invitation',\s*'administrator_assignment',\s*'migration_backfill'/);
 assert.match(fn,/bra\.assignment_status IN \('active', 'suspended'\)/);
 assert.match(fn,/bra\.revoked_at IS NULL/);
});
test('an active Finance assignment preserves its branch membership after a primary pointer move',()=>{
 assert.match(fn,/public\.church_financial_user_roles AS finance_assignment/);
 assert.match(fn,/finance_assignment\.church_id = bm\.church_id/);
 assert.match(fn,/finance_assignment\.user_id = bm\.user_id/);
 assert.match(fn,/finance_assignment\.revoked_at IS NULL/);
});
test('explicit branch membership departure revokes branch roles only for the affected user and branch',()=>{
 const at=migration.indexOf('CREATE OR REPLACE FUNCTION private.m2_revoke_branch_roles_on_membership_departure');
 const marker=migration.indexOf('AS $function$',at),end=migration.indexOf('$function$;',marker);
 const fn=migration.slice(marker+13,end);
 assert.match(fn,/assignment\.organization_id = NEW\.organization_id/);
 assert.match(fn,/assignment\.church_id = NEW\.church_id/);
 assert.match(fn,/assignment\.user_id = NEW\.user_id/);
 assert.match(fn,/assignment_status = 'revoked'/);
 assert.match(migration,/AFTER UPDATE OF membership_status ON public\.branch_memberships/);
 assert.match(migration,/AFTER DELETE ON public\.branch_memberships/);
});
test('global account status and block snapshots still synchronize across every branch',()=>{
 assert.match(fn,/UPDATE public\.branch_memberships AS bm\s+SET profile_status_snapshot = COALESCE\(NEW\.status/);
 assert.match(fn,/profile_is_blocked_snapshot = COALESCE\(NEW\.is_blocked/);
 assert.match(fn,/WHERE bm\.user_id = NEW\.id/);
});
test('organization membership is retained while any branch membership or organization role remains active',()=>{
 assert.match(fn,/UPDATE public\.organization_memberships AS om/);
 assert.match(fn,/bm\.membership_status NOT IN \('left', 'revoked', 'removed'\)/);
 assert.match(fn,/ora\.assignment_status = 'active'/);
});
