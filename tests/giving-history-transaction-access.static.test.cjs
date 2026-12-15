const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const read = file => fs.readFileSync(path.join(__dirname, '..', file), 'utf8');

const migrationPath = 'supabase/migrations/20261215180000_allow_donors_read_own_transactions.sql';

test('donor transaction read policy is limited to the authenticated row owner', () => {
    const sql = read(migrationPath);

    assert.match(sql, /CREATE\\s+POLICY\\s+"transactions_read_own"/i);
    assert.match(sql, /ON\\s+public\\.transactions/i);
    assert.match(sql, /AS\\s+PERMISSIVE/i);
    assert.match(sql, /FOR\\s+SELECT/i);
    assert.match(sql, /TO\\s+authenticated/i);
    assert.match(sql, /USING\\s*\\(\\s*user_id\\s*=\\s*\\(\\s*SELECT\\s+auth\\.uid\\(\\)\\s*\\)\\s*\\)/i);
    assert.ok(sql.includes('transactions_church_admin_read'), 'the existing Church Admin policy must remain intact');
    assert.doesNotMatch(sql, /USING\\s*\\(\\s*true\\s*\\)/i);
});

test('donor access migration does not replace existing policies or grant write privileges', () => {
    const sql = read(migrationPath);
    const executableSql = sql.replace(/--[^\\n]*/g, '');

    assert.doesNotMatch(executableSql, /\\bDROP\\s+POLICY\\b/i);
    assert.doesNotMatch(executableSql, /\\bALTER\\s+POLICY\\b/i);
    assert.doesNotMatch(executableSql, /\\bGRANT\\b|\\bREVOKE\\b/i);
    assert.doesNotMatch(executableSql, /\\bFOR\\s+(?:INSERT|UPDATE|DELETE|ALL)\\b/i);
    assert.doesNotMatch(executableSql, /\\b(?:INSERT\\s+INTO|UPDATE\\s+public\\.|DELETE\\s+FROM)\\b/i);
});

test('Giving History requests only transactions owned by the signed-in user', {
    skip: !fs.existsSync(path.join(__dirname, '..', 'giving-history.html'))
}, () => {
    const history = read('giving-history.html');
    const start = history.indexOf('async function loadHistory()');
    const end = history.indexOf('function checkPaymentStatus(', start);

    assert.ok(start >= 0 && end > start, 'Giving History loader must be present');
    const loader = history.slice(start, end);

    assert.match(loader, /\\.from\\('transactions'\\)/);
    assert.match(loader, /\\.eq\\('user_id',\\s*state\\.user\\.id\\)/);
    assert.match(loader, /\\.order\\('created_at',\\s*\\{\\s*ascending:\\s*false\\s*\\}\\)/);
    assert.match(history, /auth\\.getUser\\(\\)/);
});
