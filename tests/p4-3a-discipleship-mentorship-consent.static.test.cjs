'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const root = path.resolve(__dirname, '..');
const read = file => fs.readFileSync(path.join(root, file), 'utf8');
const migration = read('supabase/migrations/20270101210000_p43a_discipleship_mentorship_consent.sql');

function functionSection(name) {
  const startToken = 'CREATE OR REPLACE FUNCTION ' + name + '(';
  const start = migration.indexOf(startToken);
  assert.notEqual(start, -1, 'Missing function: ' + name);
  const end = migration.indexOf('$function$;', start);
  assert.notEqual(end, -1, 'Missing function terminator: ' + name);
  return migration.slice(start, end + '$function$;'.length);
}

test('P4.3-A depends on the protected Academy foundation and current exact-branch eligibility helpers', () => {
  for (const token of [
    'private.discipleship_enrolments',
    'private.discipleship_course_versions',
    'private.discipleship_lesson_progress',
    'private.discipleship_audit_events',
    'private.discipleship_user_is_eligible_branch_member',
    'private.discipleship_user_can_manage_branch',
    'private.discipleship_course_lesson_count'
  ]) assert.ok(migration.includes(token), 'Missing prerequisite: ' + token);
  assert.match(migration, /FOREIGN KEY \(organization_id, church_id\)/);
  assert.match(migration, /assignment\.assignment_status = 'active'/);
});

test('mentorship must pass proposal, mentor acceptance and learner consent in order', () => {
  const propose = functionSection('public.propose_my_discipleship_mentorship');
  const accept = functionSection('public.accept_my_discipleship_mentorship');
  const consent = functionSection('public.grant_my_discipleship_mentorship_consent');
  const learnerRead = functionSection('public.list_my_discipleship_mentored_learners');
  assert.match(propose, /private\.discipleship_user_can_manage_branch/);
  assert.match(propose, /p_publication_id uuid/);
  assert.match(propose, /enrolment\.publication_id = p_publication_id/);
  assert.match(propose, /publication_id, learner_user_id/);
  assert.match(accept, /v_assignment\.mentor_user_id <> v_actor_id/);
  assert.match(accept, /v_assignment\.assignment_status <> 'proposed'/);
  assert.match(consent, /v_assignment\.learner_user_id <> v_actor_id/);
  assert.match(consent, /v_assignment\.assignment_status <> 'mentor_accepted'/);
  assert.match(learnerRead, /private\.discipleship_user_can_view_mentored_learner/);
  assert.match(learnerRead, /assignment\.assignment_status = 'active'/);
});

test('consent scopes are allow-listed, versioned and append-only', () => {
  assert.match(migration, /consent_version integer NOT NULL/);
  assert.match(migration, /event_type text NOT NULL CHECK \(event_type IN \('granted', 'revoked'\)\)/);
  assert.match(migration, /ARRAY\['course_summary', 'lesson_progress_summary'\]/);
  assert.match(migration, /CREATE TRIGGER discipleship_mentor_consent_events_immutable/);
  assert.match(migration, /BEFORE UPDATE OR DELETE ON private\.discipleship_mentor_consent_events/);
  assert.match(functionSection('public.revoke_my_discipleship_mentorship_consent'), /'mentor_consent_revoked'/);
  assert.doesNotMatch(migration, /pastoral_notes|prayer_requests|private_reflection_scope/i);
});

test('mentors see only current consented active learners and only scoped summaries', () => {
  const helper = functionSection('private.discipleship_user_can_view_mentored_learner');
  const readModel = functionSection('public.list_my_discipleship_mentored_learners');
  assert.match(helper, /assignment\.assignment_status = 'active'/);
  assert.match(helper, /consent\.scopes @> ARRAY\['course_summary'\]/);
  assert.match(helper, /NOT EXISTS[\s\S]*revoked/);
  assert.match(helper, /private\.discipleship_user_is_eligible_branch_member/);
  assert.match(readModel, /'course_title'/);
  assert.match(readModel, /enrolment\.publication_id = assignment\.publication_id/);
  assert.match(readModel, /'lesson_progress'/);
  assert.match(readModel, /'total_lessons'/);
  assert.match(readModel, /'completed_lessons'/);
  assert.doesNotMatch(readModel, /'learner_user_id'\s*,|'lesson_key'\s*,|'reflection'\s*,/i);
});

test('organization owners, group leaders and facilitators do not inherit mentor access', () => {
  const helper = functionSection('private.discipleship_user_can_view_mentored_learner');
  assert.match(helper, /assignment\.mentor_user_id = p_mentor_user_id/);
  assert.match(helper, /private\.discipleship_user_is_eligible_branch_member/);
  assert.doesNotMatch(helper, /organization_role|group_leader|discipleship_coordinator/);
  assert.match(functionSection('public.list_my_discipleship_mentor_admin_workspace'), /private\.discipleship_user_can_manage_branch/);
});

test('learner/mentor can end own assignment and branch manager has separate termination capability', () => {
  const selfEnd = functionSection('public.end_my_discipleship_mentorship');
  const managerEnd = functionSection('public.end_my_discipleship_mentor_assignment');
  assert.match(selfEnd, /v_assignment\.learner_user_id <> v_actor_id/);
  assert.match(selfEnd, /v_assignment\.mentor_user_id <> v_actor_id/);
  assert.match(managerEnd, /private\.discipleship_user_can_manage_branch/);
  assert.match(managerEnd, /'mentor_assignment_ended'/);
});

test('all public mentorship RPCs are SECURITY DEFINER with empty search_path and authenticated-only grants', () => {
  const functions = [
    ['public.list_my_discipleship_mentor_candidates', 'uuid'],
    ['public.list_my_discipleship_mentor_course_options', 'uuid'],
    ['public.list_my_discipleship_mentor_learner_candidates', 'uuid'],
    ['public.propose_my_discipleship_mentorship', 'uuid,uuid,uuid,uuid,text'],
    ['public.accept_my_discipleship_mentorship', 'uuid'],
    ['public.decline_my_discipleship_mentorship', 'uuid'],
    ['public.grant_my_discipleship_mentorship_consent', 'uuid,text[]'],
    ['public.revoke_my_discipleship_mentorship_consent', 'uuid,text'],
    ['public.end_my_discipleship_mentorship', 'uuid,text'],
    ['public.end_my_discipleship_mentor_assignment', 'uuid,text'],
    ['public.list_my_discipleship_mentorships', 'uuid'],
    ['public.list_my_discipleship_mentor_admin_workspace', 'uuid'],
    ['public.list_my_discipleship_mentored_learners', 'uuid']
  ];
  for (const [name, args] of functions) {
    const section = functionSection(name);
    assert.match(section, /SECURITY DEFINER/);
    assert.match(section, /SET search_path = ''/);
    const signature = name + '(' + args + ')';
    assert.ok(migration.includes('REVOKE ALL ON FUNCTION ' + signature + ' FROM PUBLIC, anon'));
    assert.ok(migration.includes('GRANT EXECUTE ON FUNCTION ' + signature + ' TO authenticated'));
  }
  for (const table of [
    'private.discipleship_mentor_assignments',
    'private.discipleship_mentor_consent_events'
  ]) {
    assert.ok(migration.includes('ALTER TABLE ' + table + ' ENABLE ROW LEVEL SECURITY'));
  }
  assert.match(migration, /FROM PUBLIC, anon, authenticated, service_role/);
});

test('P4.3-A preserves existing P4.0–P4.2-B audit actions and adds an explicit assignment-ended event', () => {
  for (const action of [
    'mentor_assigned',
    'mentor_consent_granted',
    'mentor_consent_revoked',
    'mentor_assignment_ended',
    'cohort_created',
    'cohort_joined',
    'cohort_group_unlinked',
    'lesson_completed',
    'certificate_issued',
    'certificate_revoked'
  ]) assert.ok(migration.includes("'" + action + "'"), 'Missing audit action: ' + action);
});


test('mentorship UI is linked from the member Academy and authorized admin workspace', () => {
  const academy = read('discipleship-academy.html');
  const admin = read('discipleship-admin.html');
  const page = read('discipleship-mentorship.html');
  const script = read('js/discipleship-mentorship.js');

  assert.match(academy, /href="discipleship-mentorship\.html"/);
  assert.match(admin, /href="discipleship-mentorship\.html"/);
  assert.match(page, /data-bm-active-branch-workspace="true"/);
  assert.match(script, /BelieversMeetBranchContextReady/);
  assert.match(script, /getSelectedBranch/);
  for (const rpc of [
    'list_my_discipleship_mentorships',
    'list_my_discipleship_mentored_learners',
    'can_manage_my_discipleship_workspace',
    'list_my_discipleship_mentor_candidates',
    'list_my_discipleship_mentor_admin_workspace',
    'propose_my_discipleship_mentorship',
    'accept_my_discipleship_mentorship',
    'decline_my_discipleship_mentorship',
    'grant_my_discipleship_mentorship_consent',
    'revoke_my_discipleship_mentorship_consent',
    'end_my_discipleship_mentorship',
    'end_my_discipleship_mentor_assignment'
  ]) assert.ok(script.includes(rpc), 'Missing UI RPC: ' + rpc);
  assert.match(script, /textContent/);
  assert.doesNotMatch(script, /\.innerHTML\s*=|insertAdjacentHTML|eval\s*\(/);
  assert.match(page, /A proposed mentor must accept, then you decide exactly which learning summaries for the selected course to share/);
  assert.match(page, /private reflections|pastoral-care or counselling/i);
  assert.match(script, /list_my_discipleship_mentor_course_options/);
  assert.match(script, /list_my_discipleship_mentor_learner_candidates/);
  assert.match(script, /course_summary/);
  assert.match(script, /lesson_progress_summary/);
  assert.doesNotThrow(() => new (require('node:vm').Script)(script, { filename: 'discipleship-mentorship.js' }));
});
