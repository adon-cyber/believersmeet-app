-- BelieversMeet Staging migration applied as 20261219132512.
-- Church Admin subscription checkout, prepayment and verified Pesapal settlement.
-- The fail-closed preflight and PostgreSQL 17 runtime contract are retained.
-- Amounts, membership counts and billing periods are calculated server-side.
-- Active subscription access is never changed by a pending/failed payment.
-- The preflight below is read-only and must pass before any schema object is created.

BEGIN;

DO $preflight$
DECLARE
    v_missing_roles text;
    v_missing_relations text;
    v_missing_columns text;
    v_helper_count integer;
    v_secure_helper_count integer;
BEGIN
    IF current_user IS DISTINCT FROM 'postgres' THEN
        RAISE EXCEPTION
            'Refusing subscription checkout migration: expected postgres owner, current_user=%',
            current_user;
    END IF;

    IF to_regnamespace('auth') IS NULL
       OR to_regnamespace('private') IS NULL THEN
        RAISE EXCEPTION
            'Refusing subscription checkout migration: required auth/private schemas are missing.';
    END IF;

    SELECT string_agg(required.role_name, ', ' ORDER BY required.role_name)
      INTO v_missing_roles
      FROM (VALUES ('anon'), ('authenticated'), ('service_role')) AS required(role_name)
     WHERE NOT EXISTS (
         SELECT 1 FROM pg_catalog.pg_roles AS db_role
          WHERE db_role.rolname = required.role_name
     );

    IF v_missing_roles IS NOT NULL THEN
        RAISE EXCEPTION
            'Refusing subscription checkout migration: required Supabase roles are missing: %',
            v_missing_roles;
    END IF;

    IF to_regprocedure('auth.uid()') IS NULL
       OR to_regprocedure('auth.role()') IS NULL THEN
        RAISE EXCEPTION
            'Refusing subscription checkout migration: auth.uid() and auth.role() must exist.';
    END IF;

    SELECT string_agg(format('%I.%I', required.schema_name, required.relation_name), ', '
                      ORDER BY required.schema_name, required.relation_name)
      INTO v_missing_relations
      FROM (
          VALUES
              ('auth', 'users'),
              ('public', 'churches'),
              ('public', 'profiles'),
              ('public', 'church_subscriptions'),
              ('public', 'subscription_price_catalog'),
              ('public', 'church_invoices'),
              ('public', 'church_payments'),
              ('public', 'subscription_events')
      ) AS required(schema_name, relation_name)
      LEFT JOIN pg_catalog.pg_namespace AS ns
        ON ns.nspname = required.schema_name
      LEFT JOIN pg_catalog.pg_class AS base_relation
        ON base_relation.relnamespace = ns.oid
       AND base_relation.relname = required.relation_name
       AND base_relation.relkind IN ('r', 'p')
     WHERE base_relation.oid IS NULL;

    IF v_missing_relations IS NOT NULL THEN
        RAISE EXCEPTION
            'Refusing subscription checkout migration: required base tables are missing: %',
            v_missing_relations;
    END IF;

    SELECT string_agg(
               format('%I.%I.%I', required.schema_name, required.table_name, required.column_name),
               ', ' ORDER BY required.schema_name, required.table_name, required.column_name
           )
      INTO v_missing_columns
      FROM (
          VALUES
              ('public', 'churches', 'id'),
              ('public', 'churches', 'name'),
              ('public', 'churches', 'status'),
              ('public', 'churches', 'billing_currency'),
              ('public', 'churches', 'country_code'),
              ('public', 'profiles', 'id'),
              ('public', 'profiles', 'church_id'),
              ('public', 'profiles', 'role'),
              ('public', 'profiles', 'status'),
              ('public', 'profiles', 'is_blocked'),
              ('public', 'profiles', 'full_name'),
              ('public', 'church_subscriptions', 'id'),
              ('public', 'church_subscriptions', 'church_id'),
              ('public', 'church_subscriptions', 'plan_name'),
              ('public', 'church_subscriptions', 'currency'),
              ('public', 'church_subscriptions', 'base_fee'),
              ('public', 'church_subscriptions', 'included_members'),
              ('public', 'church_subscriptions', 'additional_member_fee'),
              ('public', 'church_subscriptions', 'billing_interval'),
              ('public', 'church_subscriptions', 'status'),
              ('public', 'church_subscriptions', 'trial_starts_at'),
              ('public', 'church_subscriptions', 'trial_ends_at'),
              ('public', 'church_subscriptions', 'current_period_start'),
              ('public', 'church_subscriptions', 'current_period_end'),
              ('public', 'church_subscriptions', 'next_invoice_at'),
              ('public', 'church_subscriptions', 'grace_period_days'),
              ('public', 'church_subscriptions', 'is_internal_test'),
              ('public', 'church_subscriptions', 'updated_at'),
              ('public', 'church_invoices', 'id'),
              ('public', 'church_invoices', 'church_id'),
              ('public', 'church_invoices', 'subscription_id'),
              ('public', 'church_invoices', 'invoice_number'),
              ('public', 'church_invoices', 'currency'),
              ('public', 'church_invoices', 'billing_interval'),
              ('public', 'church_invoices', 'billing_period_start'),
              ('public', 'church_invoices', 'billing_period_end'),
              ('public', 'church_invoices', 'member_count'),
              ('public', 'church_invoices', 'included_members'),
              ('public', 'church_invoices', 'additional_members'),
              ('public', 'church_invoices', 'base_fee'),
              ('public', 'church_invoices', 'additional_member_fee'),
              ('public', 'church_invoices', 'additional_members_amount'),
              ('public', 'church_invoices', 'subtotal_amount'),
              ('public', 'church_invoices', 'discount_percentage'),
              ('public', 'church_invoices', 'discount_amount'),
              ('public', 'church_invoices', 'total_amount'),
              ('public', 'church_invoices', 'status'),
              ('public', 'church_invoices', 'issued_at'),
              ('public', 'church_invoices', 'due_at'),
              ('public', 'church_invoices', 'paid_at'),
              ('public', 'church_invoices', 'grace_expires_at'),
              ('public', 'church_invoices', 'grace_period_days_snapshot'),
              ('public', 'church_payments', 'id'),
              ('public', 'church_payments', 'church_id'),
              ('public', 'church_payments', 'invoice_id'),
              ('public', 'church_payments', 'provider'),
              ('public', 'church_payments', 'provider_order_id'),
              ('public', 'church_payments', 'provider_transaction_id'),
              ('public', 'church_payments', 'amount'),
              ('public', 'church_payments', 'currency'),
              ('public', 'church_payments', 'status'),
              ('public', 'church_payments', 'payment_method'),
              ('public', 'church_payments', 'provider_status'),
              ('public', 'church_payments', 'verified_at'),
              ('public', 'church_payments', 'updated_at'),
              ('public', 'subscription_price_catalog', 'currency'),
              ('public', 'subscription_price_catalog', 'monthly_base_fee'),
              ('public', 'subscription_price_catalog', 'monthly_additional_member_fee'),
              ('public', 'subscription_price_catalog', 'is_enabled'),
              ('public', 'subscription_events', 'church_id'),
              ('public', 'subscription_events', 'subscription_id'),
              ('public', 'subscription_events', 'invoice_id'),
              ('public', 'subscription_events', 'event_type'),
              ('public', 'subscription_events', 'description'),
              ('public', 'subscription_events', 'actor_user_id'),
              ('public', 'subscription_events', 'metadata')
      ) AS required(schema_name, table_name, column_name)
      LEFT JOIN information_schema.columns AS column_info
        ON column_info.table_schema = required.schema_name
       AND column_info.table_name = required.table_name
       AND column_info.column_name = required.column_name
     WHERE column_info.column_name IS NULL;

    IF v_missing_columns IS NOT NULL THEN
        RAISE EXCEPTION
            'Refusing subscription checkout migration: required billing columns are missing: %',
            v_missing_columns;
    END IF;

    IF to_regclass('private.church_subscription_checkout_attempts') IS NOT NULL THEN
        RAISE EXCEPTION
            'Refusing subscription checkout migration: private.church_subscription_checkout_attempts already exists; inspect partial or prior rollout state.';
    END IF;

    IF EXISTS (
        SELECT 1
          FROM pg_catalog.pg_class AS base_relation
          JOIN pg_catalog.pg_namespace AS ns
            ON ns.oid = base_relation.relnamespace
         WHERE ns.nspname = 'public'
           AND base_relation.relname IN (
               'church_subscriptions', 'church_invoices',
               'church_payments', 'subscription_price_catalog', 'subscription_events'
           )
           AND (
               base_relation.relrowsecurity IS NOT TRUE
               OR has_table_privilege('anon', base_relation.oid, 'SELECT')
               OR has_table_privilege('anon', base_relation.oid, 'INSERT')
               OR has_table_privilege('anon', base_relation.oid, 'UPDATE')
               OR has_table_privilege('anon', base_relation.oid, 'DELETE')
               OR has_table_privilege('authenticated', base_relation.oid, 'SELECT')
               OR has_table_privilege('authenticated', base_relation.oid, 'INSERT')
               OR has_table_privilege('authenticated', base_relation.oid, 'UPDATE')
               OR has_table_privilege('authenticated', base_relation.oid, 'DELETE')
           )
    ) THEN
        RAISE EXCEPTION
            'Refusing subscription checkout migration: billing base tables must retain RLS and no direct anon/authenticated table privileges.';
    END IF;

    SELECT count(*)::integer
      INTO v_helper_count
      FROM pg_catalog.pg_proc AS proc
      JOIN pg_catalog.pg_namespace AS ns ON ns.oid = proc.pronamespace
     WHERE (ns.nspname = 'private' AND proc.proname = 'church_has_subscription_entitlement')
        OR (ns.nspname = 'public' AND proc.proname = 'get_my_subscription_entitlement');

    IF v_helper_count NOT IN (0, 2) THEN
        RAISE EXCEPTION
            'Refusing subscription checkout migration: existing entitlement helpers are in a partial state; expected both helpers or neither.';
    END IF;

    IF v_helper_count = 2 THEN
        SELECT count(*)::integer
          INTO v_secure_helper_count
          FROM pg_catalog.pg_proc AS proc
         WHERE proc.oid IN (
                   to_regprocedure('private.church_has_subscription_entitlement(uuid,timestamptz)'),
                   to_regprocedure('public.get_my_subscription_entitlement()')
               )
           AND proc.prosecdef IS TRUE
           AND pg_catalog.pg_get_userbyid(proc.proowner) = 'postgres'
           AND COALESCE(proc.proconfig, ARRAY[]::text[]) @> ARRAY['search_path=""'];

        IF v_secure_helper_count <> 2 THEN
            RAISE EXCEPTION
                'Refusing subscription checkout migration: existing entitlement helpers do not match the expected postgres-owned SECURITY DEFINER/empty-search_path contract.';
        END IF;
    END IF;

    IF EXISTS (
        SELECT 1
          FROM pg_catalog.pg_proc AS proc
          JOIN pg_catalog.pg_namespace AS ns ON ns.oid = proc.pronamespace
         WHERE ns.nspname = 'public'
           AND proc.proname IN (
               'get_my_church_subscription_overview',
               'begin_church_subscription_checkout',
               'claim_church_subscription_checkout',
               'finalize_church_subscription_checkout',
               'fail_church_subscription_checkout',
               'settle_church_subscription_payment',
               'get_my_subscription_checkout_attempt'
           )
    ) THEN
        RAISE EXCEPTION
            'Refusing subscription checkout migration: one or more checkout RPCs already exist; inspect partial or prior rollout state.';
    END IF;
END;
$preflight$;

CREATE TABLE IF NOT EXISTS private.church_subscription_checkout_attempts (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    church_id uuid NOT NULL REFERENCES public.churches(id) ON DELETE RESTRICT,
    subscription_id uuid NOT NULL REFERENCES public.church_subscriptions(id) ON DELETE RESTRICT,
    invoice_id uuid NOT NULL REFERENCES public.church_invoices(id) ON DELETE RESTRICT,
    payment_id uuid NOT NULL REFERENCES public.church_payments(id) ON DELETE RESTRICT,
    request_id uuid NOT NULL,
    merchant_reference text NOT NULL UNIQUE,
    lease_id uuid,
    state text NOT NULL DEFAULT 'reserved',
    provider_tracking_id text UNIQUE,
    redirect_url text,
    last_error text,
    created_by uuid NOT NULL REFERENCES auth.users(id) ON DELETE RESTRICT,
    created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
    updated_at timestamptz NOT NULL DEFAULT clock_timestamp(),
    CONSTRAINT church_subscription_checkout_request_unique UNIQUE (church_id, request_id),
    CONSTRAINT church_subscription_checkout_payment_unique UNIQUE (payment_id),
    CONSTRAINT church_subscription_checkout_state_check
        CHECK (state IN ('reserved', 'submitting', 'ready', 'completed', 'failed', 'review')),
    CONSTRAINT church_subscription_checkout_reference_check
        CHECK (merchant_reference ~ '^BM-SUB-[A-F0-9]{32}$')
);

CREATE INDEX IF NOT EXISTS idx_subscription_checkout_church_created
    ON private.church_subscription_checkout_attempts (church_id, created_at DESC);
CREATE INDEX IF NOT EXISTS idx_subscription_checkout_state
    ON private.church_subscription_checkout_attempts (state, updated_at DESC);

ALTER TABLE private.church_subscription_checkout_attempts ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.church_subscription_checkout_attempts FORCE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE private.church_subscription_checkout_attempts
    FROM PUBLIC, anon, authenticated, service_role;

COMMENT ON TABLE private.church_subscription_checkout_attempts IS
    'Private idempotent Pesapal order ledger for BelieversMeet platform subscription invoices.';

-- Church Admin subscription page data. This RPC is deliberately independent of
-- subscription entitlement so an expired Church Admin can still renew.
CREATE OR REPLACE FUNCTION public.get_my_church_subscription_overview()
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_user_id uuid := auth.uid();
    v_profile public.profiles%ROWTYPE;
    v_church public.churches%ROWTYPE;
    v_subscription public.church_subscriptions%ROWTYPE;
    v_price public.subscription_price_catalog%ROWTYPE;
    v_member_count integer := 0;
    v_invoices jsonb := '[]'::jsonb;
    v_payments jsonb := '[]'::jsonb;
BEGIN
    IF v_user_id IS NULL THEN
        RAISE EXCEPTION 'Authentication is required.' USING ERRCODE = '42501';
    END IF;

    SELECT p.* INTO v_profile
      FROM public.profiles p
     WHERE p.id = v_user_id;

    IF NOT FOUND
       OR v_profile.role <> 'church_admin'
       OR v_profile.status <> 'active'
       OR COALESCE(v_profile.is_blocked, false)
       OR v_profile.church_id IS NULL THEN
        RAISE EXCEPTION 'An active Church Admin account is required.' USING ERRCODE = '42501';
    END IF;

    SELECT c.* INTO v_church
      FROM public.churches c
     WHERE c.id = v_profile.church_id;

    IF NOT FOUND OR v_church.status <> 'approved' THEN
        RAISE EXCEPTION 'Only an approved church can manage its subscription.' USING ERRCODE = '42501';
    END IF;

    SELECT s.* INTO v_subscription
      FROM public.church_subscriptions s
     WHERE s.church_id = v_church.id;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'The church subscription record is not available. Contact BelieversMeet support.';
    END IF;

    SELECT pc.* INTO v_price
      FROM public.subscription_price_catalog pc
     WHERE pc.currency = v_church.billing_currency;

    SELECT count(*)::integer INTO v_member_count
      FROM public.profiles p
     WHERE p.church_id = v_church.id
       AND p.role = 'member'
       AND p.status = 'active'
       AND COALESCE(p.is_blocked, false) IS FALSE;

    SELECT COALESCE(jsonb_agg(to_jsonb(x) ORDER BY x.issued_at DESC NULLS LAST, x.created_at DESC), '[]'::jsonb)
      INTO v_invoices
      FROM (
        SELECT i.id, i.invoice_number, i.currency, i.billing_interval,
               i.billing_period_start, i.billing_period_end, i.member_count,
               i.included_members, i.additional_members, i.subtotal_amount,
               i.discount_percentage, i.discount_amount, i.total_amount,
               i.status, i.issued_at, i.due_at, i.paid_at, i.grace_expires_at,
               i.created_at
          FROM public.church_invoices i
         WHERE i.church_id = v_church.id
           AND i.subscription_id = v_subscription.id
         ORDER BY i.issued_at DESC NULLS LAST, i.created_at DESC
         LIMIT 20
      ) x;

    SELECT COALESCE(jsonb_agg(to_jsonb(x) ORDER BY x.created_at DESC), '[]'::jsonb)
      INTO v_payments
      FROM (
        SELECT cp.id, cp.invoice_id, i.invoice_number, cp.provider,
               cp.amount, cp.currency, cp.status, cp.payment_method,
               cp.provider_status, cp.verified_at, cp.created_at
          FROM public.church_payments cp
          JOIN public.church_invoices i ON i.id = cp.invoice_id
         WHERE cp.church_id = v_church.id
         ORDER BY cp.created_at DESC
         LIMIT 20
      ) x;

    RETURN jsonb_build_object(
        'church', jsonb_build_object(
            'id', v_church.id,
            'name', v_church.name,
            'status', v_church.status,
            'billing_currency', v_church.billing_currency,
            'country_code', v_church.country_code
        ),
        'subscription', jsonb_build_object(
            'id', v_subscription.id,
            'plan_name', v_subscription.plan_name,
            'currency', v_subscription.currency,
            'base_fee', v_subscription.base_fee,
            'included_members', v_subscription.included_members,
            'additional_member_fee', v_subscription.additional_member_fee,
            'billing_interval', v_subscription.billing_interval,
            'status', CASE
                WHEN v_subscription.status = 'trial'
                     AND v_subscription.trial_ends_at <= clock_timestamp()
                     AND v_subscription.current_period_start <= clock_timestamp()
                     AND v_subscription.current_period_end > clock_timestamp()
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
        'pricing', CASE WHEN v_price.currency IS NULL THEN NULL ELSE jsonb_build_object(
            'currency', v_price.currency,
            'monthly_base_fee', v_price.monthly_base_fee,
            'monthly_additional_member_fee', v_price.monthly_additional_member_fee,
            'is_enabled', v_price.is_enabled,
            'included_members', v_subscription.included_members
        ) END,
        'invoices', v_invoices,
        'payments', v_payments
    );
END;
$function$;

CREATE OR REPLACE FUNCTION private.church_has_subscription_entitlement(
    p_church_id uuid,
    p_as_of timestamptz DEFAULT pg_catalog.statement_timestamp()
)
RETURNS boolean
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_subscription public.church_subscriptions%ROWTYPE;
BEGIN
    IF p_church_id IS NULL OR p_as_of IS NULL THEN
        RETURN false;
    END IF;

    SELECT s.* INTO v_subscription
      FROM public.church_subscriptions s
     WHERE s.church_id = p_church_id;
    IF NOT FOUND THEN RETURN false; END IF;

    CASE v_subscription.status
        WHEN 'trial' THEN
            RETURN (
                v_subscription.trial_starts_at IS NOT NULL
                AND v_subscription.trial_ends_at IS NOT NULL
                AND v_subscription.trial_starts_at <= p_as_of
                AND v_subscription.trial_ends_at > p_as_of
            ) OR (
                v_subscription.current_period_start IS NOT NULL
                AND v_subscription.current_period_end IS NOT NULL
                AND v_subscription.current_period_start <= p_as_of
                AND v_subscription.current_period_end > p_as_of
            );
        WHEN 'active' THEN
            RETURN v_subscription.current_period_start IS NOT NULL
               AND v_subscription.current_period_end IS NOT NULL
               AND v_subscription.current_period_start <= p_as_of
               AND v_subscription.current_period_end > p_as_of;
        WHEN 'past_due' THEN
            RETURN EXISTS (
                SELECT 1 FROM public.church_invoices i
                 WHERE i.church_id = p_church_id
                   AND i.subscription_id = v_subscription.id
                   AND i.status IN ('issued','overdue')
                   AND i.paid_at IS NULL
                   AND i.issued_at IS NOT NULL
                   AND i.issued_at <= p_as_of
                   AND i.grace_period_days_snapshot IS NOT NULL
                   AND i.grace_expires_at IS NOT NULL
                   AND i.grace_expires_at > p_as_of
            )
            AND NOT EXISTS (
                SELECT 1 FROM public.church_invoices i
                 WHERE i.church_id = p_church_id
                   AND i.subscription_id = v_subscription.id
                   AND i.status IN ('issued','overdue')
                   AND (
                       i.paid_at IS NOT NULL
                       OR i.issued_at IS NULL
                       OR i.issued_at > p_as_of
                       OR i.grace_period_days_snapshot IS NULL
                       OR i.grace_expires_at IS NULL
                       OR i.grace_expires_at <= p_as_of
                       OR EXISTS (
                           SELECT 1 FROM public.church_payments cp
                            WHERE cp.invoice_id = i.id
                              AND cp.status = 'completed'
                       )
                   )
            );
        WHEN 'exempt' THEN RETURN true;
        WHEN 'suspended' THEN RETURN false;
        WHEN 'cancelled' THEN RETURN false;
        ELSE RETURN false;
    END CASE;
END;
$function$;

ALTER FUNCTION private.church_has_subscription_entitlement(uuid,timestamptz) OWNER TO postgres;
REVOKE ALL ON FUNCTION private.church_has_subscription_entitlement(uuid,timestamptz)
    FROM PUBLIC, anon, authenticated, service_role;

ALTER FUNCTION public.get_my_church_subscription_overview() OWNER TO postgres;
REVOKE ALL ON FUNCTION public.get_my_church_subscription_overview()
    FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.get_my_church_subscription_overview()
    TO authenticated;

-- Creates an invoice and pending payment. The caller cannot supply an amount,
-- currency, membership count, price or billing period.
CREATE OR REPLACE FUNCTION public.begin_church_subscription_checkout(
    p_request_id uuid,
    p_billing_interval text,
    p_invoice_id uuid DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_user_id uuid := auth.uid();
    v_church_id uuid;
    v_church public.churches%ROWTYPE;
    v_subscription public.church_subscriptions%ROWTYPE;
    v_price public.subscription_price_catalog%ROWTYPE;
    v_invoice public.church_invoices%ROWTYPE;
    v_payment public.church_payments%ROWTYPE;
    v_attempt private.church_subscription_checkout_attempts%ROWTYPE;
    v_member_count integer;
    v_additional_members integer;
    v_base_fee numeric(18,2);
    v_additional_fee numeric(18,2);
    v_additional_amount numeric(18,2);
    v_subtotal numeric(18,2);
    v_discount_pct numeric(5,2);
    v_discount_amount numeric(18,2);
    v_total numeric(18,2);
    v_period_start timestamptz;
    v_period_end timestamptz;
    v_now timestamptz := clock_timestamp();
    v_invoice_number text;
    v_merchant_reference text;
BEGIN
    IF v_user_id IS NULL OR p_request_id IS NULL THEN
        RAISE EXCEPTION 'Sign-in and a valid checkout request ID are required.' USING ERRCODE = '42501';
    END IF;
    IF p_billing_interval IS NULL OR p_billing_interval NOT IN ('monthly', 'annual') THEN
        RAISE EXCEPTION 'Choose monthly or annual billing.';
    END IF;

    SELECT p.church_id INTO v_church_id
      FROM public.profiles p
      JOIN public.churches c
        ON c.id = p.church_id
       AND c.status = 'approved'
     WHERE p.id = v_user_id
       AND p.role = 'church_admin'
       AND p.status = 'active'
       AND COALESCE(p.is_blocked, false) IS FALSE;

    IF v_church_id IS NULL THEN
        RAISE EXCEPTION 'Only an active Church Admin can start a subscription checkout.' USING ERRCODE = '42501';
    END IF;

    SELECT c.* INTO v_church
      FROM public.churches c
     WHERE c.id = v_church_id
     FOR UPDATE;

    IF NOT FOUND OR v_church.status <> 'approved' THEN
        RAISE EXCEPTION 'Only an approved church can subscribe.' USING ERRCODE = '42501';
    END IF;

    SELECT s.* INTO v_subscription
      FROM public.church_subscriptions s
     WHERE s.church_id = v_church_id
     FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'The church subscription record is missing. Contact BelieversMeet support.';
    END IF;
    IF v_subscription.status = 'exempt' THEN
        RAISE EXCEPTION 'This church has an exempt subscription and does not need an online payment.';
    END IF;
    IF v_subscription.currency IS DISTINCT FROM v_church.billing_currency THEN
        RAISE EXCEPTION 'The church billing currency and subscription currency do not match. Billing reconciliation is required.';
    END IF;
    IF v_subscription.is_internal_test IS TRUE THEN
        RAISE EXCEPTION 'This is an internal test subscription and cannot be billed.';
    END IF;

    -- Idempotent replay: never create a second invoice/payment for the same request.
    SELECT a.* INTO v_attempt
      FROM private.church_subscription_checkout_attempts a
     WHERE a.church_id = v_church_id
       AND a.request_id = p_request_id
     FOR UPDATE;
    IF FOUND THEN
        IF v_attempt.state = 'ready' THEN
            RETURN jsonb_build_object(
                'attempt_id', v_attempt.id, 'state', v_attempt.state,
                'merchant_reference', v_attempt.merchant_reference,
                'redirect_url', v_attempt.redirect_url,
                'provider_tracking_id', v_attempt.provider_tracking_id,
                'invoice_id', v_attempt.invoice_id
            );
        END IF;
        RETURN jsonb_build_object(
            'attempt_id', v_attempt.id,
            'state', v_attempt.state,
            'merchant_reference', v_attempt.merchant_reference,
            'invoice_id', v_attempt.invoice_id,
            'message', CASE
                WHEN v_attempt.state = 'completed' THEN 'This checkout is already paid.'
                WHEN v_attempt.state IN ('submitting', 'review') THEN 'This payment attempt is already being processed or needs reconciliation. Do not pay again.'
                WHEN v_attempt.state = 'failed' THEN 'This attempt failed before payment completion. Start a new checkout request.'
                ELSE 'This checkout request is already reserved.'
            END
        );
    END IF;

    IF p_invoice_id IS NOT NULL THEN
        SELECT i.* INTO v_invoice
          FROM public.church_invoices i
         WHERE i.id = p_invoice_id
           AND i.church_id = v_church_id
           AND i.subscription_id = v_subscription.id
         FOR UPDATE;
        IF NOT FOUND OR v_invoice.status NOT IN ('issued', 'overdue') THEN
            RAISE EXCEPTION 'The selected invoice is not payable for this church.';
        END IF;
        IF v_invoice.currency <> v_subscription.currency THEN
            RAISE EXCEPTION 'Invoice currency does not match this church subscription.';
        END IF;

        -- A payable invoice may have only one active/ambiguous provider order.
        -- Reuse that attempt instead of creating a second charge.
        SELECT a.* INTO v_attempt
          FROM private.church_subscription_checkout_attempts a
         WHERE a.invoice_id = v_invoice.id
           AND a.state IN ('reserved', 'submitting', 'ready', 'review')
         ORDER BY a.created_at DESC
         LIMIT 1
         FOR UPDATE;
        IF FOUND THEN
            RETURN jsonb_build_object(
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

        v_period_start := v_invoice.billing_period_start;
        v_period_end := v_invoice.billing_period_end;
        p_billing_interval := v_invoice.billing_interval;
    ELSE
        -- Do not create a second open invoice. The Church Admin must pay the
        -- outstanding invoice first or explicitly choose it in the page.
        SELECT i.* INTO v_invoice
          FROM public.church_invoices i
         WHERE i.church_id = v_church_id
           AND i.subscription_id = v_subscription.id
           AND i.status IN ('issued', 'overdue')
         ORDER BY i.issued_at ASC
         LIMIT 1
         FOR UPDATE;
        IF FOUND THEN
            RAISE EXCEPTION 'An unpaid invoice already exists. Select that invoice in Subscription History to continue payment.';
        END IF;

        SELECT pc.* INTO v_price
          FROM public.subscription_price_catalog pc
         WHERE pc.currency = v_church.billing_currency
           AND pc.is_enabled IS TRUE;
        IF NOT FOUND THEN
            RAISE EXCEPTION 'Online subscriptions are not yet enabled for this billing currency.';
        END IF;

        SELECT count(*)::integer INTO v_member_count
          FROM public.profiles p
         WHERE p.church_id = v_church_id
           AND p.role = 'member'
           AND p.status = 'active'
           AND COALESCE(p.is_blocked, false) IS FALSE;

        v_additional_members := GREATEST(v_member_count - v_subscription.included_members, 0);
        IF p_billing_interval = 'annual' THEN
            v_base_fee := v_price.monthly_base_fee * 12;
            v_additional_fee := v_price.monthly_additional_member_fee * 12;
            v_discount_pct := 20;
        ELSE
            v_base_fee := v_price.monthly_base_fee;
            v_additional_fee := v_price.monthly_additional_member_fee;
            v_discount_pct := 0;
        END IF;

        v_additional_amount := v_additional_members * v_additional_fee;
        v_subtotal := v_base_fee + v_additional_amount;
        IF v_church.billing_currency = 'UGX' THEN
            v_discount_amount := round(v_subtotal * v_discount_pct / 100);
            v_total := round(v_subtotal - v_discount_amount);
        ELSE
            v_discount_amount := round(v_subtotal * v_discount_pct / 100, 2);
            v_total := round(v_subtotal - v_discount_amount, 2);
        END IF;

        v_period_start := GREATEST(
            COALESCE(v_subscription.current_period_end, '-infinity'::timestamptz),
            COALESCE(v_subscription.trial_ends_at, '-infinity'::timestamptz),
            v_now
        );
        v_period_end := CASE
            WHEN p_billing_interval = 'annual' THEN v_period_start + interval '1 year'
            ELSE v_period_start + interval '1 month'
        END;

        v_invoice_number := 'BM-SUB-' || upper(substr(replace(gen_random_uuid()::text, '-', ''), 1, 20));
        INSERT INTO public.church_invoices (
            church_id, subscription_id, invoice_number, currency,
            billing_period_start, billing_period_end, member_count,
            included_members, additional_members, base_fee,
            additional_member_fee, additional_members_amount,
            subtotal_amount, discount_percentage, discount_amount,
            total_amount, status, billing_interval
        ) VALUES (
            v_church_id, v_subscription.id, v_invoice_number, v_subscription.currency,
            v_period_start, v_period_end, v_member_count,
            v_subscription.included_members, v_additional_members, v_base_fee,
            v_additional_fee, v_additional_amount,
            v_subtotal, v_discount_pct, v_discount_amount,
            v_total, 'issued', p_billing_interval
        ) RETURNING * INTO v_invoice;
    END IF;

    -- A legacy pending order with a provider tracking ID but no private
    -- attempt ledger is ambiguous. Never create a second charge for that invoice.
    IF EXISTS (
        SELECT 1
          FROM public.church_payments cp
         WHERE cp.invoice_id = v_invoice.id
           AND cp.church_id = v_church_id
           AND cp.status = 'pending'
           AND cp.provider_order_id IS NOT NULL
           AND NOT EXISTS (
               SELECT 1 FROM private.church_subscription_checkout_attempts a
                WHERE a.payment_id = cp.id
           )
    ) THEN
        RAISE EXCEPTION 'An existing Pesapal order for this invoice needs reconciliation. Do not pay again; contact BelieversMeet support.';
    END IF;

    -- Reuse an existing pending payment for this invoice only when it has not
    -- already been claimed by another active checkout.
    SELECT cp.* INTO v_payment
      FROM public.church_payments cp
     WHERE cp.invoice_id = v_invoice.id
       AND cp.church_id = v_church_id
       AND cp.status = 'pending'
       AND cp.provider_order_id IS NULL
       AND NOT EXISTS (
           SELECT 1
             FROM private.church_subscription_checkout_attempts a
            WHERE a.payment_id = cp.id
       )
     ORDER BY cp.created_at DESC
     LIMIT 1
     FOR UPDATE;

    IF NOT FOUND THEN
        INSERT INTO public.church_payments (
            church_id, invoice_id, provider, amount, currency, status
        ) VALUES (
            v_church_id, v_invoice.id, 'pesapal', v_invoice.total_amount,
            v_invoice.currency, 'pending'
        ) RETURNING * INTO v_payment;
    END IF;

    v_merchant_reference := 'BM-SUB-' || upper(replace(gen_random_uuid()::text, '-', ''));

    INSERT INTO private.church_subscription_checkout_attempts (
        church_id, subscription_id, invoice_id, payment_id,
        request_id, merchant_reference, created_by
    ) VALUES (
        v_church_id, v_subscription.id, v_invoice.id, v_payment.id,
        p_request_id, v_merchant_reference, v_user_id
    ) RETURNING * INTO v_attempt;

    RETURN jsonb_build_object(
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

ALTER FUNCTION public.begin_church_subscription_checkout(uuid, text, uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.begin_church_subscription_checkout(uuid, text, uuid)
    FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.begin_church_subscription_checkout(uuid, text, uuid)
    TO authenticated;

-- Server-only claim. A repeated browser request cannot submit a second Pesapal order.
CREATE OR REPLACE FUNCTION public.claim_church_subscription_checkout(
    p_attempt_id uuid,
    p_lease_id uuid
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_attempt private.church_subscription_checkout_attempts%ROWTYPE;
    v_invoice public.church_invoices%ROWTYPE;
    v_payment public.church_payments%ROWTYPE;
BEGIN
    IF COALESCE(auth.role(), '') <> 'service_role' THEN
        RAISE EXCEPTION 'Service role required.' USING ERRCODE = '42501';
    END IF;
    IF p_attempt_id IS NULL OR p_lease_id IS NULL THEN
        RAISE EXCEPTION 'Attempt and lease IDs are required.';
    END IF;

    SELECT a.* INTO v_attempt
      FROM private.church_subscription_checkout_attempts a
     WHERE a.id = p_attempt_id
     FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Subscription checkout attempt not found.'; END IF;

    IF v_attempt.state = 'ready' THEN
        RETURN jsonb_build_object('state', v_attempt.state, 'redirect_url', v_attempt.redirect_url,
                                  'provider_tracking_id', v_attempt.provider_tracking_id);
    END IF;
    IF v_attempt.state <> 'reserved' THEN
        RETURN jsonb_build_object('state', v_attempt.state, 'message', 'This attempt has already been claimed. Do not resubmit it.');
    END IF;

    UPDATE private.church_subscription_checkout_attempts
       SET state = 'submitting', lease_id = p_lease_id, updated_at = clock_timestamp()
     WHERE id = v_attempt.id
     RETURNING * INTO v_attempt;

    SELECT * INTO v_invoice FROM public.church_invoices WHERE id = v_attempt.invoice_id;
    SELECT * INTO v_payment FROM public.church_payments WHERE id = v_attempt.payment_id;

    RETURN jsonb_build_object(
        'state', v_attempt.state,
        'attempt_id', v_attempt.id,
        'lease_id', v_attempt.lease_id,
        'merchant_reference', v_attempt.merchant_reference,
        'invoice_number', v_invoice.invoice_number,
        'amount', v_invoice.total_amount,
        'currency', v_invoice.currency,
        'billing_period_start', v_invoice.billing_period_start,
        'billing_period_end', v_invoice.billing_period_end,
        'payment_id', v_payment.id,
        'church_id', v_attempt.church_id
    );
END;
$function$;

ALTER FUNCTION public.claim_church_subscription_checkout(uuid, uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.claim_church_subscription_checkout(uuid, uuid)
    FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.claim_church_subscription_checkout(uuid, uuid)
    TO service_role;

CREATE OR REPLACE FUNCTION public.finalize_church_subscription_checkout(
    p_attempt_id uuid,
    p_lease_id uuid,
    p_tracking_id text,
    p_redirect_url text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_attempt private.church_subscription_checkout_attempts%ROWTYPE;
BEGIN
    IF COALESCE(auth.role(), '') <> 'service_role' THEN
        RAISE EXCEPTION 'Service role required.' USING ERRCODE = '42501';
    END IF;
    IF p_tracking_id IS NULL OR length(p_tracking_id) < 8 OR length(p_tracking_id) > 120
       OR p_redirect_url IS NULL OR length(p_redirect_url) > 2000 THEN
        RAISE EXCEPTION 'Pesapal checkout details are invalid.';
    END IF;

    SELECT * INTO v_attempt
      FROM private.church_subscription_checkout_attempts
     WHERE id = p_attempt_id
     FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Subscription checkout attempt not found.'; END IF;

    IF v_attempt.state = 'completed' AND v_attempt.provider_tracking_id = p_tracking_id THEN
        RETURN jsonb_build_object('state', 'completed', 'message', 'Payment was verified before checkout finalization.');
    END IF;
    IF v_attempt.state = 'ready' AND v_attempt.provider_tracking_id = p_tracking_id THEN
        RETURN jsonb_build_object('state', 'ready', 'redirect_url', v_attempt.redirect_url);
    END IF;
    IF v_attempt.state <> 'submitting' OR v_attempt.lease_id IS DISTINCT FROM p_lease_id THEN
        RAISE EXCEPTION 'The subscription checkout lease is no longer valid.';
    END IF;

    UPDATE private.church_subscription_checkout_attempts
       SET state = 'ready',
           provider_tracking_id = p_tracking_id,
           redirect_url = p_redirect_url,
           last_error = NULL,
           updated_at = clock_timestamp()
     WHERE id = v_attempt.id
     RETURNING * INTO v_attempt;

    UPDATE public.church_payments
       SET provider_order_id = p_tracking_id,
           updated_at = clock_timestamp()
     WHERE id = v_attempt.payment_id
       AND status = 'pending';

    RETURN jsonb_build_object('state', 'ready', 'redirect_url', v_attempt.redirect_url);
END;
$function$;

ALTER FUNCTION public.finalize_church_subscription_checkout(uuid, uuid, text, text) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.finalize_church_subscription_checkout(uuid, uuid, text, text)
    FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.finalize_church_subscription_checkout(uuid, uuid, text, text)
    TO service_role;

CREATE OR REPLACE FUNCTION public.fail_church_subscription_checkout(
    p_attempt_id uuid,
    p_lease_id uuid,
    p_error text,
    p_ambiguous boolean DEFAULT false
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_attempt private.church_subscription_checkout_attempts%ROWTYPE;
BEGIN
    IF COALESCE(auth.role(), '') <> 'service_role' THEN
        RAISE EXCEPTION 'Service role required.' USING ERRCODE = '42501';
    END IF;

    SELECT * INTO v_attempt
      FROM private.church_subscription_checkout_attempts
     WHERE id = p_attempt_id
       AND lease_id = p_lease_id
     FOR UPDATE;
    IF NOT FOUND THEN
        RETURN jsonb_build_object('state', 'missing');
    END IF;
    IF v_attempt.state IN ('completed', 'failed', 'ready', 'review') THEN
        RETURN jsonb_build_object('state', v_attempt.state);
    END IF;

    UPDATE private.church_subscription_checkout_attempts
       SET state = CASE WHEN p_ambiguous THEN 'review' ELSE 'failed' END,
           last_error = left(COALESCE(p_error, 'Subscription checkout could not be submitted.'), 500),
           updated_at = clock_timestamp()
     WHERE id = v_attempt.id;

    IF NOT p_ambiguous THEN
        UPDATE public.church_payments
           SET status = 'failed',
               provider_status = 'NOT_SUBMITTED',
               updated_at = clock_timestamp()
         WHERE id = v_attempt.payment_id
           AND status = 'pending';
    END IF;

    RETURN jsonb_build_object('state', CASE WHEN p_ambiguous THEN 'review' ELSE 'failed' END);
END;
$function$;

ALTER FUNCTION public.fail_church_subscription_checkout(uuid, uuid, text, boolean) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.fail_church_subscription_checkout(uuid, uuid, text, boolean)
    FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.fail_church_subscription_checkout(uuid, uuid, text, boolean)
    TO service_role;

-- Verified provider settlement. Called only after the server has queried
-- Pesapal GetTransactionStatus and validated reference, tracking ID, amount
-- and currency. PENDING/INVALID never changes the entitlement.
CREATE OR REPLACE FUNCTION public.get_my_subscription_entitlement()
RETURNS TABLE (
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
SET search_path TO ''
AS $function$
DECLARE
    v_user_id uuid := auth.uid();
    v_church_id uuid;
    v_church_approved boolean := false;
    v_subscription_id uuid;
    v_status text;
    v_trial_ends_at timestamptz;
    v_current_period_start timestamptz;
    v_current_period_end timestamptz;
    v_next_invoice_at timestamptz;
    v_grace_expires_at timestamptz;
    v_subscription_entitled boolean := false;
    v_now timestamptz := pg_catalog.statement_timestamp();
BEGIN
    IF v_user_id IS NULL THEN
        RAISE EXCEPTION 'Authentication is required.' USING ERRCODE = '42501';
    END IF;

    SELECT p.church_id INTO v_church_id
      FROM public.profiles p WHERE p.id = v_user_id;
    IF NOT FOUND OR v_church_id IS NULL THEN
        RETURN QUERY SELECT false,NULL::text,NULL::timestamptz,NULL::timestamptz,NULL::timestamptz,NULL::timestamptz;
        RETURN;
    END IF;

    SELECT (c.status = 'approved') INTO v_church_approved
      FROM public.churches c WHERE c.id = v_church_id;
    IF NOT FOUND THEN
        RETURN QUERY SELECT false,NULL::text,NULL::timestamptz,NULL::timestamptz,NULL::timestamptz,NULL::timestamptz;
        RETURN;
    END IF;

    SELECT s.id,s.status,s.trial_ends_at,s.current_period_start,s.current_period_end,s.next_invoice_at
      INTO v_subscription_id,v_status,v_trial_ends_at,v_current_period_start,v_current_period_end,v_next_invoice_at
      FROM public.church_subscriptions s WHERE s.church_id = v_church_id;
    IF NOT FOUND THEN
        RETURN QUERY SELECT false,NULL::text,NULL::timestamptz,NULL::timestamptz,NULL::timestamptz,NULL::timestamptz;
        RETURN;
    END IF;

    v_subscription_entitled := COALESCE(v_church_approved,false)
        AND private.church_has_subscription_entitlement(v_church_id,v_now);

    IF v_status = 'trial'
       AND v_trial_ends_at <= v_now
       AND v_current_period_start <= v_now
       AND v_current_period_end > v_now THEN
        v_status := 'active';
    END IF;

    IF v_status = 'past_due' AND v_subscription_entitled THEN
        SELECT min(i.grace_expires_at) INTO v_grace_expires_at
          FROM public.church_invoices i
         WHERE i.church_id = v_church_id
           AND i.subscription_id = v_subscription_id
           AND i.status IN ('issued','overdue')
           AND i.paid_at IS NULL
           AND i.issued_at IS NOT NULL
           AND i.issued_at <= v_now
           AND i.grace_period_days_snapshot IS NOT NULL
           AND i.grace_expires_at IS NOT NULL
           AND i.grace_expires_at > v_now
           AND NOT EXISTS (
               SELECT 1 FROM public.church_payments cp
                WHERE cp.invoice_id = i.id AND cp.status = 'completed'
           );
    END IF;

    RETURN QUERY SELECT v_subscription_entitled,v_status,v_trial_ends_at,
                        v_current_period_end,v_next_invoice_at,v_grace_expires_at;
END;
$function$;

ALTER FUNCTION public.get_my_subscription_entitlement() OWNER TO postgres;
REVOKE ALL ON FUNCTION public.get_my_subscription_entitlement()
    FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.get_my_subscription_entitlement() TO authenticated;

CREATE OR REPLACE FUNCTION public.settle_church_subscription_payment(
    p_merchant_reference text,
    p_tracking_id text,
    p_provider_status text,
    p_provider_transaction_id text,
    p_amount numeric,
    p_currency text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_attempt private.church_subscription_checkout_attempts%ROWTYPE;
    v_invoice public.church_invoices%ROWTYPE;
    v_payment public.church_payments%ROWTYPE;
    v_subscription public.church_subscriptions%ROWTYPE;
    v_status text := upper(btrim(COALESCE(p_provider_status, '')));
    v_transaction_id text := nullif(btrim(COALESCE(p_provider_transaction_id, '')), '');
BEGIN
    IF COALESCE(auth.role(), '') <> 'service_role' THEN
        RAISE EXCEPTION 'Service role required.' USING ERRCODE = '42501';
    END IF;
    IF p_merchant_reference IS NULL OR p_tracking_id IS NULL
       OR length(p_tracking_id) < 8 OR length(p_tracking_id) > 120 THEN
        RAISE EXCEPTION 'Verified Pesapal identifiers are required.';
    END IF;

    SELECT * INTO v_attempt
      FROM private.church_subscription_checkout_attempts a
     WHERE a.merchant_reference = p_merchant_reference
     FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Subscription payment reference not found.'; END IF;

    SELECT * INTO v_invoice FROM public.church_invoices WHERE id = v_attempt.invoice_id FOR UPDATE;
    SELECT * INTO v_payment FROM public.church_payments WHERE id = v_attempt.payment_id FOR UPDATE;
    SELECT * INTO v_subscription FROM public.church_subscriptions WHERE id = v_attempt.subscription_id FOR UPDATE;

    IF v_attempt.provider_tracking_id IS NOT NULL AND v_attempt.provider_tracking_id <> p_tracking_id THEN
        RAISE EXCEPTION 'Pesapal tracking ID does not match the subscription attempt.';
    END IF;

    IF v_attempt.provider_tracking_id IS NULL THEN
        UPDATE private.church_subscription_checkout_attempts
           SET provider_tracking_id = p_tracking_id,
               updated_at = clock_timestamp()
         WHERE id = v_attempt.id;
        UPDATE public.church_payments
           SET provider_order_id = p_tracking_id,
               updated_at = clock_timestamp()
         WHERE id = v_payment.id
           AND provider_order_id IS NULL;
    END IF;

    -- A verified reversal is more important than the local completed state.
    -- Do not let the completed-payment idempotency shortcut hide a later Pesapal
    -- reversal. Keep subscription access unchanged pending independent review.
    IF v_status = 'REVERSED' THEN
        IF p_amount IS NULL OR p_currency IS NULL THEN
            RAISE EXCEPTION 'Pesapal amount and currency are required for a terminal payment status.';
        END IF;
        IF p_amount IS NOT NULL AND
           (v_invoice.total_amount <> p_amount OR v_payment.amount <> p_amount) THEN
            RAISE EXCEPTION 'Pesapal amount does not match the saved subscription invoice.';
        END IF;
        IF p_currency IS NOT NULL AND
           (upper(v_invoice.currency) <> upper(p_currency) OR upper(v_payment.currency) <> upper(p_currency)) THEN
            RAISE EXCEPTION 'Pesapal currency does not match the saved subscription invoice.';
        END IF;

        IF v_attempt.state = 'review'
           AND v_attempt.last_error = 'Pesapal returned REVERSED; subscription access was not changed.' THEN
            RETURN jsonb_build_object('state', 'review', 'idempotent', true,
                                      'payment_status', 'reversed',
                                      'message', 'The provider reversal is recorded for manual review. Subscription access has not been changed.');
        END IF;

        UPDATE public.church_payments
           SET provider_status = 'REVERSED',
               updated_at = clock_timestamp()
         WHERE id = v_payment.id;

        UPDATE private.church_subscription_checkout_attempts
           SET state = 'review',
               last_error = 'Pesapal returned REVERSED; subscription access was not changed.',
               updated_at = clock_timestamp()
         WHERE id = v_attempt.id;

        INSERT INTO public.subscription_events (
            church_id, subscription_id, invoice_id, event_type,
            description, actor_user_id, metadata
        ) VALUES (
            v_attempt.church_id, v_attempt.subscription_id, v_attempt.invoice_id,
            'subscription_payment_review',
            'Pesapal reported a reversal for a previously completed subscription payment. Access was left unchanged pending independent review.',
            NULL,
            jsonb_build_object(
                'merchant_reference', p_merchant_reference,
                'provider_tracking_id', p_tracking_id,
                'provider_transaction_id', COALESCE(v_transaction_id, p_tracking_id),
                'provider_status', 'REVERSED',
                'payment_record_status', v_payment.status,
                'subscription_access_changed', false
            )
        );

        RETURN jsonb_build_object(
            'state', 'review',
            'payment_status', 'reversed',
            'message', 'Pesapal reported a reversal. The payment is flagged for manual review; subscription access has not been changed.'
        );
    END IF;

    -- A previously flagged reversal must stay in review if a stale completion
    -- notification arrives after it. Only a separate review workflow may resolve it.
    IF v_attempt.state = 'review'
       AND v_attempt.last_error = 'Pesapal returned REVERSED; subscription access was not changed.' THEN
        RETURN jsonb_build_object('state', 'review', 'idempotent', true,
                                  'payment_status', 'reversed',
                                  'message', 'The provider reversal remains under manual review.');
    END IF;

    IF v_attempt.state = 'completed' OR v_payment.status = 'completed' THEN
        RETURN jsonb_build_object('state', 'completed', 'idempotent', true,
                                  'invoice_id', v_invoice.id,
                                  'current_period_end', v_subscription.current_period_end);
    END IF;

    IF v_status = 'PENDING' THEN
        -- A pending provider reply cannot clear a payment already classified
        -- as failed or a checkout that requires manual review.
        IF v_attempt.state = 'review' THEN
            RETURN jsonb_build_object(
                'state', 'review',
                'payment_status', 'review',
                'idempotent', true,
                'message', 'This checkout remains under manual review. A pending provider response does not clear that review. Contact BelieversMeet Support before trying again.'
            );
        END IF;

        IF v_attempt.state = 'failed' OR v_payment.status = 'failed' THEN
            RETURN jsonb_build_object(
                'state', 'failed',
                'payment_status', 'failed',
                'idempotent', true,
                'message', 'This subscription checkout is already recorded as failed. A later pending response did not reopen it. Return to Subscription History to retry the issued invoice; do not submit another payment for this checkout.'
            );
        END IF;

        RETURN jsonb_build_object('state', v_attempt.state, 'payment_status', 'pending',
                                  'message', 'Pesapal is still processing this payment.');
    END IF;

    IF p_amount IS NOT NULL AND
       (v_invoice.total_amount <> p_amount OR v_payment.amount <> p_amount) THEN
        RAISE EXCEPTION 'Pesapal amount does not match the saved subscription invoice.';
    END IF;
    IF p_currency IS NOT NULL AND
       (upper(v_invoice.currency) <> upper(p_currency) OR upper(v_payment.currency) <> upper(p_currency)) THEN
        RAISE EXCEPTION 'Pesapal currency does not match the saved subscription invoice.';
    END IF;
    IF v_status IN ('COMPLETED', 'FAILED') AND (p_amount IS NULL OR p_currency IS NULL) THEN
        RAISE EXCEPTION 'Pesapal amount and currency are required for a terminal payment status.';
    END IF;

    IF v_status = 'INVALID' THEN
        IF v_attempt.state = 'review'
           AND v_attempt.last_error = 'Pesapal returned INVALID; subscription access was not changed.' THEN
            RETURN jsonb_build_object('state', 'review', 'idempotent', true,
                                      'payment_status', 'invalid');
        END IF;
        UPDATE private.church_subscription_checkout_attempts
           SET state = 'review',
               last_error = 'Pesapal returned INVALID; subscription access was not changed.',
               updated_at = clock_timestamp()
         WHERE id = v_attempt.id;
        INSERT INTO public.subscription_events (
            church_id, subscription_id, invoice_id, event_type,
            description, actor_user_id, metadata
        ) VALUES (
            v_attempt.church_id, v_attempt.subscription_id, v_attempt.invoice_id,
            'subscription_payment_review',
            'Pesapal payment requires manual review.',
            NULL,
            jsonb_build_object('merchant_reference', p_merchant_reference,
                               'provider_tracking_id', p_tracking_id,
                               'provider_status', v_status)
        );
        RETURN jsonb_build_object('state', 'review', 'payment_status', 'invalid',
                                  'message', 'Payment requires review. Subscription access has not been changed.');
    ELSIF v_status = 'FAILED' THEN
        IF v_attempt.state = 'failed' AND v_payment.status = 'failed' THEN
            RETURN jsonb_build_object('state', 'failed', 'idempotent', true,
                                      'payment_status', 'failed');
        END IF;
        UPDATE public.church_payments
           SET status = 'failed', provider_status = v_status, updated_at = clock_timestamp()
         WHERE id = v_payment.id AND status = 'pending';
        UPDATE private.church_subscription_checkout_attempts
           SET state = 'failed', last_error = 'Pesapal confirmed that the payment failed.',
               updated_at = clock_timestamp()
         WHERE id = v_attempt.id;
        INSERT INTO public.subscription_events (
            church_id, subscription_id, invoice_id, event_type,
            description, actor_user_id, metadata
        ) VALUES (
            v_attempt.church_id, v_attempt.subscription_id, v_attempt.invoice_id,
            'subscription_payment_failed', 'Pesapal confirmed a failed subscription payment.',
            NULL, jsonb_build_object('merchant_reference', p_merchant_reference,
                                     'provider_tracking_id', p_tracking_id,
                                     'provider_status', v_status)
        );
        RETURN jsonb_build_object('state', 'failed', 'payment_status', 'failed',
                                  'message', 'Payment failed. The current subscription period was not changed.');
    ELSIF v_status <> 'COMPLETED' THEN
        RAISE EXCEPTION 'Unrecognized Pesapal subscription payment status.';
    END IF;

    IF v_attempt.state NOT IN ('ready', 'submitting', 'review') THEN
        RAISE EXCEPTION 'Subscription checkout attempt is not in a payable state.';
    END IF;

    UPDATE public.church_payments
       SET status = 'completed',
           provider_order_id = p_tracking_id,
           provider_transaction_id = COALESCE(v_transaction_id, p_tracking_id),
           provider_status = v_status,
           verified_at = clock_timestamp(),
           updated_at = clock_timestamp()
     WHERE id = v_payment.id
       AND status = 'pending';

    -- The immutable invoice trigger validates the matching completed payment
    -- and stamps paid_at. The invoice is the authoritative period/price snapshot.
    UPDATE public.church_invoices
       SET status = 'paid'
     WHERE id = v_invoice.id
       AND status IN ('issued', 'overdue');

    SELECT * INTO v_subscription
      FROM public.church_subscriptions
     WHERE id = v_attempt.subscription_id
     FOR UPDATE;

    UPDATE public.church_subscriptions
       SET status = CASE
               WHEN status = 'trial' AND trial_ends_at > clock_timestamp() THEN 'trial'
               ELSE 'active'
           END,
           billing_interval = v_invoice.billing_interval,
           current_period_start = CASE
               WHEN current_period_start IS NULL OR status IN ('trial', 'past_due', 'suspended', 'cancelled')
               THEN v_invoice.billing_period_start
               ELSE current_period_start
           END,
           current_period_end = GREATEST(COALESCE(current_period_end, '-infinity'::timestamptz),
                                         v_invoice.billing_period_end),
           next_invoice_at = GREATEST(COALESCE(current_period_end, '-infinity'::timestamptz),
                                      v_invoice.billing_period_end),
           updated_at = clock_timestamp()
     WHERE id = v_subscription.id;

    UPDATE public.churches
       SET subscription_status = CASE
               WHEN v_subscription.status = 'trial' AND v_subscription.trial_ends_at > clock_timestamp() THEN 'trial'
               ELSE 'active'
           END
     WHERE id = v_attempt.church_id;

    UPDATE private.church_subscription_checkout_attempts
       SET state = 'completed', last_error = NULL, updated_at = clock_timestamp()
     WHERE id = v_attempt.id;

    INSERT INTO public.subscription_events (
        church_id, subscription_id, invoice_id, event_type,
        description, actor_user_id, metadata
    ) VALUES (
        v_attempt.church_id, v_attempt.subscription_id, v_attempt.invoice_id,
        'subscription_payment_completed',
        'Subscription invoice paid after server-verified Pesapal payment.',
        v_attempt.created_by,
        jsonb_build_object(
            'merchant_reference', p_merchant_reference,
            'provider_tracking_id', p_tracking_id,
            'provider_transaction_id', COALESCE(v_transaction_id, p_tracking_id),
            'amount', v_invoice.total_amount,
            'currency', v_invoice.currency,
            'billing_interval', v_invoice.billing_interval,
            'billing_period_start', v_invoice.billing_period_start,
            'billing_period_end', v_invoice.billing_period_end
        )
    );

    RETURN jsonb_build_object('state', 'completed', 'payment_status', 'completed',
                              'invoice_id', v_invoice.id,
                              'current_period_end', v_invoice.billing_period_end,
                              'message', 'Subscription payment verified and period updated.');
END;
$function$;

ALTER FUNCTION public.settle_church_subscription_payment(text, text, text, text, numeric, text) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.settle_church_subscription_payment(text, text, text, text, numeric, text)
    FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.settle_church_subscription_payment(text, text, text, text, numeric, text)
    TO service_role;


CREATE OR REPLACE FUNCTION public.get_my_subscription_checkout_attempt(
    p_attempt_id uuid
)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_user_id uuid := auth.uid();
    v_church_id uuid;
    v_result jsonb;
BEGIN
    IF v_user_id IS NULL THEN
        RAISE EXCEPTION 'Authentication is required.' USING ERRCODE = '42501';
    END IF;

    SELECT p.church_id INTO v_church_id
      FROM public.profiles p
      JOIN public.churches c
        ON c.id = p.church_id
       AND c.status = 'approved'
     WHERE p.id = v_user_id
       AND p.role = 'church_admin'
       AND p.status = 'active'
       AND COALESCE(p.is_blocked, false) IS FALSE;

    IF v_church_id IS NULL THEN
        RAISE EXCEPTION 'An active Church Admin account is required.' USING ERRCODE = '42501';
    END IF;

    SELECT jsonb_build_object(
        'attempt_id', a.id,
        'state', a.state,
        'merchant_reference', a.merchant_reference,
        'provider_tracking_id', a.provider_tracking_id,
        'invoice_id', i.id,
        'invoice_number', i.invoice_number,
        'amount', i.total_amount,
        'currency', i.currency,
        'billing_interval', i.billing_interval,
        'billing_period_start', i.billing_period_start,
        'billing_period_end', i.billing_period_end
    )
      INTO v_result
      FROM private.church_subscription_checkout_attempts a
      JOIN public.church_invoices i ON i.id = a.invoice_id
     WHERE a.id = p_attempt_id
       AND a.church_id = v_church_id;

    IF v_result IS NULL THEN
        RAISE EXCEPTION 'Subscription checkout attempt was not found for this church.' USING ERRCODE = '42501';
    END IF;
    RETURN v_result;
END;
$function$;

ALTER FUNCTION public.get_my_subscription_checkout_attempt(uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.get_my_subscription_checkout_attempt(uuid)
    FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.get_my_subscription_checkout_attempt(uuid)
    TO authenticated;

NOTIFY pgrst, 'reload schema';
COMMIT;
