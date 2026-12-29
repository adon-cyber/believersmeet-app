'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const root = path.resolve(__dirname, '..');
const read = file => fs.readFileSync(path.join(root, file), 'utf8');

const member = read('member-profile.html');
const profile = read('profile.html');
const admin = read('js/super-admin.js');
const migration = read('supabase/migrations/20261228200324_20261228195430_member_block_report_controls.sql');
const chatMigration = read('supabase/migrations/20261212141308_same_church_auto_connection_and_cross_church_message_gate.sql');
const privacyMigration = read('supabase/migrations/20261228194758_20261228201500_profile_visibility_privacy_controls.sql');

test('Member profiles provide block and report actions without direct table writes', () => {
    assert.match(member, /id="block-profile-btn"/);
    assert.match(member, /id="report-profile-btn"/);
    assert.match(member, /rpc\('block_fellowship_member'/);
    assert.match(member, /rpc\('report_fellowship_member'/);
    assert.doesNotMatch(member, /from\('blocks'\)[\s\S]{0,120}\.insert/);
    assert.match(member, /Contact BelieversMeet Support/);
});

test('Members can view their own blocked list and unblock only their own blocks', () => {
    assert.match(profile, /id="blocked-members-settings"/);
    assert.match(profile, /list_my_blocked_fellowship_members/);
    assert.match(profile, /unblock_fellowship_member/);
    assert.match(profile, /data-unblock-user/);
    assert.match(migration, /DELETE FROM public\.blocks[\s\S]*?blocker_id = v_actor_id[\s\S]*?blocked_id = p_target_user_id/);
});

test('Block RPC validates actor and target and ends existing cross-church connections', () => {
    assert.match(migration, /CREATE OR REPLACE FUNCTION public\.block_fellowship_member/);
    assert.match(migration, /auth\.uid\(\)/);
    assert.match(migration, /INSERT INTO public\.blocks \(blocker_id, blocked_id\)/);
    assert.match(migration, /UPDATE public\.connections[\s\S]*?status = 'rejected'/);
});

test('Blocked pairs remain excluded from discovery, connection requests and direct chat', () => {
    assert.match(privacyMigration, /NOT EXISTS \([\s\S]*?FROM public\.blocks AS b/);
    assert.match(chatMigration, /public\.blocks AS b/);
    assert.match(chatMigration, /Connection requests are unavailable between these members/);
    assert.match(chatMigration, /public\.blocks AS b/);
});

test('Member reports use controlled reasons, bounded details and rate limits', () => {
    assert.match(migration, /CREATE OR REPLACE FUNCTION public\.report_fellowship_member/);
    assert.match(migration, /p_reason NOT IN/);
    assert.match(migration, /length\(p_details\) > 3000/);
    assert.match(migration, /v_recent_count >= 10/);
    assert.match(migration, /INSERT INTO public\.violations/);
    assert.match(migration, /'pending'/);
});

test('Super Admin moderation queue remains the privileged report reader and resolver', () => {
    assert.match(admin, /super_admin_list_violation_reports/);
    assert.match(admin, /super_admin_update_violation_status/);
    assert.match(admin, /super_admin_list_moderation_audit_log/);
    assert.match(admin, /super_admin_set_profile_blocked/);
    assert.match(migration, /COMMENT ON FUNCTION public\.report_fellowship_member/);
    assert.match(migration, /FROM private\.platform_admins/);
    assert.match(migration, /member_safety_report/);
    assert.match(migration, /super-admin\.html#terms-violation-reports-section/);
});
