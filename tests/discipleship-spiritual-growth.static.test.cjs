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
        assert.ok(migration.includes('CREATE TABLE private.' + table));
        assert.ok(migration.includes('ALTER TABLE private.' + table + ' ENABLE ROW LEVEL SECURITY'));
    }
    assert.ok(migration.includes('FROM PUBLIC, anon, authenticated, service_role'));
    assert.ok(migration.includes('FOREIGN KEY (pathway_id, church_id)'));
    assert.ok(migration.includes('FOREIGN KEY (enrollment_id, pathway_id)'));
    assert.ok(migration.includes('FOREIGN KEY (step_id, pathway_id)'));
});

test('every public RPC independently enforces branch, role, member or enrollment-owner authorization', () => {
    assert.ok(migration.includes("m2_finance_user_has_branch_role(p_user_id, p_church_id, 'branch_admin')"));
    assert.ok(migration.includes("m2_finance_user_has_branch_role(p_user_id, p_church_id, 'pastor')"));
    assert.ok(migration.includes('m2_finance_branch_member_is_active(p_user_id, p_church_id)'));
    for (const rpc of [
        'discipleship_list_pathways',
        'discipleship_list_managed_pathways',
        'discipleship_create_pathway',
        'discipleship_add_pathway_step',
        'discipleship_publish_pathway',
        'discipleship_join_pathway',
        'discipleship_get_my_pathway_progress',
        'discipleship_set_my_step_progress'
    ]) {
        assert.ok(migration.includes('CREATE OR REPLACE FUNCTION public.' + rpc), 'missing ' + rpc);
    }
    assert.ok((migration.match(/v_member_id <> auth\.uid\(\)/g) || []).length >= 2);
    assert.ok(migration.includes('private.discipleship_can_participate(auth.uid(), v_church_id)'));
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
    assert.doesNotMatch(client, /\.from\(['"]discipleship_/i);
    assert.ok(client.includes("profile.status !== 'active'"));
    assert.ok(client.includes('profile.is_blocked === true'));
    assert.ok(client.includes('getSelectedBranchId'));
    assert.ok(page.includes('data-bm-active-branch-workspace="true"'));
    assert.ok(navigation.includes("href: 'discipleship.html', label: 'Discipleship'"));
});

test('personal reflection remains a prompt and no notes or leader progress surface is introduced', () => {
    assert.ok(page.includes('Reflection steps are prompts only'));
    assert.ok(client.includes('Your individual learning progress is private to your account'));
    assert.doesNotMatch(migration, /reflection_note|journal_text|counselling_note|mentor_note/i);
    assert.doesNotMatch(client, /get_all_enrollments|list_member_progress|leader_progress|mentor_notes/i);
    assert.ok(design.includes('No leader-facing individual-progress, roster or per-member completion RPC exists'));
    assert.ok(design.includes('No discipleship records are sent to the BelieversMeet AI assistant'));
});

test('published curriculum can be authored only as draft, with ordered validated steps', () => {
    assert.ok(migration.includes("status text NOT NULL DEFAULT 'draft'"));
    assert.ok(migration.includes('CONSTRAINT discipleship_steps_unique_order UNIQUE (pathway_id, step_order)'));
    assert.ok(migration.includes("step_type IN ('scripture', 'teaching', 'practice', 'reflection')"));
    assert.ok(migration.includes('Add at least one pathway step before publishing.'));
    assert.ok(page.includes('Publish pathway'));
    assert.ok(page.includes('Create draft pathway'));
});

test('step progress is self-attested and completion is calculated server-side', () => {
    assert.ok(migration.includes('INSERT INTO private.discipleship_step_progress AS existing'));
    assert.ok(migration.includes('ON CONFLICT (enrollment_id, step_id) DO UPDATE'));
    assert.ok(migration.includes("SET status = 'completed'"));
    assert.ok(migration.includes('completed_at = COALESCE(completed_at, pg_catalog.statement_timestamp())'));
    assert.ok(client.includes('Mark complete'));
    assert.ok(client.includes('Reopen step'));
});
