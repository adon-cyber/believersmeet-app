'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const root = path.resolve(__dirname, '..');
const migration = fs.readFileSync(
    path.join(root, 'supabase/migrations/20261218133417_platform_finance_ledger_foundation.sql'),
    'utf8'
);
const preflight = fs.readFileSync(
    path.join(root, 'tests/platform-finance-ledger-foundation.preflight.sql'),
    'utf8'
);
const runtime = fs.readFileSync(
    path.join(root, 'tests/platform-finance-ledger-foundation.runtime.sql'),
    'utf8'
);

const platformTables = [
    'platform_finance_currencies',
    'platform_finance_settings',
    'platform_finance_periods',
    'platform_finance_accounts',
    'platform_finance_exchange_rates',
    'platform_finance_source_events',
    'platform_finance_journals',
    'platform_finance_journal_lines',
    'platform_finance_audit_log'
];

test('foundation reuses the canonical ISO catalogue and seeds UGX only as enabled', () => {
    assert.match(migration, /REFERENCES public\.accounting_currency_catalog\(currency_code\)/i);
    assert.match(migration, /FROM public\.accounting_currency_catalog c/i);
    assert.match(migration, /c\.currency_code = 'UGX'/i);
    assert.match(migration, /INSERT INTO private\.platform_finance_settings[\s\S]*?'UGX'/i);
    assert.ok(migration.includes("    c.currency_code = 'UGX',"), 'UGX must be the only currency enabled in the bootstrap seed.');
    assert.ok(migration.includes("    CASE WHEN c.currency_code = 'UGX' THEN pg_catalog.clock_timestamp() END,"), 'UGX must receive the bootstrap enablement timestamp.');
    assert.match(migration, /Provisioned from the canonical ISO catalogue; awaiting explicit platform enablement/i);
    assert.match(runtime, /'USD' AND is_enabled IS FALSE/i);
    assert.match(runtime, /'KWD',1\.234,3/i);
    assert.match(runtime, /'JPY',500,0/i);
});

test('all platform ledger objects are private and client table access is explicitly denied', () => {
    for (const table of platformTables) {
        assert.match(
            migration,
            new RegExp('CREATE TABLE private\\.' + table + '\\s*\\(', 'i'),
            table + ' must be created in private schema'
        );
        assert.match(
            migration,
            new RegExp('ALTER TABLE private\\.' + table + ' ENABLE ROW LEVEL SECURITY', 'i'),
            table + ' must enable RLS'
        );
        assert.match(
            migration,
            new RegExp('ALTER TABLE private\\.' + table + ' FORCE ROW LEVEL SECURITY', 'i'),
            table + ' must force RLS'
        );
    }
    assert.doesNotMatch(migration, /CREATE TABLE public\.platform_finance_/i);
    assert.match(migration, /USING \(false\) WITH CHECK \(false\)/i);
    assert.match(migration, /REVOKE ALL ON TABLE[\s\S]*FROM PUBLIC, anon, authenticated/i);
    assert.match(migration, /TO service_role/i);
    assert.match(runtime, /has_table_privilege\('anon'/i);
    assert.match(runtime, /has_table_privilege\('authenticated'/i);
});

test('platform finance trigger functions use invoker security and an empty search_path', () => {
    assert.match(migration, /CREATE FUNCTION private\.platform_finance_audit_row\(\)[\s\S]*?SET search_path = ''/i);
    assert.match(migration, /REVOKE ALL ON FUNCTION private\.platform_finance_audit_row\(\) FROM PUBLIC, anon, authenticated, service_role/i);
    assert.doesNotMatch(
        migration,
        /CREATE FUNCTION private\.platform_finance_[\s\S]{0,500}?SECURITY DEFINER/i
    );
    assert.match(runtime, /p\.prosecdef IS TRUE/i);
    assert.match(runtime, /search_path=""/i);
});

test('currency snapshots and native/functional values have catalogue-driven precision', () => {
    assert.match(migration, /minor_unit_exponent_snapshot smallint NOT NULL/i);
    assert.match(migration, /transaction_amount = pg_catalog\.round\(transaction_amount, minor_unit_exponent_snapshot\)/i);
    assert.match(migration, /native_debit = pg_catalog\.round\(native_debit, transaction_minor_unit_exponent_snapshot\)/i);
    assert.match(migration, /functional_debit = pg_catalog\.round\(functional_debit, functional_minor_unit_exponent_snapshot\)/i);
    assert.match(migration, /functional_debit <> pg_catalog\.round\(NEW\.native_debit \* NEW\.conversion_rate_snapshot/i);
    assert.match(migration, /fx_rate_max_age_days IS NULL/i);
    assert.match(runtime, /Expected KWD precision constraint rejection/i);
    assert.match(runtime, /Expected ISO exponent snapshot rejection/i);
});

test('FX rates use explicit direction, approval and age checks', () => {
    assert.match(migration, /quote-currency units per one base-currency unit/i);
    assert.match(migration, /platform_finance_exchange_rate_rejection_recovery_trg/i);
    assert.match(migration, /next available revision number/i);
    assert.match(migration, /OLD\.status = 'superseded'[\s\S]*?NEW\.status = 'approved'/i);
    assert.match(migration, /v_rate\.base_currency_code <> NEW\.transaction_currency_code/i);
    assert.match(migration, /v_rate\.quote_currency_code <> v_journal\.functional_currency_code/i);
    assert.match(migration, /journal_date - v_rate\.effective_date > v_max_rate_age/i);
    assert.match(migration, /NEW\.approved_by IS DISTINCT FROM NEW\.created_by/i);
    assert.match(migration, /approved_by = created_by/i);
    assert.match(runtime, /sole Super Admin who created and submitted the FX rate confirms it/i);
    assert.doesNotMatch(runtime, /Expected FX rate self-approval rejection/i);
});

test('posting enforces the sole-admin lifecycle, open periods, balance, and immutable posted history', () => {
    assert.match(migration, /v_line_count < 2 OR v_debits <= 0 OR v_debits <> v_credits/i);
    assert.match(migration, /NEW\.approved_by IS DISTINCT FROM NEW\.created_by/i);
    assert.match(migration, /NEW\.posted_by IS DISTINCT FROM NEW\.created_by/i);
    assert.match(migration, /approved_by = created_by/i);
    assert.match(migration, /posted_by = created_by/i);
    assert.match(migration, /v_period\.status <> 'open'/i);
    assert.match(migration, /Posted and voided platform journals cannot be modified/i);
    assert.match(migration, /functional_currency_locked_at =/i);
    assert.match(runtime, /sole Super Admin who created and submitted the journal confirms it/i);
    assert.doesNotMatch(runtime, /Expected journal self-approval rejection/i);
    assert.match(runtime, /Expected posted journal immutability rejection/i);
    assert.match(runtime, /Expected functional currency immutability rejection/i);
});

test('period, FX, account, source-event and journal lifecycle controls remain immutable', () => {
    assert.match(migration, /cannot be closed while % journal\(s\) remain unfinished/i);
    assert.match(migration, /p\.period_id = NEW\.period_id[\s\S]*?FOR UPDATE/i);
    assert.match(migration, /platform_finance_exchange_rates_one_approved_revision_idx/i);
    assert.match(migration, /supersedes_rate_id IS DISTINCT FROM OLD\.supersedes_rate_id/i);
    assert.match(migration, /matching submitted replacement revision/i);
    assert.match(migration, /single-currency platform account requires an enabled platform currency/i);
    assert.match(migration, /NEW\.verified_by IS NULL/i);
    assert.match(migration, /journal submission metadata is immutable/i);
    assert.match(migration, /journal approval metadata is immutable/i);
    assert.match(migration, /Platform journal description cannot be modified after submission/i);
    assert.match(migration, /OLD\.status = 'approved' AND NEW\.status IN \('posted','voided'\)/i);
    assert.match(migration, /WHERE j\.journal_id = OLD\.journal_id[\s\S]*?FOR UPDATE/i);
    assert.match(migration, /NEW\.journal_id IS DISTINCT FROM OLD\.journal_id[\s\S]*?parent journal is immutable/i);
    assert.match(migration, /ORDER BY a\.account_id[\s\S]*?FOR SHARE OF a/i);
    assert.match(migration, /ORDER BY c\.currency_code[\s\S]*?FOR SHARE OF c/i);
    assert.match(migration, /ORDER BY r\.rate_id[\s\S]*?FOR SHARE OF r/i);
    assert.match(migration, /app\.platform_finance_actor_user_id/i);
    assert.match(runtime, /Expected approved journal description immutability rejection/i);
    assert.match(runtime, /Expected approved-to-submitted transition rejection/i);
    assert.match(runtime, /Expected period close to reject unfinished journals/i);
    assert.match(runtime, /Expected FX revision lineage immutability rejection/i);
    assert.match(runtime, /Expected journal-line parent identity rejection/i);
    assert.match(runtime, /Rejecting a replacement FX rate did not restore/i);
    assert.match(runtime, /Rejected first attempt/i);
    assert.match(runtime, /explicit server actor context/i);
    assert.match(runtime, /Expected verified source-event actor rejection/i);
});

const concurrency = fs.readFileSync(
    path.join(__dirname, 'platform-finance-ledger-foundation.concurrent.sh'),
    'utf8'
);

test('posting dependency locks are exercised with two concurrent PostgreSQL sessions', () => {
    assert.match(concurrency, /FOR UPDATE/);
    assert.match(concurrency, /pg_catalog\.pg_sleep\(2\)/);
    assert.match(concurrency, /inactive or non-postable account/);
    assert.match(concurrency, /status='approved'/);
    assert.match(concurrency, /posting_status/);
});

test('platform journals never write subscription receipts into church accounting', () => {
    assert.doesNotMatch(migration, /INSERT INTO public\.transactions/i);
    assert.doesNotMatch(migration, /INSERT INTO public\.accounting_journals/i);
    assert.match(migration, /customer_church_id uuid/i);
    assert.match(migration, /Customer church\/invoice\/payment IDs are traceability references only/i);
});

test('isolated PostgreSQL fixture supplies catalogue contract and rolls back all test records', () => {
    assert.match(preflight, /CREATE ROLE service_role NOLOGIN BYPASSRLS/i);
    assert.match(preflight, /CREATE TABLE public\.accounting_currency_catalog/i);
    assert.match(preflight, /'KWD','414','Kuwaiti Dinar',3/i);
    assert.match(runtime, /^BEGIN;/m);
    assert.match(runtime, /^ROLLBACK;/m);
    assert.match(runtime, /Platform finance ledger PostgreSQL 17 runtime fixture passed/i);
    assert.match(migration, /^BEGIN;/m);
    assert.match(migration, /^COMMIT;/m);
});
