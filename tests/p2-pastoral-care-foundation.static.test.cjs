'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const root = path.resolve(__dirname, '..');
const read = relative => fs.readFileSync(path.join(root, relative), 'utf8');
const migration = read('supabase/migrations/20261226063628_pastoral_care_intake_foundation.sql');
const runnerMigration = read('supabase/migrations/20261226063641_pastoral_care_retention_scheduler_runner.sql');
const cronMigration = read('supabase/migrations/20261226063704_pastoral_care_retention_cron_job.sql');

function functionBody(functionName) {
    const match = migration.match(new RegExp(
        'CREATE OR REPLACE FUNCTION public\\.' + functionName +
        '[\\s\\S]*?\\$function\\$([\\s\\S]*?)\\$function\\$;',
        'i'
    ));
    assert.ok(match, 'missing function definition: ' + functionName);
    return match[1];
}

test('P2.1 uses an isolated request store and leaves Prayer Wall and Counselling source tables untouched', () => {
    assert.match(migration, /CREATE TABLE IF NOT EXISTS public\.pastoral_care_requests/);
    assert.match(migration, /CREATE TABLE IF NOT EXISTS public\.pastoral_care_assignments/);
    assert.doesNotMatch(migration, /ALTER TABLE public\.(prayer_requests|counseling_appointments|church_request_assignments)/i);
    assert.doesNotMatch(migration, /INSERT INTO public\.(prayer_requests|counseling_appointments)/i);
});

test('intake is disabled by default and requires church-configured consent and retention', () => {
    assert.match(migration, /is_enabled boolean NOT NULL DEFAULT false/);
    assert.match(migration, /retention_days BETWEEN 30 AND 3650/);
    assert.match(migration, /p_consent_version IS DISTINCT FROM v_policy\.consent_version/);
    assert.match(functionBody('set_pastoral_care_intake_policy'), /public\.can_manage_pastoral_care_configuration\(p_church_id\)/);
    assert.match(functionBody('set_pastoral_care_intake_policy'), /Assign at least one active, unblocked Pastor/);
    assert.match(functionBody('submit_pastoral_care_request'), /policy\.is_enabled IS TRUE/);
    assert.match(functionBody('submit_pastoral_care_request'), /p\.church_id/);
    assert.match(functionBody('submit_pastoral_care_request'), /p\.status = 'active'/);
    assert.match(functionBody('submit_pastoral_care_request'), /COALESCE\(p\.is_blocked, false\) IS FALSE/);
    assert.doesNotMatch(functionBody('submit_pastoral_care_request'), /p_church_id/);
});

test('P2.1 accepts only the four fixed non-clinical categories and stores no request narrative', () => {
    for (const category of ['home_visit', 'bereavement_support', 'practical_support', 'pastoral_follow_up']) {
        assert.ok(migration.includes("'" + category + "'"), 'missing category ' + category);
    }
    assert.match(migration, /category text NOT NULL CHECK/);
    assert.match(migration, /consent_text_snapshot text NOT NULL/);
    assert.match(migration, /retention_days_snapshot integer NOT NULL CHECK/);
    assert.match(functionBody('set_pastoral_care_intake_policy'), /Changing the privacy notice or retention period requires a new consent version/);
    assert.match(functionBody('submit_pastoral_care_request'), /v_policy\.consent_text/);
    assert.doesNotMatch(migration, /request_body|case_narrative|medical_history|child_name|diagnosis/i);
    assert.match(migration, /No free-text narrative or contact details/i);
});

test('direct browser table access is revoked and RLS is enabled on all care tables', () => {
    for (const table of [
        'pastoral_care_intake_policies',
        'pastoral_care_requests',
        'pastoral_care_routes',
        'pastoral_care_assignments',
        'pastoral_care_route_audit',
        'pastoral_care_events',
        'pastoral_care_retention_scheduler_state'
    ]) {
        assert.match(migration, new RegExp('ALTER TABLE public\\.' + table + ' ENABLE ROW LEVEL SECURITY', 'i'));
        assert.match(migration, new RegExp('public\\.' + table, 'i'));
    }
    assert.match(migration, /REVOKE ALL ON TABLE[\s\S]*FROM PUBLIC, anon, authenticated, service_role/);
});

test('only active, unblocked same-church Pastors can be configured and access exact assignments', () => {
    const routeSetter = functionBody('set_pastoral_care_routes');
    const routeRoster = functionBody('get_pastoral_care_route_roster');
    const configHelper = functionBody('can_manage_pastoral_care_configuration');
    const adminPolicy = functionBody('get_pastoral_care_admin_policy');
    const accessHelper = functionBody('can_view_assigned_pastoral_care_request');
    const inbox = functionBody('get_my_pastoral_care_inbox');
    assert.match(configHelper, /p\.role = 'church_admin'/);
    assert.match(configHelper, /p\.church_id = p_church_id/);
    assert.match(routeRoster, /p\.role = 'church_admin'/);
    assert.match(routeRoster, /public\.can_manage_pastoral_care_configuration\(v_church_id\)/);
    assert.match(routeRoster, /p\.role = 'pastor'/);
    assert.match(adminPolicy, /public\.can_manage_pastoral_care_configuration\(p_church_id\)/);
    assert.match(adminPolicy, /policy\.consent_text/);
    assert.match(routeSetter, /public\.can_manage_pastoral_care_configuration\(p_church_id\)/);
    assert.match(routeSetter, /p\.church_id = p_church_id/);
    assert.match(routeSetter, /p\.role = 'pastor'/);
    assert.match(routeSetter, /p\.status = 'active'/);
    assert.match(routeSetter, /COALESCE\(p\.is_blocked, false\) IS FALSE/);
    assert.match(routeSetter, /Intake cannot remain enabled without at least one eligible Pastor/);
    assert.match(routeSetter, /SET is_enabled = false/);
    assert.match(accessHelper, /v_profile_role IS DISTINCT FROM 'pastor'/);
    assert.match(accessHelper, /v_profile_church_id IS NULL/);
    assert.match(accessHelper, /a\.church_id = v_profile_church_id/);
    assert.doesNotMatch(migration, /GRANT EXECUTE ON FUNCTION public\.can_view_assigned_pastoral_care_request\(uuid\) TO authenticated/);
    assert.match(accessHelper, /a\.recipient_profile_id = v_actor_id/);
    assert.match(accessHelper, /a\.assignment_status IN \('assigned', 'contacted'\)/);
    assert.match(inbox, /Only an active, unblocked Pastor may access this queue/);
    assert.doesNotMatch(inbox, /contact_detail|phone|email|narrative/i);
});

test('requesters can read and withdraw only their own cases; workers cannot read other assignments', () => {
    const ownRequests = functionBody('get_my_pastoral_care_requests');
    const withdraw = functionBody('withdraw_my_pastoral_care_request');
    const update = functionBody('update_my_pastoral_care_assignment_status');
    assert.match(ownRequests, /p\.id = v_actor_id/);
    assert.match(ownRequests, /p\.church_id = r\.church_id/);
    assert.match(withdraw, /p\.id = v_actor_id/);
    assert.match(withdraw, /p\.id = v_actor_id/);
    assert.match(withdraw, /p\.church_id = r\.church_id/);
    assert.match(withdraw, /r\.retention_days_snapshot/);
    assert.match(update, /a\.recipient_profile_id = v_actor_id/);
    assert.match(update, /public\.can_view_assigned_pastoral_care_request\(v_request_id\)/);
    assert.match(update, /r\.retention_days_snapshot/);
});

test('role loss closes route assignments, and generic notifications exclude request content', () => {
    const sync = functionBody('sync_pastoral_care_profile_eligibility');
    const audit = functionBody('audit_pastoral_care_assignment_change');
    assert.match(sync, /NEW\.role IS DISTINCT FROM 'pastor'/);
    assert.match(sync, /NEW\.status IS DISTINCT FROM 'active'/);
    assert.match(sync, /COALESCE\(NEW\.is_blocked, false\) IS TRUE/);
    assert.match(sync, /SET is_enabled = false/);
    assert.match(sync, /r\.requester_profile_id = NEW\.id/);
    assert.match(sync, /r\.retention_days_snapshot/);
    const deletion = functionBody('close_pastoral_care_requests_on_profile_delete');
    assert.match(deletion, /r\.requester_profile_id = OLD\.id/);
    assert.match(deletion, /requester_profile_id = NULL/);
    assert.match(deletion, /r\.retention_days_snapshot/);
    assert.match(deletion, /pastoral_care_routes/);
    assert.match(deletion, /assignment_status = 'closed'/);
    assert.match(deletion, /SET is_enabled = false/);
    assert.match(audit, /Pastoral care request assigned/);
    assert.match(audit, /A pastoral-care request has been assigned to you/);
    assert.match(audit, /'\/pastoral-care\.html'/);
    assert.doesNotMatch(audit, /v_request|category|consent_text|phone|email/i);
});

test('retention purge is bounded and service-role-only', () => {
    const purge = functionBody('purge_expired_pastoral_care_requests');
    assert.match(purge, /auth\.role\(\) IS DISTINCT FROM 'service_role'/);
    assert.match(purge, /status IN \('closed', 'withdrawn'\)/);
    assert.match(purge, /retention_expires_at IS NOT NULL/);
    assert.match(purge, /LIMIT v_limit/);
    assert.match(migration, /GRANT EXECUTE ON FUNCTION public\.purge_expired_pastoral_care_requests\(integer\) TO service_role/);
});

test('intake is fail-closed until a trusted retention scheduler has a recent successful heartbeat', () => {
    const readiness = functionBody('is_pastoral_care_retention_ready');
    const configure = functionBody('set_pastoral_care_retention_scheduler_configured');
    const enable = functionBody('set_pastoral_care_intake_policy');
    const submit = functionBody('submit_pastoral_care_request');
    const purge = functionBody('purge_expired_pastoral_care_requests');
    const adminPolicy = functionBody('get_pastoral_care_admin_policy');

    assert.match(migration, /is_configured boolean NOT NULL DEFAULT false/);
    assert.match(readiness, /scheduler\.is_configured IS TRUE/);
    assert.match(readiness, /last_successful_run_at >=[\s\S]*interval '48 hours'/);
    assert.match(configure, /auth\.role\(\) IS DISTINCT FROM 'service_role'/);
    assert.match(configure, /SET is_enabled = false/);
    assert.match(enable, /public\.is_pastoral_care_retention_ready\(\)/);
    assert.match(submit, /public\.is_pastoral_care_retention_ready\(\)/);
    assert.match(purge, /UPDATE public\.pastoral_care_retention_scheduler_state/);
    assert.match(purge, /last_successful_run_at = v_now/);
    assert.match(purge, /v_previous_successful_run_at < v_now - interval '48 hours'/);
    assert.match(purge, /UPDATE public\.pastoral_care_intake_policies[\s\S]*SET is_enabled = false/);
    assert.match(migration, /retention_job_ready boolean/);
    assert.match(migration, /GRANT EXECUTE ON FUNCTION public\.set_pastoral_care_retention_scheduler_configured\(boolean\) TO service_role/);
    assert.doesNotMatch(migration, /GRANT EXECUTE ON FUNCTION public\.set_pastoral_care_retention_scheduler_configured\(boolean\) TO authenticated/);
    assert.doesNotMatch(migration, /GRANT EXECUTE ON FUNCTION public\.is_pastoral_care_retention_ready\(\) TO/);
});


test('the database-owned retention runner grants a temporary service claim only inside its trusted wrapper', () => {
    const functionStart = runnerMigration.indexOf(
        'CREATE OR REPLACE FUNCTION public.run_pastoral_care_retention_job()'
    );
    const bodyStart = runnerMigration.indexOf('AS $function$', functionStart);
    const bodyEnd = runnerMigration.indexOf('$function$;', bodyStart);
    assert.ok(functionStart >= 0 && bodyStart > functionStart && bodyEnd > bodyStart,
        'missing trusted retention runner function');
    const runner = runnerMigration.slice(bodyStart, bodyEnd);

    assert.ok(runnerMigration.includes('SECURITY DEFINER'));
    assert.ok(runnerMigration.includes("SET search_path TO ''"));
    for (const fragment of [
        "current_setting('request.jwt.claim.role', true)",
        "current_setting('request.jwt.claims', true)",
        "set_config('request.jwt.claim.role', 'service_role', true)",
        "set_config('request.jwt.claims', '{\"role\":\"service_role\"}', true)",
        'public.set_pastoral_care_retention_scheduler_configured(true)',
        'public.purge_expired_pastoral_care_requests(2000)',
        "COALESCE(v_previous_role, '')",
        "COALESCE(v_previous_claims, '')"
    ]) {
        assert.ok(runner.includes(fragment), 'runner is missing: ' + fragment);
    }

    assert.ok(runnerMigration.includes(
        'ALTER FUNCTION public.run_pastoral_care_retention_job() OWNER TO postgres'
    ));
    assert.ok(runnerMigration.includes(
        'REVOKE ALL ON FUNCTION public.run_pastoral_care_retention_job()'
    ));
    assert.ok(runnerMigration.includes('FROM PUBLIC, anon, authenticated, service_role'));
    assert.doesNotMatch(runnerMigration, /GRANT EXECUTE ON FUNCTION public\.run_pastoral_care_retention_job/);
});


test('the Staging retention scheduler is a tracked six-hour database-owned Cron job', () => {
    assert.ok(cronMigration.includes('cron.schedule('));
    assert.ok(cronMigration.includes('believersmeet-pastoral-care-retention'));
    assert.ok(cronMigration.includes("'0 */6 * * *'"));
    assert.ok(cronMigration.includes('public.run_pastoral_care_retention_job()'));
});

test('PostgreSQL runtime fixture covers two-church isolation, role denials, withdrawal and retention', () => {
    const runtime = read('tests/p2-pastoral-care-foundation.runtime.sql');
    for (const phrase of [
        'cross-church Pastor route',
        'Deacon access',
        'Super Admin pastoral policy access',
        'Super Admin route roster',
        'Super Admin Pastor candidate roster',
        'Super Admin Pastoral Care policy reader',
        'ordinary member Pastoral Care policy access',
        'Church Admin roster must include only the two active same-church Pastors',
        'Expected enabling intake without a Pastor route to fail',
        'Expected retention policy change without a new consent version to fail',
        'Closing a request did not use its original 30-day retention snapshot',
        'Requester withdrawal did not use its original 45-day retention snapshot',
        'Expected authenticated scheduler configuration to be denied',
        'Expected enablement without retention scheduler heartbeat to fail',
        'Expired retention heartbeat did not disable the member intake view',
        'Expected stale retention heartbeat to block member submission',
        'Stale scheduler recovery silently re-enabled member intake',
        'Fresh retention heartbeat did not permit explicit Admin re-enable',
        'Disabling the retention scheduler did not fail closed',
        'Expected disabled retention scheduler to prevent intake',
        'The database-owned runner supplies the service-role claim',
        'The stale-recovery runner did not restore the caller role claim',
        'The scheduled runner did not restore the caller role claim',
        'run_pastoral_care_retention_job',
        'Losing the final eligible Pastor did not disable intake',
        'Deleting the final eligible Pastor did not disable intake',
        'Removing the final Pastor route did not disable intake',
        'Unassigned Pastor',
        'another member',
        'Pastor demotion',
        'Requester church change did not close',
        'Blocked requester case was not closed',
        'Profile deletion did not anonymize',
        'Deleted Pastor retained an active assignment',
        'Deleted Pastor route removal was not audited',
        'Expired request was not deleted',
        'direct pastoral-care table privileges'
    ]) assert.ok(runtime.includes(phrase), 'runtime fixture is missing scenario: ' + phrase);
});
