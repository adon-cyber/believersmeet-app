const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const read = (relative) => fs.readFileSync(path.join(process.cwd(), relative), 'utf8');

const churchCurrencies = read('supabase/migrations/20261129184000_restore_accounting_church_currencies.sql');
const exchangeRates = read('supabase/migrations/20261129185000_restore_accounting_exchange_rates.sql');
const rateSelector = read('supabase/migrations/20261129186000_restore_approved_exchange_rate_selector.sql');
const ticketAccounting = read('supabase/migrations/20261129190000_event_ticket_deferred_revenue_accounting.sql');
const support = read('supabase/migrations/20261209091853_accounting_recovered_support_foundation.sql');
const ticketPrecision = read('supabase/migrations/20261130100000_event_ticket_multicurrency_foundation.sql');
const native = read('supabase/migrations/20261209091854_accounting_native_multicurrency_foundation.sql');

test('currency and exchange-rate dependencies are restored before ticket Accounting Tranche 2C', () => {
    assert.match(churchCurrencies, /CREATE TABLE public\.accounting_church_currencies\s*\(/);
    assert.match(exchangeRates, /CREATE TABLE public\.accounting_exchange_rates\s*\(/);
    assert.match(rateSelector, /CREATE FUNCTION public\.accounting_select_approved_exchange_rate\s*\(/);
    assert.match(ticketAccounting, /to_regclass\('public\.accounting_exchange_rates'\)/);

    assert.doesNotMatch(churchCurrencies, /CREATE TABLE public\.accounting_exchange_rates/);
    assert.doesNotMatch(exchangeRates, /CREATE TABLE public\.accounting_church_currencies/);
});

test('ticket Tranche 2C remains the sole creator of its three event-ticket Accounting tables', () => {
    for (const table of [
        'accounting_event_ticket_mappings',
        'accounting_event_ticket_mapping_audit',
        'accounting_event_ticket_accounting_snapshots'
    ]) {
        assert.match(ticketAccounting, new RegExp('CREATE TABLE public\\.' + table + '\\s*\\('));
        assert.doesNotMatch(support, new RegExp('^CREATE TABLE public\\.' + table + '\\s*\\(', 'm'));
        assert.match(support, new RegExp("to_regclass\\('public\\." + table + "'\\) IS NULL"));
    }
});

test('Tranche 3A is the single owner of event-ticket ISO precision snapshots and trigger', () => {
    assert.match(ticketPrecision, /ADD COLUMN IF NOT EXISTS currency_minor_unit_exponent smallint/);
    assert.match(ticketPrecision, /ADD COLUMN IF NOT EXISTS source_currency_minor_unit_exponent smallint/);
    assert.match(ticketPrecision, /CREATE OR REPLACE FUNCTION public\.accounting_event_ticket_snapshot_currency_precision_guard/);
    assert.match(ticketPrecision, /CREATE TRIGGER accounting_event_ticket_snapshot_currency_precision_guard_trg/);
    assert.match(ticketPrecision, /source_amount = pg_catalog\.round\(/);
    assert.doesNotMatch(support, /source_currency_minor_unit_exponent smallint/);
    assert.doesNotMatch(support, /accounting_event_ticket_snapshot_currency_precision_guard/);
    assert.doesNotMatch(support, /accounting_event_ticket_snapshots_source_amount_chk/);
    assert.doesNotMatch(support, /accounting_event_ticket_snapshots_source_currency_chk/);
});

test('support recovery does not recreate immutable ticket audit/snapshot triggers already created by Tranche 2C', () => {
    assert.doesNotMatch(support, /CREATE TRIGGER accounting_event_ticket_snapshots_immutable_trg/);
    assert.doesNotMatch(support, /CREATE TRIGGER accounting_event_ticket_snapshots_no_truncate_trg/);
    assert.doesNotMatch(support, /CREATE TRIGGER accounting_event_ticket_mapping_audit_immutable_trg/);
    assert.doesNotMatch(support, /CREATE TRIGGER accounting_event_ticket_mapping_audit_no_truncate_trg/);
});

test('recovered support constraints are safe to run after Tranche 2C has already created some keys', () => {
    assert.match(support, /IF NOT EXISTS \(SELECT 1 FROM pg_catalog\.pg_constraint WHERE conrelid='public\./);
    assert.match(support, /accounting_event_ticket_accounting_snapshots_pkey/);
    assert.match(support, /accounting_event_ticket_mapping_audit_pkey/);
    assert.match(support, /accounting_event_ticket_mappings_pkey/);
});

test('native FX migration extends rather than recreates earlier currency and exchange-rate foundations', () => {
    assert.doesNotMatch(native, /^CREATE TABLE public\.accounting_church_currencies\s*\(/m);
    assert.doesNotMatch(native, /^CREATE TABLE public\.accounting_exchange_rates\s*\(/m);
    assert.match(native, /to_regclass\('public\.accounting_church_currencies'\) IS NULL/);
    assert.match(native, /to_regclass\('public\.accounting_exchange_rates'\) IS NULL/);
    assert.match(native, /CREATE TABLE public\.accounting_fx_account_config\s*\(/);
    assert.match(native, /CREATE TABLE public\.accounting_fx_account_fund_positions\s*\(/);
    assert.match(native, /CREATE TABLE public\.accounting_fx_valuation_runs\s*\(/);
    assert.match(native, /CREATE TABLE public\.accounting_fx_valuation_items\s*\(/);
});

test('native FX migration reuses the event-ticket source_type constraint instead of dropping its old name', () => {
    assert.doesNotMatch(native, /DROP CONSTRAINT accounting_journals_source_type_chk/);
    assert.doesNotMatch(native, /ADD CONSTRAINT "accounting_journals_event_ticket_source_type_chk"/);
    assert.match(native, /accounting_journals_event_ticket_source_type_chk/);
    assert.match(native, /journal_source_type_preflight/);
    for (const sourceType of [
        'manual', 'pesapal_payment', 'pesapal_reversal', 'manual_reversal',
        'fx_valuation', 'event_ticket_payment', 'event_ticket_revenue'
    ]) {
        assert.ok(native.includes("%" + sourceType + "%"), 'Missing source_type assertion for ' + sourceType);
    }
});

test('native FX migration does not recreate Tranche 2C ticket receipt trigger or snapshot exchange-rate FK', () => {
    assert.doesNotMatch(native, /CREATE TRIGGER accounting_event_ticket_receipt_posted_trg/);
    assert.doesNotMatch(native, /ADD CONSTRAINT accounting_event_ticket_snapshots_exchange_rate_fk/);
    assert.match(native, /CREATE OR REPLACE FUNCTION public\.accounting_event_ticket_receipt_posted_trigger/);
});
