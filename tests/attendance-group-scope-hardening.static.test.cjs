'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const root = path.resolve(__dirname, '..');
const read = relative => fs.readFileSync(path.join(root, relative), 'utf8');
const baseMigration = read('supabase/migrations/20261213190000_church_service_and_group_attendance.sql');
const hardeningMigration = read('supabase/migrations/20261213220000_harden_attendance_group_scope.sql');
const archivedAlternative = path.join(root, 'docs/archived-attendance/20261213213200_church_service_and_group_attendance.sql.disabled');

test('base attendance authorization validates group type and church scope before admin shortcuts', () => {
    const helper = baseMigration.slice(
        baseMigration.indexOf('CREATE OR REPLACE FUNCTION private.can_manage_attendance'),
        baseMigration.indexOf('CREATE OR REPLACE FUNCTION private.attendance_profile_in_session')
    );
    const validation = helper.indexOf("p_session_type NOT IN ('church_service','small_group')");
    const superAdminShortcut = helper.indexOf('IF public.is_super_admin() THEN');
    const groupScope = helper.indexOf('g.id=p_group_id AND g.church_id=p_church_id');
    assert.ok(validation >= 0);
    assert.ok(groupScope > validation && groupScope < superAdminShortcut);
});

test('session roster helper rejects a group belonging to another church', () => {
    assert.ok(baseMigration.includes("v_session.session_type IS DISTINCT FROM 'small_group'"));
    assert.ok(baseMigration.includes('g.id=v_session.group_id'));
    assert.ok(baseMigration.includes('g.church_id=v_session.church_id'));
    assert.ok(hardeningMigration.includes("v_session.session_type IS DISTINCT FROM 'small_group'"));
});

test('Staging hardening migration protects service/group pairing for admins and Super Admins', () => {
    const validation = hardeningMigration.indexOf("p_session_type NOT IN ('church_service','small_group')");
    const superAdminShortcut = hardeningMigration.indexOf('IF public.is_super_admin() THEN');
    assert.ok(validation >= 0 && validation < superAdminShortcut);
    assert.ok(hardeningMigration.includes("(p_session_type='church_service' AND p_group_id IS NOT NULL)"));
    assert.ok(hardeningMigration.includes("(p_session_type='small_group' AND p_group_id IS NULL)"));
    assert.ok(hardeningMigration.includes('g.id=p_group_id'));
    assert.ok(hardeningMigration.includes('g.church_id=p_church_id'));
    assert.ok(hardeningMigration.includes('REVOKE ALL ON FUNCTION private.can_manage_attendance'));
    assert.ok(hardeningMigration.includes('REVOKE ALL ON FUNCTION private.attendance_profile_in_session'));
});

test('visitor attendance in the active module remains anonymous aggregate data', () => {
    assert.ok(baseMigration.includes('visitor_count integer NOT NULL DEFAULT 0'));
    assert.ok(baseMigration.includes('public.attendance_set_visitor_count'));
    assert.ok(!baseMigration.includes('visitor_name'));
    assert.ok(!baseMigration.includes('visitor_contact'));
    assert.ok(!baseMigration.includes('visitor_phone'));
});

test('alternative attendance schema is preserved but is not an executable Supabase migration', () => {
    assert.ok(fs.existsSync(archivedAlternative));
    assert.ok(!fs.existsSync(path.join(root, 'supabase/migrations/20261213213200_church_service_and_group_attendance.sql')));
    const archived = fs.readFileSync(archivedAlternative, 'utf8');
    assert.ok(archived.includes('ARCHIVED ALTERNATIVE DESIGN — DO NOT APPLY'));
    assert.ok(archived.includes('visitor_contact_consent'));
});
