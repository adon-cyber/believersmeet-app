-- BelieversMeet — Super Admin subscription price catalogue controls
-- Staging-first migration for regional subscription prices and catalogue controls.
--
-- UGX remains enabled. Approved regional starting prices are seeded for KES,
-- TZS and USD, but those currencies remain disabled for new church approvals
-- until the platform Pesapal API 3/live merchant, payment methods and settlement
-- arrangements are confirmed and recorded by a Super Admin.
-- The canonical ISO currency catalogue supplies minor-unit precision.
-- Existing subscription and invoice price snapshots are preserved for renewals.

BEGIN;

-- Version each catalogue price set and snapshot its version onto subscriptions
-- and invoices. Existing records receive version 0 (legacy / unknown); new
-- approvals receive the catalogue version through the insert trigger.
ALTER TABLE public.subscription_price_catalog
    ADD COLUMN IF NOT EXISTS pricing_version integer NOT NULL DEFAULT 1
        CHECK (pricing_version >= 1);

ALTER TABLE IF EXISTS public.church_subscriptions
    ADD COLUMN IF NOT EXISTS pricing_version integer NOT NULL DEFAULT 0
        CHECK (pricing_version >= 0);

ALTER TABLE IF EXISTS public.church_invoices
    ADD COLUMN IF NOT EXISTS pricing_version integer NOT NULL DEFAULT 0
        CHECK (pricing_version >= 0);

ALTER TABLE public.subscription_price_catalog
    ADD COLUMN IF NOT EXISTS provider_confirmation_reference text,
    ADD COLUMN IF NOT EXISTS provider_confirmed_at timestamptz,
    ADD COLUMN IF NOT EXISTS provider_confirmed_by uuid REFERENCES auth.users(id);

ALTER TABLE public.subscription_price_catalog
    DROP CONSTRAINT IF EXISTS subscription_price_catalog_provider_reference_length_check;
ALTER TABLE public.subscription_price_catalog
    ADD CONSTRAINT subscription_price_catalog_provider_reference_length_check
        CHECK (
            provider_confirmation_reference IS NULL
            OR char_length(provider_confirmation_reference) BETWEEN 6 AND 250
        );

ALTER TABLE public.subscription_price_catalog
    ADD CONSTRAINT subscription_price_catalog_provider_confirmation_metadata_check
        CHECK (
            (
                provider_confirmation_reference IS NULL
                AND provider_confirmed_at IS NULL
                AND provider_confirmed_by IS NULL
            )
            OR (
                provider_confirmation_reference IS NOT NULL
                AND provider_confirmed_at IS NOT NULL
                AND provider_confirmed_by IS NOT NULL
            )
        ),
    ADD CONSTRAINT subscription_price_catalog_non_ugx_provider_confirmation_check
        CHECK (
            currency = 'UGX'
            OR NOT is_enabled
            OR (
                provider_confirmation_reference IS NOT NULL
                AND provider_confirmed_at IS NOT NULL
                AND provider_confirmed_by IS NOT NULL
            )
        );

CREATE TABLE IF NOT EXISTS private.platform_settings_audit_log (
    id uuid PRIMARY KEY DEFAULT pg_catalog.gen_random_uuid(),
    setting_key text NOT NULL,
    setting_identifier text NOT NULL,
    changed_by uuid REFERENCES auth.users(id),
    old_values jsonb NOT NULL,
    new_values jsonb NOT NULL,
    provider_confirmation_reference text,
    created_at timestamptz NOT NULL DEFAULT pg_catalog.statement_timestamp(),
    CONSTRAINT platform_settings_audit_log_key_check
        CHECK (setting_key ~ '^[a-z][a-z0-9_]{2,80}$'),
    CONSTRAINT platform_settings_audit_log_identifier_check
        CHECK (char_length(setting_identifier) BETWEEN 1 AND 80)
);

ALTER TABLE private.platform_settings_audit_log ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE private.platform_settings_audit_log
    FROM PUBLIC, anon, authenticated, service_role;
-- New subscriptions snapshot the catalogue version once at creation.
-- Updates never rewrite the version of an existing subscription.
CREATE OR REPLACE FUNCTION private.snapshot_church_subscription_pricing_version()
RETURNS trigger
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path TO ''
AS $function$
DECLARE
    v_pricing_version integer;
BEGIN
    IF TG_OP = 'UPDATE' THEN
        -- A church's agreed subscription price is immutable. In particular,
        -- approval's ON CONFLICT update may refresh status/trial metadata but
        -- must never rewrite the existing commercial terms.
        NEW.currency := OLD.currency;
        NEW.base_fee := OLD.base_fee;
        NEW.included_members := OLD.included_members;
        NEW.additional_member_fee := OLD.additional_member_fee;
        NEW.pricing_version := OLD.pricing_version;
        RETURN NEW;
    END IF;

    -- Snapshot the version from the exact enabled price row that matches the
    -- fees read by the approval flow. FOR SHARE prevents a concurrent catalogue
    -- edit between validation and transaction commit.
    SELECT pc.pricing_version
      INTO v_pricing_version
      FROM public.subscription_price_catalog AS pc
     WHERE pc.currency = NEW.currency
       AND pc.is_enabled IS TRUE
       AND pc.monthly_base_fee = NEW.base_fee
       AND pc.monthly_additional_member_fee = NEW.additional_member_fee
     FOR SHARE;

    IF NOT FOUND THEN
        RAISE EXCEPTION
            'Subscription pricing changed or is unavailable for currency %. Retry approval using the current approved catalogue price.',
            NEW.currency;
    END IF;

    NEW.pricing_version := v_pricing_version;
    RETURN NEW;
END;
$function$;

ALTER FUNCTION private.snapshot_church_subscription_pricing_version() OWNER TO postgres;
REVOKE ALL ON FUNCTION private.snapshot_church_subscription_pricing_version()
    FROM PUBLIC, anon, authenticated, service_role;

DROP TRIGGER IF EXISTS trg_snapshot_church_subscription_pricing_version
    ON public.church_subscriptions;
CREATE TRIGGER trg_snapshot_church_subscription_pricing_version
    BEFORE INSERT OR UPDATE ON public.church_subscriptions
    FOR EACH ROW
    EXECUTE FUNCTION private.snapshot_church_subscription_pricing_version();


-- Record the approved regional starting prices without enabling those currencies.
-- Refuse to overwrite any already-configured or enabled regional rate.
DO $regional_price_seed$
DECLARE
    v_rate record;
    v_current record;
BEGIN
    FOR v_rate IN
        SELECT *
          FROM (VALUES
              ('KES'::text, 1500.00::numeric, 3.00::numeric),
              ('TZS'::text, 40000.00::numeric, 150.00::numeric),
              ('USD'::text, 9.99::numeric, 0.05::numeric)
          ) AS rates(currency, monthly_base_fee, monthly_additional_member_fee)
    LOOP
        SELECT pc.monthly_base_fee,
               pc.monthly_additional_member_fee,
               pc.is_enabled,
               pc.provider_confirmation_reference,
               pc.provider_confirmed_at,
               pc.provider_confirmed_by
          INTO v_current
          FROM public.subscription_price_catalog AS pc
         WHERE pc.currency = v_rate.currency
         FOR UPDATE;

        IF NOT FOUND THEN
            RAISE EXCEPTION 'Regional subscription currency % is missing from the approved catalogue.', v_rate.currency;
        ELSIF v_current.monthly_base_fee IS NULL
          AND v_current.monthly_additional_member_fee IS NULL
          AND v_current.is_enabled IS FALSE
          AND v_current.provider_confirmation_reference IS NULL
          AND v_current.provider_confirmed_at IS NULL
          AND v_current.provider_confirmed_by IS NULL
        THEN
            UPDATE public.subscription_price_catalog AS pc
               SET monthly_base_fee = v_rate.monthly_base_fee,
                   monthly_additional_member_fee = v_rate.monthly_additional_member_fee,
                   is_enabled = false,
                   updated_at = pg_catalog.statement_timestamp()
             WHERE pc.currency = v_rate.currency;

            INSERT INTO private.platform_settings_audit_log (
                setting_key,
                setting_identifier,
                changed_by,
                old_values,
                new_values,
                provider_confirmation_reference
            )
            VALUES (
                'subscription_currency_price',
                v_rate.currency,
                NULL,
                pg_catalog.jsonb_build_object(
                    'monthly_base_fee', v_current.monthly_base_fee,
                    'monthly_additional_member_fee', v_current.monthly_additional_member_fee,
                    'pricing_version', 1,
                    'is_enabled', v_current.is_enabled,
                    'provider_confirmation_reference', v_current.provider_confirmation_reference
                ),
                pg_catalog.jsonb_build_object(
                    'monthly_base_fee', v_rate.monthly_base_fee,
                    'monthly_additional_member_fee', v_rate.monthly_additional_member_fee,
                    'pricing_version', 1,
                    'is_enabled', false,
                    'provider_confirmation_reference', NULL
                ),
                NULL
            );
        ELSIF v_current.monthly_base_fee IS DISTINCT FROM v_rate.monthly_base_fee
           OR v_current.monthly_additional_member_fee IS DISTINCT FROM v_rate.monthly_additional_member_fee
           OR v_current.is_enabled IS TRUE
           OR v_current.provider_confirmation_reference IS NOT NULL
           OR v_current.provider_confirmed_at IS NOT NULL
           OR v_current.provider_confirmed_by IS NOT NULL
        THEN
            RAISE EXCEPTION
                'Refusing to overwrite existing % subscription pricing or provider state. Review the catalogue before applying this migration.',
                v_rate.currency;
        END IF;
    END LOOP;
END;
$regional_price_seed$;

CREATE OR REPLACE FUNCTION public.super_admin_list_subscription_price_catalog()
RETURNS TABLE (
    currency text,
    currency_name text,
    minor_unit_exponent smallint,
    monthly_base_fee numeric,
    monthly_additional_member_fee numeric,
    is_enabled boolean,
    provider_confirmation_reference text,
    provider_confirmed_at timestamptz,
    provider_confirmed_by uuid
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
BEGIN
    IF NOT public.is_super_admin() THEN
        RAISE EXCEPTION 'Unauthorized: Super Admin required.';
    END IF;

    RETURN QUERY
    SELECT pc.currency,
           cc.currency_name,
           cc.minor_unit_exponent,
           pc.monthly_base_fee,
           pc.monthly_additional_member_fee,
           pc.is_enabled,
           pc.provider_confirmation_reference,
           pc.provider_confirmed_at,
           pc.provider_confirmed_by
      FROM public.subscription_price_catalog AS pc
      JOIN public.accounting_currency_catalog AS cc
        ON cc.currency_code = pc.currency
       AND cc.is_current = true
       AND cc.is_platform_supported = true
     ORDER BY CASE pc.currency WHEN 'UGX' THEN 0 WHEN 'KES' THEN 1 WHEN 'TZS' THEN 2 WHEN 'USD' THEN 3 ELSE 4 END;
END;
$function$;

REVOKE ALL ON FUNCTION public.super_admin_list_subscription_price_catalog()
    FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.super_admin_list_subscription_price_catalog()
    TO authenticated;

CREATE OR REPLACE FUNCTION public.super_admin_set_subscription_price_catalog(
    p_currency text,
    p_monthly_base_fee numeric,
    p_monthly_additional_member_fee numeric,
    p_is_enabled boolean,
    p_provider_confirmation_reference text DEFAULT NULL
)
RETURNS TABLE (
    currency text,
    currency_name text,
    minor_unit_exponent smallint,
    monthly_base_fee numeric,
    monthly_additional_member_fee numeric,
    is_enabled boolean,
    provider_confirmation_reference text,
    provider_confirmed_at timestamptz,
    provider_confirmed_by uuid
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_currency text := pg_catalog.upper(pg_catalog.btrim(p_currency));
    v_reference text := NULLIF(pg_catalog.btrim(p_provider_confirmation_reference), '');
    v_exponent smallint;
    v_actor uuid := auth.uid();
    v_old public.subscription_price_catalog%ROWTYPE;
    v_new public.subscription_price_catalog%ROWTYPE;
BEGIN
    IF NOT public.is_super_admin() THEN
        RAISE EXCEPTION 'Unauthorized: Super Admin required.';
    END IF;

    IF v_currency IS NULL OR v_currency !~ '^[A-Z]{3}$' THEN
        RAISE EXCEPTION 'Choose a valid three-letter subscription currency.';
    END IF;
    IF p_monthly_base_fee IS NULL OR p_monthly_base_fee <= 0
       OR p_monthly_additional_member_fee IS NULL OR p_monthly_additional_member_fee < 0 THEN
        RAISE EXCEPTION 'Enter a positive monthly base fee and a non-negative additional-member fee.';
    END IF;
    IF p_is_enabled IS NULL THEN
        RAISE EXCEPTION 'Choose whether this subscription currency is enabled for new approvals.';
    END IF;

    SELECT pc.*
      INTO v_old
      FROM public.subscription_price_catalog AS pc
     WHERE pc.currency = v_currency
     FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Currency % is not part of the approved subscription price catalogue.', v_currency;
    END IF;

    SELECT cc.minor_unit_exponent
      INTO v_exponent
      FROM public.accounting_currency_catalog AS cc
     WHERE cc.currency_code = v_currency
       AND cc.is_current = true
       AND cc.is_platform_supported = true;

    IF NOT FOUND OR v_exponent IS NULL OR v_exponent < 0 OR v_exponent > 4 THEN
        RAISE EXCEPTION 'The canonical ISO minor-unit precision is unavailable for currency %.', v_currency;
    END IF;

    IF p_monthly_base_fee <> pg_catalog.round(p_monthly_base_fee, v_exponent)
       OR p_monthly_additional_member_fee <> pg_catalog.round(p_monthly_additional_member_fee, v_exponent) THEN
        RAISE EXCEPTION 'Prices for % may have no more than % decimal places.', v_currency, v_exponent;
    END IF;

    -- Non-UGX currencies cannot be enabled without an explicit, auditable
    -- confirmation reference for the platform Pesapal API 3/live merchant.
    IF p_is_enabled AND v_currency <> 'UGX'
       AND (v_reference IS NULL OR char_length(v_reference) < 6 OR char_length(v_reference) > 250) THEN
        RAISE EXCEPTION 'Record the Pesapal API 3/live merchant support confirmation before enabling %.', v_currency;
    END IF;

    IF p_is_enabled AND v_currency <> 'UGX' THEN
        UPDATE public.subscription_price_catalog AS pc
           SET monthly_base_fee = p_monthly_base_fee,
               monthly_additional_member_fee = p_monthly_additional_member_fee,
               pricing_version = CASE
                   WHEN v_old.monthly_base_fee IS DISTINCT FROM p_monthly_base_fee
                     OR v_old.monthly_additional_member_fee IS DISTINCT FROM p_monthly_additional_member_fee
                   THEN v_old.pricing_version + 1
                   ELSE v_old.pricing_version
               END,
               is_enabled = true,
               provider_confirmation_reference = v_reference,
               provider_confirmed_at = pg_catalog.statement_timestamp(),
               provider_confirmed_by = v_actor,
               updated_at = pg_catalog.statement_timestamp()
         WHERE pc.currency = v_currency
         RETURNING pc.* INTO v_new;
    ELSE
        UPDATE public.subscription_price_catalog AS pc
           SET monthly_base_fee = p_monthly_base_fee,
               monthly_additional_member_fee = p_monthly_additional_member_fee,
               pricing_version = CASE
                   WHEN v_old.monthly_base_fee IS DISTINCT FROM p_monthly_base_fee
                     OR v_old.monthly_additional_member_fee IS DISTINCT FROM p_monthly_additional_member_fee
                   THEN v_old.pricing_version + 1
                   ELSE v_old.pricing_version
               END,
               is_enabled = p_is_enabled,
               updated_at = pg_catalog.statement_timestamp()
         WHERE pc.currency = v_currency
         RETURNING pc.* INTO v_new;
    END IF;

    INSERT INTO private.platform_settings_audit_log (
        setting_key,
        setting_identifier,
        changed_by,
        old_values,
        new_values,
        provider_confirmation_reference
    )
    VALUES (
        'subscription_currency_price',
        v_currency,
        v_actor,
        pg_catalog.jsonb_build_object(
            'monthly_base_fee', v_old.monthly_base_fee,
            'monthly_additional_member_fee', v_old.monthly_additional_member_fee,
            'pricing_version', v_old.pricing_version,
            'is_enabled', v_old.is_enabled,
            'provider_confirmation_reference', v_old.provider_confirmation_reference
        ),
        pg_catalog.jsonb_build_object(
            'monthly_base_fee', v_new.monthly_base_fee,
            'monthly_additional_member_fee', v_new.monthly_additional_member_fee,
            'pricing_version', v_new.pricing_version,
            'is_enabled', v_new.is_enabled,
            'provider_confirmation_reference', v_new.provider_confirmation_reference
        ),
        CASE WHEN p_is_enabled AND v_currency <> 'UGX' THEN v_reference ELSE NULL END
    );

    RETURN QUERY
    SELECT v_new.currency,
           cc.currency_name,
           cc.minor_unit_exponent,
           v_new.monthly_base_fee,
           v_new.monthly_additional_member_fee,
           v_new.is_enabled,
           v_new.provider_confirmation_reference,
           v_new.provider_confirmed_at,
           v_new.provider_confirmed_by
      FROM public.accounting_currency_catalog AS cc
     WHERE cc.currency_code = v_new.currency
       AND cc.is_current = true
       AND cc.is_platform_supported = true;
END;
$function$;

REVOKE ALL ON FUNCTION public.super_admin_set_subscription_price_catalog(text, numeric, numeric, boolean, text)
    FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.super_admin_set_subscription_price_catalog(text, numeric, numeric, boolean, text)
    TO authenticated;

COMMENT ON FUNCTION public.super_admin_list_subscription_price_catalog() IS
    'Super Admin-only read of approved subscription currencies, canonical ISO precision, price and provider-confirmation metadata.';
COMMENT ON FUNCTION public.super_admin_set_subscription_price_catalog(text, numeric, numeric, boolean, text) IS
    'Super Admin-only subscription price update; non-UGX enablement requires an auditable Pesapal API 3/live merchant support reference. Existing subscription price snapshots are not changed.';

-- Renewal invoices must use the fee snapshot stored on each subscription at
-- approval time. Catalogue changes are for future approvals only.
--
-- The conditional keeps the price-catalogue-only PostgreSQL fixture usable;
-- on the integrated billing schema, the scheduler function already exists
-- and is replaced with the snapshot-preserving implementation below.
DO $subscription_invoice_snapshot_patch$
BEGIN
    IF pg_catalog.to_regprocedure('public.issue_due_church_subscription_invoices()') IS NOT NULL THEN
        EXECUTE $subscription_invoice_snapshot_ddl$
CREATE OR REPLACE FUNCTION public.issue_due_church_subscription_invoices()
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_now timestamptz := clock_timestamp();
    v_subscription record;
    v_member_count integer;
    v_additional_members integer;
    v_months integer;
    v_base_fee numeric(18,2);
    v_additional_fee numeric(18,2);
    v_additional_amount numeric(18,2);
    v_subtotal numeric(18,2);
    v_discount_pct numeric(5,2);
    v_discount_amount numeric(18,2);
    v_total numeric(18,2);
    v_period_start timestamptz;
    v_period_end timestamptz;
    v_invoice_number text;
    v_invoice public.church_invoices%ROWTYPE;
    v_issued_count integer := 0;
    v_missing_snapshot_count integer := 0;
BEGIN
    FOR v_subscription IN
        SELECT
            s.id AS subscription_id,
            s.church_id,
            s.currency,
            s.base_fee,
            s.additional_member_fee,
            s.pricing_version,
            s.billing_interval,
            s.included_members,
            s.grace_period_days,
            s.trial_ends_at,
            s.current_period_end,
            s.next_invoice_at,
            s.is_internal_test,
            c.name AS church_name
        FROM public.church_subscriptions s
        JOIN public.churches c ON c.id = s.church_id
        WHERE c.status = 'approved'
          AND s.status IN ('trial', 'active', 'past_due')
          AND COALESCE(s.is_internal_test, false) IS FALSE
          AND COALESCE(s.next_invoice_at, s.current_period_end, s.trial_ends_at) <= v_now
          AND NOT EXISTS (
              SELECT 1
                FROM public.church_invoices i
               WHERE i.church_id = s.church_id
                 AND i.subscription_id = s.id
                 AND i.status IN ('issued', 'overdue')
          )
        ORDER BY COALESCE(s.next_invoice_at, s.current_period_end, s.trial_ends_at), s.id
        FOR UPDATE OF s SKIP LOCKED
    LOOP
        v_period_start := COALESCE(
            v_subscription.next_invoice_at,
            v_subscription.current_period_end,
            v_subscription.trial_ends_at
        );

        IF v_period_start IS NULL OR v_period_start > v_now THEN
            CONTINUE;
        END IF;

        IF v_subscription.billing_interval NOT IN ('monthly', 'annual') THEN
            CONTINUE;
        END IF;

        IF v_subscription.base_fee IS NULL
           OR v_subscription.base_fee <= 0
           OR v_subscription.additional_member_fee IS NULL
           OR v_subscription.additional_member_fee < 0
        THEN
            v_missing_snapshot_count := v_missing_snapshot_count + 1;
            CONTINUE;
        END IF;

        v_months := CASE WHEN v_subscription.billing_interval = 'annual' THEN 12 ELSE 1 END;

        SELECT count(*)::integer
          INTO v_member_count
          FROM public.profiles p
         WHERE p.church_id = v_subscription.church_id
           AND p.role = 'member'
           AND p.status = 'active'
           AND COALESCE(p.is_blocked, false) IS FALSE;

        v_additional_members := GREATEST(v_member_count - v_subscription.included_members, 0);
        v_base_fee := v_subscription.base_fee * v_months;
        v_additional_fee := v_subscription.additional_member_fee * v_months;
        v_additional_amount := v_additional_members * v_additional_fee;
        v_subtotal := v_base_fee + v_additional_amount;
        v_discount_pct := CASE WHEN v_subscription.billing_interval = 'annual' THEN 20 ELSE 0 END;

        IF v_subscription.currency = 'UGX' THEN
            v_discount_amount := round(v_subtotal * v_discount_pct / 100);
            v_total := round(v_subtotal - v_discount_amount);
        ELSE
            v_discount_amount := round(v_subtotal * v_discount_pct / 100, 2);
            v_total := round(v_subtotal - v_discount_amount, 2);
        END IF;

        v_period_end := CASE
            WHEN v_subscription.billing_interval = 'annual' THEN v_period_start + interval '1 year'
            ELSE v_period_start + interval '1 month'
        END;

        IF EXISTS (
            SELECT 1
              FROM public.church_invoices i
             WHERE i.church_id = v_subscription.church_id
               AND i.billing_period_start = v_period_start
               AND i.billing_period_end = v_period_end
        ) THEN
            CONTINUE;
        END IF;

        v_invoice_number := 'BM-SUB-' ||
            upper(substr(replace(pg_catalog.gen_random_uuid()::text, '-', ''), 1, 20));

        INSERT INTO public.church_invoices (
            church_id, subscription_id, invoice_number, currency, pricing_version,
            billing_period_start, billing_period_end, member_count,
            included_members, additional_members, base_fee,
            additional_member_fee, additional_members_amount,
            subtotal_amount, discount_percentage, discount_amount,
            total_amount, status, billing_interval
        ) VALUES (
            v_subscription.church_id, v_subscription.subscription_id,
            v_invoice_number, v_subscription.currency, v_subscription.pricing_version,
            v_period_start, v_period_end, v_member_count,
            v_subscription.included_members, v_additional_members,
            v_base_fee, v_additional_fee, v_additional_amount,
            v_subtotal, v_discount_pct, v_discount_amount,
            v_total, 'issued', v_subscription.billing_interval
        )
        RETURNING * INTO v_invoice;

        UPDATE public.church_subscriptions
           SET status = 'past_due',
               updated_at = clock_timestamp()
         WHERE id = v_subscription.subscription_id;

        UPDATE public.churches
           SET subscription_status = 'past_due'
         WHERE id = v_subscription.church_id;

        INSERT INTO public.subscription_events (
            church_id, subscription_id, invoice_id, event_type,
            description, actor_user_id, metadata
        ) VALUES (
            v_subscription.church_id,
            v_subscription.subscription_id,
            v_invoice.id,
            'subscription_invoice_issued',
            'BelieversMeet automatically issued the subscription invoice at the scheduled billing date.',
            NULL,
            jsonb_build_object(
                'invoice_number', v_invoice.invoice_number,
                'billing_interval', v_invoice.billing_interval,
                'billing_period_start', v_invoice.billing_period_start,
                'billing_period_end', v_invoice.billing_period_end,
                'member_count', v_invoice.member_count,
                'currency', v_invoice.currency,
                'pricing_version', v_invoice.pricing_version,
                'total_amount', v_invoice.total_amount,
                'issued_by', 'believersmeet_billing_scheduler',
                'pricing_source', 'subscription_fee_snapshot'
            )
        );

        INSERT INTO public.notifications (
            user_id, title, message, is_read, type, content,
            actor_id, church_id, link
        )
        SELECT
            pa.user_id,
            'Subscription invoice issued',
            'BelieversMeet automatically issued invoice ' || v_invoice.invoice_number ||
                ' for ' || v_subscription.church_name || ' (' ||
                v_invoice.currency || ' ' || v_invoice.total_amount::text || ').',
            false,
            'subscription_billing',
            'A church subscription invoice is ready for payment.',
            NULL,
            v_subscription.church_id,
            'super-admin.html#super-admin-billing-section'
        FROM private.platform_admins pa
        JOIN public.profiles p ON p.id = pa.user_id
        WHERE p.status = 'active'
          AND COALESCE(p.is_blocked, false) IS FALSE;

        INSERT INTO public.notifications (
            user_id, title, message, is_read, type, content,
            actor_id, church_id, link
        )
        SELECT
            p.id,
            'Church subscription invoice ready',
            'BelieversMeet issued invoice ' || v_invoice.invoice_number ||
                ' for ' || v_invoice.currency || ' ' || v_invoice.total_amount::text ||
                '. Open Subscriptions & Billing to review and pay.',
            false,
            'subscription_billing',
            'A new church subscription invoice is ready for payment.',
            NULL,
            v_subscription.church_id,
            'subscriptions.html'
        FROM public.profiles p
        WHERE p.church_id = v_subscription.church_id
          AND p.role = 'church_admin'
          AND p.status = 'active'
          AND COALESCE(p.is_blocked, false) IS FALSE;

        v_issued_count := v_issued_count + 1;
    END LOOP;

    RETURN jsonb_build_object(
        'issued_count', v_issued_count,
        -- Retain the existing response key for callers that already read it.
        'missing_enabled_price_count', v_missing_snapshot_count,
        'missing_price_snapshot_count', v_missing_snapshot_count,
        'checked_at', v_now
    );
END;
$function$;

ALTER FUNCTION public.issue_due_church_subscription_invoices() OWNER TO postgres;
REVOKE ALL ON FUNCTION public.issue_due_church_subscription_invoices()
    FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.issue_due_church_subscription_invoices()
    TO postgres;
COMMENT ON FUNCTION public.issue_due_church_subscription_invoices() IS
    'Scheduler-only invoice issuer. Uses the immutable subscription fee snapshot; the live price catalogue applies only to future church approvals.';
        $subscription_invoice_snapshot_ddl$;
    END IF;
END;
$subscription_invoice_snapshot_patch$;


-- Church Admin estimates must reflect the same immutable subscription price
-- snapshot that the scheduler uses for renewal invoices, not today's catalogue.
DO $subscription_overview_snapshot_patch$
BEGIN
    IF pg_catalog.to_regprocedure('public.get_my_church_subscription_overview()') IS NOT NULL THEN
        EXECUTE $subscription_overview_snapshot_ddl$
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

    SELECT count(*)::integer INTO v_member_count
      FROM public.profiles p
     WHERE p.church_id = v_church.id
       AND p.role = 'member'
       AND p.status = 'active'
       AND COALESCE(p.is_blocked, false) IS FALSE;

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
               i.billing_interval, i.billing_period_start, i.billing_period_end,
               i.member_count, i.included_members, i.additional_members,
               i.subtotal_amount, i.discount_percentage, i.discount_amount,
               i.total_amount, i.status, i.issued_at, i.due_at, i.paid_at,
               i.grace_expires_at, i.created_at
          FROM public.church_invoices i
         WHERE i.church_id = v_church.id
           AND i.subscription_id = v_subscription.id
         ORDER BY i.issued_at DESC NULLS LAST, i.created_at DESC
         LIMIT 20
      ) x;

    SELECT COALESCE(
               jsonb_agg(to_jsonb(x) ORDER BY x.created_at DESC),
               '[]'::jsonb
           )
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
            'billing_currency', v_subscription.currency,
            'country_code', v_church.country_code
        ),
        'subscription', jsonb_build_object(
            'id', v_subscription.id,
            'plan_name', v_subscription.plan_name,
            'currency', v_subscription.currency,
            'base_fee', v_subscription.base_fee,
            'included_members', v_subscription.included_members,
            'additional_member_fee', v_subscription.additional_member_fee,
            'pricing_version', v_subscription.pricing_version,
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
        'pricing', jsonb_build_object(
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
        $subscription_overview_snapshot_ddl$;
    END IF;
END;
$subscription_overview_snapshot_patch$;

COMMIT;
