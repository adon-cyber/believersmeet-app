'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const root = path.resolve(__dirname, '..');
const reconciliation = fs.readFileSync(path.join(root, 'js/accounting-reconciliation-v2.js'), 'utf8');
const runtimeContract = fs.readFileSync(path.join(root, 'supabase/tests/accounting_reconciliation_v2_behavior.sql'), 'utf8');
const auditMigration = fs.readFileSync(path.join(root, 'supabase/migrations/20261211142154_allow_reconciliation_audit_actions.sql'), 'utf8');

test('new account choices require an active monetary ledger asset of the matching kind', () => {
    assert.match(reconciliation, /account\.is_monetary_account === true/);
    assert.match(reconciliation, /account\.monetary_account_kind === kind/);
    assert.match(reconciliation, /account\.is_active === true/);
    assert.match(reconciliation, /account\.allow_direct_posting === true/);
    assert.match(reconciliation, /account\.account_type === 'asset'/);
    assert.match(reconciliation, /account\.normal_balance === 'debit'/);
    assert.match(reconciliation, /prefixByKind = \{ bank: '112', cash: '111', mobile_money: '113' \}/);
    assert.match(reconciliation, /\.eq\('is_monetary_account', true\)/);
    assert.match(reconciliation, /!registeredLedgerAccountIds\.has\(account\.id\)/);
});

test('authorized account managers can open the edit interface, while read-only roles cannot', () => {
    assert.match(reconciliation, /data-action="edit-account"/);
    assert.match(reconciliation, /if \(action === 'edit-account'\)/);
    assert.match(reconciliation, /function openEditAccountPanel\(accountId\)/);
    assert.match(reconciliation, /if \(!canManage\(\)\) throw new Error\('You do not have permission to edit reconciliation accounts\.'/);
    assert.match(reconciliation, /data-action="toggle-account"/);
    assert.match(reconciliation, /if \(!canManage\(\)\) throw new Error\('You do not have permission to manage reconciliation accounts\.'/);
});

test('editing changes only descriptive fields and preserves account type, ledger mapping and native currency', () => {
    const start = reconciliation.indexOf('if (editingAccount) {');
    const end = reconciliation.indexOf('} else {', start);
    assert.ok(start >= 0 && end > start, 'edit branch exists in saveAccount');
    const editBranch = reconciliation.slice(start, end);
    assert.match(editBranch, /accounting_update_reconciliation_account_v2/);
    assert.match(editBranch, /p_display_name: displayName/);
    assert.match(editBranch, /p_institution_name: institutionName/);
    assert.match(editBranch, /p_account_identifier_last4: last4/);
    assert.match(editBranch, /p_is_active: editingAccount\.is_active/);
    assert.doesNotMatch(editBranch, /p_ledger_account_id|p_account_kind|p_currency/);
    assert.match(reconciliation, /control\.disabled = state\.busy \|\| control\.dataset\.locked === 'true'/);
    assert.match(reconciliation, /rc-account-kind'\)\.dataset\.locked = 'true'/);
    assert.match(reconciliation, /rc-ledger-account'\)\.dataset\.locked = 'true'/);
});

test('bank institution and final-four fields are required only for bank accounts', () => {
    assert.match(reconciliation, /\$\('rc-institution'\)\.required = isBank/);
    assert.match(reconciliation, /\$\('rc-last4'\)\.required = isBank/);
    assert.match(reconciliation, /exactly four final digits/);
});

test('the profile does not create a second opening balance; statement intake remains the source', () => {
    assert.match(reconciliation, /This profile does not create or change a ledger opening balance/);
    assert.match(reconciliation, /Opening book balances come from posted journal entries/);
    assert.match(reconciliation, /Record the bank or mobile-money statement opening balance in the first statement import/);
    assert.match(reconciliation, /id="rc-opening-balance"/);
    const accountForm = reconciliation.slice(reconciliation.indexOf('id="rc-account-form"'), reconciliation.indexOf('</form>', reconciliation.indexOf('id="rc-account-form"')));
    assert.doesNotMatch(accountForm, /opening.balance/i);
});

test('the account kind selector refreshes both eligible ledger choices and the native currency label', () => {
    const kindChange = reconciliation.slice(reconciliation.indexOf("if (event.target.id === 'rc-account-kind')"), reconciliation.indexOf("});", reconciliation.indexOf("if (event.target.id === 'rc-account-kind')")));
    assert.match(kindChange, /ledgerAccountOptions\(\)/);
    assert.match(kindChange, /syncAccountKindFields\(\)/);
    assert.match(kindChange, /updateRegisterCurrencyLabel\(\)/);
});

test('the PostgreSQL contract covers editable details, immutable mapping, permissions and deactivation safeguards', () => {
    assert.match(runtimeContract, /accounting_update_reconciliation_account_v2/);
    assert.match(runtimeContract, /v_saved_ledger IS DISTINCT FROM/);
    assert.match(runtimeContract, /v_saved_currency IS DISTINCT FROM 'UGX'/);
    assert.match(runtimeContract, /invalid bank identifier/);
    assert.match(runtimeContract, /Financial Viewer unexpectedly edited a reconciliation account/);
    assert.match(runtimeContract, /imported statement was unexpectedly deactivated/);
    assert.match(runtimeContract, /v_cash_account_id:=public\.accounting_create_reconciliation_account_v2/);
    assert.match(runtimeContract, /v_mobile_account_id:=public\.accounting_create_reconciliation_account_v2/);
    assert.match(runtimeContract, /accepted a cash ledger under the bank kind/);
});

test('the updated reconciliation controller parses as valid JavaScript', () => {
    assert.doesNotThrow(() => new vm.Script(reconciliation));
});

test('Reconciliation V2 audit actions and entity types are explicitly permitted by the migration', () => {
    for (const action of [
        'reconciliation_account_created',
        'reconciliation_account_updated',
        'reconciliation_account_deactivated',
        'reconciliation_statement_imported',
        'reconciliation_statement_voided',
        'reconciliation_created',
        'reconciliation_submitted',
        'reconciliation_approved',
        'reconciliation_returned',
        'reconciliation_cancelled',
        'reconciliation_completed',
        'reconciliation_match_created',
        'reconciliation_match_removed'
    ]) assert.ok(auditMigration.includes("'" + action + "'"), 'missing allowed audit action: ' + action);

    for (const entity of [
        'reconciliation_account',
        'reconciliation_statement',
        'reconciliation',
        'reconciliation_match'
    ]) assert.ok(auditMigration.includes("'" + entity + "'"), 'missing allowed audit entity: ' + entity);

    assert.match(auditMigration, /DROP CONSTRAINT accounting_audit_log_action_chk/);
    assert.match(auditMigration, /DROP CONSTRAINT accounting_audit_log_entity_chk/);
});
