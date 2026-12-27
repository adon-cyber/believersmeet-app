'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const root = path.resolve(__dirname, '..');
const migration = fs.readFileSync(
  path.join(root, 'supabase/migrations/20261227220000_accounting_supplier_bill_intake_v1.sql'),
  'utf8'
);
const runtime = fs.readFileSync(
  path.join(root, 'supabase/tests/accounting_supplier_bills_behavior.sql'),
  'utf8'
);
const page = fs.readFileSync(path.join(root, 'accounting.html'), 'utf8');
const ui = fs.readFileSync(path.join(root, 'js/accounting-supplier-bills.js'), 'utf8');
const accounting = fs.readFileSync(path.join(root, 'js/accounting.js'), 'utf8');
const workflow = fs.readFileSync(path.join(root, '.github/workflows/staging-static-checks.yml'), 'utf8');

function extractAllowlist(source, constraintName) {
  const marker = 'ADD CONSTRAINT ' + constraintName;
  const start = source.indexOf(marker);
  assert.notEqual(start, -1, 'Missing ' + constraintName);
  const end = source.indexOf(']::text[]', start);
  assert.notEqual(end, -1, 'Unterminated ' + constraintName);
  return [...source.slice(start, end).matchAll(/'([^']+)'/g)].map((match) => match[1]);
}

test('Supplier Registry and Supplier Bills create four church-scoped RLS tables', () => {
  for (const table of [
    'accounting_suppliers',
    'accounting_supplier_bills',
    'accounting_supplier_bill_lines',
    'accounting_supplier_bill_decisions'
  ]) {
    assert.match(migration, new RegExp('CREATE TABLE public\\.' + table + '\\s*\\('));
    assert.match(migration, new RegExp('ALTER TABLE public\\.' + table + ' ENABLE ROW LEVEL SECURITY'));
    assert.match(migration, new RegExp('ALTER TABLE public\\.' + table + ' FORCE ROW LEVEL SECURITY'));
    assert.match(migration, new RegExp('public\\.' + table + '\\s+FOR SELECT TO authenticated'));
  }
  assert.match(migration, /GRANT SELECT ON TABLE public\.accounting_suppliers,public\.accounting_supplier_bills/);
  assert.doesNotMatch(migration, /GRANT\s+(?:INSERT|UPDATE|DELETE|ALL)\s+ON TABLE\s+public\.accounting_supplier/i);
  assert.match(migration, /FROM PUBLIC,anon,authenticated,service_role/);
});

test('Supplier invoice identity is unique per church and supplier, case-insensitively', () => {
  assert.match(migration, /supplier_invoice_number_normalized text[\s\S]{0,180}GENERATED ALWAYS AS/);
  assert.match(migration, /CREATE UNIQUE INDEX accounting_supplier_bills_supplier_invoice_uq\s+ON public\.accounting_supplier_bills\(church_id,supplier_id,supplier_invoice_number_normalized\)/);
  assert.match(migration, /pg_advisory_xact_lock/);
  assert.match(migration, /This supplier invoice number has already been recorded for this supplier/);
  assert.match(migration, /ON DELETE RESTRICT/);
});

test('Bill lines are allocated to active same-church expense accounts, funds and departments', () => {
  assert.match(migration, /FOREIGN KEY \(church_id,expense_account_id,functional_currency\)/);
  assert.match(migration, /FOREIGN KEY \(church_id,fund_id\)/);
  assert.match(migration, /FOREIGN KEY \(church_id,department_id\)/);
  assert.match(migration, /v_account_type IS DISTINCT FROM 'expense'/);
  assert.match(migration, /v_account_currency IS DISTINCT FROM v_functional_currency/);
  assert.match(migration, /v_direct_posting IS NOT TRUE/);
  assert.match(migration, /Bill lines must use an active fund belonging to this church/);
  assert.match(migration, /A bill line department must be active and belong to this church/);
  assert.match(migration, /between 1 and 100 allocation lines/);
});

test('Native amounts, ISO precision and approved FX snapshots are resolved on the server', () => {
  assert.match(migration, /accounting_currency_minor_unit\(v_currency\)/);
  assert.match(migration, /accounting_currency_minor_unit\(v_functional_currency\)/);
  assert.match(migration, /accounting_select_approved_exchange_rate\(/);
  assert.match(migration, /p_invoice_date,'spot'/);
  assert.match(migration, /round\(v_amount\*v_rate,v_functional_minor\)/);
  assert.match(migration, /The supplier bill exchange-rate snapshot has changed/);
  assert.match(migration, /return the bill so the creator can correct\/resubmit/);
});

test('Only a distinct authorized reviewer may approve, return or reject submitted bills', () => {
  assert.match(migration, /assert_church_accounting_permission\(v_church_id,'accounting\.bills\.approve'\)/);
  assert.match(migration, /v_actor=v_bill\.created_by OR v_actor=v_bill\.submitted_by/);
  assert.match(migration, /The original creator and submitter cannot review their own supplier bill/);
  assert.match(migration, /NEW\.approved_by IS DISTINCT FROM v_actor/);
  assert.match(migration, /CREATE FUNCTION public\.accounting_guard_supplier_bill_transition/);
  assert.match(migration, /Approved or rejected supplier bills are immutable/);
});

test('Supplier bill decisions are append-only and all lifecycle functions are RPC-only', () => {
  assert.match(migration, /accounting_supplier_bill_decisions_append_only_trg/);
  assert.match(migration, /accounting_supplier_bill_decisions_no_truncate_trg/);
  for (const fn of [
    'accounting_create_supplier',
    'accounting_update_supplier',
    'accounting_create_supplier_bill',
    'accounting_update_supplier_bill',
    'accounting_submit_supplier_bill',
    'accounting_approve_supplier_bill',
    'accounting_return_supplier_bill',
    'accounting_reject_supplier_bill'
  ]) {
    assert.ok(migration.includes('CREATE FUNCTION public.' + fn + '('), 'Missing function definition ' + fn);
    assert.ok(migration.includes('GRANT EXECUTE ON FUNCTION public.' + fn + '('), 'Missing authenticated execute grant ' + fn);
    assert.ok(migration.includes('REVOKE ALL ON FUNCTION public.' + fn + '('), 'Missing execution privilege revocation ' + fn);
  }
  assert.match(migration, /SECURITY DEFINER\s+SET search_path TO ''/);
});

test('Existing supplier-bill permission matrix is preserved and no user roles are granted', () => {
  for (const pair of [
    ['finance_administrator','accounting.bills.read'],
    ['finance_administrator','accounting.bills.manage'],
    ['finance_administrator','accounting.bills.approve'],
    ['accountant','accounting.bills.read'],
    ['accountant','accounting.bills.manage'],
    ['financial_approver','accounting.bills.read'],
    ['financial_approver','accounting.bills.approve'],
    ['financial_viewer','accounting.bills.read'],
    ['treasurer','accounting.bills.read'],
    ['treasurer','accounting.bills.approve']
  ]) {
    assert.ok(migration.includes("('" + pair[0] + "','" + pair[1] + "'") ||
      migration.includes("('" + pair[0] + "', '" + pair[1] + "'"),
      'Missing audited permission matrix entry ' + pair.join(' / '));
  }
  assert.doesNotMatch(migration, /INSERT\s+INTO\s+public\.church_financial_user_roles/i);
  assert.doesNotMatch(migration, /INSERT\s+INTO\s+public\.church_financial_role_permissions/i);
});

test('Supplier bill audit extension preserves all prior Accounting and Expense action/entity values', () => {
  const base = fs.readFileSync(
    path.join(root, 'supabase/migrations/20261224140000_accounting_expense_requests_workflow.sql'),
    'utf8'
  );
  const oldActions = extractAllowlist(base, 'accounting_audit_log_action_chk');
  const newActions = extractAllowlist(migration, 'accounting_audit_log_action_chk');
  const oldEntities = extractAllowlist(base, 'accounting_audit_log_entity_chk');
  const newEntities = extractAllowlist(migration, 'accounting_audit_log_entity_chk');

  for (const value of oldActions) assert.ok(newActions.includes(value), 'Lost audit action ' + value);
  for (const value of oldEntities) assert.ok(newEntities.includes(value), 'Lost audit entity ' + value);
  for (const value of [
    'supplier_created','supplier_updated','supplier_bill_created','supplier_bill_updated',
    'supplier_bill_submitted','supplier_bill_approved','supplier_bill_returned','supplier_bill_rejected'
  ]) assert.ok(newActions.includes(value), 'Missing supplier audit action ' + value);
  for (const value of ['supplier','supplier_bill','supplier_bill_line','supplier_bill_decision']) {
    assert.ok(newEntities.includes(value), 'Missing supplier audit entity ' + value);
  }
});

test('V1 approval does not create payment, settlement, reimbursement or journal capability', () => {
  assert.match(migration, /An approved bill is not paid and does not create a ledger journal or settlement/);
  assert.doesNotMatch(migration, /INSERT\s+INTO\s+public\.accounting_journals/i);
  assert.doesNotMatch(migration, /INSERT\s+INTO\s+public\.(?:transactions|accounting_supplier_bill_payments|accounting_payments)/i);
  assert.doesNotMatch(migration, /CREATE TABLE public\.accounting_supplier_bill_payments/i);
});

test('Supplier Bills browser workspace is permission-gated and uses RPC lifecycle writes only', () => {
  assert.doesNotThrow(() => new vm.Script(ui, { filename: 'accounting-supplier-bills.js' }));
  assert.match(page, /id="supplier-bills-workspace"/);
  assert.match(page, /js\/accounting-supplier-bills\.js/);
  assert.match(accounting, /accounting\.bills\.read/);
  assert.match(accounting, /accounting\.bills\.manage/);
  assert.match(accounting, /accounting\.bills\.approve/);

  for (const permission of ['accounting.bills.read','accounting.bills.manage','accounting.bills.approve']) {
    assert.ok(ui.includes(permission), 'Missing supplier bill permission check: ' + permission);
  }
  for (const fn of [
    'accounting_create_supplier',
    'accounting_update_supplier',
    'accounting_create_supplier_bill',
    'accounting_update_supplier_bill',
    'accounting_submit_supplier_bill',
    'accounting_approve_supplier_bill',
    'accounting_return_supplier_bill',
    'accounting_reject_supplier_bill'
  ]) assert.ok(ui.includes(fn), 'Missing supplier bill RPC: ' + fn);

  assert.doesNotMatch(ui, /\.(?:insert|update|delete|upsert)\s*\(/);
  assert.match(ui, /Approval does not pay this bill or post a journal/);
  assert.match(ui, /BelieversMeetAccountingCurrency/);
});

test('PostgreSQL 17 acceptance covers tenant isolation, duplicate invoices, maker-checker, FX staleness and rollback', () => {
  for (const marker of [
    'join_church_by_code',
    'accounting_create_supplier',
    'accounting_create_supplier_bill',
    'Duplicate supplier invoice case-insensitive check',
    'Cross-church supplier reference was accepted.',
    'Cross-church expense account was accepted.',
    'DO $creator_cannot_review$',
    'DO $submitter_cannot_review$',
    'Supplier bill creator was not denied all three review decisions.',
    'Supplier bill submitter was not denied all three review decisions despite holding multiple roles.',
    'Supplier bill with stale approved-FX snapshot was approved.',
    'Financial Viewer unexpectedly created a supplier.',
    'Other church approver read church A supplier rows.',
    'Supplier bill approval changed the church journal count.',
    'Supplier bill decision history unexpectedly allowed mutation.'
  ]) assert.ok(runtime.includes(marker), 'Missing supplier-bill runtime marker: ' + marker);
  assert.match(runtime, /ROLLBACK;\s*$/);
});

test('Canonical V4 Accounting workflow runs Supplier Bills PostgreSQL runtime acceptance', () => {
  assert.match(
    workflow,
    /--file supabase\/tests\/accounting_supplier_bills_behavior\.sql/
  );
});
,
    '$submitter_cannot_review
    'stale approved-FX snapshot was approved',
    'Financial Viewer unexpectedly',
    'Other church approver read church A',
    'Supplier bill approval changed the church journal count',
    'Supplier bill decision history unexpectedly allowed mutation'
  ]) assert.ok(runtime.includes(marker), 'Missing supplier-bill runtime marker: ' + marker);
  assert.match(runtime, /ROLLBACK;\s*$/);
});

test('Canonical V4 Accounting workflow runs Supplier Bills PostgreSQL runtime acceptance', () => {
  assert.match(
    workflow,
    /--file supabase\/tests\/accounting_supplier_bills_behavior\.sql/
  );
});
,
    'stale approved-FX snapshot was approved',
    'Financial Viewer unexpectedly',
    'Other church approver read church A',
    'Supplier bill approval changed the church journal count',
    'Supplier bill decision history unexpectedly allowed mutation'
  ]) assert.ok(runtime.includes(marker), 'Missing supplier-bill runtime marker: ' + marker);
  assert.match(runtime, /ROLLBACK;\s*$/);
});

test('Canonical V4 Accounting workflow runs Supplier Bills PostgreSQL runtime acceptance', () => {
  assert.match(
    workflow,
    /--file supabase\/tests\/accounting_supplier_bills_behavior\.sql/
  );
});
