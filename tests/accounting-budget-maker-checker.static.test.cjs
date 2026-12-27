'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const read = (relative) => fs.readFileSync(path.join(__dirname, '..', relative), 'utf8');
const guardMigration = read('supabase/migrations/20261214191500_accounting_budget_creator_checker_guard.sql');
const budgetContract = read('supabase/tests/accounting_budget_creator_checker_behavior.sql');
const workflow = read('.github/workflows/staging-static-checks.yml');

test('Budget review guard blocks both original creator and submitter from every review decision', () => {
    assert.match(guardMigration, /v_actor\s*=\s*OLD\.created_by/);
    assert.match(guardMigration, /v_actor\s*=\s*OLD\.submitted_by/);
    assert.match(guardMigration, /OLD\.status\s*=\s*'submitted'/);
    assert.match(guardMigration, /NEW\.status\s+IN\s*\(\s*'approved'\s*,\s*'returned'\s*,\s*'rejected'/);
    assert.match(guardMigration, /BEFORE UPDATE OF status ON public\.accounting_budgets/);
    assert.match(guardMigration, /REVOKE ALL ON FUNCTION public\.accounting_guard_budget_review_separation\(\)/);
});

test('Budget maker-checker PostgreSQL fixture proves six denials and independent review', () => {
    assert.match(budgetContract, /CURRENT_USER <> 'postgres'/);
    assert.match(budgetContract, /fixture IDs already exist; refusing to overwrite data/);
    assert.match(budgetContract, /INSERT INTO auth\.users/);
    assert.match(budgetContract, /INSERT INTO public\.accounting_budgets/);
    assert.match(budgetContract, /ARRAY\[v_creator, v_submitter\]/);
    assert.match(budgetContract, /ARRAY\['approved', 'returned', 'rejected'\]/);
    assert.match(budgetContract, /SQLSTATE '42501'/);
    assert.match(budgetContract, /original budget creator/);
    assert.match(budgetContract, /budget submitter/);
    assert.match(budgetContract, /v_denial_count <> 6 OR v_allowed_count <> 3/);
    assert.match(budgetContract, /ROLLBACK;/);
});

test('Canonical V4 PostgreSQL 17 workflow executes the budget maker-checker runtime contract', () => {
    assert.match(workflow, /name: Run budget maker-checker PostgreSQL runtime contract/);
    assert.match(workflow, /--file supabase\/tests\/accounting_budget_creator_checker_behavior\.sql/);
    assert.match(workflow, /DATABASE_URL: postgresql:\/\/postgres:postgres@127\.0\.0\.1:54322\/postgres/);
    assert.match(workflow, /PGPASSWORD: postgres/);
});
