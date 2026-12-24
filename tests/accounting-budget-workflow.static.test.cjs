const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const root = process.cwd();
const read = (relative) => fs.readFileSync(path.join(root, relative), 'utf8');

const foundation = read('supabase/migrations/20261122100000_accounting_budget_foundation.sql');
const workflow = read('supabase/migrations/20261122110000_accounting_budget_workflow.sql');
const creatorGuard = read('supabase/migrations/20261214191500_accounting_budget_creator_checker_guard.sql');
const runtime = read('supabase/tests/accounting_reconciliation_v2_behavior.sql');
const ui = read('js/accounting-budgets.js');
const acceptanceWorkflow = read('.github/workflows/reconciliation-transaction-matching-acceptance.yml');

const between = (source, startText, endText) => {
    const start = source.indexOf(startText);
    assert.notEqual(start, -1, 'Missing source start: ' + startText);
    const end = source.indexOf(endText, start);
    assert.notEqual(end, -1, 'Missing source end: ' + endText);
    return source.slice(start, end);
};

test('budget foundation keeps versions, decision history and all budget tables behind read-only RLS', () => {
    assert.match(foundation, /accounting_budgets_one_approved_per_year_uk/);
    assert.match(foundation, /accounting_budgets_one_in_progress_per_year_uk/);
    assert.match(foundation, /FOREIGN KEY \(church_id, fiscal_year_start, parent_budget_id\)/);
    assert.match(foundation, /CREATE TABLE public\.accounting_budget_approvals/);
    assert.match(foundation, /'submitted', 'returned', 'rejected'/);
    assert.match(foundation, /accounting_budget_approvals_reason_required_chk/);
    for (const table of ['accounting_budgets','accounting_budget_lines','accounting_budget_allocations','accounting_budget_approvals']) {
        assert.match(foundation, new RegExp('ALTER TABLE public\\.' + table + ' ENABLE ROW LEVEL SECURITY'));
        assert.match(foundation, new RegExp('ALTER TABLE public\\.' + table + ' FORCE ROW LEVEL SECURITY'));
        assert.match(foundation, new RegExp('GRANT SELECT ON TABLE public\\.' + table + ' TO authenticated'));
    }
});

test('budget completeness requires twelve exact monthly periods and one allocation per line/month', () => {
    const validateYear = between(workflow, 'CREATE FUNCTION public.accounting_budget_validate_year(', 'CREATE FUNCTION public.accounting_budget_validate_line(');
    assert.match(validateYear, /functional_currency/);
    assert.match(validateYear, /fiscal_year_start_month/);
    assert.match(validateYear, /FOR v_offset IN 0\.\.11 LOOP/);
    assert.match(validateYear, /v_period_count <> 1/);

    const complete = between(workflow, 'CREATE FUNCTION public.accounting_budget_assert_complete(', 'CREATE FUNCTION public.accounting_budget_review_decision(');
    assert.match(complete, /accounting_budget_validate_year/);
    assert.match(complete, /accounting_budget_validate_line/);
    assert.match(complete, /A budget must contain at least one line/);
    assert.match(complete, /count\(a\.id\) <> 12/);
    assert.match(complete, /FILTER \([\s\S]*?\) <> 12/);
    assert.match(complete, /budgeted_amount::TEXT IN \('NaN', 'Infinity', '-Infinity'\)/);
    assert.match(complete, /pg_catalog\.round\([\s\S]*?CASE v_currency WHEN 'UGX' THEN 0 ELSE 2 END/);
});

test('budget lines and allocations enforce same-church dimensions, editable states and currency precision', () => {
    const validateLine = between(workflow, 'CREATE FUNCTION public.accounting_budget_validate_line(', 'CREATE FUNCTION public.accounting_budget_assert_complete(');
    assert.match(validateLine, /account_type NOT IN \('income', 'expense'\)/);
    assert.match(validateLine, /allow_direct_posting IS NOT TRUE/);
    assert.match(validateLine, /fund belonging to this church/);
    assert.match(validateLine, /active department belonging to this church/);

    const line = between(workflow, 'CREATE FUNCTION public.accounting_save_budget_line(', 'CREATE FUNCTION public.accounting_delete_budget_line(');
    assert.match(line, /accounting\.budgets\.manage/);
    assert.match(line, /v_status NOT IN \('draft', 'returned'\)/);

    const allocation = between(workflow, 'CREATE FUNCTION public.accounting_set_budget_allocation(', '-- ---------------------------------------------------------------------------\n-- 5. Submission and approval workflow');
    assert.match(allocation, /accounting\.budgets\.manage/);
    assert.match(allocation, /v_status NOT IN \('draft', 'returned'\)/);
    assert.match(allocation, /p_budgeted_amount::TEXT IN \('NaN', 'Infinity', '-Infinity'\)/);
    assert.match(allocation, /round\(p_budgeted_amount, v_scale\)/);
    assert.match(allocation, /period_type <> 'monthly'/);
    assert.match(allocation, /exact calendar-month period within the budget fiscal year/);
});

test('budget submission, return, rejection and approval are separate permission-checked transitions', () => {
    const submit = between(workflow, 'CREATE FUNCTION public.accounting_submit_budget(', 'CREATE FUNCTION public.accounting_return_budget(');
    assert.match(submit, /accounting\.budgets\.submit/);
    assert.match(submit, /v_status NOT IN \('draft', 'returned'\)/);
    assert.match(submit, /accounting_budget_assert_complete/);
    assert.match(submit, /budget_submitted/);

    const review = between(workflow, 'CREATE FUNCTION public.accounting_budget_review_decision(', '-- Internal helper ACLs');
    assert.match(review, /accounting\.budgets\.approve/);
    assert.match(review, /p_to_status NOT IN \('returned', 'rejected'\)/);
    assert.match(review, /BETWEEN 10 AND 500/);
    assert.match(review, /v_submitted_by = v_actor/);
    assert.match(review, /budget_returned/);
    assert.match(review, /budget_rejected/);

    const approve = between(workflow, 'CREATE FUNCTION public.accounting_approve_budget(', 'CREATE FUNCTION public.accounting_cancel_budget(');
    assert.match(approve, /accounting\.budgets\.approve/);
    assert.match(approve, /v_status <> 'submitted'/);
    assert.match(approve, /v_submitted_by = v_actor/);
    assert.match(approve, /accounting_budget_assert_complete/);
    assert.match(approve, /status = 'superseded'/);
    assert.match(approve, /budget_approved/);
});

test('the forward creator-checker trigger blocks the original creator and submitter from every review decision', () => {
    const guard = between(creatorGuard, 'CREATE FUNCTION public.accounting_guard_budget_review_separation()', 'ALTER FUNCTION public.accounting_guard_budget_review_separation()');
    assert.match(guard, /OLD\.status = 'submitted'/);
    assert.match(guard, /NEW\.status IN \('approved', 'returned', 'rejected'\)/);
    assert.match(guard, /OLD\.created_by IS NULL/);
    assert.match(guard, /v_actor = OLD\.created_by/);
    assert.match(guard, /OLD\.submitted_by IS NULL OR v_actor = OLD\.submitted_by/);
    assert.match(creatorGuard, /CREATE TRIGGER accounting_budgets_independent_review_guard/);
});

test('budget UI hides review actions from both the creator and submitter while preserving status-specific actions', () => {
    assert.match(ui, /budget\.created_by !== state\.user\?\.id && budget\.submitted_by !== state\.user\?\.id/);
    assert.match(ui, /data-action="approve-budget"/);
    assert.match(ui, /data-action="return-budget"/);
    assert.match(ui, /data-action="reject-budget"/);
    assert.match(ui, /status === 'approved' && hasPermission\('accounting\.budgets\.manage'\)/);
    assert.match(ui, /data-action="create-revision"/);
});

test('budget-versus-actual reports ledger actuals only from posted/reversed journals; budgets are not journal-posting RPCs', () => {
    const report = between(workflow, 'CREATE FUNCTION public.accounting_budget_vs_actual(', '-- ---------------------------------------------------------------------------\n-- 7. Ownership, function ACLs, and documentation');
    assert.match(report, /accounting\.budgets\.read/);
    assert.match(report, /j\.status IN \('posted', 'reversed'\)/);
    assert.doesNotMatch(workflow, /CREATE FUNCTION public\.accounting_post_budget\(/);
    assert.doesNotMatch(workflow, /CREATE FUNCTION public\.accounting_post_budget_journal\(/);
});

test('PostgreSQL runtime contract covers completeness, maker-checker, version history, audit and non-posting', () => {
    for (const marker of [
        '$budget_create_and_incomplete_guard$',
        '$budget_line_and_allocation_fixture$',
        '$budget_submit_and_creator_guard$',
        '$budget_creator_review_guard$',
        '$budget_submitter_review_guard$',
        '$budget_return_review$',
        '$budget_resubmit$',
        '$budget_first_approval$',
        '$budget_revision_two_reject$',
        '$budget_revision_three_approval$',
        '$budget_workflow_postconditions$',
        'ROLLBACK;'
    ]) {
        assert.ok(runtime.includes(marker), 'Missing PostgreSQL budget acceptance section: ' + marker);
    }
    assert.match(runtime, /Original budget creator bypassed independent approval\/return\/rejection separation/);
    assert.match(runtime, /Budget Manager role must manage\/submit but must not approve budgets/);
    assert.match(runtime, /Budget preparation\/review\/approval unexpectedly created accounting journals/);
    assert.match(runtime, /Budget approval unexpectedly posted expense ledger activity/);
});

test('PostgreSQL acceptance workflow replays the creator-checker guard before the budget lifecycle test', () => {
    assert.match(acceptanceWorkflow, /20261214191500_accounting_budget_creator_checker_guard\.sql/);
    assert.match(acceptanceWorkflow, /node --test tests\/accounting-budget-workflow\.static\.test\.cjs/);
    assert.match(acceptanceWorkflow, /Run Budget, Reconciliation and Fiscal-Year Close PostgreSQL 17 runtime contract/);
});
