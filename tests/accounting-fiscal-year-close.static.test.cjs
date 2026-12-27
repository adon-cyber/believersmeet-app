const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const root = path.resolve(__dirname, '..');
const migration = fs.readFileSync(
    path.join(root, 'supabase/migrations/20261211142153_accounting_reconciliation_fiscal_close_and_event_ticket_workflows.sql'),
    'utf8'
);
const runtime = fs.readFileSync(
    path.join(root, 'supabase/tests/accounting_reconciliation_v2_behavior.sql'),
    'utf8'
);

function functionBody(name) {
    const start = migration.indexOf('CREATE OR REPLACE FUNCTION public.' + name + '(');
    assert.notEqual(start, -1, 'Missing SQL function ' + name);
    const bodyStart = migration.indexOf('$function$', start);
    const bodyEnd = migration.indexOf('$function$', bodyStart + '$function$'.length);
    assert.notEqual(bodyStart, -1);
    assert.notEqual(bodyEnd, -1);
    return migration.slice(bodyStart, bodyEnd);
}

test('fiscal-year preparation requires a fully elapsed year and the exact 12-month close sequence', () => {
    const body = functionBody('accounting_prepare_fiscal_year_close');
    assert.match(body, /v_end\s*>=\s*v_local_today/i);
    assert.match(body, /generate_series\(0,\s*11\)/i);
    assert.match(body, /v_month_count\s*<>\s*12/i);
    assert.match(body, /first 11 closed and the final month open/i);
    assert.match(body, /accounting_assert_period_close_ready|accounting_reconciliation_accounts/i);
});

test('fiscal-year finalization requires an independent actor and closes the run and final period atomically', () => {
    const body = functionBody('accounting_finalize_fiscal_year_close');
    assert.match(body, /v_run\.prepared_by\s*=\s*v_actor/i);
    assert.match(body, /accounting_assert_period_close_ready/i);
    assert.match(body, /SET status\s*=\s*'closed'/i);
    assert.match(body, /closed_by\s*=\s*v_actor/i);
    assert.match(body, /fiscal_year_closed/);
    assert.match(body, /accounting_period_closed/);
});

test('runtime fixture exercises monthly closing, bypass denial, maker-checker finalization and audit postconditions', () => {
    assert.match(runtime, /accounting_close_period\(/);
    assert.match(runtime, /accounting_prepare_fiscal_year_close\(/);
    assert.match(runtime, /Prepared fiscal-year final period was closed outside the fiscal-year workflow/i);
    assert.match(runtime, /Fiscal-year preparer unexpectedly finalized their own close/i);
    assert.match(runtime, /accounting_finalize_fiscal_year_close\(/);
    assert.match(runtime, /A closed fiscal year was finalized a second time/i);
    assert.match(runtime, /fiscal_year_closed/);
});
