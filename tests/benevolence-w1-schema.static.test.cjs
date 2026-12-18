'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const root = path.resolve(__dirname, '..');
const read = relative => fs.readFileSync(path.join(root, relative), 'utf8');
const candidate = read('tests/fixtures/benevolence-w1-schema-candidate.sql');
const runtime = read('tests/benevolence-w1-schema.runtime.sql');

test('W1 candidate is a test fixture, not a deployable Supabase migration', () => {
    assert.ok(fs.existsSync(path.join(root, 'tests/fixtures/benevolence-w1-schema-candidate.sql')));
    assert.match(candidate, /TEST-ONLY Benevolence W1 schema candidate/i);
    assert.match(candidate, /NOT a Supabase migration/i);
    assert.doesNotMatch(candidate, /^(?:BEGIN|COMMIT);/m);
    assert.doesNotMatch(candidate, /CREATE TABLE\s+(?:public|auth)\./i);
    assert.doesNotMatch(candidate, /ALTER TABLE\s+public\./i);
    assert.doesNotMatch(candidate, /INSERT INTO\s+public\./i);
});

test('W1 keeps the five Benevolence responsibilities in the private schema', () => {
    const expected = [
        'benevolence_cases',
        'benevolence_case_private_details',
        'benevolence_consent_snapshots',
        'benevolence_assignments',
        'benevolence_case_events'
    ];

    for (const table of expected) {
        assert.match(candidate, new RegExp('CREATE TABLE private\\.' + table + '\\b', 'i'));
        assert.match(candidate, new RegExp('ALTER TABLE private\\.' + table + ' ENABLE ROW LEVEL SECURITY', 'i'));
        assert.match(candidate, new RegExp('ALTER TABLE private\\.' + table + ' FORCE ROW LEVEL SECURITY', 'i'));
    }

    assert.match(candidate, /FOREIGN KEY \(church_id, case_id\)[\s\S]*REFERENCES private\.benevolence_cases\(church_id, id\)/i);
    assert.match(candidate, /Sensitive explanation is physically separated/i);
    assert.match(candidate, /Metadata-only lifecycle evidence/i);
});

test('W1 exposes no table, schema or API access and defines no client RLS policy', () => {
    assert.match(candidate, /REVOKE ALL ON TABLE[\s\S]*FROM PUBLIC, anon, authenticated, service_role/i);
    assert.doesNotMatch(candidate, /CREATE POLICY/i);
    assert.doesNotMatch(candidate, /GRANT\s+(?:SELECT|INSERT|UPDATE|DELETE|ALL|EXECUTE)/i);
    assert.doesNotMatch(candidate, /CREATE OR REPLACE FUNCTION public\./i);
    assert.match(candidate, /REVOKE ALL ON FUNCTION private\.benevolence_assert_case_scope\(\)[\s\S]*FROM PUBLIC, anon, authenticated, service_role/i);
    assert.match(candidate, /REVOKE ALL ON FUNCTION private\.benevolence_assert_assignment_scope\(\)[\s\S]*FROM PUBLIC, anon, authenticated, service_role/i);
    assert.match(candidate, /REVOKE ALL ON FUNCTION private\.benevolence_reject_immutable_change\(\)[\s\S]*FROM PUBLIC, anon, authenticated, service_role/i);
});

test('security-definer scope checks pin search_path and derive membership from current source tables', () => {
    for (const name of ['benevolence_assert_case_scope', 'benevolence_assert_assignment_scope']) {
        const expression = new RegExp(
            'CREATE FUNCTION private\\.' + name +
            '[\\s\\S]*?SECURITY DEFINER[\\s\\S]*?SET search_path = \'\'[\\s\\S]*?\\$function\\$;',
            'i'
        );
        assert.match(candidate, expression, name + ' must be SECURITY DEFINER with an empty search_path');
    }

    assert.match(candidate, /v_profile_church_id IS DISTINCT FROM NEW\.church_id/);
    assert.match(candidate, /v_profile_status IS DISTINCT FROM 'active'/);
    assert.match(candidate, /p\.status = 'active'/);
    assert.match(candidate, /v_profile_blocked IS TRUE/);
    assert.match(candidate, /COALESCE\(p\.is_blocked, false\) IS FALSE/);
    assert.match(candidate, /v_church_status IS DISTINCT FROM 'approved'/);
    assert.match(candidate, /An assignment target is immutable; create a new assignment record/);
    assert.match(candidate, /Assignee must be active, unblocked and belong to the case church/);
    assert.match(candidate, /Assigning actor must be active, unblocked and belong to the case church/);
});

test('consent and lifecycle evidence are immutable except profile-reference anonymization', () => {
    assert.match(candidate, /BEFORE UPDATE OR DELETE ON private\.benevolence_consent_snapshots/i);
    assert.match(candidate, /BEFORE UPDATE OR DELETE ON private\.benevolence_case_events/i);
    assert.match(candidate, /OLD\.accepted_by_profile_id IS NOT NULL[\s\S]*NEW\.accepted_by_profile_id IS NULL/i);
    assert.match(candidate, /OLD\.actor_profile_id IS NOT NULL[\s\S]*NEW\.actor_profile_id IS NULL/i);
    assert.match(candidate, /Benevolence consent and event evidence is append-only/i);
});

test('W1 does not create approval, payout, accounting, storage or retention infrastructure', () => {
    assert.doesNotMatch(candidate, /accounting_source_events|accounting_create_journal|public\.transactions/i);
    assert.doesNotMatch(candidate, /CREATE TABLE private\.benevolence_(?:approvals|disbursements|payouts|attachments|retention)/i);
    assert.doesNotMatch(candidate, /CREATE POLICY|CREATE TRIGGER[^;]*retention/i);
    assert.match(candidate, /No intake RPC, role catalogue, public API grant, approval, payout, Accounting/i);
});

test('PostgreSQL 17 runtime fixture exercises cross-church denial, immutability and RLS', () => {
    for (const phrase of [
        'foreign-church requester',
        'inactive requester',
        'blocked requester',
        'unapproved church',
        'cross-church assignment',
        'cross-church case detail',
        'case church transfer',
        'assignment target mutation',
        'inactive same-church assignee',
        'blocked same-church assignee',
        'inactive assigning actor',
        'foreign-church assignee',
        'foreign-church assigning actor',
        'consent snapshot mutation',
        'lifecycle event deletion',
        'duplicate active assignment',
        'Requester profile deletion did not anonymize',
        'Deleted assignment profiles were not anonymized',
        'FORCE RLS without a policy exposed Benevolence cases',
        'Expected RLS to reject direct insert'
    ]) {
        assert.ok(runtime.includes(phrase), 'runtime fixture is missing: ' + phrase);
    }
    assert.match(runtime, /postgres:17|PostgreSQL 17/i);
    assert.match(runtime, /\\ir fixtures\/benevolence-w1-schema-candidate\.sql/);
    assert.match(runtime, /ROLLBACK;/);
});
