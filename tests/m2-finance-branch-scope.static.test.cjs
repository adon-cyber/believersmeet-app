'use strict';
const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const migration = fs.readFileSync(path.join(__dirname, '../supabase/migrations/20261229230000_m2_finance_branch_scope.sql'), 'utf8');
function body(schema, name) {
    const start = migration.indexOf('CREATE OR REPLACE FUNCTION ' + schema + '.' + name);
    assert.ok(start >= 0, 'missing function ' + schema + '.' + name);
    const marker = migration.indexOf('AS $function$', start);
    const end = migration.indexOf('$function$;', marker);
    assert.ok(marker > start && end > marker, 'incomplete function ' + name);
    return migration.slice(marker + 13, end);
}

test('branch membership and global eligibility snapshots are mandatory', () => {
    assert.match(migration, /private\.m2_sync_profile_membership_lifecycle/);
    assert.match(migration, /private\.m2_sync_profile_branch_role_mirror/);
    assert.match(migration, /profile_status_snapshot/);
    assert.match(migration, /profile_is_blocked_snapshot/);
});

test('exact branch membership, profile eligibility and church approval gate Finance access', () => {
    const eligible = body('private', 'm2_finance_branch_member_is_active');
    for (const re of [
        /membership_status = 'active'/,
        /profile_status_snapshot = 'active'/,
        /profile_is_blocked_snapshot IS FALSE/,
        /p\.status = 'active'/,
        /COALESCE\(p\.is_blocked, false\) IS FALSE/,
        /c\.status = 'approved'/
    ]) assert.match(eligible, re);
    assert.doesNotMatch(eligible, /p\.church_id/);
});

test('permission RPC uses exact branch membership and still maps Finance roles to permissions', () => {
    const permission = body('public', 'has_church_financial_permission');
    assert.match(permission, /m2_finance_branch_member_is_active\(auth\.uid\(\),p_church_id\)/);
    assert.match(permission, /ur\.church_id = p_church_id/);
    assert.match(permission, /rp\.permission_key = pg_catalog\.btrim\(p_permission_key\)/);
    assert.doesNotMatch(permission, /p\.church_id\s*=\s*p_church_id/);
});

test('only exact-branch Branch Admin assignments authorize Finance role management', () => {
    const manager = body('public', 'can_manage_church_financial_roles');
    assert.match(manager, /m2_finance_user_has_branch_role\(auth\.uid\(\),p_church_id,'branch_admin'\)/);
    assert.doesNotMatch(manager, /profile_role|church_admin|profiles/);
});

test('primary pointer changes are not a global revocation; global inactivation remains account-wide', () => {
    const cleanup = body('public', 'accounting_revoke_financial_roles_on_eligibility_change');
    assert.match(cleanup, /OLD\.status IS DISTINCT FROM NEW\.status/);
    assert.match(cleanup, /OLD\.is_blocked IS DISTINCT FROM NEW\.is_blocked/);
    assert.match(cleanup, /NEW\.id, NULL/);
    assert.match(cleanup, /NULL, NEW\.id/);
    assert.doesNotMatch(cleanup, /NEW\.church_id IS DISTINCT FROM OLD\.church_id/);
    assert.match(migration, /M2\.4-B retires the legacy branch membership/);
});

test('branch departure revokes only the same branch and user', () => {
    const cleanup = body('private', 'm2_revoke_finance_roles_after_branch_membership_change');
    assert.match(cleanup, /OLD\.user_id, OLD\.church_id/);
    assert.match(cleanup, /NEW\.user_id, NEW\.church_id/);
    assert.match(cleanup, /NEW\.membership_status IS DISTINCT FROM 'active'/);
    assert.match(migration, /AFTER UPDATE OF membership_status ON public\.branch_memberships/);
    assert.match(migration, /AFTER DELETE ON public\.branch_memberships/);
});

test('assignment and revocation preserve locks, bootstrap, mandatory reasons, audit and last-admin guard', () => {
    const assign = body('public', 'assign_church_financial_role');
    const revoke = body('public', 'revoke_church_financial_role');
    assert.match(assign, /pg_advisory_xact_lock/);
    assert.match(assign, /actor_membership\.membership_status = 'active'/);
    assert.match(assign, /target_membership\.membership_status = 'active'/);
    assert.match(assign, /v_can_bootstrap/);
    assert.match(assign, /length\(v_reason\) NOT BETWEEN 10 AND 500/);
    assert.match(assign, /church_financial_role_audit/);
    assert.match(revoke, /pg_advisory_xact_lock/);
    assert.match(revoke, /bm\.membership_status = 'active'/);
    assert.match(revoke, /v_active_finance_admins <= 1/);
    assert.match(revoke, /church_financial_role_audit/);
});

test('roster only returns active members and roles for the requested branch', () => {
    const roster = body('public', 'get_church_financial_role_management_data');
    assert.match(roster, /FROM public\.branch_memberships AS bm/);
    assert.match(roster, /bm\.church_id = p_church_id/);
    assert.match(roster, /bm\.membership_status = 'active'/);
    assert.doesNotMatch(roster, /p\.church_id = p_church_id/);
});

test('private trigger helpers are not executable by application roles', () => {
    for (const fn of [
        'private.m2_finance_branch_member_is_active(uuid,uuid)',
        'private.m2_finance_user_has_branch_role(uuid,uuid,text)',
        'private.m2_revoke_financial_roles(uuid,uuid,uuid,text,jsonb)',
        'private.m2_revoke_finance_roles_after_branch_membership_change()'
    ]) {
        assert.ok(migration.includes('REVOKE ALL ON FUNCTION ' + fn), 'missing revoke ' + fn);
    }
    assert.match(migration, /GRANT EXECUTE ON FUNCTION public\.assign_church_financial_role\(uuid,uuid,text,text\) TO authenticated/);
});
