'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const root = path.resolve(__dirname, '..');
const read = relative => fs.readFileSync(path.join(root, relative), 'utf8');
const memberHtml = read('pastoral-care.html');
const memberJs = read('js/pastoral-care.js');
const adminHtml = read('pastoral-care-admin.html');
const adminJs = read('js/pastoral-care-admin.js');
const workspaceNav = read('js/workspace-nav.js');
const guide = read('workspace-guide.html');
const guideJs = read('js/workspace-guide.js');

test('member Pastoral Care UI offers only the four approved fixed categories', () => {
    for (const [value, label] of [
        ['home_visit', 'Home visit'],
        ['bereavement_support', 'Bereavement support'],
        ['practical_support', 'Practical or community support'],
        ['pastoral_follow_up', 'Pastoral follow-up']
    ]) {
        assert.match(memberHtml, new RegExp('value="' + value + '"'));
        assert.ok(memberJs.includes(value), 'member UI is missing category ' + value);
    }
    assert.doesNotMatch(memberHtml, /name=["']?(case_narrative|medical_history|child_name|safeguarding_details)/i);
    assert.doesNotMatch(memberJs, /p_(narrative|medical|child|safeguarding)/i);
});

test('member and Pastor pages use only pastoral-care RPCs for case data', () => {
    for (const rpc of [
        'get_pastoral_care_intake_policy',
        'get_my_pastoral_care_requests',
        'submit_pastoral_care_request',
        'withdraw_my_pastoral_care_request',
        'get_my_pastoral_care_inbox',
        'update_my_pastoral_care_assignment_status'
    ]) assert.ok(memberJs.includes("rpc('" + rpc + "'"), 'missing RPC ' + rpc);

    assert.doesNotMatch(memberJs, /\.from\(['"]pastoral_care_/i);
    assert.doesNotMatch(memberJs, /select\(['"][^'"]*(phone|email|contact_detail)/i);
    assert.match(memberJs, /state\.profile\.role === 'pastor'/);
    assert.match(memberJs, /state\.profile\.role === 'member'/);
    assert.match(memberJs, /profile\.status !== 'active'/);
    assert.match(memberJs, /profile\.is_blocked === true/);
});

test('member notice is rendered as plain text and cannot inject HTML', () => {
    assert.match(memberJs, /care-consent-notice'\)\.textContent = policy\.consent_text/);
    assert.doesNotMatch(memberJs, /care-consent-notice'\)\.innerHTML/);
    assert.match(memberHtml, /id="care-consent-checkbox" type="checkbox" required/);
});

test('Pastor queue displays minimal metadata and only contacted/closed actions', () => {
    assert.match(memberJs, /get_my_pastoral_care_inbox/);
    assert.match(memberJs, /data-care-status="contacted"/);
    assert.match(memberJs, /data-care-status="closed"/);
    assert.doesNotMatch(memberJs, /requester_email|requester_phone|contact_detail|medical_history|case_narrative/i);
});

test('Church Admin setup uses dedicated Church Admin-only RPCs and never reads private tables directly', () => {
    for (const rpc of [
        'get_pastoral_care_admin_policy',
        'get_pastoral_care_route_roster',
        'get_pastoral_care_routes',
        'set_pastoral_care_intake_policy',
        'set_pastoral_care_routes'
    ]) assert.ok(adminJs.includes("rpc('" + rpc + "'"), 'missing admin RPC ' + rpc);

    assert.match(adminJs, /state\.branchScopeMode = state\.branchContext \? 'branch' : 'legacy-primary'/);
    assert.doesNotMatch(adminJs, /rpc\(\s*'can_manage_pastoral_care_configuration'/);
    assert.match(adminJs, /state\.profile\.role === 'church_admin'/);
    assert.match(adminJs, /profile\.status !== 'active'/);
    assert.match(adminJs, /profile\.is_blocked === true/);
    assert.match(adminJs, /if \(!state\.routes\.length\)/);
    assert.doesNotMatch(adminJs, /\.from\(['"]pastoral_care_/i);
    assert.match(adminHtml, /id="pastoral-care-consent-text"/);
    assert.match(adminHtml, /id="pastoral-care-retention-days"/);
    assert.match(adminHtml, /id="pastoral-care-retention-readiness"/);
    assert.match(adminHtml, /trusted server-side scheduled purge must be configured/i);
    assert.match(adminJs, /retention_job_ready/);
    assert.match(adminJs, /the trusted scheduled retention purge is configured and has completed successfully within the last 48 hours/i);
    assert.match(adminJs, /state\.policy\?\.retention_job_ready !== true/);
});

test('both pages use the shared authenticated BelieversMeet workspace shell', () => {
    for (const html of [memberHtml, adminHtml]) {
        assert.match(html, /js\/supabase-config\.js/);
        assert.match(html, /js\/auth-guard\.js/);
        assert.match(html, /js\/workspace-nav\.js/);
        assert.match(html, /css\/workspace-nav\.css/);
    }
});

test('shared sidebar reveals Pastoral Care only after role-specific RPC authorization', () => {
    assert.match(workspaceNav, /role === 'church_admin'[\s\S]*get_pastoral_care_admin_policy/);
    assert.match(workspaceNav, /role === 'pastor'[\s\S]*get_my_pastoral_care_inbox/);
    assert.match(workspaceNav, /role === 'member'[\s\S]*get_pastoral_care_intake_policy/);
    assert.match(workspaceNav, /get_my_pastoral_care_requests/);
    assert.match(workspaceNav, /hasOwnRequests/);
    assert.match(workspaceNav, /intakeEnabled \|\| hasOwnRequests/);
    assert.match(workspaceNav, /policy\?\.is_enabled === true/);
    assert.match(workspaceNav, /canManagePastoralCare = !error/);
    assert.match(workspaceNav, /canAccessPastoralCare = !error/);
    assert.match(workspaceNav, /\.\.\.\(canAccessPastoralCare \?/);
    assert.match(workspaceNav, /if \(canManagePastoralCare\)/);
    assert.match(workspaceNav, /pastoral-care\.html/);
    assert.match(workspaceNav, /pastoral-care-admin\.html/);
    assert.match(workspaceNav, /Pastoral Care navigation check failed closed/);
    assert.doesNotMatch(workspaceNav, /role === 'deacon'[\s\S]{0,180}canAccessPastoralCare/);
});


test('P2.2 member view shows only own appointments and confirmation controls', () => {
    const memberSection = memberHtml.slice(
        memberHtml.indexOf('<section id="member-care-view"'),
        memberHtml.indexOf('<section id="pastor-care-view"')
    );
    assert.match(memberSection, /id="member-appointment-card"/);
    assert.match(memberSection, /id="my-pastoral-care-appointments"/);
    assert.match(memberJs, /get_my_pastoral_care_appointments/);
    assert.match(memberJs, /respond_to_my_pastoral_care_appointment/);
    assert.match(memberJs, /can_respond === true/);
    assert.match(memberJs, /data-care-appointment-response/);
    assert.doesNotMatch(memberSection, /data-care-note-form|Follow-up notes are restricted records/i);
    assert.match(memberJs, /else if \(state\.profile\.role === 'pastor'\)[\s\S]*loadPastorQueue\(\)/);
    assert.match(memberJs, /else if \(state\.profile\.role === 'member'\)[\s\S]*initializeMemberView\(\)/);
});

test('P2.2 Pastor queue creates appointment proposals and private note forms only for assigned requests', () => {
    assert.match(memberHtml, /id="pastor-pastoral-care-appointments"/);
    assert.match(memberHtml, /Follow-up notes are restricted records/);
    assert.match(memberJs, /schedule_my_pastoral_care_appointment/);
    assert.match(memberJs, /add_my_pastoral_care_follow_up_note/);
    assert.match(memberJs, /get_my_pastoral_care_follow_up_notes/);
    assert.match(memberJs, /data-care-schedule-form/);
    assert.match(memberJs, /data-care-note-form/);
    assert.match(memberJs, /data-care-load-notes/);
    assert.match(memberJs, /do not record counselling narratives/i);
    assert.match(memberJs, /update_my_pastoral_care_appointment_status/);
    assert.match(memberJs, /if \(row\.appointment_status === 'confirmed'\)/);
    assert.doesNotMatch(memberJs, /\.from\(['"]pastoral_care_(appointments|follow_up_notes|appointment_reminders)/i);
});

test('P2.2 in-app reminder messages stay generic and optional delivery remains preference controlled', () => {
    const migration = read('supabase/migrations/20261226073500_pastoral_care_p2_2_appointments_reminders_notes.sql');
    assert.match(migration, /Pastoral Care appointment reminder/);
    assert.match(migration, /You have a Pastoral Care appointment coming up\. Sign in to review the time and details\./);
    assert.doesNotMatch(migration.match(/FUNCTION public\.run_pastoral_care_appointment_reminder_job\(\)[\s\S]*?\$function\$;/)[0], /request_row\.category|note_text|contact_detail|medical_history/i);
    assert.match(migration, /notification preferences explicitly permit those channels/);
});

test('signed-in workspace guide includes the shared app shell and complete handbook link', () => {
    assert.match(guide, /js\/auth-guard\.js/);
    assert.match(guide, /js\/workspace-nav\.js/);
    assert.match(guide, /href="system-flow\.html"/);
    assert.match(guideJs, /roleCards\(role\)/);
    assert.match(guideJs, /get_my_subscription_entitlement/);
});

test('Church Admins are routed to setup and non-admin users are not offered an admin link', () => {
    assert.match(memberJs, /state\.profile\.role === 'church_admin'[\s\S]*pastoral-care-admin\.html/);
    assert.doesNotMatch(memberHtml, /href="pastoral-care-admin\.html"/);
});

test('member-facing copy clearly excludes emergencies, clinical data, child and safeguarding matters', () => {
    assert.match(memberHtml, /not for emergencies, clinical care, children or safeguarding reports/i);
    assert.match(memberHtml, /medical or clinical information, a safeguarding disclosure, a child-related matter/i);
    assert.match(adminHtml, /clinical or medical information, child matters, safeguarding disclosures, emergencies/i);
});

test('members retain access to their own request history when new Pastoral Care intake is disabled', () => {
    const memberStart = workspaceNav.indexOf("} else if (role === 'member') {");
    const memberEnd = workspaceNav.indexOf("\n                            }", memberStart);
    assert.ok(memberStart >= 0 && memberEnd > memberStart);
    const memberGate = workspaceNav.slice(memberStart, memberEnd);
    assert.match(memberGate, /get_pastoral_care_intake_policy/);
    assert.match(memberGate, /get_my_pastoral_care_requests/);
    assert.match(memberGate, /policy\?\.is_enabled === true/);
    assert.match(memberGate, /requestsResult\.data\.length > 0/);
    assert.match(memberGate, /canAccessPastoralCare = intakeEnabled \|\| hasOwnRequests/);
    assert.match(memberJs, /if \(!policy\?\.is_enabled\)[\s\S]*formCard\.classList\.add\('hidden'\)/);
    assert.match(memberJs, /renderMemberRequests\(requestResult\.data \|\| \[\]\)/);
});
