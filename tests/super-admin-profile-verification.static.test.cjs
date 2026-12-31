'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const root = path.resolve(__dirname, '..');
const read = relative => fs.readFileSync(path.join(root, relative), 'utf8');

test('Super Admin profile verification uses a protected allowlist-checked backend workflow', () => {
    const sql = read('supabase/migrations/20261218094850_super_admin_profile_verification_workflow.sql');
    assert.match(sql, /IF v_actor IS NULL OR NOT public\.is_super_admin\(\)/);
    assert.match(sql, /private\.platform_admins/);
    assert.match(sql, /auth\.users u ON u\.id = p\.id/);
    assert.match(sql, /u\.email_confirmed_at IS NOT NULL/);
    assert.match(sql, /c\.status = 'approved'/);
    assert.match(sql, /p\.status = 'active'/);
    assert.match(sql, /COALESCE\(p\.is_blocked, false\) IS FALSE/);
    assert.match(sql, /in_person_identity_check/);
    assert.match(sql, /official_id_sighted/);
    assert.match(sql, /church_leadership_confirmation/);
    assert.match(sql, /phone_identity_check/);
    assert.match(sql, /profile_verification_audit/);
    assert.match(sql, /REVOKE ALL ON TABLE private\.profile_verification_audit/);
    assert.match(sql, /NOTIFY pgrst, 'reload schema'/);
});

test('Super Admin user directory shows eligibility and requires method plus reason before verification', () => {
    const html = read('super-admin.html');
    const js = read('js/super-admin.js');
    assert.match(html, /Profile Verification/);
    assert.match(html, /Verification status is separate from email confirmation/);
    assert.match(html, /Profile Verification Audit History/);
    assert.match(html, /super-admin-verification-audit-tbody/);
    assert.match(html, /20261218-profile-verification-v2/);
    assert.match(js, /super_admin_list_profile_verification_users/);
    assert.match(js, /eligible_for_verification/);
    assert.match(js, /verification_block_reason/);
    assert.match(js, /super_admin_set_profile_verification/);
    assert.match(js, /super_admin_list_profile_verification_audit/);
    assert.match(js, /loadSuperAdminVerificationAudit/);
    assert.match(js, /verification-reason-/);
    assert.match(js, /verification-type-/);
    assert.match(js, /Do not enter ID numbers, passwords or sensitive personal details/);
    assert.match(js, /Revoke verification/);
    assert.match(js, /verificationRpcUnavailable/);
    assert.match(js, /verification_workflow_available: false/);
    assert.match(js, /fallback view is limited by profile row-level security/);
    assert.match(js, /Setup pending/);
});

test('Visitor assignment screen explains why an empty eligible-worker list cannot be assigned', () => {
    const page = read('visitors.html');
    const js = read('js/visitors.js');
    assert.match(page, /js\/visitors\.js\?v=20261230-branch-admin-v1/);
    assert.match(js, /No eligible follow-up workers are available/);
    assert.match(js, /Pastors, Deacons and Ushers can be assigned directly by the Church Admin/);
    assert.match(js, /Other roles must complete normal profile verification/);
    assert.match(js, /Assign follow-up/);
});
