-- BelieversMeet M2.4-D2: organization billing-contact / Owner authorization.
--
-- Depends on M2.3, M2.4-A, M2.4-B and M2.4-D1 candidates.
-- Candidate only. Do not apply before the exact Staging migration-source
-- manifest and replay preflight are accepted. Staging and Production untouched.
--
-- Compatibility:
--   * Existing zero-argument billing RPCs resolve the caller's default
--     organization from profiles.church_id (or a single billing association).
--   * New organization-scoped RPCs accept organization_id for multi-org users.
--   * No Branch Admin, church_admin profile role, or finance role alone grants
--     organization billing authority.
--   * All invoices, payments, checkout attempts and Pesapal settlement remain
--     anchored to church_subscriptions.church_id and its currency.

BEGIN;
SET LOCAL lock_timeout = '5s';
SET LOCAL statement_timeout = '90s';

DO $m24d2_preflight$
BEGIN
    IF to_regclass('public.church_organizations') IS NULL
       OR to_regclass('public.church_organization_branches') IS NULL
       OR to_regclass('public.organization_memberships') IS NULL
       OR to_regclass('public.organization_role_assignments') IS NULL
       OR to_regclass('public.organization_billing_accounts') IS NULL
       OR to_regclass('public.church_subscriptions') IS NULL
       OR to_regclass('private.church_subscription_checkout_attempts') IS NULL
       OR to_regclass('private.organization_audit_log') IS NULL THEN
        RAISE EXCEPTION 'M2.4-D2 requires the organization, billing and checkout foundation.';
    END IF;

    IF NOT EXISTS (
        SELECT 1
        FROM information_schema.columns
        WHERE table_schema = 'public'
          AND table_name = 'organization_memberships'
          AND column_name = 'profile_status_snapshot'
    ) OR NOT EXISTS (
        SELECT 1
        FROM information_schema.columns
        WHERE table_schema = 'public'
          AND table_name = 'organization_memberships'
          AND column_name = 'profile_is_blocked_snapshot'
    ) THEN
        RAISE EXCEPTION 'M2.4-D2 requires the M2.4-B account eligibility snapshots.';
    END IF;

    IF EXISTS (
        SELECT 1
        FROM public.church_subscriptions AS s
        JOIN public.organization_billing_accounts AS ba
          ON ba.organization_id = s.organization_id
        WHERE s.church_id IS DISTINCT FROM ba.bill_to_church_id
    ) THEN
        RAISE EXCEPTION 'M2.4-D2 found a subscription outside its original billing-account bill-to branch.';
    END IF;
END;
$m24d2_preflight$;

-- Only the configured billing contact and active Organization Owner can
-- manage the organization subscription. A Branch Admin, church_admin profile
-- role, Accountant, Treasurer or other finance role does not confer this
-- organization-wide billing permission.
CREATE OR REPLACE FUNCTION private.m2_can_manage_organization_billing(
    p_organization_id uuid,
    p_user_id uuid
)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
    SELECT
        p_organization_id IS NOT NULL
        AND p_user_id IS NOT NULL
        AND EXISTS (
            SELECT 1
            FROM public.profiles AS p
            JOIN public.organization_memberships AS om
              ON om.user_id = p.id
             AND om.organization_id = p_organization_id
            JOIN public.organization_billing_accounts AS ba
              ON ba.organization_id = p_organization_id
            WHERE p.id = p_user_id
              AND p.status = 'active'
              AND COALESCE(p.is_blocked, false) IS FALSE
              AND om.membership_status = 'active'
              AND om.profile_status_snapshot = 'active'
              AND om.profile_is_blocked_snapshot IS FALSE
              AND (
                  ba.billing_contact_user_id = p.id
                  OR EXISTS (
                      SELECT 1
                      FROM public.organization_role_assignments AS ora
                      WHERE ora.organization_id = p_organization_id
                        AND ora.user_id = p.id
                        AND ora.role_code = 'owner'
                        AND ora.assignment_status = 'active'
                        AND ora.revoked_at IS NULL
                  )
              )
        );
$function$;

-- Legacy pages do not pass organization_id. Resolve to the caller's primary
-- branch organization when authorized; otherwise accept exactly one active
-- billing association. Multiple organizations must use the explicit-ID RPC.
CREATE OR REPLACE FUNCTION private.m2_resolve_my_billing_organization(
    p_user_id uuid
)
RETURNS uuid
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_primary_church_id uuid;
    v_organization_id uuid;
    v_candidate_count integer;
BEGIN
    IF p_user_id IS NULL THEN
        RETURN NULL;
    END IF;

    SELECT p.church_id
      INTO v_primary_church_id
      FROM public.profiles AS p
     WHERE p.id = p_user_id;

    IF v_primary_church_id IS NOT NULL THEN
        SELECT b.organization_id
          INTO v_organization_id
          FROM public.church_organization_branches AS b
         WHERE b.church_id = v_primary_church_id;

        IF v_organization_id IS NOT NULL
           AND private.m2_can_manage_organization_billing(v_organization_id, p_user_id) THEN
            RETURN v_organization_id;
        END IF;
    END IF;

    SELECT count(*)::integer
      INTO v_candidate_count
      FROM (
          SELECT DISTINCT om.organization_id
          FROM public.organization_memberships AS om
          JOIN public.organization_billing_accounts AS ba
            ON ba.organization_id = om.organization_id
          WHERE om.user_id = p_user_id
            AND om.membership_status = 'active'
            AND om.profile_status_snapshot = 'active'
            AND om.profile_is_blocked_snapshot IS FALSE
            AND (
                ba.billing_contact_user_id = p_user_id
                OR EXISTS (
                    SELECT 1
                    FROM public.organization_role_assignments AS ora
                    WHERE ora.organization_id = om.organization_id
                      AND ora.user_id = p_user_id
                      AND ora.role_code = 'owner'
                      AND ora.assignment_status = 'active'
                      AND ora.revoked_at IS NULL
                )
            )
      ) AS eligible_organizations;

    IF v_candidate_count = 0 THEN
        RETURN NULL;
    ELSIF v_candidate_count > 1 THEN
        RAISE EXCEPTION 'You manage billing for more than one organization. Open the organization billing workspace and select the organization first.'
            USING ERRCODE = '22023';
    END IF;

    SELECT DISTINCT om.organization_id
      INTO v_organization_id
      FROM public.organization_memberships AS om
      JOIN public.organization_billing_accounts AS ba
        ON ba.organization_id = om.organization_id
     WHERE om.user_id = p_user_id
       AND om.membership_status = 'active'
       AND om.profile_status_snapshot = 'active'
       AND om.profile_is_blocked_snapshot IS FALSE
       AND (
           ba.billing_contact_user_id = p_user_id
           OR EXISTS (
               SELECT 1
               FROM public.organization_role_assignments AS ora
               WHERE ora.organization_id = om.organization_id
                 AND ora.user_id = p_user_id
                 AND ora.role_code = 'owner'
                 AND ora.assignment_status = 'active'
                 AND ora.revoked_at IS NULL
           )
       )
     LIMIT 1;

    RETURN v_organization_id;
END;
$function$;

-- Organization-scoped billing overview. Raw invoice/payment rows are returned
-- only to the configured billing contact or active Organization Owner.
CREATE OR REPLACE FUNCTION public.get_my_organization_subscription_overview(
    p_organization_id uuid
)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_user_id uuid := auth.uid();
    v_organization public.church_organizations%ROWTYPE;
    v_billing_account public.organization_billing_accounts%ROWTYPE;
    v_subscription public.church_subscriptions%ROWTYPE;
    v_church public.churches%ROWTYPE;
    v_member_count integer := 0;
    v_invoices jsonb := '[]'::jsonb;
    v_payments jsonb := '[]'::jsonb;
BEGIN
    IF v_user_id IS NULL THEN
        RAISE EXCEPTION 'Authentication is required.' USING ERRCODE = '42501';
    END IF;

    IF NOT private.m2_can_manage_organization_billing(p_organization_id, v_user_id) THEN
        RAISE EXCEPTION 'Only the organization billing contact or an active Organization Owner can manage subscription billing.'
            USING ERRCODE = '42501';
    END IF;

    SELECT o.*
      INTO v_organization
      FROM public.church_organizations AS o
     WHERE o.id = p_organization_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'The organization could not be found.';
    END IF;

    SELECT ba.*
      INTO v_billing_account
      FROM public.organization_billing_accounts AS ba
     WHERE ba.organization_id = p_organization_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'The organization billing account is not available. Contact BelieversMeet support.';
    END IF;

    SELECT s.*
      INTO v_subscription
      FROM public.church_subscriptions AS s
     WHERE s.organization_id = p_organization_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'The organization subscription record is not available. Contact BelieversMeet support.';
    END IF;

    IF v_subscription.church_id IS DISTINCT FROM v_billing_account.bill_to_church_id THEN
        RAISE EXCEPTION 'The organization subscription bill-to branch does not match its billing account.'
            USING ERRCODE = '23514';
    END IF;

    SELECT c.*
      INTO v_church
      FROM public.churches AS c
     WHERE c.id = v_subscription.church_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'The original subscription bill-to church could not be found.';
    END IF;

    SELECT count(DISTINCT bm.user_id)::integer
      INTO v_member_count
      FROM public.branch_memberships AS bm
     WHERE bm.organization_id = p_organization_id
       AND bm.membership_status = 'active'
       AND bm.is_billable_member IS TRUE
       AND bm.profile_status_snapshot = 'active'
       AND bm.profile_is_blocked_snapshot IS FALSE;

    SELECT COALESCE(
               jsonb_agg(
                   to_jsonb(x)
                   ORDER BY x.issued_at DESC NULLS LAST, x.created_at DESC
               ),
               '[]'::jsonb
           )
      INTO v_invoices
      FROM (
          SELECT i.id, i.invoice_number, i.currency, i.pricing_version,
                 i.billing_interval,
                 CASE i.billing_interval
                     WHEN 'monthly' THEN 1
                     WHEN 'two_months' THEN 2
                     WHEN 'quarterly' THEN 3
                     WHEN 'six_months' THEN 6
                     WHEN 'annual' THEN 12
                 END AS billing_period_months,
                 i.billing_period_start, i.billing_period_end,
                 i.member_count, i.included_members, i.additional_members,
                 i.subtotal_amount, i.discount_percentage, i.discount_amount,
                 i.total_amount, i.status, i.issued_at, i.due_at, i.paid_at,
                 i.grace_expires_at, i.created_at
          FROM public.church_invoices AS i
          WHERE i.church_id = v_subscription.church_id
            AND i.subscription_id = v_subscription.id
          ORDER BY i.issued_at DESC NULLS LAST, i.created_at DESC
          LIMIT 20
      ) AS x;

    SELECT COALESCE(
               jsonb_agg(to_jsonb(x) ORDER BY x.created_at DESC),
               '[]'::jsonb
           )
      INTO v_payments
      FROM (
          SELECT cp.id, cp.invoice_id, i.invoice_number, cp.provider,
                 cp.amount, cp.currency, cp.status, cp.payment_method,
                 cp.provider_status, cp.verified_at, cp.created_at
          FROM public.church_payments AS cp
          JOIN public.church_invoices AS i
            ON i.id = cp.invoice_id
           AND i.church_id = cp.church_id
          WHERE cp.church_id = v_subscription.church_id
          ORDER BY cp.created_at DESC
          LIMIT 20
      ) AS x;

    RETURN pg_catalog.jsonb_build_object(
        'organization', pg_catalog.jsonb_build_object(
            'id', v_organization.id,
            'name', v_organization.name,
            'status', v_organization.status
        ),
        'church', pg_catalog.jsonb_build_object(
            'id', v_church.id,
            'name', v_church.name,
            'status', v_church.status,
            'billing_currency', v_subscription.currency,
            'country_code', v_church.country_code
        ),
        'billing_account', pg_catalog.jsonb_build_object(
            'bill_to_church_id', v_billing_account.bill_to_church_id,
            'billing_currency', v_billing_account.billing_currency,
            'is_billing_contact', (v_billing_account.billing_contact_user_id = v_user_id)
        ),
        'subscription', pg_catalog.jsonb_build_object(
            'id', v_subscription.id,
            'plan_name', v_subscription.plan_name,
            'currency', v_subscription.currency,
            'base_fee', v_subscription.base_fee,
            'included_members', v_subscription.included_members,
            'additional_member_fee', v_subscription.additional_member_fee,
            'pricing_version', v_subscription.pricing_version,
            'billing_interval', v_subscription.billing_interval,
            'billing_period_months',
                CASE v_subscription.billing_interval
                    WHEN 'monthly' THEN 1
                    WHEN 'two_months' THEN 2
                    WHEN 'quarterly' THEN 3
                    WHEN 'six_months' THEN 6
                    WHEN 'annual' THEN 12
                END,
            'supported_billing_terms',
                pg_catalog.jsonb_build_array('monthly','two_months','quarterly','six_months','annual'),
            'status', CASE
                WHEN v_subscription.status = 'trial'
                     AND v_subscription.trial_ends_at <= pg_catalog.clock_timestamp()
                     AND v_subscription.current_period_start <= pg_catalog.clock_timestamp()
                     AND v_subscription.current_period_end > pg_catalog.clock_timestamp()
                THEN 'active'
                ELSE v_subscription.status
            END,
            'trial_starts_at', v_subscription.trial_starts_at,
            'trial_ends_at', v_subscription.trial_ends_at,
            'current_period_start', v_subscription.current_period_start,
            'current_period_end', v_subscription.current_period_end,
            'next_invoice_at', v_subscription.next_invoice_at,
            'grace_period_days', v_subscription.grace_period_days
        ),
        'member_count', v_member_count,
        'pricing', pg_catalog.jsonb_build_object(
            'currency', v_subscription.currency,
            'monthly_base_fee', v_subscription.base_fee,
            'monthly_additional_member_fee', v_subscription.additional_member_fee,
            'is_enabled', true,
            'included_members', v_subscription.included_members,
            'pricing_version', v_subscription.pricing_version
        ),
        'invoices', v_invoices,
        'payments', v_payments
    );
END;
$function$;

-- Backward-compatible wrapper for the existing single-branch billing page.
CREATE OR REPLACE FUNCTION public.get_my_church_subscription_overview()
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_user_id uuid := auth.uid();
    v_organization_id uuid;
BEGIN
    IF v_user_id IS NULL THEN
        RAISE EXCEPTION 'Authentication is required.' USING ERRCODE = '42501';
    END IF;

    v_organization_id := private.m2_resolve_my_billing_organization(v_user_id);

    IF v_organization_id IS NULL THEN
        RAISE EXCEPTION 'You are not the configured billing contact or an active Organization Owner for a subscription.'
            USING ERRCODE = '42501';
    END IF;

    RETURN public.get_my_organization_subscription_overview(v_organization_id);
END;
$function$;

CREATE OR REPLACE FUNCTION public.set_my_organization_subscription_billing_interval(
    p_organization_id uuid,
    p_billing_interval text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_user_id uuid := auth.uid();
    v_subscription public.church_subscriptions%ROWTYPE;
    v_previous_interval text;
BEGIN
    IF v_user_id IS NULL THEN
        RAISE EXCEPTION 'Authentication is required.' USING ERRCODE = '42501';
    END IF;

    IF p_billing_interval IS NULL
       OR p_billing_interval NOT IN ('monthly', 'two_months', 'quarterly', 'six_months', 'annual') THEN
        RAISE EXCEPTION 'Choose a billing term of 1, 2, 3, 6 or 12 months.';
    END IF;

    IF NOT private.m2_can_manage_organization_billing(p_organization_id, v_user_id) THEN
        RAISE EXCEPTION 'Only the organization billing contact or an active Organization Owner can change the billing preference.'
            USING ERRCODE = '42501';
    END IF;

    SELECT s.*
      INTO v_subscription
      FROM public.church_subscriptions AS s
     WHERE s.organization_id = p_organization_id
     FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'The organization subscription record is missing.';
    END IF;

    IF v_subscription.status IN ('exempt', 'cancelled', 'suspended')
       OR v_subscription.is_internal_test IS TRUE THEN
        RAISE EXCEPTION 'The billing preference cannot be changed for this subscription status.';
    END IF;

    IF NOT EXISTS (
        SELECT 1
        FROM public.subscription_price_catalog AS pc
        WHERE pc.currency = v_subscription.currency
          AND pc.is_enabled IS TRUE
    ) THEN
        RAISE EXCEPTION 'Online subscription pricing is not enabled for this organization billing currency.';
    END IF;

    IF EXISTS (
        SELECT 1
        FROM public.church_invoices AS i
        WHERE i.church_id = v_subscription.church_id
          AND i.subscription_id = v_subscription.id
          AND i.status IN ('issued', 'overdue')
    ) THEN
        RAISE EXCEPTION 'Pay or resolve the outstanding invoice before changing the next billing frequency.';
    END IF;

    v_previous_interval := v_subscription.billing_interval;

    IF v_previous_interval = p_billing_interval THEN
        RETURN pg_catalog.jsonb_build_object(
            'success', true,
            'billing_interval', v_subscription.billing_interval,
            'billing_period_months',
                CASE v_subscription.billing_interval
                    WHEN 'monthly' THEN 1
                    WHEN 'two_months' THEN 2
                    WHEN 'quarterly' THEN 3
                    WHEN 'six_months' THEN 6
                    WHEN 'annual' THEN 12
                END,
            'changed', false,
            'message', 'This billing frequency is already selected.'
        );
    END IF;

    UPDATE public.church_subscriptions
       SET billing_interval = p_billing_interval,
           updated_at = pg_catalog.clock_timestamp()
     WHERE id = v_subscription.id
       AND organization_id = p_organization_id;

    INSERT INTO public.subscription_events (
        church_id, subscription_id, event_type, description,
        actor_user_id, metadata
    ) VALUES (
        v_subscription.church_id,
        v_subscription.id,
        'billing_interval_changed',
        'The organization billing contact or Owner changed the frequency for the next automatically issued subscription invoice.',
        v_user_id,
        pg_catalog.jsonb_build_object(
            'organization_id', p_organization_id,
            'previous_interval', v_previous_interval,
            'previous_period_months',
                CASE v_previous_interval
                    WHEN 'monthly' THEN 1
                    WHEN 'two_months' THEN 2
                    WHEN 'quarterly' THEN 3
                    WHEN 'six_months' THEN 6
                    WHEN 'annual' THEN 12
                END,
            'new_interval', p_billing_interval,
            'new_period_months',
                CASE p_billing_interval
                    WHEN 'monthly' THEN 1
                    WHEN 'two_months' THEN 2
                    WHEN 'quarterly' THEN 3
                    WHEN 'six_months' THEN 6
                    WHEN 'annual' THEN 12
                END,
            'effective_at', pg_catalog.clock_timestamp(),
            'applies_to', 'next_automatically_issued_invoice'
        )
    );

    RETURN pg_catalog.jsonb_build_object(
        'success', true,
        'billing_interval', p_billing_interval,
        'billing_period_months',
            CASE p_billing_interval
                WHEN 'monthly' THEN 1
                WHEN 'two_months' THEN 2
                WHEN 'quarterly' THEN 3
                WHEN 'six_months' THEN 6
                WHEN 'annual' THEN 12
            END,
        'changed', true,
        'message', 'Billing term saved. BelieversMeet will use it for the next automatically issued invoice.'
    );
END;
$function$;

CREATE OR REPLACE FUNCTION public.set_my_church_subscription_billing_interval(
    p_billing_interval text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_user_id uuid := auth.uid();
    v_organization_id uuid;
BEGIN
    IF v_user_id IS NULL THEN
        RAISE EXCEPTION 'Authentication is required.' USING ERRCODE = '42501';
    END IF;

    v_organization_id := private.m2_resolve_my_billing_organization(v_user_id);

    IF v_organization_id IS NULL THEN
        RAISE EXCEPTION 'Only the configured organization billing contact or an active Organization Owner can change the billing preference.'
            USING ERRCODE = '42501';
    END IF;

    RETURN public.set_my_organization_subscription_billing_interval(
        v_organization_id,
        p_billing_interval
    );
END;
$function$;

-- New organization-scoped checkout entry point. Every created/reused payment,
-- invoice and checkout attempt uses the subscription's unchanged bill-to ID.
CREATE OR REPLACE FUNCTION public.begin_organization_subscription_checkout(
    p_organization_id uuid,
    p_request_id uuid,
    p_billing_interval text,
    p_invoice_id uuid DEFAULT NULL::uuid
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_user_id uuid := auth.uid();
    v_subscription public.church_subscriptions%ROWTYPE;
    v_bill_to_church_id uuid;
    v_invoice public.church_invoices%ROWTYPE;
    v_payment public.church_payments%ROWTYPE;
    v_attempt private.church_subscription_checkout_attempts%ROWTYPE;
    v_merchant_reference text;
BEGIN
    IF v_user_id IS NULL OR p_request_id IS NULL THEN
        RAISE EXCEPTION 'Sign-in and a valid checkout request ID are required.'
            USING ERRCODE = '42501';
    END IF;

    IF p_invoice_id IS NULL THEN
        RAISE EXCEPTION 'No invoice was selected. BelieversMeet issues subscription invoices automatically when billing is due; only issued invoices can be paid.';
    END IF;

    IF p_billing_interval IS NULL
       OR p_billing_interval NOT IN ('monthly', 'two_months', 'quarterly', 'six_months', 'annual') THEN
        RAISE EXCEPTION 'Choose the billing term shown on the issued invoice.';
    END IF;

    IF NOT private.m2_can_manage_organization_billing(p_organization_id, v_user_id) THEN
        RAISE EXCEPTION 'Only the organization billing contact or an active Organization Owner can pay a subscription invoice.'
            USING ERRCODE = '42501';
    END IF;

    SELECT s.*
      INTO v_subscription
      FROM public.church_subscriptions AS s
     WHERE s.organization_id = p_organization_id
     FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'The organization subscription record is missing. Contact BelieversMeet support.';
    END IF;

    v_bill_to_church_id := v_subscription.church_id;

    IF v_subscription.status = 'exempt'
       OR v_subscription.is_internal_test IS TRUE THEN
        RAISE EXCEPTION 'This organization subscription is not eligible for online payment.';
    END IF;

    -- Idempotent replay: the same request ID never creates another payment.
    SELECT a.*
      INTO v_attempt
      FROM private.church_subscription_checkout_attempts AS a
     WHERE a.church_id = v_bill_to_church_id
       AND a.request_id = p_request_id
     FOR UPDATE;

    IF FOUND THEN
        IF v_attempt.state = 'ready' THEN
            RETURN pg_catalog.jsonb_build_object(
                'attempt_id', v_attempt.id,
                'state', v_attempt.state,
                'merchant_reference', v_attempt.merchant_reference,
                'redirect_url', v_attempt.redirect_url,
                'provider_tracking_id', v_attempt.provider_tracking_id,
                'invoice_id', v_attempt.invoice_id
            );
        END IF;

        RETURN pg_catalog.jsonb_build_object(
            'attempt_id', v_attempt.id,
            'state', v_attempt.state,
            'merchant_reference', v_attempt.merchant_reference,
            'invoice_id', v_attempt.invoice_id,
            'message', CASE
                WHEN v_attempt.state = 'completed' THEN 'This invoice is already paid.'
                WHEN v_attempt.state IN ('submitting', 'review') THEN 'This payment attempt is already being processed or needs reconciliation. Do not pay again.'
                WHEN v_attempt.state = 'failed' THEN 'This attempt failed before payment completion. Start a fresh payment attempt for the same issued invoice.'
                ELSE 'This checkout request is already reserved.'
            END
        );
    END IF;

    SELECT i.*
      INTO v_invoice
      FROM public.church_invoices AS i
     WHERE i.id = p_invoice_id
       AND i.church_id = v_bill_to_church_id
       AND i.subscription_id = v_subscription.id
     FOR UPDATE;

    IF NOT FOUND OR v_invoice.status NOT IN ('issued', 'overdue') THEN
        RAISE EXCEPTION 'The selected invoice is not payable for this organization.';
    END IF;

    IF v_invoice.currency <> v_subscription.currency
       OR v_invoice.billing_interval <> p_billing_interval THEN
        RAISE EXCEPTION 'Invoice currency or billing frequency does not match this organization subscription.';
    END IF;

    -- Reuse an active/ambiguous attempt. Do not create a duplicate provider order.
    SELECT a.*
      INTO v_attempt
      FROM private.church_subscription_checkout_attempts AS a
     WHERE a.invoice_id = v_invoice.id
       AND a.state IN ('reserved', 'submitting', 'ready', 'review')
     ORDER BY a.created_at DESC
     LIMIT 1
     FOR UPDATE;

    IF FOUND THEN
        RETURN pg_catalog.jsonb_build_object(
            'attempt_id', v_attempt.id,
            'state', v_attempt.state,
            'merchant_reference', v_attempt.merchant_reference,
            'redirect_url', v_attempt.redirect_url,
            'provider_tracking_id', v_attempt.provider_tracking_id,
            'invoice_id', v_invoice.id,
            'message', CASE
                WHEN v_attempt.state = 'ready' THEN 'Continue the existing checkout.'
                WHEN v_attempt.state = 'review' THEN 'This payment needs reconciliation. Do not pay again.'
                ELSE 'This payment attempt is already being processed. Do not pay again.'
            END
        );
    END IF;

    IF EXISTS (
        SELECT 1
        FROM public.church_payments AS cp
        WHERE cp.invoice_id = v_invoice.id
          AND cp.church_id = v_bill_to_church_id
          AND cp.status = 'pending'
          AND cp.provider_order_id IS NOT NULL
          AND NOT EXISTS (
              SELECT 1
              FROM private.church_subscription_checkout_attempts AS a
              WHERE a.payment_id = cp.id
          )
    ) THEN
        RAISE EXCEPTION 'An existing Pesapal order for this invoice needs reconciliation. Do not pay again; contact BelieversMeet support.';
    END IF;

    SELECT cp.*
      INTO v_payment
      FROM public.church_payments AS cp
     WHERE cp.invoice_id = v_invoice.id
       AND cp.church_id = v_bill_to_church_id
       AND cp.status = 'pending'
       AND cp.provider_order_id IS NULL
       AND NOT EXISTS (
           SELECT 1
           FROM private.church_subscription_checkout_attempts AS a
           WHERE a.payment_id = cp.id
       )
     ORDER BY cp.created_at DESC
     LIMIT 1
     FOR UPDATE;

    IF NOT FOUND THEN
        INSERT INTO public.church_payments (
            church_id, invoice_id, provider, amount, currency, status
        ) VALUES (
            v_bill_to_church_id, v_invoice.id, 'pesapal',
            v_invoice.total_amount, v_invoice.currency, 'pending'
        )
        RETURNING * INTO v_payment;
    END IF;

    v_merchant_reference := 'BM-SUB-' ||
        pg_catalog.upper(pg_catalog.replace(pg_catalog.gen_random_uuid()::text, '-', ''));

    INSERT INTO private.church_subscription_checkout_attempts (
        church_id, subscription_id, invoice_id, payment_id,
        request_id, merchant_reference, created_by
    ) VALUES (
        v_bill_to_church_id, v_subscription.id, v_invoice.id, v_payment.id,
        p_request_id, v_merchant_reference, v_user_id
    )
    RETURNING * INTO v_attempt;

    RETURN pg_catalog.jsonb_build_object(
        'attempt_id', v_attempt.id,
        'state', v_attempt.state,
        'merchant_reference', v_attempt.merchant_reference,
        'invoice_id', v_invoice.id,
        'invoice_number', v_invoice.invoice_number,
        'payment_id', v_payment.id,
        'amount', v_invoice.total_amount,
        'currency', v_invoice.currency,
        'billing_interval', v_invoice.billing_interval,
        'billing_period_start', v_invoice.billing_period_start,
        'billing_period_end', v_invoice.billing_period_end
    );
END;
$function$;

-- Compatibility wrapper for the current church billing page.
CREATE OR REPLACE FUNCTION public.begin_church_subscription_checkout(
    p_request_id uuid,
    p_billing_interval text,
    p_invoice_id uuid DEFAULT NULL::uuid
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_user_id uuid := auth.uid();
    v_organization_id uuid;
BEGIN
    IF v_user_id IS NULL THEN
        RAISE EXCEPTION 'Authentication is required.' USING ERRCODE = '42501';
    END IF;

    v_organization_id := private.m2_resolve_my_billing_organization(v_user_id);

    IF v_organization_id IS NULL THEN
        RAISE EXCEPTION 'Only the configured organization billing contact or an active Organization Owner can pay a subscription invoice.'
            USING ERRCODE = '42501';
    END IF;

    RETURN public.begin_organization_subscription_checkout(
        v_organization_id,
        p_request_id,
        p_billing_interval,
        p_invoice_id
    );
END;
$function$;

-- Members can ask whether their own primary branch is entitled. The branch
-- approval check remains branch-specific while the subscription is found by
-- organization; past-due grace is still evaluated on the original bill-to row.
CREATE OR REPLACE FUNCTION public.get_my_subscription_entitlement()
RETURNS TABLE(
    has_subscription_entitlement boolean,
    subscription_status text,
    trial_ends_at timestamptz,
    current_period_end timestamptz,
    next_invoice_at timestamptz,
    grace_expires_at timestamptz
)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_user_id uuid := auth.uid();
    v_church_id uuid;
    v_organization_id uuid;
    v_church_approved boolean := false;
    v_subscription public.church_subscriptions%ROWTYPE;
    v_status text;
    v_grace_expires_at timestamptz;
    v_subscription_entitled boolean := false;
    v_now timestamptz := pg_catalog.statement_timestamp();
BEGIN
    IF v_user_id IS NULL THEN
        RAISE EXCEPTION 'Authentication is required.' USING ERRCODE = '42501';
    END IF;

    SELECT p.church_id
      INTO v_church_id
      FROM public.profiles AS p
     WHERE p.id = v_user_id;

    IF NOT FOUND OR v_church_id IS NULL THEN
        RETURN QUERY
        SELECT false, NULL::text, NULL::timestamptz,
               NULL::timestamptz, NULL::timestamptz, NULL::timestamptz;
        RETURN;
    END IF;

    SELECT b.organization_id, (c.status = 'approved')
      INTO v_organization_id, v_church_approved
      FROM public.church_organization_branches AS b
      JOIN public.churches AS c ON c.id = b.church_id
     WHERE b.church_id = v_church_id;

    IF NOT FOUND THEN
        RETURN QUERY
        SELECT false, NULL::text, NULL::timestamptz,
               NULL::timestamptz, NULL::timestamptz, NULL::timestamptz;
        RETURN;
    END IF;

    SELECT s.*
      INTO v_subscription
      FROM public.church_subscriptions AS s
     WHERE s.organization_id = v_organization_id;

    IF NOT FOUND THEN
        RETURN QUERY
        SELECT false, NULL::text, NULL::timestamptz,
               NULL::timestamptz, NULL::timestamptz, NULL::timestamptz;
        RETURN;
    END IF;

    v_status := v_subscription.status;
    v_subscription_entitled :=
        COALESCE(v_church_approved, false)
        AND private.church_has_subscription_entitlement(v_church_id, v_now);

    IF v_status = 'trial'
       AND v_subscription.trial_ends_at <= v_now
       AND v_subscription.current_period_start <= v_now
       AND v_subscription.current_period_end > v_now THEN
        v_status := 'active';
    END IF;

    IF v_status = 'past_due' AND v_subscription_entitled THEN
        SELECT min(i.grace_expires_at)
          INTO v_grace_expires_at
          FROM public.church_invoices AS i
         WHERE i.church_id = v_subscription.church_id
           AND i.subscription_id = v_subscription.id
           AND i.status IN ('issued', 'overdue')
           AND i.paid_at IS NULL
           AND i.issued_at IS NOT NULL
           AND i.issued_at <= v_now
           AND i.grace_period_days_snapshot IS NOT NULL
           AND i.grace_expires_at IS NOT NULL
           AND i.grace_expires_at > v_now
           AND NOT EXISTS (
               SELECT 1
               FROM public.church_payments AS cp
               WHERE cp.invoice_id = i.id
                 AND cp.church_id = v_subscription.church_id
                 AND cp.status = 'completed'
           );
    END IF;

    RETURN QUERY
    SELECT v_subscription_entitled,
           v_status,
           v_subscription.trial_ends_at,
           v_subscription.current_period_end,
           v_subscription.next_invoice_at,
           v_grace_expires_at;
END;
$function$;

-- Keep legacy church.subscription_status display fields aligned with the
-- organization subscription after invoice issuance, Pesapal settlement, trial
-- extension, or administrative status changes. This never changes churches.status
-- (approval) and never changes invoice/payment bill-to relationships.
CREATE OR REPLACE FUNCTION private.m2_sync_organization_subscription_legacy_status()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
BEGIN
    UPDATE public.churches AS c
       SET subscription_status = NEW.status,
           trial_ends_at = COALESCE(NEW.trial_ends_at, c.trial_ends_at)
      FROM public.church_organization_branches AS b
     WHERE b.organization_id = NEW.organization_id
       AND b.church_id = c.id;

    RETURN NEW;
END;
$function$;

CREATE TRIGGER m2_sync_organization_subscription_status_after_write
AFTER INSERT OR UPDATE OF status, trial_ends_at
ON public.church_subscriptions
FOR EACH ROW
EXECUTE FUNCTION private.m2_sync_organization_subscription_legacy_status();

-- Return the current branch identity but the organization's shared subscription
-- status/trial dates, rather than the branch's potentially stale legacy snapshot.
CREATE OR REPLACE FUNCTION public.get_my_church_subscription()
RETURNS TABLE(
    id uuid,
    name text,
    subscription_status text,
    trial_ends_at timestamptz
)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_user_id uuid := auth.uid();
    v_church_id uuid;
    v_organization_id uuid;
BEGIN
    IF v_user_id IS NULL THEN
        RETURN;
    END IF;

    SELECT p.church_id
      INTO v_church_id
      FROM public.profiles AS p
     WHERE p.id = v_user_id
       AND p.status = 'active'
       AND COALESCE(p.is_blocked, false) IS FALSE;

    IF v_church_id IS NULL THEN
        RETURN;
    END IF;

    SELECT b.organization_id
      INTO v_organization_id
      FROM public.church_organization_branches AS b
     WHERE b.church_id = v_church_id;

    IF v_organization_id IS NULL THEN
        RETURN;
    END IF;

    RETURN QUERY
    SELECT c.id, c.name, s.status, s.trial_ends_at
    FROM public.churches AS c
    JOIN public.church_subscriptions AS s
      ON s.organization_id = v_organization_id
    WHERE c.id = v_church_id;
END;
$function$;

-- Permit only an active Organization Owner to transfer billing-contact
-- responsibility to another active member of the same organization.
-- The original bill-to branch, subscription ID, currency and payment history
-- are not changed by a billing-contact update.
CREATE OR REPLACE FUNCTION public.set_my_organization_billing_contact(
    p_organization_id uuid,
    p_billing_contact_user_id uuid
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_user_id uuid := auth.uid();
    v_previous_contact_user_id uuid;
BEGIN
    IF v_user_id IS NULL THEN
        RAISE EXCEPTION 'Authentication is required.'
            USING ERRCODE = '42501';
    END IF;

    IF p_organization_id IS NULL OR p_billing_contact_user_id IS NULL THEN
        RAISE EXCEPTION 'Choose an active organization member as the billing contact.'
            USING ERRCODE = '22023';
    END IF;

    IF NOT EXISTS (
        SELECT 1
        FROM public.profiles AS p
        JOIN public.organization_memberships AS om
          ON om.user_id = p.id
         AND om.organization_id = p_organization_id
        JOIN public.organization_role_assignments AS ora
          ON ora.organization_id = om.organization_id
         AND ora.user_id = om.user_id
        WHERE p.id = v_user_id
          AND p.status = 'active'
          AND COALESCE(p.is_blocked, false) IS FALSE
          AND om.membership_status = 'active'
          AND om.profile_status_snapshot = 'active'
          AND om.profile_is_blocked_snapshot IS FALSE
          AND ora.role_code = 'owner'
          AND ora.assignment_status = 'active'
          AND ora.revoked_at IS NULL
    ) THEN
        RAISE EXCEPTION 'Only an active Organization Owner can change the billing contact.'
            USING ERRCODE = '42501';
    END IF;

    IF NOT EXISTS (
        SELECT 1
        FROM public.profiles AS p
        JOIN public.organization_memberships AS om
          ON om.user_id = p.id
         AND om.organization_id = p_organization_id
        WHERE p.id = p_billing_contact_user_id
          AND p.status = 'active'
          AND COALESCE(p.is_blocked, false) IS FALSE
          AND om.membership_status = 'active'
          AND om.profile_status_snapshot = 'active'
          AND om.profile_is_blocked_snapshot IS FALSE
    ) THEN
        RAISE EXCEPTION 'The new billing contact must be an active, unblocked member of this organization.'
            USING ERRCODE = '22023';
    END IF;

    SELECT ba.billing_contact_user_id
      INTO v_previous_contact_user_id
      FROM public.organization_billing_accounts AS ba
     WHERE ba.organization_id = p_organization_id
     FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'The organization billing account is not available.';
    END IF;

    IF v_previous_contact_user_id IS NOT DISTINCT FROM p_billing_contact_user_id THEN
        RETURN pg_catalog.jsonb_build_object(
            'success', true,
            'changed', false,
            'billing_contact_user_id', p_billing_contact_user_id,
            'message', 'This member is already the organization billing contact.'
        );
    END IF;

    UPDATE public.organization_billing_accounts
       SET billing_contact_user_id = p_billing_contact_user_id,
           updated_at = pg_catalog.statement_timestamp()
     WHERE organization_id = p_organization_id;

    INSERT INTO private.organization_audit_log (
        organization_id,
        branch_church_id,
        actor_user_id,
        target_user_id,
        action,
        details
    ) VALUES (
        p_organization_id,
        NULL,
        v_user_id,
        p_billing_contact_user_id,
        'organization_billing_contact_changed',
        pg_catalog.jsonb_build_object(
            'previous_billing_contact_user_id', v_previous_contact_user_id,
            'new_billing_contact_user_id', p_billing_contact_user_id
        )
    );

    RETURN pg_catalog.jsonb_build_object(
        'success', true,
        'changed', true,
        'billing_contact_user_id', p_billing_contact_user_id,
        'message', 'Organization billing contact updated.'
    );
END;
$function$;

-- Private helper functions are not public RPC endpoints.
REVOKE ALL ON FUNCTION private.m2_can_manage_organization_billing(uuid, uuid)
    FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION private.m2_resolve_my_billing_organization(uuid)
    FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION private.m2_sync_organization_subscription_legacy_status()
    FROM PUBLIC, anon, authenticated;

-- New organization-scoped billing RPCs are authenticated-only. Existing
-- single-branch RPC signatures retain their existing authenticated grants.
REVOKE ALL ON FUNCTION public.get_my_organization_subscription_overview(uuid)
    FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_my_organization_subscription_overview(uuid)
    TO authenticated;

REVOKE ALL ON FUNCTION public.set_my_organization_subscription_billing_interval(uuid, text)
    FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.set_my_organization_subscription_billing_interval(uuid, text)
    TO authenticated;

REVOKE ALL ON FUNCTION public.begin_organization_subscription_checkout(uuid, uuid, text, uuid)
    FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.begin_organization_subscription_checkout(uuid, uuid, text, uuid)
    TO authenticated;
REVOKE ALL ON FUNCTION public.set_my_organization_billing_contact(uuid, uuid)
    FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.set_my_organization_billing_contact(uuid, uuid)
    TO authenticated;

COMMENT ON FUNCTION private.m2_can_manage_organization_billing(uuid, uuid) IS
    'M2.4-D2 permits organization subscription billing only to the configured billing contact or an active Organization Owner with an active eligible organization membership.';
COMMENT ON FUNCTION private.m2_sync_organization_subscription_legacy_status() IS
    'M2.4-D2 synchronizes legacy per-church subscription display fields from the one organization subscription without changing church approval state.';
COMMENT ON FUNCTION private.m2_resolve_my_billing_organization(uuid) IS
    'M2.4-D2 resolves the legacy billing page context without guessing when a user manages multiple organizations.';
COMMENT ON FUNCTION public.get_my_organization_subscription_overview(uuid) IS
    'M2.4-D2 organization-scoped billing overview. Returns original bill-to invoices and payments only to the configured billing contact or active Organization Owner.';
COMMENT ON FUNCTION public.set_my_organization_subscription_billing_interval(uuid, text) IS
    'M2.4-D2 changes the next billing frequency only for the configured organization billing contact or active Organization Owner.';
COMMENT ON FUNCTION public.set_my_organization_billing_contact(uuid, uuid) IS
    'M2.4-D2 permits an active Organization Owner to assign the billing contact to another active eligible organization member and writes a private audit entry.';
COMMENT ON FUNCTION public.begin_organization_subscription_checkout(uuid, uuid, text, uuid) IS
    'M2.4-D2 starts an idempotent Pesapal checkout for the original bill-to invoice, authorized only for the configured billing contact or active Organization Owner.';

COMMIT;