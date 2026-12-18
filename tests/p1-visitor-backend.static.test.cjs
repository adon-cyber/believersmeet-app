'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const root = path.resolve(__dirname, '..');
const read = relative => fs.readFileSync(path.join(root, relative), 'utf8');
const migration = read('supabase/migrations/20261216190000_church_visitor_management_foundation.sql');
const visitorReports = read('supabase/migrations/20261217083100_add_church_visitor_reporting_rpcs.sql');
const intake = read('supabase/functions/church-visitor-intake/index.ts');
const runtime = read('tests/church-visitor-management.runtime.sql');
const workflow = read('.github/workflows/p1-visitor-management-runtime.yml');

test('visitor database foundation remains private and does not alter the existing attendance schema', () => {
    for (const table of [
        'church_visitor_intake_settings',
        'church_visitor_retention_control',
        'church_visitors',
        'church_visitor_visits',
        'church_visitor_assignments',
        'church_visitor_followup_log',
        'church_visitor_audit_log',
        'church_visitor_intake_rate_limits'
    ]) {
        assert.ok(migration.includes('CREATE TABLE private.' + table));
        assert.ok(migration.includes('ALTER TABLE private.' + table + ' ENABLE ROW LEVEL SECURITY'));
    }
    assert.ok(migration.includes('FROM PUBLIC, anon, authenticated, service_role'));
    assert.ok(!/ALTER\s+TABLE\s+private\.church_attendance_/i.test(migration));
    assert.ok(!/GRANT\s+SELECT[^;]*ON\s+TABLE\s+private\.church_visitors/i.test(migration));
});

test('visitor managers are same-church active Church Admins, without a Super Admin bypass', () => {
    const helper = migration.slice(
        migration.indexOf('CREATE OR REPLACE FUNCTION private.can_manage_church_visitors'),
        migration.indexOf('CREATE OR REPLACE FUNCTION private.can_access_assigned_church_visitor')
    );
    assert.ok(helper.includes("p.role = 'church_admin'"));
    assert.ok(helper.includes("p.status = 'active'"));
    assert.ok(helper.includes("COALESCE(p.is_blocked, false) IS FALSE"));
    assert.ok(helper.includes("c.status = 'approved'"));
    assert.ok(helper.includes('private.church_has_subscription_entitlement'));
    assert.ok(helper.includes('NOT public.is_platform_admin(p.id)'));
    assert.ok(!helper.includes('is_super_admin'));
    const assignedHelper = migration.slice(migration.indexOf('CREATE OR REPLACE FUNCTION private.can_access_assigned_church_visitor'), migration.indexOf('CREATE OR REPLACE FUNCTION public.configure_church_visitor_intake'));
    assert.ok(assignedHelper.includes('NOT public.is_platform_admin(p.id)'));
    assert.ok(assignedHelper.includes("p.role NOT IN ('super_admin', 'super-admin')"));
    assert.ok(assignedHelper.includes('p.is_verified IS TRUE'));
    const workerDirectory = migration.slice(migration.indexOf('CREATE OR REPLACE FUNCTION public.get_church_visitor_followup_workers'), migration.indexOf('CREATE OR REPLACE FUNCTION public.create_church_visitor'));
    assert.ok(workerDirectory.includes('NOT public.is_platform_admin(p.id)'));

    const reportAccess = visitorReports.slice(
        visitorReports.indexOf('CREATE OR REPLACE FUNCTION private.can_view_my_visitor_followup_report'),
        visitorReports.indexOf('CREATE OR REPLACE FUNCTION public.get_my_visitor_followup_report')
    );
    assert.ok(reportAccess.includes('p.is_verified IS TRUE'));
    assert.match(reportAccess, /p\.role = 'church_admin'[\s\S]*OR\s*\(\s*p\.is_verified IS TRUE[\s\S]*EXISTS\s*\(/);
    assert.ok(reportAccess.includes("p.role NOT IN ('super_admin', 'super-admin')"));
    assert.ok(reportAccess.includes('NOT public.is_platform_admin(p.id)'));
});

test('identifiable visitor capture requires affirmative consent and service-side intake controls', () => {
    assert.match(migration, /p_consent_confirmed boolean/);
    assert.match(migration, /p_consent_given boolean/);
    assert.ok(migration.includes('p_consent_confirmed IS DISTINCT FROM TRUE'));
    assert.ok(migration.includes('p_consent_given IS DISTINCT FROM TRUE'));
    assert.ok(migration.includes('intake_enabled boolean NOT NULL DEFAULT false'));
    assert.ok(migration.includes('intake_idempotency_key'));
    assert.ok(migration.includes('pg_advisory_xact_lock'));
    assert.ok(migration.includes("INTERVAL '15 minutes'"));
    assert.ok(migration.includes('IF v_count >= 8'));
    assert.ok(migration.includes('public.anonymize_expired_church_visitors'));
    assert.ok(migration.includes('CREATE TABLE private.church_visitor_retention_control'));
    assert.ok(migration.includes("cron.schedule("));
    assert.ok(migration.includes("IF EXISTS ("));
    assert.ok(migration.includes("FROM cron.job"));
    assert.ok(migration.includes("AND username = CURRENT_USER::name"));
    const cronGuard = migration.indexOf("IF EXISTS (", migration.indexOf("CREATE OR REPLACE FUNCTION public.run_church_visitor_retention"));
    const cronUnschedule = migration.indexOf("PERFORM cron.unschedule('believersmeet-church-visitor-retention')", cronGuard);
    const cronGuardEnd = migration.indexOf("END IF;", cronUnschedule);
    assert.ok(cronGuard >= 0 && cronUnschedule > cronGuard && cronGuardEnd > cronUnschedule,
        "the named retention job must only be unscheduled inside its existence guard");
    assert.ok(migration.includes("'15 23 * * *'"));
    assert.ok(migration.includes("INTERVAL '36 hours'"));
    assert.ok(migration.includes('public.run_church_visitor_retention()'));
    assert.ok(migration.includes('A separate audited correction workflow is required'));
    assert.ok(migration.includes('retention_job_ready'));
});

test('public intake edge function uses a server HMAC IP fingerprint and never returns visitor PII', () => {
    assert.ok(intake.includes('cf-connecting-ip'));
    assert.ok(intake.includes('crypto.subtle.importKey'));
    assert.ok(intake.includes('name: "HMAC", hash: "SHA-256"'));
    assert.ok(intake.includes('SERVICE_ROLE_KEY'));
    assert.ok(intake.includes('submit_church_visitor_intake'));
    assert.ok(intake.includes('body.consentGiven !== true'));
    assert.ok(intake.includes('Cache-Control": "no-store"'));
    assert.ok(intake.includes('Do not return visitor IDs, contact data'));
    assert.ok(!/console\.(log|error)\([^\n]*(email|phone|displayName|rawBody)/i.test(intake));
    assert.ok(intake.includes('Access-Control-Allow-Origin'));
});

test('public intake enforces the request body byte limit before buffering JSON', () => {
    assert.ok(intake.includes('const MAX_BODY_BYTES = 4096'));
    assert.ok(intake.includes('request.body?.getReader()'));
    assert.ok(intake.includes('value.byteLength'));
    assert.ok(intake.includes('await reader.cancel()'));
    assert.ok(intake.includes('request.headers.get("content-length")'));
    assert.ok(intake.includes('if (!/^\\d+$/.test(contentLength)) return { status: "invalid" };'),
        'content-length must accept ordinary decimal digits rather than a double-escaped literal \\d');
    assert.ok(intake.includes('new TextDecoder("utf-8", { fatal: true })'));
    assert.ok(!intake.includes('request.text()'));
    assert.ok(!intake.includes('rawBody.length > 4096'));
});

test('public visitor intake accepts only the verified Staging, general Preview and dedicated feature Preview origins', () => {
    assert.ok(intake.includes('"https://believersmeet-app-git-staging-adoniakasango-3522s-projects.vercel.app"'));
    assert.ok(intake.includes('"https://believersmeet-app-git-previ-8d5d84-adoniakasango-3522s-projects.vercel.app"'));
    assert.ok(intake.includes('"https://believersmeet-app-git-previ-163698-adoniakasango-3522s-projects.vercel.app"'));
    assert.match(intake, /parsed\.protocol === "https:"[\s\S]*parsed\.origin === origin[\s\S]*ALLOWED_ORIGINS\.has\(parsed\.origin\)/);
    assert.doesNotMatch(intake, /hostname\.startsWith|hostname\.endsWith/);
});

test('isolated PostgreSQL runtime suite covers RLS, church/assignment boundaries, consent, idempotency and lifecycle', () => {
    assert.ok(runtime.includes('\\i supabase/migrations/20261216190000_church_visitor_management_foundation.sql'));
    for (const scenario of [
        'RLS is not enabled',
        'Super Admin was incorrectly granted visitor PII access',
        'Unassigned worker must not see visitor contact details',
        'Church Beta must not see Church Alpha visitor records',
        'An event from another church was incorrectly accepted',
        'An intake without explicit consent was incorrectly accepted',
        'Visitor intake IP rate limit was not enforced',
        'An unverified and unconfirmed member account was incorrectly linked',
        'A member from another church was incorrectly linked',
        'An allowlisted platform-admin Church Admin profile was incorrectly linked',
        'The same member was incorrectly linked to two visitor records',
        'The member picker must contain only the two eligible verified Church Alpha members',
        'Consent withdrawal must clear visitor contact details',
        'Retention job must anonymize expired visitor contact details',
        'allowlisted platform administrator',
        'This admin is intentionally unverified'
    ]) assert.ok(runtime.includes(scenario), 'missing runtime scenario: ' + scenario);
    assert.ok(workflow.includes('image: postgres:17'));
    assert.ok(workflow.includes('work/p1-visitor-attendance-*'));
    assert.ok(workflow.includes('tests/church-visitor-management.runtime.sql'));
});
