const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const read = (relativePath) => fs.readFileSync(path.join(__dirname, '..', relativePath), 'utf8');

const migration = read('supabase/migrations/20261231120000_m2_existing_church_organization_affiliations.sql');
const runtime = read('tests/m2-organization-registration.postgres.sql');
const governance = read('organization-governance.html');
const superAdmin = read('js/super-admin.js');
const superAdminHtml = read('super-admin.html');

test('affiliation is a separate organisation relationship and does not rewrite branch ownership', () => {
  assert.match(migration, /CREATE TABLE public\.organization_affiliations/);
  assert.match(migration, /affiliate_organization_id uuid NOT NULL UNIQUE/);
  assert.match(migration, /CREATE TABLE private\.organization_affiliation_applications/);
  assert.match(migration, /FOREIGN KEY \(affiliate_organization_id, affiliate_church_id\)/);
  assert.match(migration, /organization_affiliations_source_branch_fkey/);
  assert.match(migration, /organization_affiliation_applications_source_branch_fkey/);
  assert.match(migration, /ENABLE ROW LEVEL SECURITY/);
  assert.match(migration, /REVOKE ALL ON TABLE public\.organization_affiliations/);
  assert.match(migration, /REVOKE ALL ON TABLE private\.organization_affiliation_applications/);
  assert.match(migration, /single-branch organisation/);
  assert.match(migration, /No church or billing data is transferred/);
  assert.match(migration, /cross_branch_data_access_granted', false/);
  assert.doesNotMatch(migration, /UPDATE public\.church_organization_branches\s+SET organization_id/);
  assert.doesNotMatch(migration, /UPDATE public\.organization_billing_accounts\s+SET/);
  assert.doesNotMatch(migration, /UPDATE public\.church_subscriptions\s+SET/);
});

test('receiving Owner creates a request only for an active eligible destination organisation', () => {
  assert.match(migration, /create_my_organization_affiliation_application/);
  assert.match(migration, /role_assignment\.role_code = 'owner'/);
  assert.match(migration, /application_status = 'pending_source_consent'/);
  assert.match(migration, /join_code/);
  assert.match(migration, /organization\.primary_church_id = church\.id/);
  assert.match(migration, /count\(\*\).*source_branch\.organization_id/s);
});

test('existing church Owner provides separate explicit consent before platform review', () => {
  assert.match(migration, /list_my_incoming_organization_affiliation_requests/);
  assert.match(migration, /respond_to_my_organization_affiliation_request/);
  assert.match(migration, /source_consent_status = 'accepted'/);
  assert.match(migration, /source_consent_by = v_actor_id/);
  assert.match(migration, /application_status = 'pending_platform_review'/);
  assert.match(migration, /Only an active, eligible Owner of the existing church organisation can provide consent/);
});

test('Super Admin final decision checks consent, revalidates Owners and blocks circular affiliation', () => {
  assert.match(migration, /super_admin_list_organization_affiliation_applications/);
  assert.match(migration, /super_admin_review_organization_affiliation_application/);
  assert.match(migration, /application\.source_consent_status = 'accepted'/);
  assert.match(migration, /source Owner who gave consent is no longer an active/);
  assert.match(migration, /WITH RECURSIVE descendants/);
  assert.match(migration, /circular organisation relationship/);
  assert.match(migration, /INSERT INTO public\.organization_affiliations/);
});

test('affiliation read model is scoped to Owners or Administrators of either related organisation', () => {
  assert.match(migration, /list_my_organization_affiliation_applications/);
  assert.match(migration, /list_my_organization_affiliations/);
  assert.match(migration, /assignment\.role_code IN \('owner', 'administrator'\)/);
  assert.match(migration, /REVOKE ALL ON FUNCTION public\.super_admin_review_organization_affiliation_application/);
  assert.match(migration, /GRANT EXECUTE ON FUNCTION public\.super_admin_review_organization_affiliation_application.*TO authenticated/s);
});

test('Organization Governance shows relationship boundaries and provides both Owner actions', () => {
  assert.match(governance, /gov-affiliation-create-form/);
  assert.match(governance, /gov-affiliation-join-code/);
  assert.match(governance, /create_my_organization_affiliation_application/);
  assert.match(governance, /list_my_incoming_organization_affiliation_requests/);
  assert.match(governance, /respond_to_my_organization_affiliation_request/);
  assert.match(governance, /Consent to affiliation/);
  assert.match(governance, /own members, branch data, subscription, invoices/);
});

test('Super Admin has a dedicated affiliation review queue and final decision action', () => {
  assert.match(superAdminHtml, /super-admin-organization-affiliations-tbody/);
  assert.match(superAdmin, /super_admin_list_organization_affiliation_applications/);
  assert.match(superAdmin, /super_admin_review_organization_affiliation_application/);
  assert.match(superAdmin, /Approve affiliation/);
  assert.match(superAdmin, /OWNER CONSENTED/);
});

test('PostgreSQL acceptance covers the three-party flow and preservation of source and destination billing anchors', () => {
  assert.match(runtime, /HOPECHURCH2026/);
  assert.match(runtime, /create_my_organization_affiliation_application/);
  assert.match(runtime, /respond_to_my_organization_affiliation_request/);
  assert.match(runtime, /super_admin_review_organization_affiliation_application/);
  assert.match(runtime, /source church Owner explicitly consents/);
  assert.match(runtime, /both organisations original billing anchors/);
  assert.match(runtime, /list_my_organization_affiliations/);
  assert.doesNotMatch(runtime, /namosoubpvwbspuczzqj|tgwbhvutozgcmnthxhzo|SERVICE_ROLE_KEY|SUPABASE_URL/i);
});
