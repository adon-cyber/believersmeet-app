'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const root = path.resolve(__dirname, '..');
const read = relative => fs.readFileSync(path.join(root, relative), 'utf8');
const migration = read('supabase/migrations/20270101100000_discipleship_spiritual_growth_foundation.sql');
const page = read('discipleship.html');
const client = read('js/discipleship.js');
const navigation = read('js/workspace-nav.js');
const design = read('docs/architecture/discipleship-spiritual-growth.md');

test('Discipleship data is private, branch-bound and inaccessible through direct table grants', () => {
    for (const table of [
        'discipleship_pathways',
        'discipleship_pathway_steps',
        'discipleship_enrollments',
        'discipleship_step_progress'
    ]) {
        assert.match(migration, new RegExp('CREATE TABLE private\\.' + table));
        assert.match(migration, new RegExp('ALTER TABLE private\\.' + table + ' ENABLE ROW LEVEL SECURITY'));
    }
    assert.match(migration, /REVOKE ALL ON TABLE[\\s\\S]*?FROM PUBLIC, anon, authenticated, service_role/);
    assert.match(migration, /FOREIGN KEY \\(pathway_id, church_id\\)/);
    assert.match(migration, /FOREIGN KEY \\(enrollment_id, pathway_id\\)/);
    assert.match(migration, /FOREIGN KEY \\(step_id, pathway_id\\)/);
});

test('every public RPC independently enforces branch, role, member or enrollment-owner authorization', () => {
    assert.match(migration, /discipleship_can_manage_branch[\\s\\S]*?branch_admin[\\s\\S]*?pastor/);
    assert.match(migration, /discipleship_can_participate[\\s\\S]*?m2_finance_branch_member_is_active/);
    assert.match(migration, /public\\.discipleship_list_pathways[\\s\\S]*?discipleship_can_participate/);
    assert.match(migration, /public\\.discipleship_list_managed_pathways[\\s\\S]*?discipleship_can_manage_branch/);
    assert.match(migration, /public\\.discipleship_create_pathway[\\s\\S]*?discipleship_can_manage_branch/);
    assert.match(migration, /public\\.discipleship_add_pathway_step[\\s\\S]*?discipleship_can_manage_branch/);
    assert.match(migration, /public\\.discipleship_publish_pathway[\\s\\S]*?discipleship_can_manage_branch/);
    assert.match(migration, /public\\.discipleship_join_pathway[\\s\\S]*?discipleship_can_participate/);
    assert.match(migration, /public\\.discipleship_get_my_pathway_progress[\\s\\S]*?v_member_id <> auth\\.uid\\(\\)/);
    assert.match(migration, /public\\.discipleship_set_my_step_progress[\\s\\S]*?v_member_id <> auth\\.uid\\(\\)/);
});

test('browser uses only guarded Discipleship RPCs and never queries private tables', () => {
    for (const rpc of [
        'discipleship_list_pathways',
        'discipleship_list_managed_pathways',
        'discipleship_create_pathway',
        'discipleship_add_pathway_step',
        'discipleship_publish_pathway',
        'discipleship_join_pathway',
        'discipleship_get_my_pathway_progress',
        'discipleship_set_my_step_progress'
    ]) assert.ok(client.includes("'" + rpc + "'"), 'missing ' + rpc);
    assert.doesNotMatch(client, /\\.from\\(['"]discipleship_/i);
    assert.match(client, /profile\\.status !== 'active'/);
    assert.match(client, /profile\\.is_blocked === true/);
    assert.match(client, /getSelectedBranchId/);
    assert.match(page, /data-bm-active-branch-workspace="true"/);
    assert.match(navigation, /href: 'discipleship\\.html', label: 'Discipleship'/);
});

test('personal reflection remains a prompt and no notes or leader progress surface is introduced', () => {
    assert.match(page, /Reflection steps are prompts only/);
    assert.match(client, /Your individual learning progress is private to your account/);
    assert.doesNotMatch(migration, /reflection_note|journal_text|counselling_note|mentor_note/i);
    assert.doesNotMatch(client, /get_all_enrollments|list_member_progress|leader_progress|mentor_notes/i);
    assert.match(design, /No leader-facing individual-progress, roster or per-member completion RPC exists/);
    assert.match(design, /not sent to the BelieversMeet AI assistant/);
});

test('published curriculum can be authored only as draft, with ordered validated steps', () => {
    assert.match(migration, /status text NOT NULL DEFAULT 'draft'/);
    assert.match(migration, /UNIQUE \\(pathway_id, step_order\\)/);
    assert.match(migration, /step_type IN \\('scripture', 'teaching', 'practice', 'reflection'\\)/);
    assert.match(migration, /Add at least one pathway step before publishing/);
    assert.match(client, /Publish pathway/);
    assert.match(client, /Create draft pathway/);
});

test('step progress is self-attested and completion is calculated server-side', () => {
    assert.match(migration, /INSERT INTO private\\.discipleship_step_progress/);
    assert.match(migration, /IF NOT EXISTS \\([\\s\\S]*?COALESCE\\(progress\\.is_completed, false\\) IS FALSE/);
    assert.match(migration, /status = 'completed'[\\s\\S]*?completed_at = COALESCE/);
    assert.match(client, /Mark complete/);
    assert.match(client, /Reopen step/);
});
