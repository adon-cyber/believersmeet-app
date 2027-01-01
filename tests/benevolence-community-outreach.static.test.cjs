'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const root = path.resolve(__dirname, '..');
const read = relative => fs.readFileSync(path.join(root, relative), 'utf8');
const migration = read('supabase/migrations/20270101110000_benevolence_community_outreach_foundation.sql');
const page = read('benevolence.html');
const client = read('js/benevolence.js');
const navigation = read('js/workspace-nav.js');
const design = read('docs/architecture/benevolence-community-outreach.md');

test('all Benevolence records are private, RLS forced and direct API table access revoked', () => {
    for (const table of [
        'benevolence_programmes','benevolence_cases','benevolence_case_assignments',
        'benevolence_assessments','benevolence_awards','benevolence_finance_handoffs',
        'benevolence_distributions','benevolence_audit_log'
    ]) {
        assert.ok(migration.includes('CREATE TABLE private.' + table), 'missing ' + table);
        assert.ok(migration.includes('ENABLE ROW LEVEL SECURITY'));
        assert.ok(migration.includes('FORCE ROW LEVEL SECURITY'));
    }
    assert.ok(migration.includes('FROM PUBLIC, anon, authenticated, service_role'));
    assert.ok(migration.includes('Benevolence audit records are append-only'));
});

test('case details are restricted to the applicant, explicit assignees and branch managers', () => {
    assert.ok(migration.includes('private.benevolence_can_work_case'));
    assert.ok(migration.includes('private.benevolence_can_view_case'));
    assert.ok(migration.includes('private.church_has_subscription_entitlement(p_church_id, pg_catalog.statement_timestamp())'));
    assert.ok(migration.includes('assignment.worker_profile_id = p_user_id'));
    assert.ok(migration.includes('case_record.applicant_profile_id = p_user_id'));
    assert.ok(migration.includes('case_record.beneficiary_profile_id = p_user_id'));
    assert.ok(migration.includes('Only an assigned caseworker or branch manager may view the case queue.'));
    assert.ok(migration.includes('private.benevolence_can_participate'));
    assert.ok(migration.includes('Only a Branch Admin or Pastor may assign caseworkers.'));
});

test('approval requires an independent branch decision maker after an eligible assessment', () => {
    assert.ok(migration.includes("v_latest_recommendation IS DISTINCT FROM 'eligible'"));
    assert.ok(migration.includes('v_assessor=auth.uid()'));
    assert.ok(migration.includes('v_applicant=auth.uid()'));
    assert.ok(migration.includes("p_decision NOT IN ('approve','decline')"));
    assert.ok(migration.includes('Prepare at least one support award before approving this case.'));
    assert.ok(migration.includes("'case_'||p_decision"));
});

test('financial awards enforce Accounting currency precision, same-branch fund and Finance permissions', () => {
    assert.ok(migration.includes('public.accounting_currency_minor_unit(v_currency)'));
    assert.ok(migration.includes("public.has_church_financial_permission(v_church_id,'accounting.funds.read')"));
    assert.ok(migration.includes('FOREIGN KEY (church_id, fund_id)'));
    assert.ok(migration.includes('FOREIGN KEY (church_id, department_id)'));
    assert.ok(migration.includes('public.has_church_financial_permission(p_church_id,\'accounting.journals.read\')'));
    assert.ok(migration.includes('public.has_church_financial_permission(v_church_id,\'accounting.journals.post\')'));
});

test('Finance handoffs are anonymous and journal link validates posted same-branch expense accounting', () => {
    const start = migration.indexOf('CREATE OR REPLACE FUNCTION public.benevolence_list_finance_handoffs');
    const end = migration.indexOf('$function$;', start) + '$function$;'.length;
    const financeBody = migration.slice(start, end);
    assert.ok(financeBody.includes('h.case_reference'));
    assert.ok(financeBody.includes('h.amount'));
    assert.ok(financeBody.includes('f.fund_name'));
    assert.doesNotMatch(financeBody, /beneficiary_name|beneficiary_contact|case_summary|applicant_profile_id|assessment_notes|worker_profile_id/);
    assert.ok(migration.includes("v_status<>'posted'"));
    assert.ok(migration.includes('pg_catalog.strpos(COALESCE(v_description,\'\'),v_reference)=0'));
    assert.ok(migration.includes("account.account_type='expense'"));
    assert.ok(migration.includes('v_expense_total<>v_amount'));
});

test('cash assistance is not delivered until a posted journal is linked and actual receipt is recorded', () => {
    assert.ok(migration.includes("h.status='ledger_recorded'"));
    assert.ok(migration.includes("SET status='ledger_recorded'"));
    assert.ok(migration.includes("p_recipient_confirmation NOT IN ('confirmed','witnessed')"));
    assert.ok(migration.includes('support_distribution_recorded'));
    assert.ok(migration.includes("status='fulfilled'"));
    assert.doesNotMatch(migration, /pesapal|payment_provider|initiate_payment|payment_intent/i);
});

test('UI exposes member, restricted casework and anonymized Finance experiences without direct case-table queries', () => {
    for (const rpc of [
        'benevolence_list_programmes','benevolence_create_programme','benevolence_submit_request',
        'benevolence_create_referral','benevolence_list_my_cases','benevolence_list_staff_cases',
        'benevolence_list_caseworkers','benevolence_assign_caseworker','benevolence_assess_case',
        'benevolence_create_award','benevolence_decide_case','benevolence_list_case_awards',
        'benevolence_record_distribution','benevolence_list_financial_options',
        'benevolence_list_finance_handoffs','benevolence_link_posted_journal'
    ]) assert.ok(client.includes("'" + rpc + "'"), 'missing RPC ' + rpc);
    assert.doesNotMatch(client, /\.from\(['"]benevolence_/i);
    assert.ok(client.includes('beneficiary_contact'));
    assert.ok(page.includes('Do not submit medical or clinical records'));
    assert.ok(page.includes('Finance users receive anonymous case references'));
    assert.ok(page.includes('This module does not initiate payments'));
    assert.ok(navigation.includes("href: 'benevolence.html', label: 'Benevolence & Outreach'"));
    assert.ok(design.includes('Finance never sees them'));
});
