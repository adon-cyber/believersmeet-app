'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const root = path.resolve(__dirname, '..');
const design = fs.readFileSync(
    path.join(root, 'docs/BENEVOLENCE_W2_1_RETENTION_GOVERNANCE_DESIGN.md'),
    'utf8'
);
const migration = fs.readFileSync(
    path.join(root, 'supabase/migrations/20261218203000_benevolence_w1_w2_foundation.sql'),
    'utf8'
);

test('W2.1 remains a design proposal with no migration, worker or rollout', () => {
    assert.match(design, /Design proposal only/i);
    assert.match(design, /no retention worker is installed/i);
    assert.match(design, /no shared Staging or Production change is authorized/i);
    assert.match(design, /does \*\*not\*\* approve any real retention period/i);
    assert.match(design, /does not pretend that a submitted non-binding assessment closes a case/i);
});

test('the record-class catalogue separates narratives, assessments, consent, identities and audit', () => {
    for (const code of [
        'case_narrative',
        'assessment',
        'consent_evidence',
        'identity_link',
        'assignment_history',
        'case_lifecycle_audit',
        'case_index',
        'retention_audit',
        'appointment_audit'
    ]) assert.ok(design.includes(code), 'missing class: ' + code);
    assert.match(design, /per-case snapshots/i);
    assert.match(design, /no seeded or default duration/i);
    assert.match(design, /later policy version does not retroactively change an existing case/i);
});

test('retention clocks start on an authorised terminal closure event, not age or inactivity', () => {
    assert.match(design, /clock starts only when a separate authorised case workflow records a terminal state and a trustworthy closed_at timestamp/i);
    assert.match(design, /No worker may infer closure from updated_at, inactivity/i);
    assert.match(design, /open, pending and unresolved cases out of the purge path/i);
});

test('scheduler is trusted, bounded, idempotent and fail-closed', () => {
    assert.match(design, /service-role-granted SECURITY DEFINER RPC with an empty search_path/i);
    assert.match(design, /FOR UPDATE SKIP LOCKED/i);
    assert.match(design, /An exception must not refresh the heartbeat/i);
    assert.match(design, /A missed or failed run blocks new intake/i);
    assert.match(design, /Setting an application GUC alone must never grant a client the ability to delete evidence/i);
    assert.match(design, /only service_role can configure scheduler attestation and execute the purge worker/i);
});

test('dependency ordering and class-scoped holds are explicit', () => {
    assert.match(design, /information responses are deleted before information requests/i);
    assert.match(design, /information requests and assessments are removed before their referenced assignment rows/i);
    assert.match(design, /case index is deleted only after every required case class is purged/i);
    assert.match(design, /Holds are record-class scoped/i);
    assert.match(design, /case index cannot be deleted while any class is held/i);
});

test('W2 currently has no trusted retention worker or per-class snapshot tables', () => {
    assert.match(migration, /retention_worker_heartbeat_at timestamptz/i);
    assert.doesNotMatch(migration, /CREATE TABLE private\.benevolence_retention_policies/i);
    assert.doesNotMatch(migration, /CREATE TABLE private\.benevolence_case_retention_snapshots/i);
    assert.doesNotMatch(migration, /CREATE FUNCTION public\.purge_expired_benevolence_records/i);
    assert.doesNotMatch(migration, /CREATE FUNCTION public\.run_benevolence_retention/i);
});

test('design does not borrow another module retention durations or introduce sensitive integrations', () => {
    assert.doesNotMatch(design, /30\s*[-–]\s*3650/);
    assert.doesNotMatch(design, /retention_days\s*=\s*\d+/i);
    assert.doesNotMatch(design, /medical diagnosis|clinical case data/i);
    assert.match(design, /does not modify Pastoral Care, visitor retention or Accounting/i);
});
