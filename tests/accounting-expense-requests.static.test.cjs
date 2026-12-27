const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const root = path.resolve(__dirname, '..');
const migrationPath = path.join(
  root,
  'supabase/migrations/20261224140000_accounting_expense_requests_workflow.sql'
);
const runtimePath = path.join(
  root,
  'supabase/tests/accounting_expense_requests_behavior.sql'
);
const workflowPath = path.join(
  root,
  '.github/workflows/staging-static-checks.yml'
);
const baseAuditPath = path.join(
  root,
  'supabase/migrations/20261224124500_allow_period_close_audit_actions.sql'
);

const migration = fs.readFileSync(migrationPath, 'utf8');
const runtime = fs.readFileSync(runtimePath, 'utf8');
const workflow = fs.readFileSync(workflowPath, 'utf8');
const baseAudit = fs.readFileSync(baseAuditPath, 'utf8');

function extractAllowlist(source, constraintName) {
  const marker = `ADD CONSTRAINT ${constraintName}`;
  const start = source.indexOf(marker);
  assert.notEqual(start, -1, `Missing ${constraintName}`);
  const end = source.indexOf(']::text[]', start);
  assert.notEqual(end, -1, `Unterminated ${constraintName}`);
  return [...source.slice(start, end).matchAll(/'([^']+)'/g)].map((match) => match[1]);
}

test('expense request tables are church-scoped, private-write and read through financial RLS', () => {
  assert.match(migration, /CREATE TABLE public\.accounting_expense_requests/);
  assert.match(migration, /CREATE TABLE public\.accounting_expense_request_decisions/);
  assert.match(migration, /FOREIGN KEY \(church_id,expense_account_id,functional_currency\)/);
  assert.match(migration, /FOREIGN KEY \(church_id,fund_id\)/);
  assert.match(migration, /FOREIGN KEY \(church_id,department_id\)/);
  assert.match(migration, /ALTER TABLE public\.accounting_expense_requests ENABLE ROW LEVEL SECURITY/);
  assert.match(migration, /ALTER TABLE public\.accounting_expense_requests FORCE ROW LEVEL SECURITY/);
  assert.match(migration, /ALTER TABLE public\.accounting_expense_request_decisions FORCE ROW LEVEL SECURITY/);
  assert.match(migration, /GRANT SELECT ON TABLE public\.accounting_expense_requests,public\.accounting_expense_request_decisions\s+TO authenticated/);
  assert.match(migration, /accounting\.expenses\.read/);
  assert.doesNotMatch(migration, /GRANT\s+(?:INSERT|UPDATE|DELETE|ALL)\s+ON\s+TABLE\s+public\.accounting_expense_requests/i);
});

test('expense request lifecycle RPCs are SECURITY DEFINER and client-executable only where intended', () => {
  for (const fn of [
    'accounting_create_expense_request',
    'accounting_update_expense_request',
    'accounting_submit_expense_request',
    'accounting_return_expense_request',
    'accounting_reject_expense_request',
    'accounting_approve_expense_request'
  ]) {
    assert.match(migration, new RegExp(`CREATE FUNCTION public\\.${fn}\\(`));
    assert.match(migration, new RegExp(`GRANT EXECUTE ON FUNCTION public\\.${fn}\\(`));
    assert.match(migration, new RegExp(`REVOKE ALL ON FUNCTION public\\.${fn}\\(`));
  }
  assert.match(migration, /PERFORM public\.assert_church_accounting_permission\(p_church_id,'accounting\.expenses\.create'\)/);
  assert.match(migration, /PERFORM public\.assert_church_accounting_permission\(v_church_id,'accounting\.expenses\.submit'\)/);
  assert.match(migration, /PERFORM public\.assert_church_accounting_permission\(v_church_id,'accounting\.expenses\.approve'\)/);
  assert.match(migration, /pg_advisory_xact_lock/);
  assert.match(migration, /SET search_path TO ''/);
});

test('creator and submitter are blocked from approving, returning or rejecting their own request', () => {
  assert.match(migration, /accounting_guard_expense_request_review_separation/);
  assert.match(migration, /v_actor=OLD\.created_by/);
  assert.match(migration, /v_actor=OLD\.submitted_by/);
  assert.match(migration, /The original creator and submitter cannot review their own expense request/);
  assert.match(migration, /OLD\.status='submitted' AND NEW\.status IN \('approved','returned','rejected'\)/);
  assert.match(migration, /approved_by IS DISTINCT FROM created_by/);
  assert.match(migration, /approved_by IS DISTINCT FROM submitted_by/);
});

test('native amount precision and functional currency are derived from approved currency/rate sources', () => {
  assert.match(migration, /accounting_currency_minor_unit\(v_currency\)/);
  assert.match(migration, /accounting_currency_minor_unit\(v_functional_currency\)/);
  assert.match(migration, /v_account_currency IS DISTINCT FROM v_functional_currency/);
  assert.match(migration, /accounting_select_approved_exchange_rate\(/);
  assert.match(migration, /p_expense_date,'spot'/);
  assert.match(migration, /round\(p_amount\*v_rate,v_functional_minor\)/);
  assert.match(migration, /accounting_expense_requests_rate_chk/);
  assert.match(migration, /The submitted expense request FX snapshot is no longer the latest approved spot rate/);
});

test('decision history is append-only and every lifecycle action is audited', () => {
  assert.match(migration, /accounting_expense_request_decisions_append_only_trg/);
  assert.match(migration, /accounting_expense_request_decisions_no_truncate_trg/);
  for (const action of [
    'expense_request_created',
    'expense_request_updated',
    'expense_request_submitted',
    'expense_request_approved',
    'expense_request_returned',
    'expense_request_rejected'
  ]) {
    assert.match(migration, new RegExp(action));
  }
  assert.match(migration, /reason of 10 to 500 characters is required/);
});

test('approval is not settlement and this tranche cannot create ledger journals or payment records', () => {
  assert.match(migration, /Expense request independently approved; no payment or journal was created/);
  assert.doesNotMatch(migration, /INSERT\s+INTO\s+public\.accounting_journals/i);
  assert.doesNotMatch(migration, /accounting_create_journal\s*\(/i);
  assert.doesNotMatch(migration, /INSERT\s+INTO\s+public\.(?:transactions|accounting_expense_payments)/i);
});

test('expense audit extension preserves every existing Accounting action and entity', () => {
  const oldActions = extractAllowlist(baseAudit, 'accounting_audit_log_action_chk');
  const newActions = extractAllowlist(migration, 'accounting_audit_log_action_chk');
  const oldEntities = extractAllowlist(baseAudit, 'accounting_audit_log_entity_chk');
  const newEntities = extractAllowlist(migration, 'accounting_audit_log_entity_chk');

  for (const value of oldActions) assert.ok(newActions.includes(value), `Lost audit action ${value}`);
  for (const value of oldEntities) assert.ok(newEntities.includes(value), `Lost audit entity ${value}`);
  for (const value of ['expense_request_created','expense_request_updated','expense_request_submitted',
    'expense_request_approved','expense_request_returned','expense_request_rejected']) {
    assert.ok(newActions.includes(value), `Missing expense audit action ${value}`);
  }
  assert.ok(newEntities.includes('expense_request'));
  assert.ok(newEntities.includes('expense_request_decision'));
});

test('Expense permission recovery reproduces the exact Staging role matrix without assigning users', () => {
  const permissionMigration = fs.readFileSync(
    path.join(root, 'supabase/migrations/20261224130000_accounting_expense_request_permissions.sql'),
    'utf8'
  );
  const expected = [
    ['finance_administrator','accounting.expenses.read'],
    ['finance_administrator','accounting.expenses.create'],
    ['finance_administrator','accounting.expenses.submit'],
    ['finance_administrator','accounting.expenses.approve'],
    ['accountant','accounting.expenses.read'],
    ['accountant','accounting.expenses.create'],
    ['accountant','accounting.expenses.submit'],
    ['financial_approver','accounting.expenses.read'],
    ['financial_approver','accounting.expenses.approve'],
    ['treasurer','accounting.expenses.read'],
    ['treasurer','accounting.expenses.approve'],
    ['financial_viewer','accounting.expenses.read'],
    ['budget_manager','accounting.expenses.read']
  ];
  for (const [role, permission] of expected) {
    assert.ok(permissionMigration.includes("('" + role + "','" + permission + "'"), 'Missing audited grant ' + role + ' / ' + permission);
  }
  assert.match(permissionMigration, /ON CONFLICT \(role_id, permission_key\) DO NOTHING/);
  assert.match(permissionMigration, /v_count <> 13/);
  assert.doesNotMatch(permissionMigration, /INSERT INTO public\.church_financial_user_roles/i);
});

test('PostgreSQL runtime contract covers distinct actors, USD conversion, RLS and rollback', () => {
  for (const marker of [
    'recon-v2-accountant@example.invalid',
    'Disposable Accountant submitter for Expense Requests V1 acceptance',
    'Expense Requests V1 runtime acceptance',
    'accounting_create_expense_request',
    'accounting_submit_expense_request',
    'accounting_return_expense_request',
    'accounting_reject_expense_request',
    'accounting_approve_expense_request',
    'v_functional<>4429',
    'creator/submitter/reviewer identities were not preserved',
    'Cross-church Financial Approver read Expense Requests from another church.',
    'Cross-church expense account was accepted.',
    'Cross-church expense fund was accepted.',
    'Cross-church expense department was accepted.',
    'Submitted USD expense was approved after a newer approved effective-date FX rate changed its snapshot.',
    'Stale FX approval attempt mutated the submitted request snapshot or status.',
    'Resubmitted USD expense did not receive the current approved FX snapshot.',
    'Expense request decision history unexpectedly allowed an UPDATE.',
    'Direct INSERT into accounting_expense_requests unexpectedly succeeded.',
    'Direct UPDATE on accounting_expense_requests unexpectedly succeeded.',
    'Direct DELETE from accounting_expense_requests unexpectedly succeeded.',
    'Direct INSERT into accounting_expense_request_decisions unexpectedly succeeded.',
    'Direct UPDATE on accounting_expense_request_decisions unexpectedly succeeded.',
    'Direct DELETE from accounting_expense_request_decisions unexpectedly succeeded.'
  ]) {
    assert.ok(runtime.includes(marker), `Missing runtime acceptance marker: ${marker}`);
  }
  assert.match(runtime, /ROLLBACK;\s*$/);
});

test('Current Accounting PostgreSQL 17 workflow replays Expense Requests and runs its behavior contract', () => {
  for (const migration of [
    '20261224123000_harden_reconciliation_statement_intake.sql',
    '20261224124500_allow_period_close_audit_actions.sql',
    '20261224130000_accounting_expense_request_permissions.sql',
    '20261224140000_accounting_expense_requests_workflow.sql'
  ]) {
    assert.ok(
      fs.existsSync(path.join(root, 'supabase/migrations', migration)),
      'Missing Expense Requests replay dependency: ' + migration
    );
  }
  assert.match(workflow, /find supabase\/migrations -maxdepth 1/);
  assert.match(workflow, /supabase\/tests\/accounting_expense_requests_behavior\.sql/);
  assert.match(workflow, /node --test tests\/\*\.test\.cjs/);
});


test('Expense Requests browser workspace is permission-gated and uses lifecycle RPCs only', () => {
  const uiPath = path.join(root, 'js/accounting-expense-requests.js');
  const pagePath = path.join(root, 'accounting.html');
  const ui = fs.readFileSync(uiPath, 'utf8');
  const page = fs.readFileSync(pagePath, 'utf8');
  const accounting = fs.readFileSync(path.join(root, 'js/accounting.js'), 'utf8');
  assert.doesNotThrow(() => new vm.Script(ui, { filename: 'accounting-expense-requests.js' }));

  assert.match(page, /id="expense-requests-workspace"/);
  assert.match(page, /id="expense-request-rows"/);
  assert.match(page, /js\/accounting-expense-requests\.js/);
  assert.match(ui, /accounting\.expenses\.read/);
  assert.match(ui, /accounting\.expenses\.create/);
  assert.match(ui, /accounting\.expenses\.submit/);
  assert.match(ui, /accounting\.expenses\.approve/);
  for (const fn of [
    'accounting_create_expense_request',
    'accounting_update_expense_request',
    'accounting_submit_expense_request',
    'accounting_return_expense_request',
    'accounting_reject_expense_request',
    'accounting_approve_expense_request'
  ]) {
    assert.ok(ui.includes(fn), `Missing Expense Requests RPC: ${fn}`);
  }
  assert.match(ui, /BelieversMeetAccountingCurrency/);
  assert.match(ui, /style:\s*'currency'/);
  assert.match(ui, /currency:\s*code/);
  assert.match(ui, /parseAmount/);
  assert.match(ui, /accounting_expense_request_decisions/);
  assert.match(ui, /created_by === state\.user\.id/);
  assert.match(ui, /submitted_by === state\.user\.id/);
  assert.doesNotMatch(ui, /\.(?:insert|update|delete|upsert)\s*\(/);
  assert.match(ui, /Approval records an independent review only/);
  for (const permission of ['accounting.expenses.read', 'accounting.expenses.create', 'accounting.expenses.submit', 'accounting.expenses.approve']) {
    assert.ok(accounting.includes("'" + permission + "'"), 'Main Accounting authorization must include ' + permission);
  }
});
