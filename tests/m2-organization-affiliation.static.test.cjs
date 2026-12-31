const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const read = (relativePath) => fs.readFileSync(path.join(__dirname, '..', relativePath), 'utf8');

const migration = read('supabase/migrations/20261231120000_m2_organization_affiliation_review.sql');
const page = read('organization-affiliations.html');
const frontend = read('js/organization-affiliations.js');
const navigation = read('js/workspace-nav.js');
const superAdminPage = read('super-admin.html');
const superAdmin = read('js/super-admin.js');
const runtime = read('tests/m2-organization-affiliations.postgres.sql');

test('affiliation applications and approved links are private and unavailable through direct table access', () => {
  assert.match(migration, /CREATE TABLE private\.organization_affiliation_applications/);
  assert.match(migration, /CREATE TABLE private\.organization_affiliations/);
  assert.match(migration, /ENABLE ROW LEVEL SECURITY/);
  assert.match(migration, /FORCE ROW LEVEL SECURITY/);
  assert.match(migration, /REVOKE ALL ON TABLE private\.organization_affiliation_applications/);
  assert.match(migration, /REVOKE ALL ON TABLE private\.organization_affiliations/);
  assert.match(migration, /GRANT EXECUTE ON FUNCTION public\.create_my_organization_affiliation_application/);
  assert.match(migration, /GRANT EXECUTE ON FUNCTION public\.super_admin_review_organization_affiliation_application/);
});

test('source consent requires an active, unblocked Organisation Owner with current membership snapshots', () => {
  assert.match(migration, /private\.m2_is_eligible_organization_owner/);
  assert.match(migration, /membership\.membership_status = 'active'/);
  assert.match(migration, /membership\.profile_status_snapshot = 'active'/);
  assert.match(migration, /membership\.profile_is_blocked_snapshot IS FALSE/);
  assert.match(migration, /assignment\.role_code = 'owner'/);
  assert.match(migration, /directory_sharing_consent IS DISTINCT FROM true/);
  assert.match(migration, /'pending_target_consent'/);
});

test('target Owner must consent separately and Super Admin rechecks both Owners before approval', () => {
  assert.match(migration, /respond_my_organization_affiliation_application/);
  assert.match(migration, /target_owner_consent_by = v_actor_id/);
  assert.match(migration, /application_status = 'pending_platform_review'/);
  assert.match(migration, /public\.is_super_admin\(\)/);
  assert.match(migration, /m2_is_eligible_organization_owner\(v_source_organization_id, v_source_consent_by\)/);
  assert.match(migration, /m2_is_eligible_organization_owner\(v_target_organization_id, v_target_consent_by\)/);
  assert.match(migration, /p_decision IS NULL OR p_decision NOT IN/);
});

test('directory affiliation does not re-parent a church or transfer private data or financial ownership', () => {
  assert.match(migration, /visibility_scope text NOT NULL DEFAULT 'directory_only'/);
  assert.match(migration, /source_primary_church_id/);
  assert.match(migration, /organization_affiliations_source_branch_fkey/);
  assert.match(migration, /FOREIGN KEY \\(source_organization_id, source_primary_church_id\\)/);
  assert.match(migration, /member_or_financial_records_transferred', false/);
  assert.match(migration, /The source primary church remains under its original organisation/);
  assert.doesNotMatch(migration, /INSERT INTO public\.church_organization_branches/);
  assert.doesNotMatch(migration, /UPDATE public\.church_organization_branches/);
  assert.doesNotMatch(migration, /UPDATE public\.organization_billing_accounts/);
  assert.doesNotMatch(migration, /UPDATE public\.church_subscriptions/);
  assert.doesNotMatch(migration, /UPDATE public\.profiles/);
  assert.doesNotMatch(migration, /UPDATE public\.branch_memberships/);
});

test('either organisation Owner may end an active affiliation with a reason and audit record', () => {
  assert.match(migration, /CREATE OR REPLACE FUNCTION public\.end_my_organization_affiliation/);
  assert.match(migration, /m2_is_eligible_organization_owner\(v_source_organization_id, v_actor_id\)/);
  assert.match(migration, /m2_is_eligible_organization_owner\(v_target_organization_id, v_actor_id\)/);
  assert.match(migration, /organization_affiliation_ended/);
  assert.match(migration, /end_reason = v_reason/);
});

test('the Owner workspace clearly presents directory-only consent and required workflow states', () => {
  assert.match(page, /Directory-only affiliation — not a transfer/);
  assert.match(page, /aff-directory-consent/);
  assert.match(page, /Members, profiles, branch roles, subscriptions, billing accounts/);
  assert.match(page, /Super Admin decision/);
  assert.match(frontend, /search_my_organization_affiliation_targets/);
  assert.match(frontend, /create_my_organization_affiliation_application/);
  assert.match(frontend, /respond_my_organization_affiliation_application/);
  assert.match(frontend, /resubmit_my_organization_affiliation_application/);
  assert.match(frontend, /withdraw_my_organization_affiliation_application/);
  assert.match(frontend, /end_my_organization_affiliation/);
});

test('single-church Organisation Owners see the affiliation workspace through a server-backed navigation gate', () => {
  assert.match(navigation, /list_my_organization_affiliation_options/);
  assert.match(navigation, /canAccessOrganizationAffiliations/);
  assert.match(navigation, /organization-affiliations\.html/);
  assert.match(navigation, /fa-handshake/);
});

test('Super Admin receives a separate queue and has approve, request-changes and reject actions', () => {
  assert.match(superAdminPage, /super-admin-organization-affiliations-tbody/);
  assert.match(superAdmin, /super_admin_list_organization_affiliation_applications/);
  assert.match(superAdmin, /super_admin_review_organization_affiliation_application/);
  assert.match(superAdmin, /approve/);
  assert.match(superAdmin, /request_changes/);
  assert.match(superAdmin, /reject/);
  assert.match(superAdmin, /does not move the church, members, roles, subscriptions, billing or financial records/);
});

test('PostgreSQL 17 fixture exercises two independent Owners, renewed consent, final approval and relationship termination', () => {
  assert.match(runtime, /m2-organization-registration\.postgres\.sql/);
  assert.match(runtime, /St Mark Independent Church/);
  assert.match(runtime, /pending_target_consent/);
  assert.match(runtime, /pending_platform_review/);
  assert.match(migration, /changes_requested/);
  assert.match(runtime, /resubmit_my_organization_affiliation_application/);
  assert.match(runtime, /super_admin_review_organization_affiliation_application/);
  assert.match(runtime, /directory_only/);
  assert.match(runtime, /m2_affiliation_branch_snapshot/);
  assert.match(runtime, /m2_affiliation_billing_snapshot/);
  assert.match(runtime, /m2_affiliation_subscription_snapshot/);
  assert.match(runtime, /end_my_organization_affiliation/);
  assert.doesNotMatch(runtime, /namosoubpvwbspuczzqj|tgwbhvutozgcmnthxhzo|SERVICE_ROLE_KEY|SUPABASE_URL/i);
});
