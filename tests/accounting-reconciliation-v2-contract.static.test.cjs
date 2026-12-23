const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const root = process.cwd();
const read = (relative) => fs.readFileSync(path.join(root, relative), 'utf8');

const activePage = read('accounting.html');
const client = read('js/accounting-reconciliation-v2.js');
const support = read('supabase/migrations/20261209091853_accounting_recovered_support_foundation.sql');
const workflow = read('supabase/migrations/20261211142153_accounting_reconciliation_fiscal_close_and_event_ticket_workflows.sql');
const runtime = read('supabase/tests/accounting_reconciliation_v2_behavior.sql');
const rolePermissions = read('supabase/migrations/20261222143300_accounting_advanced_role_permissions_recovery.sql');

const reconciliationTables = [
    'accounting_reconciliation_accounts',
    'accounting_reconciliation_statements',
    'accounting_reconciliation_statement_lines',
    'accounting_reconciliations',
    'accounting_reconciliation_matches'
];

const clientRpcNames = [...new Set(
    [...client.matchAll(/\.rpc\(\s*['"]([^'"]+)['"]/g)].map((match) => match[1])
)].filter((name) => name.endsWith('_v2')).sort();

test('Accounting page loads the native-currency Reconciliation V2 module', () => {
    assert.match(activePage, /js\/accounting-reconciliation-v2\.js/);
    assert.doesNotMatch(activePage, /js\/accounting-reconciliation-v4_2\.js/);
});

test('all 17 active V2 RPC calls have recovered database definitions and authenticated-only grants', () => {
    assert.equal(clientRpcNames.length, 17, 'Unexpected V2 RPC count: ' + clientRpcNames.join(', '));

    for (const name of clientRpcNames) {
        assert.ok(
            workflow.includes('CREATE OR REPLACE FUNCTION public.' + name + '('),
            'Missing SQL definition for ' + name
        );
        assert.ok(
            workflow.includes('ALTER FUNCTION public.' + name + '('),
            'Missing postgres ownership declaration for ' + name
        );
        assert.ok(
            workflow.includes('REVOKE ALL ON FUNCTION public.' + name + '('),
            'Missing explicit EXECUTE revocation for ' + name
        );
        assert.ok(
            workflow.includes('GRANT EXECUTE ON FUNCTION public.' + name + '('),
            'Missing authenticated EXECUTE grant for ' + name
        );
    }

    assert.match(workflow, /SECURITY DEFINER/);
    assert.match(workflow, /SET search_path TO ''/);
    assert.match(workflow, /FROM PUBLIC, anon, authenticated, service_role/);
    assert.match(workflow, /TO authenticated/);
});

test('the recovered support foundation creates all five RLS-protected reconciliation tables', () => {
    for (const table of reconciliationTables) {
        assert.match(
            support,
            new RegExp('CREATE TABLE public\\.' + table + '\\s*\\('),
            'Missing recovered table ' + table
        );
        assert.ok(
            support.includes('ALTER TABLE public.' + table + ' ENABLE ROW LEVEL SECURITY'),
            'RLS is not enabled on ' + table
        );
        assert.ok(
            support.includes('ALTER TABLE public.' + table + ' FORCE ROW LEVEL SECURITY'),
            'RLS is not forced on ' + table
        );
    }
});

test('the approval function enforces independent preparer and submitter review', () => {
    const start = workflow.indexOf('CREATE OR REPLACE FUNCTION public.accounting_approve_reconciliation_v2(');
    assert.notEqual(start, -1);
    const end = workflow.indexOf('$function$', workflow.indexOf('$function$', start) + 1);
    assert.notEqual(end, -1);
    const body = workflow.slice(start, end);
    assert.match(body, /v_actor\s*=\s*v_prepared\s+OR\s+v_actor\s*=\s*v_submitted/i);
    assert.match(body, /accounting\.reconciliation\.approve/);
});

test('PostgreSQL runtime contract exercises role boundaries and the approval lifecycle', () => {
    assert.match(runtime, /Financial Viewer unexpectedly created a reconciliation account/);
    assert.match(runtime, /Financial Approver unexpectedly received reconciliation-manage capability/);
    assert.match(runtime, /Blocked Finance Administrator unexpectedly managed reconciliation/);
    assert.match(runtime, /preparer\/submitter unexpectedly approved their own reconciliation/i);
    assert.match(runtime, /Cross-church Financial Approver unexpectedly approved/i);
    assert.match(runtime, /Independent Financial Approver did not approve/i);
    assert.match(runtime, /reconciliation_approved/);
    assert.match(runtime, /ROLLBACK/);
});


test('advanced Finance role recovery includes independent Reconciliation V2 approval', () => {
    assert.match(rolePermissions, /\('financial_approver', 'accounting\.reconciliation\.approve'/);
    assert.match(rolePermissions, /\('financial_approver', 'accounting\.reconciliation\.read'/);
    assert.match(rolePermissions, /ON CONFLICT \(role_id, permission_key\) DO NOTHING/);
    assert.match(rolePermissions, /v_expected_count <> 38/);
});
