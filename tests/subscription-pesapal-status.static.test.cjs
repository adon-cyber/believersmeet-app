'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const root = path.resolve(__dirname, '..');
const read = file => fs.readFileSync(path.join(root, file), 'utf8');

test('Pesapal subscription status code 0 takes precedence and remains INVALID for review', async () => {
    const { mapPesapalSubscriptionStatus: classify } =
        await import('../lib/pesapal-subscription-status.js');

    assert.equal(classify({ status_code: 0, payment_status_description: '' }), 'INVALID');
    assert.equal(classify({ status_code: '0', payment_status_description: 'PENDING' }), 'INVALID');
    assert.equal(classify({ status_code: 0, payment_status_description: 'COMPLETED' }), 'INVALID');
    assert.equal(classify({ payment_status_description: 'INVALID' }), 'INVALID');
});

test('ordinary subscription payment states retain their existing meanings', async () => {
    const { mapPesapalSubscriptionStatus: classify } =
        await import('../lib/pesapal-subscription-status.js');

    assert.equal(classify({ payment_status_description: '' }), 'PENDING');
    assert.equal(classify({ payment_status_description: 'PENDING' }), 'PENDING');
    assert.equal(classify({ payment_status_description: 'PROCESSING' }), 'PENDING');
    assert.equal(classify({ payment_status_description: 'COMPLETED', status_code: 1 }), 'COMPLETED');
    assert.equal(classify({ payment_status_description: 'FAILED', status_code: 2 }), 'FAILED');
    assert.equal(classify({ payment_status_description: 'REVERSED', status_code: 3 }), 'REVERSED');
    assert.equal(classify({ payment_status_description: 'UNKNOWN', status_code: 7 }), null);
});

test('both subscription entry points pass INVALID to the existing review settlement without requiring amount or currency', () => {
    const verify = read('api/subscription-verify.js');
    const ipn = read('api/pesapal-subscription-ipn.js');
    const sql = read('supabase/migrations/20261219132512_church_subscription_checkout_and_renewal.sql');
    const runtime = read('tests/subscription-checkout.runtime.sql');

    assert.match(verify, /mapPesapalSubscriptionStatus\(payment\)/);
    assert.match(ipn, /mapPesapalSubscriptionStatus\(payment\)/);
    assert.doesNotMatch(verify, /function mapStatus\(/);
    assert.doesNotMatch(ipn, /function mapStatus\(/);

    assert.match(verify, /const hasTerminalPaymentAmounts = status === 'COMPLETED' \|\| status === 'FAILED'/);
    assert.match(ipn, /const hasTerminalPaymentAmounts = status === 'COMPLETED' \|\| status === 'FAILED'/);
    assert.match(verify, /p_amount: hasTerminalPaymentAmounts \? Number\(payment\.amount\) : null/);
    assert.match(ipn, /p_amount: hasTerminalPaymentAmounts \? Number\(payment\.amount\) : null/);
    assert.match(verify, /p_currency: hasTerminalPaymentAmounts \? String\(payment\.currency \|\| ''\)\.toUpperCase\(\) : null/);
    assert.match(ipn, /p_currency: hasTerminalPaymentAmounts \? String\(payment\.currency \|\| ''\)\.toUpperCase\(\) : null/);

    assert.match(sql, /IF v_status IN \('INVALID', 'REVERSED'\) THEN/);
    assert.match(sql, /state = 'review'/);
    assert.ok(runtime.includes('INVALID provider response must enter the manual-review state without amount/currency'));
    assert.ok(runtime.includes("'TRACK-MONTHLY-INVALID-0002','INVALID',NULL,NULL,NULL"));
    assert.ok(runtime.includes('INVALID provider response must not change subscription access or dates'));
    assert.ok(runtime.includes('subscription_payment_review'));
});
