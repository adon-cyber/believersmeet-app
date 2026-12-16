const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const root = path.resolve(__dirname, '..');
const read = file => fs.readFileSync(path.join(root, file), 'utf8');

const roleMigration = 'supabase/migrations/20261120110000_church_financial_roles_permissions.sql';
const churchAdminRoleMigration = 'supabase/migrations/20261127190000_church_admin_managed_financial_roles.sql';
const journalMigration = 'supabase/migrations/20261121100000_accounting_double_entry_journals.sql';
const budgetMigration = 'supabase/migrations/20261122110000_accounting_budget_workflow.sql';
const nativeWorkflowMigration = 'supabase/migrations/20261209091856_accounting_native_journal_and_fx_workflows.sql';
const reconciliationMigration = 'supabase/migrations/20261211142153_accounting_reconciliation_fiscal_close_and_event_ticket_workflows.sql';
const budgetGuardMigration = 'supabase/migrations/20261214191500_accounting_budget_creator_checker_guard.sql';

test('dashboard revalidates permission snapshots after refresh and when the tab becomes visible', () => {
    const dashboard = read('js/accounting.js');
    assert.match(dashboard, /async function fetchFinancialPermissionMap\(\)/);
    assert.match(dashboard, /async function revalidatePermissionSnapshot\(\)/);
    assert.match(dashboard, /const changed = FINANCIAL_PERMISSION_KEYS\.some/);
    assert.match(dashboard, /window\.location\.reload\(\)/);
    assert.ok(dashboard.includes("document.addEventListener('visibilitychange', handlePermissionVisibilityChange)"));
    assert.ok(dashboard.includes("$('refresh-button')?.addEventListener('click', refreshDashboard)"));
    assert.match(dashboard, /permissionsLoaded:\s*false/);
    assert.match(dashboard, /permissionRefreshInProgress:\s*false/);
    assert.match(dashboard, /Your current Accounting permissions could not be re-verified/);
});

test('financial permission evaluation is church-scoped and unions only active role assignments', () => {
    const sql = read(roleMigration);
    const start = sql.indexOf('CREATE FUNCTION public.has_church_financial_permission');
    assert.notEqual(start, -1);
    const end = sql.indexOf('$function$;', start);
    assert.notEqual(end, -1);
    const fn = sql.slice(start, end);

    assert.match(fn, /p\.church_id\s*=\s*p_church_id/);
    assert.match(fn, /p\.status\s*=\s*'active'/);
    assert.match(fn, /p\.is_blocked\s+IS\s+FALSE/);
    assert.match(fn, /c\.status\s*=\s*'approved'/);
    assert.match(fn, /ur\.revoked_at\s+IS\s+NULL/);
    assert.match(fn, /r\.is_active\s+IS\s+TRUE/);
    assert.match(fn, /EXISTS\s*\(/);
});

test('dashboard loads every permission literal referenced by Accounting modules', () => {
    const dashboard = read('js/accounting.js');
    const match = dashboard.match(/const FINANCIAL_PERMISSION_KEYS\s*=\s*Object\.freeze\(\[([\s\S]*?)\]\);/);
    assert.ok(match, 'dashboard permission verification list must exist');
    const loaded = new Set([...match[1].matchAll(/['"](accounting\.[a-zA-Z0-9_.]+)['"]/g)].map(item => item[1]));

    const moduleFiles = fs.readdirSync(path.join(root, 'js'))
        .filter(file => /^accounting.*\.js$/.test(file));
    const required = new Set();
    for (const file of moduleFiles) {
        const source = read(path.join('js', file));
        for (const item of source.matchAll(/['"`](accounting\.[a-zA-Z0-9_.]+)['"`]/g)) {
            required.add(item[1]);
        }
    }

    const missing = [...required].filter(key => !loaded.has(key)).sort();
    assert.deepEqual(missing, [], 'all module permission checks must be verified during dashboard authorization');
    for (const key of [
        'accounting.periods.reopen',
        'accounting.fiscal_year.read',
        'accounting.fiscal_year.configure',
        'accounting.fiscal_year.prepare',
        'accounting.fiscal_year.close',
        'accounting.fx_accounts.manage',
        'accounting.approvals.rules.manage'
    ]) {
        assert.ok(loaded.has(key), key + ' must be loaded by dashboard authorization');
    }
});

test('Accounting administration loader verifies every permission used by its controls', () => {
    const adminUi = read('js/accounting-admin-ui.js');
    const match = adminUi.match(/const PERMISSIONS\s*=\s*\[([\s\S]*?)\];/);
    assert.ok(match, 'Accounting administration permission list must exist');
    const loaded = new Set([...match[1].matchAll(/['"](accounting\.[a-zA-Z0-9_.]+)['"]/g)].map(item => item[1]));
    const required = new Set([...adminUi.matchAll(/(?:can|hasPermission)\(\s*['"`](accounting\.[a-zA-Z0-9_.]+)['"`]\s*\)/g)].map(item => item[1]));
    const missing = [...required].filter(key => !loaded.has(key)).sort();
    assert.deepEqual(missing, [], 'admin UI must request every permission it checks');
    for (const key of [
        'accounting.periods.reopen',
        'accounting.fiscal_year.read',
        'accounting.fiscal_year.configure',
        'accounting.fiscal_year.prepare',
        'accounting.fiscal_year.close',
        'accounting.fx_accounts.manage',
        'accounting.approvals.rules.manage'
    ]) {
        assert.ok(loaded.has(key), key + ' must be present in the administration permission list');
    }
});

test('role catalogue separates budget preparation from budget approval', () => {
    const sql = read(roleMigration);
    assert.ok(sql.includes("('budget_manager', 'accounting.budgets.manage'"));
    assert.ok(sql.includes("('budget_manager', 'accounting.budgets.submit'"));
    assert.ok(sql.includes("('financial_approver', 'accounting.budgets.approve'"));
    assert.ok(sql.includes("('financial_approver', 'accounting.journals.read'"));
});

test('six-role permission catalogue matches the approved separation-of-duties matrix', () => {
    const roleSql = read(roleMigration);
    const journalSql = read(journalMigration);
    const nativeSql = read(nativeWorkflowMigration);
    const churchAdminSql = read(churchAdminRoleMigration);
    const grants = new Map();

    for (const source of [roleSql, nativeSql]) {
        const tuplePattern = /\(\s*'([a-z_]+)'\s*,\s*'(accounting\.[a-zA-Z0-9_.]+)'/g;
        let match;
        while ((match = tuplePattern.exec(source))) {
            if (!grants.has(match[1])) grants.set(match[1], new Set());
            grants.get(match[1]).add(match[2]);
        }
    }

    // Journal approval is added with INSERT ... SELECT rather than a VALUES tuple.
    assert.match(
        journalSql,
        /INSERT INTO public\.church_financial_role_permissions[\s\S]*?'accounting\.journals\.approve'[\s\S]*?r\.role_code = 'financial_approver'/
    );
    grants.get('financial_approver').add('accounting.journals.approve');

    // The later role-management migrations remove this legacy Finance Admin grant.
    for (const source of [churchAdminSql, nativeSql]) {
        if (/DELETE FROM public\.church_financial_role_permissions[\s\S]*?r\.role_code\s*=\s*'finance_administrator'[\s\S]*?(?:rp|p)\.permission_key\s*=\s*'accounting\.roles\.manage'/i.test(source)) {
            grants.get('finance_administrator')?.delete('accounting.roles.manage');
        }
    }

    const roleCounts = Object.fromEntries(
        [...grants].sort(([left], [right]) => left.localeCompare(right))
            .map(([role, permissions]) => [role, permissions.size])
    );
    assert.deepEqual(roleCounts, {
        accountant: 24,
        budget_manager: 10,
        finance_administrator: 45,
        financial_approver: 22,
        financial_viewer: 15,
        treasurer: 23
    });

    const has = (role, permission) => grants.get(role)?.has(permission) === true;
    const roles = ['accountant', 'budget_manager', 'finance_administrator', 'financial_approver', 'financial_viewer', 'treasurer'];

    for (const role of roles) {
        assert.equal(
            has(role, 'accounting.periods.reopen'),
            ['finance_administrator', 'financial_approver'].includes(role),
            role + ' period-reopen grant must match the approved policy'
        );
    }

    assert.equal(has('finance_administrator', 'accounting.periods.manage'), true);
    assert.equal(has('finance_administrator', 'accounting.roles.manage'), false);
    for (const key of [
        'accounting.journals.approve',
        'accounting.reconciliation.approve',
        'accounting.exchange_rates.approve',
        'accounting.fx_valuation.approve'
    ]) assert.equal(has('finance_administrator', key), false, 'Finance Administrator must not receive ' + key);

    for (const key of [
        'accounting.journals.approve',
        'accounting.budgets.approve',
        'accounting.reconciliation.approve',
        'accounting.exchange_rates.approve',
        'accounting.fx_valuation.approve'
    ]) assert.equal(has('financial_approver', key), true, 'Financial Approver must receive ' + key);
    for (const key of [
        'accounting.roles.manage',
        'accounting.periods.manage',
        'accounting.fiscal_year.close',
        'accounting.budgets.manage',
        'accounting.journals.create',
        'accounting.journals.post'
    ]) assert.equal(has('financial_approver', key), false, 'Financial Approver must not receive ' + key);

    assert.equal(has('treasurer', 'accounting.budgets.approve'), true);
    for (const key of [
        'accounting.journals.approve',
        'accounting.reconciliation.approve',
        'accounting.exchange_rates.approve',
        'accounting.fx_valuation.approve'
    ]) assert.equal(has('treasurer', key), false, 'Treasurer must not receive ' + key);

    assert.equal(has('accountant', 'accounting.journals.create'), true);
    assert.equal(has('accountant', 'accounting.journals.post'), true);
    assert.equal(has('accountant', 'accounting.fiscal_year.prepare'), true);
    for (const key of ['accounting.journals.approve', 'accounting.budgets.approve', 'accounting.fiscal_year.close']) {
        assert.equal(has('accountant', key), false, 'Accountant must not receive ' + key);
    }

    assert.equal(has('budget_manager', 'accounting.budgets.manage'), true);
    assert.equal(has('budget_manager', 'accounting.budgets.submit'), true);
    assert.equal(has('budget_manager', 'accounting.budgets.approve'), false);

    for (const key of grants.get('financial_viewer')) {
        assert.match(key, /\.read$/, 'Financial Viewer must remain read-only: ' + key);
    }
});

test('financial role assignment and roster remain Church Admin-only', () => {
    const sql = read(churchAdminRoleMigration);
    assert.match(sql, /CREATE OR REPLACE FUNCTION public\.can_manage_church_financial_roles/);
    assert.match(sql, /p\.role\s*=\s*'church_admin'/);
    assert.match(sql, /p\.status\s*=\s*'active'/);
    assert.match(sql, /p\.is_blocked\s+IS\s+FALSE/);
    assert.match(sql, /c\.status\s*=\s*'approved'/);
    assert.match(sql, /Only the active Church Admin/);
    assert.match(sql, /DELETE FROM public\.church_financial_role_permissions/);
    assert.match(sql, /r\.role_code\s*=\s*'finance_administrator'/);
    assert.match(sql, /rp\.permission_key\s*=\s*'accounting\.roles\.manage'/);
});

test('journal approval and posting retain server-side maker-checker controls', () => {
    const sql = read(journalMigration);
    const approvalStart = sql.indexOf('CREATE FUNCTION public.accounting_approve_journal');
    const postingStart = sql.indexOf('CREATE FUNCTION public.accounting_post_journal');
    assert.notEqual(approvalStart, -1);
    assert.notEqual(postingStart, -1);
    const approval = sql.slice(approvalStart, postingStart);
    const posting = sql.slice(postingStart);

    assert.match(approval, /assert_church_accounting_permission\(v_church_id, 'accounting\.journals\.approve'\)/);
    assert.match(approval, /v_created_by\s*=\s*v_actor/);
    assert.match(posting, /assert_church_accounting_permission\(v_church_id, 'accounting\.journals\.post'\)/);
    assert.match(posting, /v_approval_required\s+IS\s+TRUE/);
    assert.match(posting, /v_approved_by\s*=\s*v_created_by/);
});

test('budget review database guard prevents creator and submitter from approving, returning or rejecting', () => {
    assert.ok(fs.existsSync(path.join(root, budgetGuardMigration)), 'forward-only budget review guard migration is present');
    const sql = read(budgetGuardMigration);
    assert.match(sql, /OLD\.status\s*=\s*'submitted'/);
    assert.match(sql, /NEW\.status\s+IN\s*\(\s*'approved'\s*,\s*'returned'\s*,\s*'rejected'\s*\)/);
    assert.match(sql, /v_actor\s*=\s*OLD\.created_by/);
    assert.match(sql, /v_actor\s*=\s*OLD\.submitted_by/);
    assert.match(sql, /OLD\.created_by\s+IS\s+NULL/);
    assert.match(sql, /OLD\.submitted_by\s+IS\s+NULL/);
    assert.match(sql, /BEFORE UPDATE OF status ON public\.accounting_budgets/);
    assert.match(sql, /EXECUTE FUNCTION public\.accounting_guard_budget_review_separation\(\)/);
    assert.match(sql, /REVOKE ALL ON FUNCTION public\.accounting_guard_budget_review_separation\(\)/);
});

test('budget UI hides and rejects review actions for either the original creator or submitter', () => {
    const js = read('js/accounting-budgets.js');
    assert.match(js, /function canIndependentlyReviewBudget\(budget\)/);
    assert.match(js, /budget\.created_by\s*!==\s*actorId/);
    assert.match(js, /budget\.submitted_by\s*!==\s*actorId/);
    assert.match(js, /hasPermission\('accounting\.budgets\.approve'\)\s*&&\s*canIndependentlyReviewBudget\(budget\)/);
    assert.ok(js.includes('canIndependentlyReviewBudget(state.selectedBudget)'));
    assert.match(js, /original budget creator and the submitter must both be different/);
});

test('Finance role descriptions match implemented workflows without changing permissions', () => {
    const migration = read('supabase/migrations/20261214201500_accounting_financial_role_descriptions.sql');
    for (const role of ['finance_administrator', 'accountant', 'treasurer', 'financial_approver']) {
        assert.ok(migration.includes("role_code = '" + role + "'"), role + ' must receive a reviewed description');
    }
    assert.match(migration, /Leads the church Accounting function and manages financial configuration/);
    assert.match(migration, /Does not assign or revoke financial staff roles; that authority belongs to the active Church Admin/);
    assert.match(migration, /Maintains accounting records, prepares journals, and performs authorized posting/);
    assert.match(migration, /Supplier-bill and expense workspaces are not part of the current Accounting release/);
    assert.match(migration, /approves submitted budgets within delegated controls/);
    assert.match(migration, /Expense and supplier-bill approval workspaces are not part of the current Accounting release/);
    assert.match(migration, /journals, budgets, bank and cash reconciliations, exchange rates, and foreign-exchange valuations/);
    assert.match(migration, /permission to reopen eligible closed accounting periods/);
    assert.match(migration, /cannot assign or revoke financial staff roles/);
    assert.match(migration, /role_code IN \('finance_administrator','accountant','treasurer','financial_approver'\)/);
    assert.doesNotMatch(migration, /DELETE FROM public\.church_financial_role_permissions/i);
    assert.doesNotMatch(migration, /INSERT INTO public\.church_financial_role_permissions/i);
    assert.doesNotMatch(migration, /UPDATE public\.church_financial_role_permissions/i);
});

test('period close and reopening use distinct permissions, reasons, independent user and audit rules', () => {
    const roleGrants = read(nativeWorkflowMigration);
    assert.ok(roleGrants.includes("('finance_administrator', 'accounting.periods.reopen'"));
    assert.ok(roleGrants.includes("('financial_approver', 'accounting.periods.reopen'"));

    const sql = read(reconciliationMigration);
    const closeStart = sql.lastIndexOf('CREATE OR REPLACE FUNCTION public.accounting_close_period');
    const reopenStart = sql.lastIndexOf('CREATE OR REPLACE FUNCTION public.accounting_reopen_period');
    assert.notEqual(closeStart, -1);
    assert.notEqual(reopenStart, -1);
    const close = sql.slice(closeStart, reopenStart);
    const reopen = sql.slice(reopenStart, reopenStart + 7000);
    assert.match(close, /accounting\.periods\.manage/);
    assert.match(close, /10 AND 500/);
    assert.match(close, /accounting_period_closed/);
    assert.match(reopen, /accounting\.periods\.reopen/);
    assert.match(reopen, /length\(btrim\(COALESCE\(p_reason,''\)\)\)\s+NOT\s+BETWEEN\s+10\s+AND\s+500/);
    assert.match(reopen, /v_closed_by\s+IS\s+NOT\s+NULL\s+AND\s+v_closed_by\s*=\s*v_actor/);
    assert.match(reopen, /reverse chronological order/);
    assert.match(reopen, /fr\.status\s*=\s*'closed'/);
    assert.match(reopen, /fr\.status\s*=\s*'prepared'/);
    assert.match(reopen, /INSERT INTO public\.accounting_audit_log/);
    assert.match(reopen, /accounting_period_reopened/);
    assert.match(reopen, /'reason',\s*btrim\(p_reason\)/);
});

test('reconciliation approval separates preparer and submitter from the reviewer', () => {
    const sql = read(reconciliationMigration);
    const start = sql.indexOf('CREATE OR REPLACE FUNCTION public.accounting_approve_reconciliation_v2');
    assert.notEqual(start, -1);
    const fn = sql.slice(start, start + 11000);
    assert.match(fn, /assert_church_accounting_permission\(v_church,'accounting\.reconciliation\.approve'\)/);
    assert.match(fn, /v_actor\s*=\s*v_prepared/);
    assert.match(fn, /v_actor\s*=\s*v_submitted/);
});

test('FX valuation approval separates preparer and submitter from the approver', () => {
    const sql = read(nativeWorkflowMigration);
    const start = sql.indexOf('CREATE OR REPLACE FUNCTION public.accounting_approve_fx_valuation');
    assert.notEqual(start, -1);
    const fn = sql.slice(start, start + 5000);
    assert.match(fn, /accounting\.fx_valuation\.approve/);
    assert.match(fn, /v_run\.prepared_by\s*=\s*v_actor/);
    assert.match(fn, /v_run\.submitted_by\s*=\s*v_actor/);
});

test('fiscal-year finalization requires a different user from the preparer', () => {
    const sql = read(reconciliationMigration);
    const start = sql.indexOf('CREATE OR REPLACE FUNCTION public.accounting_finalize_fiscal_year_close');
    assert.notEqual(start, -1);
    const fn = sql.slice(start, start + 8500);
    assert.match(fn, /accounting\.fiscal_year\.close/);
    assert.match(fn, /v_run\.prepared_by\s*=\s*v_actor/);
});

test('financial role grants and revocations notify the affected user and refresh Accounting permissions in real time', () => {
    const migration = read('supabase/migrations/20261216153000_accounting_financial_role_realtime_refresh.sql');
    assert.match(migration, /CREATE FUNCTION public\.notify_church_financial_role_change\(\)/);
    assert.match(migration, /SECURITY DEFINER/);
    assert.match(migration, /SET search_path TO ''/);
    assert.match(migration, /AFTER INSERT OR UPDATE OF revoked_at/);
    assert.match(migration, /OLD\.revoked_at IS NOT NULL OR NEW\.revoked_at IS NULL/);
    assert.match(migration, /INSERT INTO public\.notifications/);
    assert.match(migration, /NEW\.granted_by/);
    assert.match(migration, /NEW\.revoked_by/);
    assert.match(migration, /'financial_role'/);
    assert.match(migration, /supabase_realtime/);
    assert.match(migration, /relation\.relrowsecurity IS TRUE/);
    assert.match(migration, /notifications_select_own/);
    assert.match(migration, /policy\.qual ILIKE '%user_id%'/);
    assert.match(migration, /policy\.qual ILIKE '%auth\.uid%'/);
    assert.match(migration, /policy\.cmd = 'INSERT'/);
    assert.match(migration, /'authenticated' = ANY\(policy\.roles\)/);
    assert.match(migration, /REVOKE ALL ON FUNCTION public\.notify_church_financial_role_change\(\)/);

    const dashboard = read('js/accounting.js');
    assert.match(dashboard, /function subscribeToFinancialRoleNotifications\(\)/);
    assert.match(dashboard, /table:\s*'notifications'/);
    assert.match(dashboard, /filter:\s*.+userId/);
    assert.match(dashboard, /payload\.new\?\.type !== 'financial_role'/);
    assert.match(dashboard, /financialRoleReloadStarted/);
    assert.match(dashboard, /window\.location\.reload\(\)/);
    assert.match(dashboard, /await loadDashboard\(\);\s*subscribeToFinancialRoleNotifications\(\);/);
});

test('Accounting permission-sensitive modules parse without syntax errors', () => {
    const files = [
        'js/accounting.js',
        'js/accounting-admin-ui.js',
        'js/accounting-journals.js',
        'js/accounting-budgets.js',
        'js/accounting-reconciliation-v2.js',
        'js/accounting-exchange-rates.js',
        'js/accounting-fx-valuation.js'
    ];
    for (const file of files) {
        assert.doesNotThrow(() => new vm.Script(read(file)), file + ' must parse');
    }
});
