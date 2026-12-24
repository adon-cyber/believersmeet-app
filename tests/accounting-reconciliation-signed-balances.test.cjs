const test = require('node:test');
const assert = require('node:assert/strict');

global.window = {};
require('../js/accounting-reconciliation-csv.js');
const csv = global.window.BelieversMeetReconciliationCsv;

function parseAmount(value, label, currency, allowZero) {
    const normalized = String(value).trim();
    const precision = currency === 'UGX' ? 0 : 2;
    const fractionLength = (normalized.split('.')[1] || '').length;
    if (!/^\d+(?:\.\d+)?$/.test(normalized) || fractionLength > precision) {
        throw new Error(label + ' must use valid ' + currency + ' precision.');
    }
    const amount = Number(normalized);
    if (!Number.isFinite(amount) || amount < 0 || (!allowZero && amount === 0)) {
        throw new Error(label + ' must be a valid positive amount.');
    }
    return amount;
}

function parseSignedAmount(value, label, currency, allowZero) {
    const normalized = String(value).trim();
    const negative = normalized.startsWith('-');
    const positive = normalized.startsWith('+');
    const unsigned = negative || positive ? normalized.slice(1) : normalized;
    const amount = parseAmount(unsigned, label, currency, allowZero);
    return negative ? -amount : amount;
}

const header = 'transaction_date,direction,description,amount,running_balance';

test('accepts negative bank running balances while transaction amounts remain positive', () => {
    const source = header + '\n2026-01-03,debit,Overdraft fee,25,"-1,250"';
    const lines = csv.parseStatementCsv(source, 'UGX', parseAmount, parseSignedAmount);
    assert.equal(lines.length, 1);
    assert.equal(lines[0].amount, 25);
    assert.equal(lines[0].running_balance, -1250);
});

test('accepts positive signed balances and preserves native-currency decimal precision', () => {
    const source = header + '\n2026-01-03,credit,Deposit,10.25,1.25';
    const lines = csv.parseStatementCsv(source, 'USD', parseAmount, parseSignedAmount);
    assert.equal(lines[0].amount, 10.25);
    assert.equal(lines[0].running_balance, 1.25);
});

test('rejects incorrectly grouped thousands separators instead of silently stripping them', () => {
    const badAmount = 'transaction_date,direction,description,amount\n2026-01-03,credit,Deposit,"1,,200"';
    assert.throws(
        () => csv.parseStatementCsv(badAmount, 'UGX', parseAmount, parseSignedAmount),
        /correctly grouped thousands separators/
    );
    const badBalance = header + '\n2026-01-03,credit,Deposit,1,"-12,50"';
    assert.throws(
        () => csv.parseStatementCsv(badBalance, 'UGX', parseAmount, parseSignedAmount),
        /correctly grouped thousands separators/
    );
});

test('does not allow negative transaction amounts', () => {
    const badAmount = 'transaction_date,direction,description,amount\n2026-01-03,credit,Deposit,-10';
    assert.throws(
        () => csv.parseStatementCsv(badAmount, 'UGX', parseAmount, parseSignedAmount),
        /correctly grouped thousands separators/
    );
});
