-- M2.4-D2 organization billing authorization acceptance checks.
-- Read-only. Run after M2.3, M2.4-A/B/C, M2.4-D1 and M2.4-D2 on isolated
-- Staging/Preview. These checks do not create payment attempts or issue invoices.
-- Never run against Production.

DO $m24d2_acceptance$
DECLARE
    v_authorizer_definition text;
    v_resolver_definition text;
    v_overview_definition text;
    v_checkout_definition text;
    v_interval_definition text;
    v_entitlement_definition text;
    v_legacy_subscription_definition text;
    v_status_sync_definition text;
    v_billing_contact_setter_definition text;
    v_trigger_exists boolean;
BEGIN
    IF to_regclass('public.church_organizations') IS NULL
       OR to_regclass('public.organization_memberships') IS NULL
       OR to_regclass('public.organization_role_assignments') IS NULL
       OR to_regclass('public.organization_billing_accounts') IS NULL THEN
        RAISE EXCEPTION 'M2.4-D2 acceptance failed: organization billing tables are missing.';
    END IF;

    SELECT pg_catalog.pg_get_functiondef(
        'private.m2_can_manage_organization_billing(uuid,uuid)'::regprocedure
    ) INTO v_authorizer_definition;

    IF v_authorizer_definition NOT LIKE '%billing_contact_user_id = p.id%'
       OR v_authorizer_definition NOT LIKE '%ora.role_code = ''owner''%'
       OR v_authorizer_definition NOT LIKE '%ora.assignment_status = ''active''%'
       OR v_authorizer_definition NOT LIKE '%om.membership_status = ''active''%'
       OR v_authorizer_definition NOT LIKE '%om.profile_status_snapshot = ''active''%'
       OR v_authorizer_definition NOT LIKE '%om.profile_is_blocked_snapshot IS FALSE%'
       OR v_authorizer_definition LIKE '%branch_role_assignments%'
       OR v_authorizer_definition LIKE '%church_financial_user_roles%' THEN
        RAISE EXCEPTION 'M2.4-D2 acceptance failed: billing authorization is not restricted to eligible billing contacts and active Organization Owners.';
    END IF;

    SELECT pg_catalog.pg_get_functiondef(
        'private.m2_resolve_my_billing_organization(uuid)'::regprocedure
    ) INTO v_resolver_definition;

    IF v_resolver_definition NOT LIKE '%v_candidate_count > 1%'
       OR v_resolver_definition NOT LIKE '%m2_can_manage_organization_billing%' THEN
        RAISE EXCEPTION 'M2.4-D2 acceptance failed: the legacy billing context resolver does not reject ambiguous multiple-organization access.';
    END IF;

    SELECT pg_catalog.pg_get_functiondef(
        'public.get_my_organization_subscription_overview(uuid)'::regprocedure
    ) INTO v_overview_definition;

    IF v_overview_definition NOT LIKE '%m2_can_manage_organization_billing%'
       OR v_overview_definition NOT LIKE '%i.church_id = v_subscription.church_id%'
       OR v_overview_definition NOT LIKE '%cp.church_id = v_subscription.church_id%'
       OR v_overview_definition NOT LIKE '%count(DISTINCT bm.user_id)%'
       OR v_overview_definition NOT LIKE '%bm.is_billable_member IS TRUE%' THEN
        RAISE EXCEPTION 'M2.4-D2 acceptance failed: organization billing overview exposes data without owner/contact authorization or uses the wrong bill-to/member scope.';
    END IF;

    SELECT pg_catalog.pg_get_functiondef(
        'public.set_my_organization_subscription_billing_interval(uuid,text)'::regprocedure
    ) INTO v_interval_definition;

    IF v_interval_definition NOT LIKE '%m2_can_manage_organization_billing%'
       OR v_interval_definition NOT LIKE '%WHERE i.church_id = v_subscription.church_id%'
       OR v_interval_definition NOT LIKE '%church_id, subscription_id, event_type%' THEN
        RAISE EXCEPTION 'M2.4-D2 acceptance failed: billing interval changes are not authorized or are detached from the original bill-to anchor.';
    END IF;

    SELECT pg_catalog.pg_get_functiondef(
        'public.begin_organization_subscription_checkout(uuid,uuid,text,uuid)'::regprocedure
    ) INTO v_checkout_definition;

    IF v_checkout_definition NOT LIKE '%m2_can_manage_organization_billing%'
       OR v_checkout_definition NOT LIKE '%v_bill_to_church_id := v_subscription.church_id%'
       OR v_checkout_definition NOT LIKE '%church_payments%'
       OR v_checkout_definition NOT LIKE '%church_subscription_checkout_attempts%'
       OR v_checkout_definition NOT LIKE '%a.church_id = v_bill_to_church_id%'
       OR v_checkout_definition NOT LIKE '%cp.church_id = v_bill_to_church_id%' THEN
        RAISE EXCEPTION 'M2.4-D2 acceptance failed: organization checkout does not enforce billing authority, idempotency and the original bill-to branch anchor.';
    END IF;

    -- The legacy wrappers must route through the same organization authorization
    -- rather than retaining the old profile.role='church_admin' requirement.
    IF pg_catalog.pg_get_functiondef(
        'public.get_my_church_subscription_overview()'::regprocedure
    ) NOT LIKE '%m2_resolve_my_billing_organization%'
       OR pg_catalog.pg_get_functiondef(
        'public.set_my_church_subscription_billing_interval(text)'::regprocedure
    ) NOT LIKE '%m2_resolve_my_billing_organization%'
       OR pg_catalog.pg_get_functiondef(
        'public.begin_church_subscription_checkout(uuid,text,uuid)'::regprocedure
    ) NOT LIKE '%m2_resolve_my_billing_organization%' THEN
        RAISE EXCEPTION 'M2.4-D2 acceptance failed: an existing billing RPC bypasses the organization billing authorization resolver.';
    END IF;

    SELECT pg_catalog.pg_get_functiondef(
        'public.get_my_subscription_entitlement()'::regprocedure
    ) INTO v_entitlement_definition;

    IF v_entitlement_definition NOT LIKE '%b.organization_id%'
       OR v_entitlement_definition NOT LIKE '%s.organization_id = v_organization_id%'
       OR v_entitlement_definition NOT LIKE '%i.church_id = v_subscription.church_id%'
       OR v_entitlement_definition NOT LIKE '%c.status = ''approved''%' THEN
        RAISE EXCEPTION 'M2.4-D2 acceptance failed: member entitlement is not organization-aware while retaining branch approval and original bill-to grace scope.';
    END IF;

    SELECT pg_catalog.pg_get_functiondef(
        'public.get_my_church_subscription()'::regprocedure
    ) INTO v_legacy_subscription_definition;

    IF v_legacy_subscription_definition NOT LIKE '%b.organization_id%'
       OR v_legacy_subscription_definition NOT LIKE '%s.organization_id = v_organization_id%' THEN
        RAISE EXCEPTION 'M2.4-D2 acceptance failed: the legacy subscription status RPC still reads only a branch-local subscription snapshot.';
    END IF;

    SELECT pg_catalog.pg_get_functiondef(
        'public.set_my_organization_billing_contact(uuid,uuid)'::regprocedure
    ) INTO v_billing_contact_setter_definition;

    IF v_billing_contact_setter_definition NOT LIKE '%ora.role_code = ''owner''%'
       OR v_billing_contact_setter_definition NOT LIKE '%p_billing_contact_user_id%'
       OR v_billing_contact_setter_definition NOT LIKE '%organization_billing_contact_changed%'
       OR v_billing_contact_setter_definition NOT LIKE '%organization_audit_log%'
       OR v_billing_contact_setter_definition LIKE '%bill_to_church_id =%' THEN
        RAISE EXCEPTION 'M2.4-D2 acceptance failed: billing-contact transfer is not Owner-only, organization-scoped, audited, or it attempts to change the original bill-to anchor.';
    END IF;

    SELECT pg_catalog.pg_get_functiondef(
        'private.m2_sync_organization_subscription_legacy_status()'::regprocedure
    ) INTO v_status_sync_definition;

    IF v_status_sync_definition NOT LIKE '%b.organization_id = NEW.organization_id%'
       OR v_status_sync_definition NOT LIKE '%subscription_status = NEW.status%'
       OR v_status_sync_definition LIKE '%SET status = NEW.status%' THEN
        RAISE EXCEPTION 'M2.4-D2 acceptance failed: the subscription status sync is not organization-scoped or attempts to change church approval.';
    END IF;

    SELECT EXISTS (
        SELECT 1
        FROM pg_catalog.pg_trigger AS t
        JOIN pg_catalog.pg_class AS c ON c.oid = t.tgrelid
        JOIN pg_catalog.pg_namespace AS n ON n.oid = c.relnamespace
        WHERE n.nspname = 'public'
          AND c.relname = 'church_subscriptions'
          AND t.tgname = 'm2_sync_organization_subscription_status_after_write'
          AND NOT t.tgisinternal
    ) INTO v_trigger_exists;

    IF v_trigger_exists IS FALSE THEN
        RAISE EXCEPTION 'M2.4-D2 acceptance failed: organization subscription status synchronization trigger is missing.';
    END IF;

    -- Private functions remain inaccessible to direct client execution.
    IF has_function_privilege('anon', 'private.m2_can_manage_organization_billing(uuid,uuid)', 'EXECUTE')
       OR has_function_privilege('authenticated', 'private.m2_can_manage_organization_billing(uuid,uuid)', 'EXECUTE')
       OR has_function_privilege('anon', 'private.m2_resolve_my_billing_organization(uuid)', 'EXECUTE')
       OR has_function_privilege('authenticated', 'private.m2_resolve_my_billing_organization(uuid)', 'EXECUTE')
       OR has_function_privilege('anon', 'private.m2_sync_organization_subscription_legacy_status()', 'EXECUTE')
       OR has_function_privilege('authenticated', 'private.m2_sync_organization_subscription_legacy_status()', 'EXECUTE') THEN
        RAISE EXCEPTION 'M2.4-D2 acceptance failed: a private billing helper or trigger function is executable directly by a client role.';
    END IF;

    -- New public RPCs are authenticated-only; existing compatibility RPCs
    -- retain their existing authenticated grants but never expose anon access.
    IF has_function_privilege('anon', 'public.get_my_organization_subscription_overview(uuid)', 'EXECUTE')
       OR NOT has_function_privilege('authenticated', 'public.get_my_organization_subscription_overview(uuid)', 'EXECUTE')
       OR has_function_privilege('anon', 'public.set_my_organization_subscription_billing_interval(uuid,text)', 'EXECUTE')
       OR NOT has_function_privilege('authenticated', 'public.set_my_organization_subscription_billing_interval(uuid,text)', 'EXECUTE')
       OR has_function_privilege('anon', 'public.begin_organization_subscription_checkout(uuid,uuid,text,uuid)', 'EXECUTE')
       OR NOT has_function_privilege('authenticated', 'public.begin_organization_subscription_checkout(uuid,uuid,text,uuid)', 'EXECUTE')
       OR has_function_privilege('anon', 'public.set_my_organization_billing_contact(uuid,uuid)', 'EXECUTE')
       OR NOT has_function_privilege('authenticated', 'public.set_my_organization_billing_contact(uuid,uuid)', 'EXECUTE') THEN
        RAISE EXCEPTION 'M2.4-D2 acceptance failed: new organization billing RPC grants are too broad or authenticated access is missing.';
    END IF;
END;
$m24d2_acceptance$;