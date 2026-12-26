import test from 'node:test';
import assert from 'node:assert/strict';

import {
    classifyPesapalRefundResponse,
    createRefundClaimIdempotencyKey,
    isRefundSubmitEnabled,
    sanitizePesapalMessage,
    validateRefundAmountRules
} from '../lib/event-ticket-refund-submit-policy.js';

test('provider submission requires all Preview, Accounting and policy gates', () => {
    assert.equal(isRefundSubmitEnabled({ VERCEL_ENV: 'preview' }), false);
    assert.equal(isRefundSubmitEnabled({
        VERCEL_ENV: 'production',
        EVENT_TICKET_REFUNDS_ENABLED: 'true',
        EVENT_TICKET_ACCOUNTING_READY: 'true',
        EVENT_TICKET_REFUNDS_POLICY_APPROVED: 'true'
    }), false);
    assert.equal(isRefundSubmitEnabled({
        VERCEL_ENV: 'preview',
        EVENT_TICKET_REFUNDS_ENABLED: 'true',
        EVENT_TICKET_ACCOUNTING_READY: 'true'
    }), false);
    assert.equal(isRefundSubmitEnabled({
        VERCEL_ENV: 'preview',
        EVENT_TICKET_REFUNDS_ENABLED: 'true',
        EVENT_TICKET_ACCOUNTING_READY: 'true',
        EVENT_TICKET_REFUNDS_POLICY_APPROVED: 'true'
    }), true);
});

test('minor-unit amount conversion preserves decimal precision and full card refunds', () => {
    const result = validateRefundAmountRules({
        originalAmount: '125.0000',
        requestedAmount: '12.34',
        currencyMinorUnitExponent: 2,
        providerRefundAmountRule: 'partial_or_full'
    });
    assert.equal(result.amount, 12.34);
    assert.equal(result.amountDecimal, '12.34');
    assert.equal(result.originalMinorUnits, 12500n);
    assert.equal(result.requestedMinorUnits, 1234n);
});

test('mobile-money tender requires the full original amount', () => {
    const result = validateRefundAmountRules({
        originalAmount: '50000.0000',
        requestedAmount: '50000',
        currencyMinorUnitExponent: 0,
        providerRefundAmountRule: 'full_only'
    });
    assert.equal(result.amount, 50000);
    assert.equal(result.amountDecimal, '50000');
    assert.throws(() => validateRefundAmountRules({
        originalAmount: '50000',
        requestedAmount: '49999',
        currencyMinorUnitExponent: 0,
        providerRefundAmountRule: 'full_only'
    }), { code: 'FULL_REFUND_REQUIRED' });
});

test('amount above original, zero, malformed and over-precision values are rejected', () => {
    assert.throws(() => validateRefundAmountRules({
        originalAmount: '125.00', requestedAmount: '125.01',
        currencyMinorUnitExponent: 2, providerRefundAmountRule: 'partial_or_full'
    }), { code: 'REFUND_EXCEEDS_ORIGINAL' });
    assert.throws(() => validateRefundAmountRules({
        originalAmount: '125.00', requestedAmount: '0',
        currencyMinorUnitExponent: 2, providerRefundAmountRule: 'partial_or_full'
    }), { code: 'INVALID_REFUND_AMOUNT' });
    assert.throws(() => validateRefundAmountRules({
        originalAmount: '1e3', requestedAmount: '1',
        currencyMinorUnitExponent: 2, providerRefundAmountRule: 'partial_or_full'
    }), { code: 'INVALID_REFUND_AMOUNT' });
    assert.throws(() => validateRefundAmountRules({
        originalAmount: '125.0001', requestedAmount: '125.00',
        currencyMinorUnitExponent: 2, providerRefundAmountRule: 'partial_or_full'
    }), { code: 'INVALID_REFUND_PRECISION' });
});

test('large numeric amounts are rejected when JSON numeric round-trip changes minor units', () => {
    assert.throws(() => validateRefundAmountRules({
        originalAmount: '90071992547409.91',
        requestedAmount: '90071992547409.91',
        currencyMinorUnitExponent: 2,
        providerRefundAmountRule: 'partial_or_full'
    }), { code: 'REFUND_AMOUNT_PRECISION_UNSAFE' });
});

test('unknown or absent tender rules fail closed', () => {
    assert.throws(() => validateRefundAmountRules({
        originalAmount: '100', requestedAmount: '100',
        currencyMinorUnitExponent: 0, providerRefundAmountRule: null
    }), { code: 'UNSUPPORTED_REFUND_TENDER' });
});

test('a refund claim idempotency key is stable, deterministic and UUID-shaped', () => {
    const requestId = '60000000-0000-4000-8000-000000000001';
    const a = createRefundClaimIdempotencyKey(requestId);
    const b = createRefundClaimIdempotencyKey(requestId.toUpperCase());
    assert.equal(a, b);
    assert.match(a, /^[0-9a-f]{8}-[0-9a-f]{4}-8[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/);
    assert.notEqual(a, createRefundClaimIdempotencyKey('60000000-0000-4000-8000-000000000002'));
    assert.throws(() => createRefundClaimIdempotencyKey('not-a-uuid'), { code: 'INVALID_REFUND_REQUEST_ID' });
});

test('Pesapal response semantics require body status and HTTP success', () => {
    assert.equal(classifyPesapalRefundResponse({ ok: true }, { status: '200' }), 'accepted');
    assert.equal(classifyPesapalRefundResponse({ ok: true }, { status: '500' }), 'rejected');
    assert.equal(classifyPesapalRefundResponse({ ok: false }, { status: '500' }), 'rejected');
    assert.equal(classifyPesapalRefundResponse({ ok: false }, { status: '200' }), 'unknown');
    assert.equal(classifyPesapalRefundResponse({ ok: true }, { status: 200 }), 'unknown');
    assert.equal(classifyPesapalRefundResponse({ ok: true }, null), 'unknown');
});

test('provider messages are bounded and strip control characters', () => {
    assert.equal(sanitizePesapalMessage(' Refund\naccepted\u0000 '), 'Refund accepted');
    assert.equal(sanitizePesapalMessage('x'.repeat(700)).length, 500);
});
