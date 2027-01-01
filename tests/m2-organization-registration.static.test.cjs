const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const read = (relativePath) => fs.readFileSync(path.join(__dirname, '..', relativePath), 'utf8');

const signup = read('signup.html');
const registration = read('register-church.html');
const status = read('church-status.html');
const superAdmin = read('js/super-admin.js');
const migration = read('supabase/migrations/20261231100000_m2_organization_registration_applications.sql');
const branchMigration = read('supabase/migrations/20261231110000_m2_additional_branch_onboarding.sql');
const governance = read('organization-governance.html');
const runtime = read('tests/m2-organization-registration.postgres.sql');
const migrationChain = read('tests/p3-release-migration-chain.postgres.sql');

test('public Get Started page distinguishes independent church, organisation and member routes', () => {
  assert.match(signup, /Register a Church/);
  assert.match(signup, /Register an Organisation/);
  assert.match(signup, /register-church\.html\?type=organization/);
  assert.match(signup, /join-church\.html\?new=1/);
});

test('organisation registration collects parent identity separately from its primary church branch', () => {
  for (const id of [
    'organization-name',
    'organization-type',
    'organization-registration-number',
    'organization-website',
    'organization-representative-name',
    'organization-representative-title',
    'church-name',
    'church-location',
    'church-address',
  ]) {
    assert.ok(registration.includes('id="' + id + '"'), 'missing organisation registration field ' + id);
  }
  assert.match(registration, /Primary Church \/ Branch Name/);
  assert.match(registration, /initial <strong>Organisation Owner<\/strong>/);
  assert.match(registration, /bm_organization_registration_draft_v1/);
  assert.match(registration, /bm_church_registration_draft_v1/);
});

test('organisation registration preserves the selected route throughout email OTP verification', () => {
  assert.match(registration, /function registrationVerifyRedirectUrl\(\)/);
  assert.match(registration, /params\.set\('type', 'organization'\)/);
  assert.match(registration, /emailRedirectTo: redirectUrl/);
  assert.match(registration, /registrationVerifyRedirectUrl\(\)/);
  assert.match(registration, /registrationType === 'organization'/);
});

test('organisation registration validates parent details and calls the dedicated secure RPC', () => {
  assert.match(registration, /function validateOrganizationDetails\(\)/);
  assert.match(registration, /submit_organization_church_application/);
  assert.match(registration, /p_organization_name: organization\.name/);
  assert.match(registration, /p_organization_type: organization\.type/);
  assert.match(registration, /p_representative_full_name: organization\.representativeName/);
  assert.match(registration, /p_primary_church_name: church\.name/);
  assert.match(registration, /account_identity_type: isOrganizationRegistration \? 'organization' : 'church'/);
  assert.match(registration, /isOrganizationRegistration && mode === 'resubmit'/);
  assert.doesNotMatch(registration, /from\(['"]church_organizations['"]\)\.insert/);
});

test('organisation application status is fetched for the signed-in applicant only', () => {
  assert.match(status, /organization-application-panel/);
  assert.match(status, /get_my_organization_registration_application/);
  assert.match(status, /application_status/);
  assert.match(status, /review_feedback/);
  assert.match(status, /application\.organization_name/);
});

test('Super Admin review distinguishes organisation applications in the existing church queue', () => {
  assert.match(superAdmin, /super_admin_list_organization_registration_applications/);
  assert.match(superAdmin, /organizationApplicationsByChurch/);
  assert.match(superAdmin, /organizationReviewHtml/);
  assert.match(superAdmin, /Organisation & Primary Branch Review/);
  assert.match(superAdmin, /Approve Organisation & Primary Branch/);
});

test('database migration stores applications privately and restricts public entry points', () => {
  assert.match(migration, /CREATE TABLE private\.organization_registration_applications/);
  assert.match(migration, /ENABLE ROW LEVEL SECURITY/);
  assert.match(migration, /REVOKE ALL ON TABLE private\.organization_registration_applications/);
  assert.match(migration, /SECURITY DEFINER/);
  assert.match(migration, /auth\.uid\(\)/);
  assert.match(migration, /public\.submit_church_application\(/);
  assert.match(migration, /public\.is_super_admin\(\)/);
  assert.match(migration, /representative_full_name text NOT NULL/);
  assert.match(migration, /p_representative_full_name text/);
  assert.match(migration, /GRANT EXECUTE ON FUNCTION public\.submit_organization_church_application/);
  assert.match(migration, /GRANT EXECUTE ON FUNCTION public\.get_my_organization_registration_application/);
  assert.match(migration, /application_status = v_status/);
});

test('runtime fixture applies the real M2 registration and branch migrations before the re-sequenced P3.1 migrations', () => {
  assert.match(runtime, /p3-release-migration-chain\.postgres\.sql/);
  assert.match(runtime, /submit_organization_church_application/);
  assert.match(runtime, /changes_requested/);
  assert.match(runtime, /application_status = 'approved'/);
  assert.match(runtime, /role_code = 'owner'/);
  assert.match(runtime, /private\.organization_registration_applications/);
  const organizationRegistration = migrationChain.indexOf('20261231100000_m2_organization_registration_applications.sql');
  const additionalBranch = migrationChain.indexOf('20261231110000_m2_additional_branch_onboarding.sql');
  const governance = migrationChain.indexOf('20270101120000_p31_organization_governance_read_model.sql');
  assert.ok(organizationRegistration >= 0 && additionalBranch > organizationRegistration && governance > additionalBranch,
    'real M2 registration and branch migrations must precede P3.1 governance');
  assert.doesNotMatch(runtime, /namosoubpvwbspuczzqj|tgwbhvutozgcmnthxhzo|SERVICE_ROLE_KEY|SUPABASE_URL/i);
});

test('Organization Governance exposes branch registration only as an Owner-controlled workflow', () => {
  assert.match(governance, /gov-branch-register-open/);
  assert.match(governance, /create_my_organization_branch_registration_application/);
  assert.match(governance, /update_my_organization_branch_registration_application/);
  assert.match(governance, /list_my_organization_branch_registration_applications/);
  assert.match(governance, /actorOrganizationRoles\(\)\.includes\('owner'\)/);
  assert.match(governance, /Revise and Resubmit/);
});

test('Super Admin has a separate organisation branch review queue and decision RPC', () => {
  const superAdminHtml = read('super-admin.html');
  assert.match(superAdminHtml, /super-admin-organization-branches-tbody/);
  assert.match(superAdmin, /super_admin_list_organization_branch_registration_applications/);
  assert.match(superAdmin, /super_admin_review_organization_branch_registration_application/);
  assert.match(superAdmin, /Approve branch/);
  assert.match(superAdmin, /Request changes/);
});

test('additional branch migration securely provisions into the target organization without a new organization or Owner', () => {
  assert.match(branchMigration, /CREATE TABLE private\.organization_branch_registration_applications/);
  assert.match(branchMigration, /REVOKE ALL ON TABLE private\.organization_branch_registration_applications/);
  assert.match(branchMigration, /create_my_organization_branch_registration_application/);
  assert.match(branchMigration, /role_assignment\.role_code = 'owner'/);
  assert.match(branchMigration, /CREATE TABLE private\.organization_branch_provisioning_authorizations/);
  assert.match(branchMigration, /backend_pid = pg_catalog\.pg_backend_pid\(\)/);
  assert.match(branchMigration, /transaction_id = pg_catalog\.txid_current\(\)/);
  assert.doesNotMatch(branchMigration, /current_setting\('believersmeet\.organization_branch_application_id'/);
  assert.match(branchMigration, /branch_status/);
  assert.match(branchMigration, /ON CONFLICT \(organization_id\) DO NOTHING/);
  assert.match(branchMigration, /billing_account_unchanged/);
  assert.match(branchMigration, /super_admin_review_organization_branch_registration_application/);
});

test('PostgreSQL fixture covers Owner-only request, platform review, feedback, resubmission and branch provisioning', () => {
  assert.match(runtime, /create_my_organization_branch_registration_application/);
  assert.match(runtime, /update_my_organization_branch_registration_application/);
  assert.match(runtime, /super_admin_review_organization_branch_registration_application/);
  assert.match(runtime, /ENT-02/);
  assert.match(runtime, /existing organization billing account/);
  assert.match(runtime, /additional branch approval reuses the existing organization billing account and creates no duplicate Owner or organization/);
  assert.doesNotMatch(runtime, /namosoubpvwbspuczzqj|tgwbhvutozgcmnthxhzo|SERVICE_ROLE_KEY|SUPABASE_URL/i);
});
