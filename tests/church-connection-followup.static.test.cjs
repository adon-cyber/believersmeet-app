'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const root = path.resolve(__dirname, '..');
const read = relative => fs.readFileSync(path.join(root, relative), 'utf8');
const migration = read('supabase/migrations/20261213200000_consent_aware_connection_followup.sql');
const controller = read('js/leadership-inbox.js');
const page = read('leadership-inbox.html');

test('follow-up extends existing request assignments instead of creating a second inbox', () => {
    assert.ok(migration.includes('ALTER TABLE public.church_request_assignments'));
    assert.ok(migration.includes('next_follow_up_at'));
    assert.ok(migration.includes('last_contact_at'));
    assert.ok(migration.includes('follow_up_outcome'));
    assert.ok(migration.includes('private.church_request_followup_log'));
    assert.ok(controller.includes('get_my_leadership_followup_overview'));
    assert.ok(controller.includes('record_my_leadership_followup'));
    assert.ok(controller.includes("['schedule','meeting_scheduled'].includes(action)"));
    assert.ok(!controller.includes(".from('church_request_followup_log')"));
});

test('follow-up is limited to consented new-believer and prayer-guidance connection requests', () => {
    assert.ok(migration.includes("a.request_type IN ('new_believer','prayer_guidance')"));
    assert.ok(migration.includes('cr.consent_given IS TRUE'));
    assert.ok(migration.includes('v_assignment.request_type NOT IN (\'new_believer\',\'prayer_guidance\')'));
    assert.ok(migration.includes('public.can_view_assigned_church_request'));
    assert.ok(controller.includes("['new_believer', 'prayer_guidance'].includes(row.request_type)"));
    assert.ok(controller.includes("renderFollowupPanel(row, row.followup || null)"));
});

test('follow-up RPCs enforce active Pastor/Deacon role and the assigned open request', () => {
    assert.ok(migration.includes("v_role NOT IN ('pastor','deacon')"));
    assert.ok(migration.includes("v_assignment.assignment_status NOT IN ('assigned','contacted')"));
    assert.ok(migration.includes('a.recipient_profile_id=v_actor_id'));
    assert.ok(migration.includes('An active Pastor or Deacon account is required.'));
    assert.ok(migration.includes('This connection request is unavailable or is not assigned to your account.'));
});

test('scheduling and contact outcomes are validated and bounded', () => {
    assert.ok(migration.includes('p_next_follow_up_at>pg_catalog.clock_timestamp()+interval \'365 days\''));
    assert.ok(migration.includes('Choose a future follow-up date.'));
    assert.ok(migration.includes('Choose the contact method used.'));
    assert.ok(migration.includes('Choose an outcome for the contact attempt.'));
    assert.ok(migration.includes("WHEN p_action IN ('completed','declined')"));
    assert.ok(migration.includes("'not_interested'"));
    assert.ok(migration.includes('operational_note text CHECK'));
});

test('follow-up notes never ingest prayer or counselling source records', () => {
    assert.ok(migration.includes("request_type IN ('new_believer','prayer_guidance')"));
    assert.ok(!migration.includes('FROM public.prayer_requests'));
    assert.ok(!migration.includes('FROM public.counseling_appointments'));
    assert.ok(migration.includes('Never store confidential prayer/counselling narratives'));
    assert.ok(controller.includes('Do not enter prayer or counselling details.'));
    assert.ok(page.includes('never enter confidential prayer or counselling details'));
});

test('follow-up audit storage is private and exposed only through authenticated RPCs', () => {
    assert.ok(migration.includes('ALTER TABLE private.church_request_followup_log ENABLE ROW LEVEL SECURITY'));
    assert.ok(migration.includes('REVOKE ALL ON TABLE private.church_request_followup_log FROM PUBLIC,anon,authenticated,service_role'));
    assert.ok(migration.includes('SECURITY DEFINER'));
    assert.ok(migration.includes('SET search_path TO \'\''));
    assert.ok(migration.includes('REVOKE ALL ON FUNCTION public.get_my_leadership_followup_overview()'));
    assert.ok(migration.includes('REVOKE ALL ON FUNCTION public.record_my_leadership_followup'));
    assert.ok(migration.includes('GRANT EXECUTE ON FUNCTION public.get_my_leadership_followup_overview()\n    TO authenticated'));
    assert.ok(migration.includes('GRANT EXECUTE ON FUNCTION public.record_my_leadership_followup'));
});

test('Leadership Inbox presents structured follow-up for connection requests, not private prayer or counselling requests', () => {
    assert.ok(controller.includes('function renderFollowupPanel(row, followup)'));
    assert.ok(controller.includes('Schedule next follow-up'));
    assert.ok(controller.includes('Log contact attempt'));
    assert.ok(controller.includes('Record successful contact'));
    assert.ok(controller.includes('Meeting scheduled'));
    assert.ok(controller.includes('Person declined further contact'));
    assert.ok(controller.includes('Operational note (optional)'));
    assert.ok(controller.includes('data-followup-form'));
    assert.ok(controller.includes("form.addEventListener('submit', saveFollowup)"));
    assert.ok(page.includes('js/leadership-inbox.js?v=20261213-connection-followup-v1'));
});
