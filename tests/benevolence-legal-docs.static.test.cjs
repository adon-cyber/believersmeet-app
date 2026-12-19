'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const root = path.resolve(__dirname, '..');
const read = relative => fs.readFileSync(path.join(root, relative), 'utf8');

const flow = read('system-flow.html');
const terms = read('terms-of-use.html');
const privacy = read('privacy-notice.html');
const roadmap = read('docs/PRODUCT_ROADMAP.md');

test('How It Works describes Benevolence and BelieversMeet AI as planned, not live', () => {
    assert.match(flow, /id="planned-benevolence-and-ai"/);
    assert.match(flow, /planned first release allows an active member of an approved church/i);
    assert.match(flow, /appointed Coordinators see queue metadata/i);
    assert.match(flow, /currently assigned Assessor/i);
    assert.match(flow, /non-binding recommendation/i);
    assert.match(flow, /Intake remains disabled until church-specific notice, controller, legal and retention controls are approved and tested/i);
    assert.match(flow, /BelieversMeet AI/i);
    assert.match(flow, /must not access private welfare, Pastoral Care/i);
    assert.match(flow, /not a statement that they are currently enabled/i);
});

test('Terms define the separate Benevolence and BelieversMeet AI boundaries', () => {
    assert.match(terms, /id="welfare"/);
    assert.match(terms, /id="believersmeet-ai"/);
    assert.match(terms, /not available for live intake in this release/i);
    assert.match(terms, /active and unblocked members of an approved church requesting practical assistance for themselves/i);
    assert.match(terms, /Attachments are disabled/i);
    assert.match(terms, /currently assigned Assessor/i);
    assert.match(terms, /structured recommendation is non-binding/i);
    assert.match(terms, /does not itself promise, fund or guarantee assistance/i);
    assert.match(terms, /platform navigation and feature use from reviewed help content/i);
    assert.match(terms, /Welfare, Pastoral Care, children's, giving and private message records are excluded/i);
});

test('Privacy Notice records planned welfare data, limited access and separate retention classes', () => {
    assert.match(privacy, /Effective 18 December 2026 · Version 1\.1/);
    assert.match(privacy, /Benevolence and welfare \(planned; not currently enabled\)/i);
    assert.match(privacy, /notice\/consent snapshot/i);
    assert.match(privacy, /child\/guardian and third-party requests, attachments/i);
    assert.match(privacy, /only the member's own receipt is visible to that member/i);
    assert.match(privacy, /Coordinators receive queue metadata only/i);
    assert.match(privacy, /currently assigned Assessor/i);
    assert.match(privacy, /Finance roles do not receive private explanations or assessment notes/i);
    assert.match(privacy, /not intended for public church pages, general member search, group messages or BelieversMeet AI/i);
    assert.match(privacy, /no universal retention period is assumed/i);
    assert.match(privacy, /does not accept child\/guardian welfare requests/i);
    assert.match(privacy, /planned BelieversMeet AI help assistant/i);
});

test('Roadmap records the approved W2 product scope and outstanding release gates', () => {
    assert.match(roadmap, /W2 implementation status \(18 December 2026\)/i);
    assert.match(roadmap, /product owner approved the initial member-only self-request policy/i);
    assert.match(roadmap, /not been applied to shared Staging or Production/i);
    assert.match(roadmap, /Intake remains disabled until church-specific notice/i);
    assert.match(roadmap, /Welfare approvals, Finance decisions, funding reservations, payouts and Accounting journal integration are separate later tranches/i);
});
