const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const read = (file) => fs.readFileSync(path.join(__dirname, '..', file), 'utf8').replace(/\r\n/g, '\n');

const migration = read('supabase/migrations/20261215150000_event_church_invitation_acceptance_workflow.sql');
const hostUi = read('js/admin-events.js');
const inboxUi = read('js/church-event-invitations.js');
const adminPage = read('admin.html');

test('church invitations are stored separately from individual member invitations', () => {
    assert.match(migration, /CREATE TABLE IF NOT EXISTS public\.event_church_invitations/i);
    assert.match(migration, /UNIQUE \(event_id, invited_church_id\)/i);
    assert.match(migration, /CREATE TABLE IF NOT EXISTS public\.event_church_invitation_activity/i);
    assert.match(migration, /ALTER TABLE public\.event_church_invitations ENABLE ROW LEVEL SECURITY/i);
    assert.match(migration, /REVOKE ALL ON TABLE public\.event_church_invitations[\s\S]*FROM PUBLIC, anon, authenticated, service_role/i);
    assert.match(migration, /CREATE OR REPLACE FUNCTION public\.get_my_church_event_invitations/i);
    assert.match(migration, /CREATE OR REPLACE FUNCTION public\.respond_to_event_church_invitation/i);
    assert.match(migration, /Existing event_invitations remains the separate individual-member invitation feature/i);
    assert.doesNotMatch(migration, /ALTER TABLE public\.event_invitations/i);
    assert.doesNotMatch(migration, /DROP TABLE public\.event_invitations/i);
});

test('legacy invited churches retain their previous access as accepted records', () => {
    assert.ok(migration.includes('INSERT INTO public.event_church_invitations'));
    assert.ok(migration.includes("'accepted',"));
    assert.ok(migration.includes('FROM public.events AS e'));
    assert.ok(migration.includes('pg_catalog.unnest('));
    assert.ok(migration.includes('e.invited_church_ids'));
    assert.ok(migration.includes('ON CONFLICT (event_id, invited_church_id) DO NOTHING'));
});

test('a new church invitation remains pending and does not grant member event visibility', () => {
    const start = migration.indexOf('CREATE OR REPLACE FUNCTION public.invite_church_to_event');
    const end = migration.indexOf('$function$;', start);
    assert.ok(start >= 0 && end > start);
    const inviteFn = migration.slice(start, end);
    assert.match(inviteFn, /'pending'/);
    assert.match(inviteFn, /INSERT INTO public\.event_church_invitations/);
    assert.doesNotMatch(inviteFn, /UPDATE public\.events[\s\S]*invited_church_ids\s*=/i);
    assert.match(inviteFn, /INSERT INTO public\.notifications/);
});

test('only an accepted church invitation grants event visibility and requires participation details', () => {
    const start = migration.indexOf('CREATE OR REPLACE FUNCTION public.respond_to_event_church_invitation');
    const end = migration.indexOf('$function$;', start);
    assert.ok(start >= 0 && end > start);
    const respondFn = migration.slice(start, end);
    assert.match(respondFn, /p_decision NOT IN \('accepted', 'declined'\)/);
    assert.match(respondFn, /IF p_decision = 'accepted' THEN/);
    assert.match(respondFn, /p_coordinator_user_id IS NULL/);
    assert.match(respondFn, /p_expected_headcount IS NULL OR p_expected_headcount < 1/);
    assert.match(respondFn, /coordinator\.church_id = v_invitation\.invited_church_id/);
    assert.match(respondFn, /UPDATE public\.events AS e[\s\S]*array_append/);
    assert.match(respondFn, /INSERT INTO public\.event_church_invitation_activity/);
    assert.match(respondFn, /INSERT INTO public\.notifications/);
    assert.match(respondFn, /'event_access_granted', \(p_decision = 'accepted'\)/);
});

test('invitation RPCs are security-definer functions with constrained execution grants', () => {
    const names = [
        'invite_church_to_event(uuid, uuid, text)',
        'get_event_church_invitations(uuid)',
        'get_my_church_event_invitations(uuid)',
        'respond_to_event_church_invitation(uuid, text, text, uuid, integer)',
        'get_event_invitable_churches(uuid)',
        'get_church_event_coordinator_candidates(uuid)'
    ];
    for (const name of names) {
        assert.ok(migration.includes('ALTER FUNCTION public.' + name + ' OWNER TO postgres'));
        assert.ok(migration.includes('REVOKE ALL ON FUNCTION public.' + name));
        assert.ok(migration.includes('GRANT EXECUTE ON FUNCTION public.' + name));
    }
    assert.match(migration, /SECURITY DEFINER/);
    assert.match(migration, /SET search_path TO ''/);
});

test('host event screen shows invitation decisions and sends the optional host note', () => {
    assert.match(hostUi, /rpc\('get_event_church_invitations'/);
    assert.match(hostUi, /pending:[\s\S]*accepted:[\s\S]*declined:/);
    assert.match(hostUi, /Awaiting response/);
    assert.match(hostUi, /expected_headcount/);
    assert.match(hostUi, /invitation\.coordinator_name/);
    assert.match(hostUi, /p_invitation_note: invitationNote/);
    assert.match(hostUi, /The invited Church Admin must accept before members of that church can access the event/);
});

test('invited Church Admin inbox supports accept, decline and coordinator/headcount details', () => {
    assert.match(inboxUi, /rpc\(\s*'get_my_church_event_invitations'/);
    assert.match(inboxUi, /rpc\(\s*'get_church_event_coordinator_candidates'/);
    assert.match(inboxUi, /rpc\('respond_to_event_church_invitation'/);
    assert.match(inboxUi, /data-coordinator/);
    assert.match(inboxUi, /data-headcount/);
    assert.match(inboxUi, /data-response-note/);
    assert.match(inboxUi, /data-accept-button/);
    assert.match(inboxUi, /data-decline-button/);
    assert.match(inboxUi, /decision === 'accepted' && !coordinatorId/);
    assert.match(inboxUi, /expectedHeadcount < 1/);
    assert.match(inboxUi, /escapeInvitationText/);
});

test('only the invited church active Church Admin may accept or decline; Super Admin oversight is read-only', () => {
    const start = migration.indexOf('CREATE OR REPLACE FUNCTION public.respond_to_event_church_invitation');
    const end = migration.indexOf('$function$;', start);
    assert.ok(start >= 0 && end > start);
    const respondFn = migration.slice(start, end);
    assert.match(respondFn, /FROM public\.profiles AS actor[\s\S]*actor\.church_id = v_invitation\.invited_church_id[\s\S]*actor\.role = 'church_admin'[\s\S]*actor\.status = 'active'[\s\S]*actor\.is_blocked IS FALSE[\s\S]*actor_church\.status = 'approved'/);
    assert.doesNotMatch(respondFn, /public\.can_manage_church_content\(v_invitation\.invited_church_id\)/);
    assert.match(inboxUi, /function buildInvitationCard\(invitation, candidates, canRespond\)/);
    assert.match(inboxUi, /if \(isPending && canRespond\)/);
    assert.match(inboxUi, /Read-only oversight: only an active Church Admin of the invited church/);
    assert.match(inboxUi, /if \(canRespond && rows\.some/);
    assert.match(adminPage, /loadChurchEventInvitationInbox\(activeDashboardChurchId, !isSuperAdmin && currentUserProfile\?\.role === 'church_admin'/);
    assert.match(adminPage, /loadChurchEventInvitationInbox\(churchId, !isSuperAdmin && currentUserProfile\?\.role === 'church_admin'/);
});


test('invitation write paths lock the event before the invitation to avoid re-invite/response deadlocks', () => {
    const inviteStart = migration.indexOf('CREATE OR REPLACE FUNCTION public.invite_church_to_event');
    const inviteEnd = migration.indexOf('$function$;', inviteStart);
    const inviteFn = migration.slice(inviteStart, inviteEnd);
    assert.match(inviteFn, /FROM public\\.events AS e[\\s\\S]*FOR UPDATE[\\s\\S]*FROM public\\.event_church_invitations AS i[\\s\\S]*FOR UPDATE/i);

    const respondStart = migration.indexOf('CREATE OR REPLACE FUNCTION public.respond_to_event_church_invitation');
    const respondEnd = migration.indexOf('$function$;', respondStart);
    const respondFn = migration.slice(respondStart, respondEnd);
    assert.match(respondFn, /SELECT i\\.event_id[\\s\\S]*FROM public\\.events AS e[\\s\\S]*FOR UPDATE[\\s\\S]*SELECT i\\.[\\s\\S]*FROM public\\.event_church_invitations AS i[\\s\\S]*FOR UPDATE/i);
});

test('Admin Console mounts and reloads the church invitation inbox for the selected church', () => {
    assert.match(adminPage, /id="church-event-invitation-inbox"/);
    assert.match(adminPage, /js\/church-event-invitations\.js/);
    assert.match(adminPage, /loadChurchEventInvitationInbox\(activeDashboardChurchId, !isSuperAdmin/);
    assert.match(adminPage, /refreshChurchEventInvitationInbox/);
});
