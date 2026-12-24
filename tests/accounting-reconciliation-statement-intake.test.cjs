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

const baseHeader = 'transaction_date,direction,description,amount';

test('CSV parser handles UTF-8 BOM, quoted commas, embedded newlines and escaped quotes', () => {
    const source = '\uFEFF' + baseHeader + ',reference\r\n'
        + '2026-01-03,credit,"Offering, Sunday","1,200",REF-1\r\n'
        + '2026-01-04,debit,"Office\nsupplies ""bulk""",50,REF-2';
    const lines = csv.parseStatementCsv(source, 'UGX', parseAmount);
    assert.equal(lines.length, 2);
    assert.equal(lines[0].amount, 1200);
    assert.equal(lines[0].description, 'Offering, Sunday');
    assert.equal(lines[1].description, 'Office\nsupplies "bulk"');
    assert.equal(lines[0].direction, 'credit');
});

test('zero-activity header-only statements remain valid', () => {
    assert.deepEqual(csv.parseStatementCsv(baseHeader, 'UGX', parseAmount), []);
});

test('rejects duplicate headers and inconsistent row column counts', () => {
    assert.throws(
        () => csv.parseStatementCsv(baseHeader + ',amount\n2026-01-03,credit,Offering,10,11', 'UGX', parseAmount),
        /duplicate column names/
    );
    assert.throws(
        () => csv.parseStatementCsv(baseHeader + '\n2026-01-03,credit,Offering', 'UGX', parseAmount),
        /expected 4 columns but found 3/
    );
});

test('rejects malformed quote placement and unterminated quoted fields', () => {
    assert.throws(
        () => csv.parseStatementCsv(baseHeader + '\n2026-01-03,credit,Off"ering,10', 'UGX', parseAmount),
        /quote in an unquoted field/
    );
    assert.throws(
        () => csv.parseStatementCsv(baseHeader + '\n2026-01-03,credit,"Offering,10', 'UGX', parseAmount),
        /unterminated quoted field/
    );
    assert.throws(
        () => csv.parseStatementCsv(baseHeader + '\n2026-01-03,credit,"Offering"x,10', 'UGX', parseAmount),
        /characters after a closing quote/
    );
});

test('validates real calendar dates for transaction and value dates', () => {
    assert.throws(
        () => csv.parseStatementCsv('transaction_date,direction,description,amount\n2026-02-31,credit,Offering,10', 'UGX', parseAmount),
        /real calendar date/
    );
    assert.throws(
        () => csv.parseStatementCsv(baseHeader + ',value_date\n2026-01-03,credit,Offering,10,2026-13-01', 'UGX', parseAmount),
        /value_date must use YYYY-MM-DD|real calendar date/
    );
});

test('rejects repeated line numbers and source line keys before database submission', () => {
    const duplicateNumbers = baseHeader + ',line_number\n'
        + '2026-01-03,credit,Offering,10,4\n'
        + '2026-01-04,debit,Expense,10,4';
    assert.throws(() => csv.parseStatementCsv(duplicateNumbers, 'UGX', parseAmount), /line_number 4 is duplicated/);

    const duplicateKeys = baseHeader + ',source_line_key\n'
        + '2026-01-03,credit,Offering,10,BANK-1\n'
        + '2026-01-04,debit,Expense,10,BANK-1';
    assert.throws(() => csv.parseStatementCsv(duplicateKeys, 'UGX', parseAmount), /source_line_key is duplicated/);
});

test('validates descriptions, opening-balance flags and positive native-currency amounts', () => {
    assert.throws(
        () => csv.parseStatementCsv(baseHeader + '\n2026-01-03,credit,,10', 'UGX', parseAmount),
        /description must contain/
    );
    assert.throws(
        () => csv.parseStatementCsv(baseHeader + ',is_opening_balance\n2026-01-03,credit,Opening,10,sometimes', 'UGX', parseAmount),
        /is_opening_balance must be/
    );
    assert.throws(
        () => csv.parseStatementCsv(baseHeader + '\n2026-01-03,credit,Offering,0', 'UGX', parseAmount),
        /positive amount/
    );
    assert.throws(
        () => csv.parseStatementCsv(baseHeader + '\n2026-01-03,credit,Offering,1.25', 'UGX', parseAmount),
        /UGX precision/
    );
});

test('enforces the transaction-line and file-size limits', () => {
    const rows = Array.from({length: csv.MAX_STATEMENT_LINES + 1}, (_, index) =>
        '2026-01-03,credit,Line ' + (index + 1) + ',1'
    );
    assert.throws(
        () => csv.parseStatementCsv(baseHeader + '\n' + rows.join('\n'), 'UGX', parseAmount),
        /at most 5,000 transaction lines/
    );
    assert.throws(
        () => csv.validateCsvFile({name:'statement.csv',size:csv.MAX_CSV_FILE_BYTES + 1}),
        /limited to 5 MB/
    );
    assert.throws(
        () => csv.validateCsvFile({name:'statement.xlsx',size:100}),
        /\.csv extension/
    );
    assert.throws(
        () => csv.validateCsvFile({name:'empty.csv',size:0}),
        /empty or unreadable/
    );
    assert.equal(csv.validateCsvFile({name:'statement.CSV',size:10}), true);
});

test('exports the cash denomination limit for both UI and server-contract checks', () => {
    assert.equal(csv.MAX_CASH_DENOMINATIONS, 100);
});
