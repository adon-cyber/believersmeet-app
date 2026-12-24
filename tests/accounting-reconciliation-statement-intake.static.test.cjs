const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const root = process.cwd();
const read = (relative) => fs.readFileSync(path.join(root, relative), 'utf8');

const html = read('accounting.html');
const client = read('js/accounting-reconciliation-v2.js');
const helper = read('js/accounting-reconciliation-csv.js');
const migration = read('supabase/migrations/20261224123000_harden_reconciliation_statement_intake.sql');
const runtime = read('supabase/tests/accounting_reconciliation_v2_behavior.sql');

test('Accounting page loads the standalone CSV validator before Reconciliation V2', () => {
    const validatorIndex = html.indexOf('js/accounting-reconciliation-csv.js');
    const reconciliationIndex = html.indexOf('js/accounting-reconciliation-v2.js');
    assert.notEqual(validatorIndex, -1);
    assert.notEqual(reconciliationIndex, -1);
    assert.ok(validatorIndex < reconciliationIndex);
});

test('statement intake validates the selected file and native currency before RPC submission', () => {
    assert.match(client, /csvValidator\.validateCsvFile\(file\)/);
    assert.match(client, /csvValidator\.parseStatementCsv\(csvText,\s*currency,\s*parseCurrencyAmount,\s*parseSignedAmount\)/);
    assert.match(client, /accounting_import_reconciliation_statement_v2/);
    assert.match(client, /openingBalance = parseSignedAmount/);
    assert.match(client, /closingBalance = parseSignedAmount/);
    assert.doesNotMatch(client, /function parseStatementCsv\s*\(/);
});

test('CSV helper enforces strict dates, shape, uniqueness and bounded input', () => {
    assert.match(helper, /MAX_CSV_FILE_BYTES = 5 \* 1024 \* 1024/);
    assert.match(helper, /MAX_STATEMENT_LINES = 5000/);
    assert.match(helper, /duplicate column names/);
    assert.match(helper, /expected .* columns but found/);
    assert.match(helper, /real calendar date/);
    assert.match(helper, /line_number .* is duplicated/);
    assert.match(helper, /source_line_key is duplicated/);
    assert.match(helper, /unterminated quoted field/);
    assert.match(helper, /correctly grouped thousands separators/);
    assert.match(helper, /parseSignedCurrencyAmount/);
});

test('server RPC repeats import bounds and duplicate identifier checks', () => {
    assert.match(migration, /jsonb_array_length\(p_lines\)>5000/);
    assert.match(migration, /jsonb_array_length\(p_cash_count_details->'items'\)>100/);
    assert.match(migration, /v_line_no=ANY\(v_seen_line_numbers\)/);
    assert.match(migration, /v_source_key=ANY\(v_seen_source_keys\)/);
    assert.match(migration, /GRANT EXECUTE ON FUNCTION public\.accounting_import_reconciliation_statement_v2[\s\S]*TO authenticated/);
});

test('PostgreSQL runtime contract exercises oversized imports, duplicate line numbers and source keys, and cash limits', () => {
    assert.match(runtime, /accepted more than 5,000 transaction lines/);
    assert.match(runtime, /accepted duplicate line numbers/);
    assert.match(runtime, /accepted duplicate source line keys/);
    assert.match(runtime, /accepted more than 100 denomination rows/);
    assert.match(runtime, /RCNV2-STATEMENT-001/);
    assert.match(runtime, /zero-activity bank/i);
});

test('zero-activity bank statements remain an explicit supported case', () => {
    assert.match(helper, /zero-activity periods are supported/);
    assert.match(runtime, /Empty statement lines make the bank-to-ledger difference exactly 0/);
});
