'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const root = path.resolve(__dirname, '..');
const read = relative => fs.readFileSync(path.join(root, relative), 'utf8');

const page = read('accounting.html');
const reconciliation = read('js/accounting-reconciliation-v2.js');

test('the active Accounting page loads native-currency Reconciliation V2 only', () => {
    assert.match(page, /js\/accounting-reconciliation-v2\.js/);
    assert.doesNotMatch(page, /js\/accounting-reconciliation-v4_2\.js/);
    assert.match(reconciliation, /Uses versioned V2 RPCs for all reconciliation data and lifecycle actions/);
});

test('the reconciliation workspace explains the three operator steps', () => {
    assert.match(reconciliation, /id="rc-guided-steps"/);
    for (const step of [
        'Choose an account',
        'Add the statement or count',
        'Match and submit'
    ]) assert.ok(reconciliation.includes(step), 'missing operator step: ' + step);
    assert.match(reconciliation, /approvals remain independent/);
    assert.match(reconciliation, /separate person to review/);
});

test('CSV help and downloadable template use the exact accepted headers', () => {
    assert.match(reconciliation, /id="rc-download-csv-template"/);
    assert.match(reconciliation, /function downloadCsvTemplate\(\)/);
    assert.match(reconciliation, /link\.download = 'believersmeet-reconciliation-template\.csv'/);
    const headers = [
        'transaction_date', 'direction', 'description', 'amount',
        'value_date', 'reference', 'running_balance', 'source_line_key',
        'line_number', 'is_opening_balance'
    ];
    const templateStart = reconciliation.indexOf('const headers = [', reconciliation.indexOf('function downloadCsvTemplate'));
    const templateEnd = reconciliation.indexOf('];', templateStart);
    assert.ok(templateStart >= 0 && templateEnd > templateStart, 'CSV header array exists');
    const templateHeaderBlock = reconciliation.slice(templateStart, templateEnd);
    for (const header of headers) {
        assert.ok(templateHeaderBlock.includes("'" + header + "'"), 'missing template column: ' + header);
    }
    assert.match(reconciliation, /'2026-12-01', 'credit', 'Example deposit'/);
    assert.ok(reconciliation.includes("type: 'text/csv;charset=utf-8'"));
    assert.match(reconciliation, /URL\.revokeObjectURL\(url\)/);
    assert.match(reconciliation, /button\.id === 'rc-download-csv-template'/);
    assert.match(reconciliation, /downloadCsvTemplate\(\)/);
});

test('CSV parser still requires the canonical four columns and normalizes transaction direction', () => {
    assert.match(reconciliation, /const required = \['transaction_date', 'direction', 'description', 'amount'\]/);
    assert.match(reconciliation, /credit: 'credit', cr: 'credit', deposit: 'credit'/);
    assert.match(reconciliation, /debit: 'debit', dr: 'debit', withdrawal: 'debit'/);
    assert.match(reconciliation, /parseStatementCsv\(csvText, currency\)/);
    assert.match(reconciliation, /accounting_import_reconciliation_statement_v2/);
});

test('account, statement and reconciliation history are collapsible without renaming controller IDs', () => {
    for (const [detailsId, bodyId] of [
        ['rc-accounts-history', 'rc-account-rows'],
        ['rc-statements-history', 'rc-statement-rows'],
        ['rc-workflow-history', 'rc-reconciliation-rows']
    ]) {
        assert.match(reconciliation, new RegExp('<details id="' + detailsId + '"'));
        assert.ok(reconciliation.includes('id="' + bodyId + '"'), 'controller table body remains: ' + bodyId);
    }
    assert.equal((reconciliation.match(/<summary\b/g) || []).length >= 3, true);
});

test('native currency continues from the selected reconciliation account into statement import', () => {
    assert.match(reconciliation, /const currency = account\.currency/);
    assert.match(reconciliation, /p_currency:\s*currency/);
    assert.match(reconciliation, /p_currency:\s*currency/);
    assert.match(reconciliation, /function updateImportCurrencyLabels\(\)/);
    assert.match(reconciliation, /Native statement currency:/);
    assert.match(reconciliation, /formatStatementMoney/);
});

test('native-currency opening and closing balances accept ISO decimal precision before server validation', () => {
    assert.match(reconciliation, /id="rc-opening-balance" type="number" step="any"/);
    assert.match(reconciliation, /id="rc-closing-balance" type="number" step="any"/);
    assert.match(reconciliation, /parseAmount\(\$\('rc-opening-balance'\)\.value, 'Opening balance', currency\)/);
    assert.match(reconciliation, /parseAmount\(\$\('rc-closing-balance'\)\.value, 'Closing balance', currency\)/);
    assert.doesNotMatch(reconciliation, /id="rc-(opening|closing)-balance" type="number" step="1"/);
});

test('preparer, independent approver and finalizer RPC transitions remain unchanged', () => {
    for (const rpc of [
        'accounting_create_reconciliation_v2',
        'accounting_match_reconciliation_line_v2',
        'accounting_submit_reconciliation_v2',
        'accounting_approve_reconciliation_v2',
        'accounting_return_reconciliation_v2',
        'accounting_complete_reconciliation_v2'
    ]) assert.ok(reconciliation.includes(rpc), 'missing workflow RPC: ' + rpc);
    assert.match(reconciliation, /rec\.prepared_by !== state\.userId && rec\.submitted_by !== state\.userId/);
    assert.match(reconciliation, /const isPreparer = rec\.prepared_by === state\.userId/);
    assert.match(reconciliation, /const canComplete = !isPreparer/);
    assert.match(reconciliation, /PERMISSIONS\.approve/);
});

test('the updated reconciliation controller parses as valid JavaScript', () => {
    assert.doesNotThrow(() => new vm.Script(reconciliation));
});
