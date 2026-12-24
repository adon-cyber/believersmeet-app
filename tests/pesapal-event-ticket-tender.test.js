import test from 'node:test';
import assert from 'node:assert/strict';

import {
    classifyPesapalTender,
    PESAPAL_TENDER_CLASSIFIER_VERSION
} from '../lib/pesapal-event-ticket-tender.js';

test('classifier version is explicit and stable', () => {
    assert.equal(PESAPAL_TENDER_CLASSIFIER_VERSION, 1);
});

test('documented Visa method is classified as card with the provider card-refund rule', () => {
    const result = classifyPesapalTender('Visa');
    assert.deepEqual(result, {
        classifierVersion: 1,
        tenderType: 'card',
        providerRefundAmountRule: 'partial_or_full',
        requiresManualReview: false,
        reason: 'recognized_card_method'
    });
});

test('recognized card-brand aliases are normalized conservatively', () => {
    for (const method of ['VISA', ' Mastercard ', 'AMEX', 'American Express']) {
        const result = classifyPesapalTender(method);
        assert.equal(result.tenderType, 'card', method);
        assert.equal(result.providerRefundAmountRule, 'partial_or_full', method);
        assert.equal(result.requiresManualReview, false, method);
    }
});

test('recognized mobile-money aliases are full-refund-only', () => {
    for (const method of ['MPESA', 'M-PESA', 'M PESA', 'Airtel Money', 'MTN MoMo', 'Tigo Pesa']) {
        const result = classifyPesapalTender(method);
        assert.equal(result.tenderType, 'mobile_money', method);
        assert.equal(result.providerRefundAmountRule, 'full_only', method);
        assert.equal(result.requiresManualReview, false, method);
    }
});

test('unknown provider values fail closed to manual review and expose no refund amount rule', () => {
    for (const method of ['M-Pesa Wallet', 'Mobile Money', 'VISA DEBIT', 'Bank Transfer', 'Cheque']) {
        const result = classifyPesapalTender(method);
        assert.equal(result.tenderType, null, method);
        assert.equal(result.providerRefundAmountRule, null, method);
        assert.equal(result.requiresManualReview, true, method);
        assert.equal(result.reason, 'unrecognized_provider_method', method);
        assert.equal(Object.hasOwn(result, 'providerPaymentMethod'), false);
    }
});

test('missing, empty and non-string tender values fail closed', () => {
    for (const method of [undefined, null, '', '   ', 42, {}, []]) {
        const result = classifyPesapalTender(method);
        assert.equal(result.tenderType, null);
        assert.equal(result.providerRefundAmountRule, null);
        assert.equal(result.requiresManualReview, true);
        assert.equal(result.reason, 'missing_provider_method');
    }
});

test('overlong and control-character tender values fail closed as invalid', () => {
    for (const method of ['VISA'.padEnd(81, 'X'), 'Visa' + String.fromCharCode(0)]) {
        const result = classifyPesapalTender(method);
        assert.equal(result.tenderType, null);
        assert.equal(result.providerRefundAmountRule, null);
        assert.equal(result.requiresManualReview, true);
        assert.equal(result.reason, 'invalid_provider_method');
    }
});

test('unicode compatibility and whitespace normalization do not broaden the allowlist', () => {
    assert.equal(classifyPesapalTender('  Visa  ').tenderType, 'card');
    assert.equal(classifyPesapalTender('Ｍａｓｔｅｒｃａｒｄ').tenderType, 'card');
    assert.equal(classifyPesapalTender('Unknown' + String.fromCharCode(10) + 'Tender').tenderType, null);
});
