'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const root = path.resolve(__dirname, '..');
const read = file => fs.readFileSync(path.join(root, file), 'utf8');
const migration = read('supabase/migrations/20270102010000_p45_discipleship_leadership_progress_intelligence.sql');
const reportPage = read('discipleship-progress-intelligence.html');
const reportScript = read('js/discipleship-progress-intelligence.js');

test('P4.5 depends on P4.4 and the established exact-branch authorization helpers', () => {
  for (const token of [
    'private.discipleship_pathway_branch_publications',
    'private.discipleship_pathway_branch_publication_items',
    'private.discipleship_pathway_enrolments',
    'private.discipleship_pathway_course_completion_met',
    'private.discipleship_user_can_manage_branch',
    'private.discipleship_user_is_eligible_branch_member'
  ]) assert.ok(migration.includes(token), 'Missing dependency: ' + token);

  assert.match(migration, /private\.discipleship_user_can_manage_branch\(\s*v_actor_id,\s*v_organization_id,\s*p_church_id/s);
});

test('leadership report is branch-manager-only and fixed to a rolling 90-day window', () => {
  assert.match(migration, /CREATE OR REPLACE FUNCTION public\.get_my_discipleship_pathway_progress_report/);
  assert.match(migration, /private\.discipleship_user_can_manage_branch/);
  assert.match(migration, /interval '90 days'/);
  assert.match(migration, /'report_window_days', 90/);
  assert.match(migration, /SECURITY DEFINER/);
  assert.match(migration, /SET search_path = ''/);
});

test('small pathway cohorts are suppressed below ten eligible learners', () => {
  assert.match(migration, /WHEN metric\.eligible_learners < 10 THEN/);
  assert.match(migration, /'suppressed', true/);
  assert.match(migration, /'minimum_eligible_learners', 10/);
  const start = migration.indexOf('WHEN metric.eligible_learners < 10 THEN');
  const elseMatch = migration.slice(start).match(/ELSE\r?\n\s+pg_catalog\.jsonb_build_object/);
  assert.ok(start >= 0 && elseMatch && elseMatch.index > 0);
  const end = start + elseMatch.index;
  const suppressed = migration.slice(start, end);
  assert.doesNotMatch(suppressed, /'eligible_learners'|'active_learners'|'completed_learners'|'milestones'/);
});

test('report contains only pathway and milestone aggregates, never member-level content', () => {
  for (const token of [
    "'pathway_title'",
    "'version_number'",
    "'eligible_learners'",
    "'active_learners'",
    "'completed_learners'",
    "'completion_rate_percentage'",
    "'milestones'",
    "'started_learners'"
  ]) assert.ok(migration.includes(token), 'Missing aggregate metric: ' + token);

  assert.doesNotMatch(migration, /'learner_user_id'|'email'|'display_name'|'full_name'|'selected_option_key'|'prayer_request'|'mentor_assignment'/);
});

test('only authenticated callers can execute the reporting RPC', () => {
  assert.match(migration, /REVOKE ALL ON FUNCTION public\.get_my_discipleship_pathway_progress_report\(uuid\)\s+FROM PUBLIC, anon/);
  assert.match(migration, /GRANT EXECUTE ON FUNCTION public\.get_my_discipleship_pathway_progress_report\(uuid\)\s+TO authenticated/);
});

test('leadership page follows active branch context and displays aggregate-only progress', () => {
  assert.match(reportPage, /data-bm-active-branch-workspace="true"/);
  assert.match(reportPage, /Discipleship Progress Intelligence/);
  assert.match(reportPage, /Aggregate pathway progress/);
  assert.match(reportPage, /No individual learner records/);
  assert.match(reportScript, /BelieversMeetBranchContextReady/);
  assert.match(reportScript, /getSelectedBranch/);
  assert.match(reportScript, /get_my_discipleship_pathway_progress_report/);
  assert.match(reportScript, /suppressed/);
  assert.match(reportScript, /textContent/);
  assert.doesNotMatch(reportScript, /\.innerHTML\s*=|insertAdjacentHTML|eval\s*\(/);
  assert.doesNotThrow(() => new vm.Script(reportScript, { filename: 'discipleship-progress-intelligence.js' }));
});

 
test('P4.5 migration version is a valid 14-digit UTC timestamp', () => {
  const version = path.basename('20270102010000_p45_discipleship_leadership_progress_intelligence.sql').slice(0, 14);
  assert.match(version, /^[0-9]{14}$/);
  const hour = Number(version.slice(8, 10));
  assert.ok(hour >= 0 && hour <= 23, 'Supabase migration timestamp hour must be between 00 and 23');
  const date = new Date(version.slice(0, 4) + '-' + version.slice(4, 6) + '-' + version.slice(6, 8) + 'T' +
    version.slice(8, 10) + ':' + version.slice(10, 12) + ':' + version.slice(12, 14) + 'Z');
  assert.ok(!Number.isNaN(date.getTime()), 'Supabase migration timestamp must be a valid UTC date/time');
});
