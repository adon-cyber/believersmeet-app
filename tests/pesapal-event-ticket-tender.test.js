import test from 'node:test';
import assert from 'node:assert/strict';

import {
    classifyPesapalTender,
    PESAPAL_TENDER_CLASSIFIER_VERSION
} from '../lib/pesapal-event-ticket-tender.js';

test('classifier version is explicit and stable', () => {
    assert.equal(PESAPAL_TENDER_CLASSIFIER_VERSION, 1);
});

test('card aliases classify with the provider card rule', () => {
    for (const method of ['VISA', ' Mastercard ', 'AMEX', 'American Express']) {
        const result = classifyPesapalTender(method);
        assert.equal(result.tenderType, 'card', method);
        assert.equal(result.providerRefundAmountRule, 'partial_or_full', method);
        assert.equal(result.requiresManualReview, false, method);
    }
});

test('known mobile-money aliases are full-refund-only', () => {
    for (const method of ['MPESA', 'M-PESA', 'M PESA', 'Airtel Money', 'MTN MoMo', 'Tigo Pesa', 'HaloPesa']) {
        const result = classifyPesapalTender(method);
        assert.equal(result.tenderType, 'mobile_money', method);
        assert.equal(result.providerRefundAmountRule, 'full_only', method);
        assert.equal(result.requiresManualReview, false, method);
    }
});

test('unknown provider values fail closed to manual review', () => {
    for (const method of ['M-Pesa Wallet', 'Mobile Money', 'VISA DEBIT', 'Bank Transfer', 'Cheque']) {
        const result = classifyPesapalTender(method);
        assert.equal(result.tenderType, null, method);
        assert.equal(result.providerRefundAmountRule, null, method);
        assert.equal(result.requiresManualReview, true, method);
    }
});

test('missing, invalid and control-character values fail closed', () => {
    for (const method of [undefined, null, '', '   ', 42, {}, [], 'VISA'.padEnd(81, 'X'), 'Visa\nWallet']) {
        const result = classifyPesapalTender(method);
        assert.equal(result.tenderType, null);
        assert.equal(result.providerRefundAmountRule, null);
        assert.equal(result.requiresManualReview, true);
    }
});

test('unicode compatibility and whitespace normalization do not broaden the allowlist', () => {
    assert.equal(classifyPesapalTender('  Visa  ').tenderType, 'card');
    assert.equal(classifyPesapalTender('Ｍａｓｔｅｒｃａｒｄ').tenderType, 'card');
    assert.equal(classifyPesapalTender('Unknown\nTender').tenderType, null);
});
