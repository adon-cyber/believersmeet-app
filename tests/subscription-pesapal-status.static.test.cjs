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

test('both subscription verification entry points share the same status classifier', () => {
    const verify = read('api/subscription-verify.js');
    const ipn = read('api/pesapal-subscription-ipn.js');
    const sql = read('supabase/migrations/20261219132512_church_subscription_checkout_and_renewal.sql');

    assert.match(verify, /mapPesapalSubscriptionStatus\(payment\)/);
    assert.match(ipn, /mapPesapalSubscriptionStatus\(payment\)/);
    assert.doesNotMatch(verify, /function mapStatus\(/);
    assert.doesNotMatch(ipn, /function mapStatus\(/);
    assert.match(sql, /IF v_status IN \('INVALID', 'REVERSED'\) THEN/);
    assert.match(sql, /state = 'review'/);
});
