'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const root = path.resolve(__dirname, '..');
const read = relative => fs.readFileSync(path.join(root, relative), 'utf8');

const page = read('benevolence.html');
const script = read('js/benevolence.js');
const navigation = read('js/workspace-nav.js');

test('Benevolence page exposes member consent and only the approved practical categories', () => {
    assert.match(page, /id="request-form"/);
    assert.match(page, /id="request-consent"[^>]*required/);
    assert.match(page, /id="notice-text"/);
    assert.match(page, /maxlength="1200"/);
    for (const code of [
        'food_household', 'emergency_practical', 'education_costs',
        'medical_costs', 'transport', 'bereavement_funeral'
    ]) {
        assert.ok(page.includes('value="' + code + '"'), 'missing member category ' + code);
    }
    assert.match(page, /Do not include diagnoses, medical records, children.s details/i);
    assert.doesNotMatch(page, /<input[^>]+type=["']file/i);
});

test('Benevolence member, Coordinator and Assessor panels use one authenticated RPC client', () => {
    for (const rpc of [
        'benevolence_get_my_access',
        'benevolence_submit_request',
        'benevolence_get_my_requests',
        'benevolence_member_respond_information',
        'benevolence_admin_list_eligible_members',
        'benevolence_admin_list_appointments',
        'benevolence_admin_grant_appointment',
        'benevolence_admin_revoke_appointment',
        'benevolence_coordinator_list_queue',
        'benevolence_coordinator_list_assessors',
        'benevolence_coordinator_assign_assessor',
        'benevolence_assessor_list_my_assignments',
        'benevolence_assessor_get_assigned_case',
        'benevolence_assessor_list_information_responses',
        'benevolence_assessor_request_information',
        'benevolence_assessor_submit_assessment'
    ]) {
        assert.ok(script.includes("rpc('" + rpc + "'"), 'missing RPC call ' + rpc);
    }
    assert.doesNotMatch(script, /\.from\s*\(/i, 'frontend must not read or write private tables directly');
    assert.doesNotMatch(script, /fetch\s*\(/i, 'frontend must not call an external service for welfare data');
    assert.doesNotMatch(script, /innerHTML|insertAdjacentHTML|document\.write|eval\s*\(/i);
    assert.match(script, /state\.client\.rpc\(name, args\)/);
    assert.match(script, /member_eligible !== true/);
    assert.match(script, /access\.intake_enabled === true/);
});

test('Benevolence dynamic content is rendered with DOM text APIs and role panels follow server capabilities', () => {
    assert.match(script, /document\.createElement/);
    assert.match(script, /textContent/);
    assert.match(script, /access\.can_manage_appointments === true/);
    assert.match(script, /access\.can_coordinate === true/);
    assert.match(script, /access\.can_assess === true/);
    assert.match(script, /p_information_request_id: item\.open_information_request_id/);
    assert.match(script, /p_assessor_profile_id: select\.value/);
    assert.match(script, /p_case_id: current\.case_id/);
    assert.match(script, /state\.access\.notice_version/);
    assert.match(script, /p_consent_accepted: true/);
    assert.match(script, /function clearAssessorCase/);
    assert.match(script, /refreshAccessOnFocus/);
    assert.match(script, /awaiting_decision: 'Awaiting independent review'/);
    assert.match(script, /document\.visibilityState === 'visible'/);
});

test('Benevolence workspace remains closed when backend RPCs are missing or church intake is paused', () => {
    assert.match(script, /PGRST202/);
    assert.match(script, /showUnavailable/);
    assert.match(script, /show\(byId\('request-form'\), false\)/);
    assert.match(page, /id="benevolence-unavailable"[^>]*hidden/);
    assert.match(page, /id="intake-paused"[^>]*hidden/);
    assert.match(page, /This workspace is not available yet/);
});

test('Benevolence has no AI, financial authorization, payout, attachment or ledger workflow', () => {
    assert.doesNotMatch(script, /openai|anthropic|generative.?ai|model\.invoke/i);
    assert.doesNotMatch(script, /benevolence_(?:approval|fund_reservation|disbursement|payout|journal)/i);
    assert.doesNotMatch(script, /transactions|accounting_source_events|pesapal|flutterwave/i);
    assert.match(page, /non-binding recommendation/i);
    assert.match(page, /does not approve assistance or authorize money/i);
    assert.match(page, /Do not include diagnoses, medical records, children.s details/i);
});

test('Benevolence navigation is limited to active church profiles and page remains server-gated', () => {
    assert.match(navigation, /active && profile\?\.church_id \? \[\{ href: 'benevolence\.html'/);
    assert.match(page, /js\/benevolence\.js/);
    assert.match(page, /js\/workspace-nav\.js/);
});
