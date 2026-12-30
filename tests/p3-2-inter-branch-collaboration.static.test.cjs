const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const root = path.resolve(__dirname, '..');
const migration = fs.readFileSync(
  path.join(root, 'supabase/migrations/20261230200000_p32_inter_branch_collaborations.sql'),
  'utf8'
);
const fixture = fs.readFileSync(
  path.join(root, 'tests/p3_2_inter_branch_collaboration.postgres.sql'),
  'utf8'
);
const uiPage = fs.readFileSync(path.join(root, 'branch-collaborations.html'), 'utf8');
const uiScript = fs.readFileSync(path.join(root, 'js/branch-collaborations.js'), 'utf8');
const navigation = fs.readFileSync(path.join(root, 'js/workspace-nav.js'), 'utf8');


function functionBody(name) {
  const start = migration.indexOf('CREATE OR REPLACE FUNCTION ' + name + '(');
  assert.notEqual(start, -1, 'expected function ' + name + ' to exist');
  const end = migration.indexOf('$function$;', start);
  assert.notEqual(end, -1, 'expected function body terminator for ' + name);
  return migration.slice(start, end + '$function$;'.length);
}

test('P3.2 uses the existing M2 organization and branch identity', () => {
  assert.match(migration, /public\.church_organizations/);
  assert.match(migration, /public\.church_organization_branches/);
  assert.match(migration, /public\.organization_memberships/);
  assert.match(migration, /public\.branch_memberships/);
  assert.match(migration, /public\.organization_role_assignments/);
  assert.match(migration, /public\.branch_role_assignments/);
  assert.match(migration, /private\.organization_audit_log/);
  assert.match(migration, /M2\.4 account-eligibility snapshots/);
});

test('collaboration data is private, forced-RLS and unavailable to direct client roles', () => {
  for (const table of [
    'organization_branch_collaborations',
    'organization_branch_collaboration_participants'
  ]) {
    assert.match(migration, new RegExp('CREATE TABLE private\\.' + table));
    assert.match(migration, new RegExp('ALTER TABLE private\\.' + table + ' ENABLE ROW LEVEL SECURITY'));
    assert.match(migration, new RegExp('ALTER TABLE private\\.' + table + ' FORCE ROW LEVEL SECURITY'));
  }
  assert.match(migration, /FROM PUBLIC, anon, authenticated, service_role/);
});

test('all public collaboration RPCs are SECURITY DEFINER with an empty search path', () => {
  for (const name of [
    'public.create_my_branch_collaboration',
    'public.list_my_branch_collaborations',
    'public.respond_to_my_branch_collaboration',
    'public.finish_my_branch_collaboration',
    'public.list_my_branch_collaboration_options'
  ]) {
    const body = functionBody(name);
    assert.match(body, /SECURITY DEFINER/);
    assert.match(body, /SET search_path = ''/);
    assert.match(body, /auth\.uid\(\)/);
  }
});

test('collaboration options are permission-filtered and distinguish host branches', () => {
  const body = functionBody('public.list_my_branch_collaboration_options');
  assert.match(body, /private\.can_manage_branch_collaboration/);
  assert.match(body, /'organization_id'/);
  assert.match(body, /'organization_name'/);
  assert.match(body, /'branches'/);
  assert.match(body, /'can_host'/);
  assert.match(body, /'can_respond'/);
  assert.match(body, /private\.can_respond_to_branch_collaboration/);
  assert.match(body, /branch\.branch_status = 'approved'/);
});

test('collaboration navigation requires at least two approved branches', () => {
  const body = functionBody('public.list_my_branch_collaboration_options');
  assert.match(body, /approved_branch\.organization_id = organization\.id/);
  assert.match(body, /approved_branch\.branch_status = 'approved'/);
  assert.match(body, /\) >= 2/);
  assert.match(fixture, /single-branch Owner receives no inter-branch collaboration navigation/);
});

test('invited branch responses require that exact branch membership and an active branch role', () => {
  const body = functionBody('private.can_respond_to_branch_collaboration');
  assert.match(body, /JOIN public\.branch_memberships/);
  assert.match(body, /JOIN public\.branch_role_assignments/);
  assert.match(body, /branch_membership\.church_id = p_church_id/);
  assert.match(body, /branch_role\.church_id = p_church_id/);
  assert.match(body, /branch_membership\.is_approved IS TRUE/);
  assert.match(body, /branch_role\.assignment_status = 'active'/);
  assert.doesNotMatch(body, /organization_role\.role_code = 'owner'/);
});

test('Organization Owner visibility does not replace explicit partner-branch acceptance', () => {
  const respond = functionBody('public.respond_to_my_branch_collaboration');
  assert.match(respond, /private\.can_respond_to_branch_collaboration\(v_organization_id, p_church_id\)/);
  assert.match(respond, /participant_role = 'partner'/);
  assert.match(respond, /v_participant_status <> 'pending'/);
});

test('collaboration responses, cancellation and completion have bounded lifecycle states', () => {
  assert.match(migration, /response_status IN \('accepted', 'pending', 'declined', 'withdrawn'\)/);
  assert.match(migration, /status IN \('pending', 'active', 'completed', 'cancelled', 'declined'\)/);
  assert.match(migration, /Only an accepted, active collaboration can be completed/);
  assert.match(migration, /response_status = 'withdrawn'/);
  assert.match(migration, /partner_count/);
  assert.match(migration, /BETWEEN 1 AND 19/);
});

test('collaboration projection returns only bounded coordination metadata', () => {
  const list = functionBody('public.list_my_branch_collaborations');
  assert.match(list, /'title', collaboration\.title/);
  assert.match(list, /'summary', collaboration\.summary/);
  assert.match(list, /'participants'/);
  assert.doesNotMatch(list, /email|phone|donation|journal|pastoral|case_note/i);
});


test('P3.2 workspace JavaScript parses without browser evaluation', () => {
  assert.doesNotThrow(() => new vm.Script(uiScript, { filename: 'branch-collaborations.js' }));
});

test('P3.2 workspace uses the shared BelieversMeet shell and responsive controls', () => {
  assert.match(uiPage, /js\/workspace-nav\.js/);
  assert.match(uiPage, /js\/branch-collaborations\.js/);
  assert.match(uiPage, /id="collab-organization"/);
  assert.match(uiPage, /id="collab-create-form"/);
  assert.match(uiPage, /id="collab-partner-branches"/);
  assert.match(uiPage, /id="collab-list"/);
  assert.match(uiPage, /meta name="viewport"/);
});

test('P3.2 client uses secured RPCs only and never reads collaboration tables directly', () => {
  for (const rpc of [
    'list_my_branch_collaboration_options',
    'list_my_branch_collaborations',
    'create_my_branch_collaboration',
    'respond_to_my_branch_collaboration',
    'finish_my_branch_collaboration'
  ]) {
    assert.ok(uiScript.includes(rpc), 'expected client call to ' + rpc);
  }
  assert.doesNotMatch(uiScript, /state\.client\.from\s*\(/);
  assert.match(uiScript, /host\?\.can_host === true/);
  assert.match(uiScript, /branch\?\.can_respond === true/);
  assert.match(uiScript, /p_partner_church_ids: partnerIds/);
});

test('P3.2 shared navigation fails closed unless the server returns collaboration options', () => {
  assert.match(navigation, /list_my_branch_collaboration_options/);
  assert.match(navigation, /canAccessBranchCollaborations/);
  assert.match(navigation, /canAccessBranchCollaborations = false/);
  assert.match(navigation, /branch-collaborations\.html/);
});

test('fixture covers branch isolation, role denial, lifecycle, RLS and audit', () => {
  assert.match(fixture, /invited branch member without a leadership role cannot respond/);
  assert.match(fixture, /cannot accept on behalf of Branch B/);
  assert.match(fixture, /Cross-organization partner IDs/);
  assert.match(fixture, /blocked actors/);
  assert.match(fixture, /all partner branches declining/);
  assert.match(fixture, /can cancel a pending collaboration/);
  assert.match(fixture, /forced RLS/);
  assert.match(fixture, /branch_collaboration_%/);
  assert.match(fixture, /collaboration options distinguish host-eligible branches/);
  assert.match(fixture, /blocked user receives no collaboration workspace options/);
});
