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
