'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const root = path.resolve(__dirname, '..');
const read = relative => fs.readFileSync(path.join(root, relative), 'utf8');

const leadership = read('supabase/migrations/20261209080507_church_pastor_deacon_request_routing.sql');
const prayerSecurity = read('supabase/migrations/20261109090000_secure_prayer_requests_and_responses.sql');
const counselingPage = read('counseling.html');
const p2Design = read('docs/P2_PASTORAL_CARE_FAMILY_SAFEGUARDING_DESIGN.md');

function functionBody(sql, functionName) {
    const escaped = functionName.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
    const match = sql.match(new RegExp(
        'CREATE OR REPLACE FUNCTION public\\.' + escaped + '[\\s\\S]*?\\$function\\$([\\s\\S]*?)\\$function\\$;',
        'i'
    ));
    assert.ok(match, 'missing function definition: ' + functionName);
    return match[1];
}

test('P2 design extends existing modules and the Staging rollout keeps intake disabled', () => {
    assert.ok(p2Design.includes('Do not turn a prayer request into a welfare, counselling, medical or safeguarding case.'));
    assert.ok(p2Design.includes('Do not copy counselling narratives into a new general-purpose care table.'));
    assert.ok(p2Design.includes('separate restricted case store rather than extending `church_request_assignments`'));
    assert.ok(p2Design.includes('The P2.1 database and scheduler have been applied to **BelieversMeet-Staging only**.'));
    assert.ok(p2Design.includes('member navigation remains available when intake is enabled and the heartbeat is healthy'));
    assert.ok(p2Design.includes('member/Pastor and Church Admin pages continue to use only the dedicated RPCs'));
    assert.ok(p2Design.includes('There are currently **zero enabled church intake policies**'));
    assert.ok(p2Design.includes('Production has not been changed.'));
    assert.ok(p2Design.includes('believersmeet-pastoral-care-retention'));
});

test('assigned leadership authorization is same-church, active, unblocked and exact-request scoped', () => {
    const body = functionBody(leadership, 'can_view_assigned_church_request');
    assert.match(body, /v_profile_church_id IS DISTINCT FROM p_church_id/i);
    assert.match(body, /v_profile_status IS DISTINCT FROM 'active'/i);
    assert.match(body, /v_is_blocked IS TRUE/i);
    assert.match(body, /v_church_status IS DISTINCT FROM 'approved'/i);
    assert.match(body, /a\.request_id = p_request_id/i);
    assert.match(body, /a\.recipient_profile_id = auth\.uid\(\)/i);
    assert.match(body, /a\.assignment_status IN \('assigned', 'contacted'\)/i);
});

test('counselling remains Pastor-only and Deacons do not inherit confidential counselling access', () => {
    const body = functionBody(leadership, 'can_view_assigned_church_request');
    assert.match(body, /p_request_type = 'counseling' AND v_role IS DISTINCT FROM 'pastor'/i);

    const routes = functionBody(leadership, 'get_church_request_routes');
    assert.match(routes, /r\.request_type = 'counseling' AND p\.role = 'pastor'/i);
    assert.match(routes, /r\.request_type <> 'counseling' AND p\.role IN \('pastor', 'deacon'\)/i);

    assert.match(p2Design, /A Deacon must not gain counselling access as a side effect/i);
});

test('confidential prayer-request visibility remains restricted to its owner, church manager or approved public-safe case', () => {
    const policyStart = prayerSecurity.indexOf('CREATE POLICY prayer_requests_scoped_select');
    assert.notEqual(policyStart, -1, 'missing prayer request scoped SELECT policy');
    const policyEnd = prayerSecurity.indexOf(';', policyStart);
    const policy = prayerSecurity.slice(policyStart, policyEnd + 1);
    assert.match(policy, /user_id = \(SELECT auth\.uid\(\)\)/i);
    assert.match(policy, /public\.can_manage_church_content\(church_id\)/i);
    assert.match(policy, /COALESCE\(is_private, false\) = false/i);
    assert.match(policy, /status IN \('approved', 'contacted'\)/i);
    assert.match(policy, /public\.can_access_feed_church\(church_id::text\)/i);
});

test('ordinary prayer SELECT grant excludes contact details and moderation returns them only through a church-authorized RPC', () => {
    const grant = prayerSecurity.match(/GRANT SELECT\s*\(([\s\S]*?)\)\s*ON TABLE public\.prayer_requests TO authenticated;/i);
    assert.ok(grant, 'missing column-scoped prayer request SELECT grant');
    for (const sensitiveColumn of ['email', 'phone', 'contact_info']) {
        assert.doesNotMatch(grant[1], new RegExp('\\b' + sensitiveColumn + '\\b', 'i'));
    }

    const moderation = functionBody(prayerSecurity, 'get_church_prayer_moderation');
    assert.match(moderation, /NOT public\.can_manage_church_content\(p_church_id\)/i);
    assert.match(moderation, /pr\.email/i);
    assert.match(moderation, /pr\.phone/i);
    assert.match(moderation, /pr\.contact_info/i);
    assert.match(prayerSecurity, /GRANT EXECUTE ON FUNCTION public\.get_church_prayer_moderation\(uuid\) TO authenticated/i);
});

test('counselling page verifies the member profile and submits through the protected RPC', () => {
    assert.match(counselingPage, /profile\.status !== 'active'/);
    assert.match(counselingPage, /profile\.is_blocked === true/);
    assert.match(counselingPage, /!profile\.church_id/);
    assert.match(counselingPage, /rpc\(\s*'submit_counseling_appointment'/);
    assert.match(counselingPage, /\.eq\('user_id', loggedInUser\.id\)/);
    assert.doesNotMatch(counselingPage, /\.from\('counseling_appointments'\)\s*\.insert\(/);
});

test('profile eligibility changes close routes and existing leadership assignments', () => {
    const body = functionBody(leadership, 'sync_church_leadership_profile_eligibility');
    assert.match(body, /UPDATE public\.church_request_assignments AS a[\s\S]*?SET assignment_status = 'closed'/i);
    assert.match(body, /NEW\.status IS DISTINCT FROM 'active'/i);
    assert.match(body, /COALESCE\(NEW\.is_blocked, false\) IS TRUE/i);
    assert.match(body, /a\.request_type = 'counseling' AND NEW\.role IS DISTINCT FROM 'pastor'/i);
    assert.match(body, /UPDATE public\.church_request_routes AS r[\s\S]*?SET is_active = false/i);
});

test('P2 data and notes are not permitted in general volunteer, profile, analytics or AI surfaces', () => {
    assert.ok(p2Design.includes('The Volunteer board is for serving assignments, not permission to browse counselling, welfare or safeguarding records.'));
    assert.match(p2Design, /Do not place sensitive narrative in notifications, Realtime payloads, search indexes, analytics, ordinary profile columns/i);
    assert.match(p2Design, /Children must not appear in public church directories, general member search/i);
});
