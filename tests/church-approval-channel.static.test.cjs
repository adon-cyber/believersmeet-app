const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const read = file => fs.readFileSync(path.join(__dirname, '..', file), 'utf8');

test('registration requires a reachable Church Admin contact number', () => {
  const page = read('register-church.html');
  assert.match(page, /id="pastor-phone"[^>]*required/);
  assert.match(page, /Church Admin Contact Number/);
  assert.match(page, /p_admin_phone:\s*\$\('pastor-phone'\)\.value\.trim\(\)/);
  assert.match(page, /Enter a valid Church Admin contact number/);
  assert.match(page, /adminPhone:\s*\$\('pastor-phone'\)\.value\.trim\(\)/);
});

test('registration supports optional private church evidence uploads', () => {
  const page = read('register-church.html');
  assert.match(page, /id="church-application-document"/);
  assert.match(page, /id="church-application-document-type"/);
  assert.match(page, /MAX_APPLICATION_DOCUMENT_BYTES = 5 \* 1024 \* 1024/);
  assert.match(page, /church-application-documents/);
  assert.match(page, /add_my_church_application_document/);
  assert.match(page, /PDF, JPG, PNG or WebP/);
});

test('new applications do not expose join codes before Super Admin approval', () => {
  const page = read('register-church.html');
  assert.match(page, /display-join-code'\)\.textContent = 'Released after approval'/);
  assert.match(page, /copyButton\.classList\.add\('hidden'\)/);
  assert.match(page, /join code is held securely and will only be released/i);
});

test('applicant status uses the approval-aware RPC and releases a join code only when approved', () => {
  const page = read('church-status.html');
  const migration = read('supabase/migrations/20261209124600_complete_church_application_review_workflow.sql');
  assert.match(page, /get_my_church_application_status_v2/);
  assert.match(page, /status === 'approved' && Boolean\(application\.join_code\)/);
  assert.match(page, /approved-join-code-panel/);
  assert.match(migration, /WHEN c\.status = 'approved'[\s\S]*?THEN COALESCE\(NULLIF\(c\.join_code/);
});

test('applicant status page lists and uploads private supporting documents', () => {
  const page = read('church-status.html');
  assert.match(page, /from\('church_application_documents'\)/);
  assert.match(page, /createSignedUrl\(documentRecord\.storage_path, 300\)/);
  assert.match(page, /add_my_church_application_document/);
  assert.match(page, /church-application-documents/);
  assert.match(page, /Only the applicant and authorised Super Admin reviewers/);
});

test('review RPC returns applicant identity, latest submission, evidence and immutable history', () => {
  const migration = read('supabase/migrations/20261209124600_complete_church_application_review_workflow.sql');
  assert.match(migration, /CREATE OR REPLACE FUNCTION public\.list_church_applications_v2\(\)/);
  assert.match(migration, /applicant_full_name text,[\s\S]*applicant_email text,[\s\S]*applicant_phone text/);
  assert.match(migration, /COALESCE\(c\.last_submitted_at, c\.created_at\)/);
  assert.match(migration, /FROM public\.church_application_documents AS d/);
  assert.match(migration, /FROM public\.church_application_status_history AS h/);
  assert.match(migration, /IF NOT public\.is_super_admin\(\)/);
  assert.match(migration, /GRANT EXECUTE ON FUNCTION public\.list_church_applications_v2\(\)[\s\S]*TO authenticated/);
});

test('Super Admin queue displays real applicant contact and supporting evidence', () => {
  const js = read('js/super-admin.js');
  const html = read('super-admin.html');
  assert.match(js, /rpc\('list_church_applications_v2'\)/);
  assert.match(js, /applicant_full_name: c\.applicant_full_name/);
  assert.match(js, /applicant_email: c\.applicant_email/);
  assert.match(js, /applicant_phone: c\.applicant_phone/);
  assert.match(js, /church\.applicant_full_name/);
  assert.match(js, /church\.applicant_email/);
  assert.match(js, /church\.applicant_phone/);
  assert.match(js, /church\.documents/);
  assert.match(js, /church\.history/);
  assert.match(js, /openChurchApplicationDocument/);
  assert.match(html, /Last Submitted/);
});

test('approval sends a notification and activates the applicant as first Church Admin using the installed helper signature', () => {
  const migration = read('supabase/migrations/20261209131100_fix_church_approval_role_assignment.sql');
  const approval = migration.slice(
    migration.indexOf('CREATE OR REPLACE FUNCTION public.approve_church_application'),
    migration.indexOf('$function$;')
  );
  assert.match(approval, /assign_profile_role\(v_applicant_id, 'church_admin'\)/);
  assert.doesNotMatch(approval, /assign_profile_role\(v_applicant_id, 'church_admin', p_church_id\)/);
  assert.match(approval, /INTERVAL '60 days'/);
  assert.match(approval, /INSERT INTO public.church_subscriptions/);
  assert.match(approval, /INSERT INTO public.notifications/);
  assert.match(approval, /'Church application approved'/);
});

test('reject and request-changes decisions require meaningful feedback and notify the applicant', () => {
  const migration = read('supabase/migrations/20261209124600_complete_church_application_review_workflow.sql');
  const reject = migration.slice(
    migration.indexOf('CREATE OR REPLACE FUNCTION public.reject_church_application'),
    migration.indexOf('CREATE OR REPLACE FUNCTION public.request_changes_church_application')
  );
  const changes = migration.slice(migration.indexOf('CREATE OR REPLACE FUNCTION public.request_changes_church_application'));
  assert.match(reject, /pg_catalog\.length\(v_feedback\) < 10/);
  assert.match(reject, /INSERT INTO public\.notifications/);
  assert.match(changes, /pg_catalog\.length\(v_feedback\) < 10/);
  assert.match(changes, /INSERT INTO public\.notifications/);
  assert.match(changes, /'church_application', false/);
});

test('document registration metadata cannot be attached by another applicant', () => {
  const migration = read('supabase/migrations/20261209124600_complete_church_application_review_workflow.sql');
  assert.match(migration, /c\.applicant_user_id = v_actor_id/);
  assert.match(migration, /o\.owner = v_actor_id/);
  assert.match(migration, /p_storage_path !~/);
  assert.match(migration, /SET search_path TO ''/);
  assert.match(migration, /INSERT INTO storage\.buckets[\s\S]*?'church-application-documents'[\s\S]*?false,[\s\S]*?5242880/);
});

test('private storage policies bind the church lookup to the uploaded object path', () => {
  const migration = read('supabase/migrations/20261209125528_fix_church_application_document_storage_path_scope.sql');
  assert.match(migration, /split_part\(storage\.objects\.name, '\/', 2\)/);
  assert.doesNotMatch(migration, /split_part\(c\.name/);
  assert.match(migration, /FOR INSERT TO authenticated/);
  assert.match(migration, /FOR DELETE TO authenticated/);
});

test('modified registration and status inline controllers parse as JavaScript', () => {
  const vm = require('node:vm');
  for (const file of ['register-church.html', 'church-status.html']) {
    const html = read(file);
    const scripts = [...html.matchAll(/<script\b(?![^>]*\bsrc=)[^>]*>([\s\S]*?)<\/script>/gi)];
    assert.ok(scripts.length > 0, file + ' should contain an inline controller');
    for (const match of scripts) {
      if (match[1].trim()) assert.doesNotThrow(() => new vm.Script(match[1]), file + ' inline script should parse');
    }
  }
});

test('Super Admin summary handles the table-shaped stats RPC response', () => {
  const js = read('js/super-admin.js');
  assert.match(js, /const \{ data: statsData, error: statsError \} = await window\.sbClient\.rpc\('get_super_admin_church_stats'\)/);
  assert.match(js, /const stats = Array\.isArray\(statsData\) \? statsData\[0\] : statsData/);
});

test('Super Admin and applicant evidence viewers open a tab before awaiting the signed URL', () => {
  const admin = read('js/super-admin.js');
  const applicant = read('church-status.html');
  const adminStart = admin.indexOf('async function openChurchApplicationDocument');
  const adminOpen = admin.indexOf("const documentTab = window.open('about:blank', '_blank')", adminStart);
  const adminSigned = admin.indexOf('createSignedUrl(documentRecord.storage_path, 300)', adminStart);
  assert.ok(adminOpen >= 0 && adminSigned > adminOpen, 'Super Admin opens the tab synchronously before fetching its signed URL');

  const applicantOpen = applicant.indexOf("const documentTab = window.open('about:blank', '_blank')");
  const applicantSigned = applicant.indexOf('createSignedUrl(documentRecord.storage_path, 300)', applicantOpen);
  assert.ok(applicantOpen >= 0 && applicantSigned > applicantOpen, 'Applicant opens the tab synchronously before fetching its signed URL');
});
