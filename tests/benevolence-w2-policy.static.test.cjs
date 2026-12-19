'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const root = path.resolve(__dirname, '..');
const read = relative => fs.readFileSync(path.join(root, relative), 'utf8');
const proposal = read('docs/BENEVOLENCE_W2_POLICY_PROPOSAL.md');

test('W2 product defaults are owner-approved while church legal/controller launch gates remain open', () => {
    assert.match(proposal, /Product-owner-approved initial product defaults \(18 December 2026\)/i);
    assert.match(proposal, /does not constitute a church controller.s adoption, local legal advice/i);
    assert.match(proposal, /The product owner has adopted the W2 defaults above/i);
    assert.match(proposal, /No live W2 intake or shared Staging migration is authorized/i);
    assert.match(proposal, /Intake disabled until privacy, retention, roles, financial controls/i);
});

test('initial eligibility and categories keep the first release narrowly scoped', () => {
    assert.match(proposal, /Active, unblocked, authenticated member of the same approved church; self-request only/i);
    assert.match(proposal, /Assisted\/non-member and child\/guardian routes need separate design and review/i);
    for (const category of [
        'Food and basic household needs',
        'Emergency practical support',
        'Education-related costs',
        'Medical-cost assistance',
        'Transport assistance',
        'Bereavement and funeral practical costs'
    ]) assert.ok(proposal.includes(category), 'missing proposed category: ' + category);
    assert.match(proposal, /Do not include counselling, safeguarding disclosures, clinical case management/i);
});

test('W2 role and approval proposals preserve independent maker-checker and Finance privacy', () => {
    assert.match(proposal, /structured, non-binding recommendation only/i);
    assert.match(proposal, /Later welfare gate \(not W2\)/i);
    assert.match(proposal, /every monetary assistance instruction/i);
    assert.match(proposal, /Later financial gate \(not W2\)/i);
    assert.match(proposal, /Accounting reviewer sees amount, currency, fund\/budget reference/i);
    assert.match(proposal, /never case narratives or assessment notes/i);
    assert.match(proposal, /No one-person exception/i);
    assert.match(proposal, /A requester.s own case, a case created by the actor, or a case where the actor declares a conflict must be reassigned/i);
});

test('funding does not invent reservations or reuse Pesapal payment source events', () => {
    assert.match(proposal, /Do not claim a budget reservation until an atomic Accounting reservation contract exists/i);
    assert.match(proposal, /accounting_source_events\.source_type.*pesapal_transaction/i);
    assert.ok(proposal.includes('Do not reuse it, invent a `transactions` row'), 'must not fabricate a transaction row');
    assert.match(proposal, /W3 funding approval is blocked rather than simulated/i);
});

test('delivery defaults to manual verified evidence and no payment secrets or provider payout', () => {
    assert.match(proposal, /Manual, verifiable delivery only/i);
    assert.match(proposal, /Later delivery gate \(not W2\)/i);
    assert.match(proposal, /No PINs, OTPs or payment secrets/i);
    assert.match(proposal, /Any automatic payout integration is a separate later tranche/i);
    assert.match(proposal, /A provider response of Pending is not proof of delivery/i);
});

test('consent, retention and AI exclusion remain mandatory fail-closed gates', () => {
    assert.match(proposal, /feature-specific explanation/i);
    assert.match(proposal, /not used for BelieversMeet AI/i);
    assert.match(proposal, /copy Pastoral Care retention values/i);
    assert.match(proposal, /Until that schedule, notice and a tested trusted purge process exist, intake remains disabled/i);
    assert.match(proposal, /W2 must \*\*not\*\* implement approval, financial reservation, payout, journal posting, file uploads, AI lookup or live intake activation/i);
});
