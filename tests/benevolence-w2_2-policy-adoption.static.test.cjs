'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const root = path.resolve(__dirname, '..');
const design = fs.readFileSync(
    path.join(root, 'docs/BENEVOLENCE_W2_2_POLICY_ADOPTION_DESIGN.md'),
    'utf8'
);
const engine = fs.readFileSync(
    path.join(root, 'supabase/migrations/20261218214000_benevolence_retention_engine.sql'),
    'utf8'
);

test('W2.2 is a design proposal and introduces no default retention periods or live activation', () => {
    assert.match(design, /Design proposal only/i);
    assert.match(design, /No church retention period is selected/i);
    assert.match(design, /no church intake is enabled/i);
    assert.match(design, /no seeded duration/i);
    assert.match(design, /no policy-authoring UI or RPC is deployed/i);
});

test('the approved policy table remains immutable and draft authoring is separately versioned', () => {
    assert.match(design, /current policy table is an approved-policy catalogue, not a draft form/i);
    assert.match(design, /benevolence_retention_policy_versions/i);
    assert.match(design, /separate private draft-class table/i);
    assert.match(design, /nullable retention_days while the draft is incomplete/i);
    assert.match(design, /publish the seven approved rows into benevolence_retention_policies/i);
    assert.match(engine, /CREATE TABLE private\.benevolence_retention_policies/i);
    assert.match(engine, /approved_at timestamptz NOT NULL/i);
    assert.doesNotMatch(engine, /CREATE TABLE private\.benevolence_retention_policy_versions/i);
});

test('preparer, controller approver, local legal reviewer and platform operator remain separate', () => {
    assert.match(design, /Retention Policy Preparer/i);
    assert.match(design, /Church Controller Approver/i);
    assert.match(design, /must be a different active church person from the preparer/i);
    assert.match(design, /A Church Admin is not automatically the church's data controller/i);
    assert.match(design, /Platform Retention Operator/i);
    assert.match(design, /service-only attestation RPC/i);
    assert.match(design, /introduces no profiles\.role values/i);
});

test('approved versions are immutable and changes cannot rewrite existing case snapshots', () => {
    assert.match(design, /A schedule change always creates a new version/i);
    assert.match(design, /Existing benevolence_case_retention_snapshots remain unchanged/i);
    assert.match(design, /must never let the preparer approve their own policy/i);
    assert.match(design, /Superseding or withdrawing an active version prevents new submissions/i);
});

test('scheduler installation is a separate platform operation and not part of a migration', () => {
    assert.match(design, /Scheduler deployment is not a church policy action/i);
    assert.match(design, /No migration should silently install or schedule pg_cron/i);
    assert.match(design, /secret reference \(never store the secret itself/i);
    assert.match(design, /A missed\/failed heartbeat closes new intake/i);
    assert.doesNotMatch(engine, /cron\.schedule|pg_cron|cron\.job/i);
});

test('the required seven class policy and all intake gates are explicit', () => {
    for (const code of [
        'case_narrative',
        'assessment',
        'consent_evidence',
        'identity_link',
        'assignment_history',
        'case_lifecycle_audit',
        'case_index'
    ]) assert.ok(design.includes(code), 'missing policy class: ' + code);
    assert.match(design, /current approved\/active church-controller policy version/i);
    assert.match(design, /trusted scheduler configuration and fresh successful heartbeat/i);
    assert.match(design, /No UI should offer Enable Intake while a single prerequisite is missing/i);
});

test('the unresolved governance decisions are recorded before W2.2 implementation', () => {
    for (const phrase of [
        'Confirm the proposed distinct Policy Preparer and Controller Approver capabilities',
        'Confirm the evidence the controller must record for local legal review',
        'Confirm whether the controller may approve a future-effective version',
        'Confirm who at platform level owns scheduler installation, monitoring and incident response'
    ]) assert.ok(design.includes(phrase), 'missing decision gate: ' + phrase);
});
