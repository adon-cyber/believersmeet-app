const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const root = path.resolve(__dirname, '..');
const multicurrency = fs.readFileSync(
    path.join(root, 'supabase/migrations/20261209091854_accounting_native_multicurrency_foundation.sql'),
    'utf8'
);
const journals = fs.readFileSync(
    path.join(root, 'supabase/migrations/20261209091856_accounting_native_journal_and_fx_workflows.sql'),
    'utf8'
);
const runtime = fs.readFileSync(
    path.join(root, 'supabase/tests/accounting_reconciliation_v2_behavior.sql'),
    'utf8'
);

function functionBody(source, name) {
    const start = source.indexOf('CREATE OR REPLACE FUNCTION public.' + name + '(');
    assert.notEqual(start, -1, 'Missing SQL function ' + name);
    const bodyStart = source.indexOf('$function$', start);
    const bodyEnd = source.indexOf('$function$', bodyStart + '$function$'.length);
    assert.notEqual(bodyStart, -1);
    assert.notEqual(bodyEnd, -1);
    return source.slice(bodyStart, bodyEnd);
}

test('FX valuation preparation fails closed while native multicurrency is disabled', () => {
    const body = functionBody(journals, 'accounting_prepare_fx_valuation');
    assert.match(body, /native_multicurrency_journals_enabled/);
    assert.match(body, /v_multicurrency_enabled\s+IS\s+NOT\s+TRUE/i);
    assert.match(body, /New FX valuation preparation is disabled until the church native multicurrency feature gate is enabled/);
});

test('exchange-rate approval rejects the creator and records an independent approver', () => {
    const body = functionBody(multicurrency, 'accounting_approve_exchange_rate');
    assert.match(body, /v_rate\.created_by\s*=\s*v_actor/i);
    assert.match(body, /The creator cannot approve their own exchange rate/i);
    assert.match(body, /exchange_rate_approved/);
    assert.match(body, /approved_by/);
});

test('runtime fixture proves FX rate self-approval denial and disabled valuation gate behavior', () => {
    assert.match(runtime, /Exchange-rate creator unexpectedly approved their own rate/i);
    assert.match(runtime, /Denied self-approval changed the FX exchange-rate state/i);
    assert.match(runtime, /Independent Financial Approver did not approve and audit the FX rate correctly/i);
    assert.match(runtime, /FX valuation preparation did not fail closed on the disabled native multicurrency gate/i);
    assert.match(runtime, /FX runtime test unexpectedly enabled the church native multicurrency feature gate/i);
    assert.match(runtime, /Disabled FX feature gate created a valuation run unexpectedly/i);
});


test('foreign-currency journal lines require the release gate and use an approved effective spot rate', () => {
    const body = functionBody(journals, 'accounting_replace_journal_lines');
    assert.match(body, /v_multicurrency_enabled\s+IS\s+NOT\s+TRUE/i);
    assert.match(body, /accounting_select_approved_exchange_rate/);
    assert.match(body, /'spot'/);
    assert.match(body, /foreign_inflow_spot/);
    assert.match(body, /v_native_debit\s*\*\s*v_spot_rate/i);
});

test('FX valuation calculation snapshots current positions and approved closing rates', () => {
    const body = functionBody(journals, 'accounting_calculate_fx_valuation');
    assert.match(body, /p\.native_balance/);
    assert.match(body, /accounting_fx_account_config/);
    assert.match(body, /accounting_select_approved_exchange_rate/);
    assert.match(body, /'closing'/);
    assert.match(body, /target_functional_amount/);
    assert.match(body, /adjustment_amount/);
    assert.match(body, /position_version_snapshot/);
});

test('only independently approved FX valuation runs can generate revaluation journals', () => {
    const body = functionBody(journals, 'accounting_create_fx_valuation_journal');
    assert.match(body, /v_run\.status\s*<>\s*'approved'/i);
    assert.match(body, /v_run\.approved_by\s*=\s*v_run\.prepared_by/i);
    assert.match(body, /generated_journal_id/);
    assert.match(body, /fx_revaluation/);
});

test('runtime fixture executes the complete disposable FX valuation and posting lifecycle', () => {
    assert.match(runtime, /accounting_configure_monetary_account/);
    assert.match(runtime, /accounting_upsert_fx_account_config/);
    assert.match(runtime, /'spot'[\s\S]*?3600\.000000000000/);
    assert.match(runtime, /accounting_update_draft_journal/);
    assert.match(runtime, /accounting_submit_journal/);
    assert.match(runtime, /accounting_approve_journal/);
    assert.match(runtime, /accounting_post_journal/);
    assert.match(runtime, /accounting_prepare_fx_valuation/);
    assert.match(runtime, /accounting_calculate_fx_valuation/);
    assert.match(runtime, /accounting_submit_fx_valuation/);
    assert.match(runtime, /accounting_approve_fx_valuation/);
    assert.match(runtime, /accounting_create_fx_valuation_journal/);
    assert.match(runtime, /FX valuation did not complete independent approval, journal posting/i);
    assert.match(runtime, /native_multicurrency_journals_enabled=TRUE/i);
});
