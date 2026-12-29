-- M2.4-D1 organization billing/entitlement acceptance checks.
-- Read-only. Run after M2.3, M2.4-A, M2.4-B and M2.4-D1 on isolated
-- Staging/Preview. These checks do not issue invoices or create test payments.
-- Never run against Production.

DO $m24d1_acceptance$
DECLARE
    v_entitlement_definition text;
    v_count_definition text;
    v_scheduler_definition text;
    v_org_subscription_unique boolean;
    v_invoice_bill_to_fk boolean;
    v_payment_bill_to_fk boolean;
BEGIN
    IF to_regclass('public.church_organizations') IS NULL
       OR to_regclass('public.church_organization_branches') IS NULL
       OR to_regclass('public.branch_memberships') IS NULL
       OR to_regclass('public.organization_billing_accounts') IS NULL THEN
        RAISE EXCEPTION 'M2.4-D1 acceptance failed: organization billing foundations are missing.';
    END IF;

    IF NOT EXISTS (
        SELECT 1
        FROM information_schema.columns
        WHERE table_schema='public'
          AND table_name='church_subscriptions'
          AND column_name='organization_id'
    ) THEN
        RAISE EXCEPTION 'M2.4-D1 acceptance failed: subscription organization_id is missing.';
    END IF;

    IF pg_catalog.pg_get_functiondef(
        'private.m2_map_church_subscription_organization()'::regprocedure
    ) NOT LIKE '%v_expected_bill_to_church_id%' OR
       pg_catalog.pg_get_functiondef(
        'private.m2_map_church_subscription_organization()'::regprocedure
    ) NOT LIKE '%NEW.church_id IS DISTINCT FROM v_expected_bill_to_church_id%' THEN
        RAISE EXCEPTION 'M2.4-D1 acceptance failed: subscription writes do not preserve the billing-account bill-to anchor.';
    END IF;

    SELECT pg_catalog.pg_get_functiondef(
        'private.church_has_subscription_entitlement(uuid,timestamptz)'::regprocedure
    ) INTO v_entitlement_definition;

    IF v_entitlement_definition NOT LIKE '%church_organization_branches%'
       OR v_entitlement_definition NOT LIKE '%s.organization_id = v_organization_id%'
       OR v_entitlement_definition NOT LIKE '%i.church_id = v_bill_to_church_id%'
       OR v_entitlement_definition NOT LIKE '%i.subscription_id = v_subscription.id%' THEN
        RAISE EXCEPTION 'M2.4-D1 acceptance failed: entitlement does not resolve through organization scope and the immutable original bill-to invoice anchor.';
    END IF;

    SELECT pg_catalog.pg_get_functiondef(
        'public.get_billable_member_count(uuid)'::regprocedure
    ) INTO v_count_definition;

    IF v_count_definition NOT LIKE '%count(DISTINCT bm.user_id)%'
       OR v_count_definition NOT LIKE '%bm.organization_id = v_organization_id%'
       OR v_count_definition NOT LIKE '%bm.membership_status = ''active''%'
       OR v_count_definition NOT LIKE '%bm.profile_status_snapshot = ''active''%'
       OR v_count_definition NOT LIKE '%bm.profile_is_blocked_snapshot IS FALSE%' THEN
        RAISE EXCEPTION 'M2.4-D1 acceptance failed: the organization member count is not distinct and eligibility-filtered.';
    END IF;

    SELECT pg_catalog.pg_get_functiondef(
        'public.issue_due_church_subscription_invoices()'::regprocedure
    ) INTO v_scheduler_definition;

    IF v_scheduler_definition NOT LIKE '%s.organization_id%'
       OR v_scheduler_definition NOT LIKE '%o.status = ''active''%'
       OR v_scheduler_definition NOT LIKE '%count(DISTINCT bm.user_id)%'
       OR v_scheduler_definition NOT LIKE '%bm.is_billable_member IS TRUE%'
       OR v_scheduler_definition NOT LIKE '%bm.membership_status = ''active''%'
       OR v_scheduler_definition NOT LIKE '%bm.profile_status_snapshot = ''active''%'
       OR v_scheduler_definition NOT LIKE '%bm.profile_is_blocked_snapshot IS FALSE%'
       OR v_scheduler_definition NOT LIKE '%v_subscription.bill_to_church_id%'
       OR v_scheduler_definition NOT LIKE '%ba.billing_contact_user_id%'
       OR v_scheduler_definition NOT LIKE '%ora.role_code = ''owner''%' THEN
        RAISE EXCEPTION 'M2.4-D1 acceptance failed: the invoice scheduler does not use distinct eligible organization members, preserve the bill-to branch, or notify the billing contact/Owners.';
    END IF;

    IF v_scheduler_definition LIKE '%p.church_id = v_subscription.bill_to_church_id%'
       OR v_scheduler_definition LIKE '%c.status = ''approved''%' THEN
        RAISE EXCEPTION 'M2.4-D1 acceptance failed: the invoice scheduler still counts only the bill-to profile pointer or requires that one branch to be approved.';
    END IF;

    SELECT EXISTS (
        SELECT 1
        FROM pg_catalog.pg_index AS i
        JOIN pg_catalog.pg_class AS c ON c.oid = i.indrelid
        JOIN pg_catalog.pg_namespace AS n ON n.oid = c.relnamespace
        WHERE n.nspname = 'public'
          AND c.relname = 'church_subscriptions'
          AND i.indisunique
          AND pg_catalog.pg_get_indexdef(i.indexrelid) LIKE '%(organization_id)%'
    ) INTO v_org_subscription_unique;

    IF v_org_subscription_unique IS FALSE THEN
        RAISE EXCEPTION 'M2.4-D1 acceptance failed: one-subscription-per-organization uniqueness is missing.';
    END IF;

    SELECT EXISTS (
        SELECT 1
        FROM pg_catalog.pg_constraint
        WHERE conrelid = 'public.church_invoices'::regclass
          AND conname = 'church_invoices_subscription_church_currency_fkey'
          AND pg_catalog.pg_get_constraintdef(oid) LIKE '%(subscription_id, church_id, currency)%'
    ) INTO v_invoice_bill_to_fk;

    SELECT EXISTS (
        SELECT 1
        FROM pg_catalog.pg_constraint
        WHERE conrelid = 'public.church_payments'::regclass
          AND conname = 'church_payments_invoice_church_currency_fkey'
          AND pg_catalog.pg_get_constraintdef(oid) LIKE '%(invoice_id, church_id, currency)%'
    ) INTO v_payment_bill_to_fk;

    IF v_invoice_bill_to_fk IS FALSE OR v_payment_bill_to_fk IS FALSE THEN
        RAISE EXCEPTION 'M2.4-D1 acceptance failed: original invoice/payment church-and-currency settlement constraints were not preserved.';
    END IF;

    -- These privileged functions remain inaccessible to direct anon and
    -- authenticated execution. Existing scheduler invocation stays external.
    IF has_function_privilege('anon', 'public.issue_due_church_subscription_invoices()', 'EXECUTE')
       OR has_function_privilege('authenticated', 'public.issue_due_church_subscription_invoices()', 'EXECUTE')
       OR has_function_privilege('anon', 'public.get_billable_member_count(uuid)', 'EXECUTE')
       OR has_function_privilege('authenticated', 'public.get_billable_member_count(uuid)', 'EXECUTE')
       OR has_function_privilege('anon', 'private.church_has_subscription_entitlement(uuid,timestamptz)', 'EXECUTE')
       OR has_function_privilege('authenticated', 'private.church_has_subscription_entitlement(uuid,timestamptz)', 'EXECUTE') THEN
        RAISE EXCEPTION 'M2.4-D1 acceptance failed: a privileged billing or entitlement function is directly executable by a client role.';
    END IF;
END;
$m24d1_acceptance$;