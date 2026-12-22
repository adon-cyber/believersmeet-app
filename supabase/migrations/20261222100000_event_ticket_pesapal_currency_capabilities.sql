-- BelieversMeet event-ticket Pesapal merchant currency capabilities
-- Review candidate only. Apply to BelieversMeet-Staging only after the restore drill,
-- exact-head Preview acceptance and explicit Staging approval.
--
-- Event price currency is independent of church subscription billing currency.
-- Accounting currency enablement and approved FX remain governed by the Accounting
-- module. This migration adds a separate per-church Pesapal capability gate.
--
-- A currency is usable for online event checkout only after a Super Admin records
-- written confirmation for the receiving church's own Pesapal merchant. This does
-- not enable that currency on the BelieversMeet platform subscription merchant.

BEGIN;

SET LOCAL lock_timeout = '5s';
SET LOCAL statement_timeout = '90s';

DO $preflight$
BEGIN
    IF to_regnamespace('private') IS NULL
       OR to_regprocedure('public.is_super_admin()') IS NULL
       OR to_regprocedure('auth.uid()') IS NULL
       OR to_regclass('public.churches') IS NULL
       OR to_regclass('public.accounting_currency_catalog') IS NULL
       OR to_regclass('public.accounting_church_currencies') IS NULL THEN
        RAISE EXCEPTION
            'Event Pesapal currency capability preflight failed: required Staging schemas, tables or Super Admin/Auth helpers are missing.';
    END IF;

    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname = 'anon')
       OR NOT EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname = 'authenticated')
       OR NOT EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname = 'service_role') THEN
        RAISE EXCEPTION
            'Event Pesapal currency capability preflight failed: expected Supabase API roles are missing.';
    END IF;
END;
$preflight$;

CREATE TABLE private.church_pesapal_currency_capabilities (
    church_id uuid NOT NULL
        REFERENCES public.churches(id) ON DELETE CASCADE,
    currency_code text NOT NULL
        REFERENCES public.accounting_currency_catalog(currency_code) ON DELETE RESTRICT,
    is_enabled boolean NOT NULL DEFAULT false,
    evidence_reference text,
    verified_by uuid REFERENCES auth.users(id) ON DELETE RESTRICT,
    verified_at timestamptz,
    updated_by uuid NOT NULL REFERENCES auth.users(id) ON DELETE RESTRICT,
    change_reason text NOT NULL,
    created_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp(),
    updated_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp(),
    CONSTRAINT church_pesapal_currency_capabilities_pk
        PRIMARY KEY (church_id, currency_code),
    CONSTRAINT church_pesapal_currency_capabilities_code_chk
        CHECK (currency_code ~ '^[A-Z]{3}$'),
    CONSTRAINT church_pesapal_currency_capabilities_evidence_chk
        CHECK (
            evidence_reference IS NULL
            OR (
                pg_catalog.length(pg_catalog.btrim(evidence_reference)) BETWEEN 3 AND 300
            )
        ),
    CONSTRAINT church_pesapal_currency_capabilities_reason_chk
        CHECK (pg_catalog.length(pg_catalog.btrim(change_reason)) BETWEEN 10 AND 500),
    CONSTRAINT church_pesapal_currency_capabilities_verified_chk
        CHECK (
            is_enabled IS FALSE
            OR (
                verified_by IS NOT NULL
                AND verified_at IS NOT NULL
                AND evidence_reference IS NOT NULL
                AND pg_catalog.length(pg_catalog.btrim(evidence_reference)) BETWEEN 3 AND 300
            )
        )
);

CREATE TABLE private.church_pesapal_currency_capability_audit (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    church_id uuid NOT NULL REFERENCES public.churches(id) ON DELETE RESTRICT,
    currency_code text NOT NULL,
    actor_user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE RESTRICT,
    action text NOT NULL CHECK (action IN ('enabled', 'disabled')),
    reason text NOT NULL CHECK (pg_catalog.length(pg_catalog.btrim(reason)) BETWEEN 10 AND 500),
    evidence_reference text,
    before_snapshot jsonb,
    after_snapshot jsonb NOT NULL,
    created_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp()
);

CREATE INDEX church_pesapal_currency_capability_audit_church_created_idx
    ON private.church_pesapal_currency_capability_audit (church_id, created_at DESC);

ALTER TABLE private.church_pesapal_currency_capabilities ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.church_pesapal_currency_capabilities FORCE ROW LEVEL SECURITY;
ALTER TABLE private.church_pesapal_currency_capability_audit ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.church_pesapal_currency_capability_audit FORCE ROW LEVEL SECURITY;

REVOKE ALL ON TABLE
    private.church_pesapal_currency_capabilities,
    private.church_pesapal_currency_capability_audit
FROM PUBLIC, anon, authenticated, service_role;

COMMENT ON TABLE private.church_pesapal_currency_capabilities IS
    'Super Admin verified online event-ticket currencies for each church-owned Pesapal merchant. Independent from platform subscription currencies.';
COMMENT ON TABLE private.church_pesapal_currency_capability_audit IS
    'Private before/after audit history for Super Admin event-ticket Pesapal currency capability changes.';

CREATE OR REPLACE FUNCTION public.is_event_pesapal_currency_enabled(
    p_church_id uuid,
    p_currency_code text
)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
    SELECT EXISTS (
        SELECT 1
          FROM private.church_pesapal_currency_capabilities AS capability
          INNER JOIN public.churches AS church
            ON church.id = capability.church_id
          INNER JOIN public.accounting_church_currencies AS enabled_currency
            ON enabled_currency.church_id = capability.church_id
           AND enabled_currency.currency_code = capability.currency_code
           AND enabled_currency.is_enabled IS TRUE
          INNER JOIN public.accounting_currency_catalog AS currency
            ON currency.currency_code = capability.currency_code
         WHERE capability.church_id = p_church_id
           AND capability.currency_code = pg_catalog.upper(pg_catalog.btrim(COALESCE(p_currency_code, '')))
           AND capability.is_enabled IS TRUE
           AND capability.verified_by IS NOT NULL
           AND capability.verified_at IS NOT NULL
           AND NULLIF(pg_catalog.btrim(capability.evidence_reference), '') IS NOT NULL
           AND pg_catalog.lower(COALESCE(church.status, '')) = 'approved'
           AND NULLIF(pg_catalog.btrim(church.pesapal_consumer_key), '') IS NOT NULL
           AND NULLIF(pg_catalog.btrim(church.pesapal_consumer_secret), '') IS NOT NULL
           AND currency.is_current IS TRUE
           AND currency.is_platform_supported IS TRUE
           AND currency.iso_item_type = 'currency'
           AND currency.is_fund IS FALSE
           AND currency.minor_unit_exponent BETWEEN 0 AND 4
           AND (currency.valid_from IS NULL OR currency.valid_from <= CURRENT_DATE)
           AND (currency.valid_to IS NULL OR currency.valid_to >= CURRENT_DATE)
    );
$function$;

CREATE OR REPLACE FUNCTION public.super_admin_list_church_pesapal_currency_capabilities(
    p_church_id uuid
)
RETURNS TABLE (
    currency_code text,
    currency_name text,
    minor_unit_exponent smallint,
    accounting_enabled boolean,
    pesapal_enabled boolean,
    evidence_reference text,
    verified_at timestamptz,
    verified_by uuid,
    change_reason text
)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
BEGIN
    IF NOT public.is_super_admin() THEN
        RAISE EXCEPTION 'Only an allowlisted Super Admin may inspect church Pesapal currency capabilities.'
            USING ERRCODE = '42501';
    END IF;

    IF p_church_id IS NULL
       OR NOT EXISTS (SELECT 1 FROM public.churches AS church WHERE church.id = p_church_id) THEN
        RAISE EXCEPTION 'Choose an existing church.'
            USING ERRCODE = '22023';
    END IF;

    RETURN QUERY
    SELECT
        currency.currency_code,
        currency.currency_name,
        currency.minor_unit_exponent,
        true AS accounting_enabled,
        COALESCE(capability.is_enabled, false) AS pesapal_enabled,
        capability.evidence_reference,
        capability.verified_at,
        capability.verified_by,
        capability.change_reason
    FROM public.accounting_church_currencies AS enabled_currency
    INNER JOIN public.accounting_currency_catalog AS currency
      ON currency.currency_code = enabled_currency.currency_code
    LEFT JOIN private.church_pesapal_currency_capabilities AS capability
      ON capability.church_id = enabled_currency.church_id
     AND capability.currency_code = enabled_currency.currency_code
    WHERE enabled_currency.church_id = p_church_id
      AND enabled_currency.is_enabled IS TRUE
      AND currency.is_current IS TRUE
      AND currency.is_platform_supported IS TRUE
      AND currency.iso_item_type = 'currency'
      AND currency.is_fund IS FALSE
      AND currency.minor_unit_exponent BETWEEN 0 AND 4
      AND (currency.valid_from IS NULL OR currency.valid_from <= CURRENT_DATE)
      AND (currency.valid_to IS NULL OR currency.valid_to >= CURRENT_DATE)
    ORDER BY currency.currency_code;
END;
$function$;

CREATE OR REPLACE FUNCTION public.super_admin_set_church_pesapal_currency_capability(
    p_church_id uuid,
    p_currency_code text,
    p_is_enabled boolean,
    p_evidence_reference text,
    p_reason text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_actor uuid := auth.uid();
    v_currency_code text := pg_catalog.upper(pg_catalog.btrim(COALESCE(p_currency_code, '')));
    v_evidence text := NULLIF(pg_catalog.btrim(COALESCE(p_evidence_reference, '')), '');
    v_reason text := pg_catalog.btrim(COALESCE(p_reason, ''));
    v_church RECORD;
    v_currency RECORD;
    v_before jsonb;
    v_after jsonb;
BEGIN
    IF NOT public.is_super_admin() OR v_actor IS NULL THEN
        RAISE EXCEPTION 'Only an allowlisted Super Admin may change church Pesapal currency capabilities.'
            USING ERRCODE = '42501';
    END IF;

    IF p_church_id IS NULL OR v_currency_code !~ '^[A-Z]{3}$'
       OR p_is_enabled IS NULL
       OR pg_catalog.length(v_reason) NOT BETWEEN 10 AND 500 THEN
        RAISE EXCEPTION 'A church, valid ISO currency, enable/disable decision and 10–500 character reason are required.'
            USING ERRCODE = '22023';
    END IF;

    SELECT church.id, church.status, church.pesapal_consumer_key, church.pesapal_consumer_secret
      INTO v_church
      FROM public.churches AS church
     WHERE church.id = p_church_id
     FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'The selected church does not exist.'
            USING ERRCODE = 'P0002';
    END IF;

    IF p_is_enabled IS TRUE THEN
        IF pg_catalog.lower(COALESCE(v_church.status, '')) <> 'approved'
           OR NULLIF(pg_catalog.btrim(v_church.pesapal_consumer_key), '') IS NULL
           OR NULLIF(pg_catalog.btrim(v_church.pesapal_consumer_secret), '') IS NULL THEN
            RAISE EXCEPTION 'The church must be approved and have its own Pesapal merchant credentials configured before a currency can be enabled.'
                USING ERRCODE = '55000';
        END IF;

        SELECT currency.currency_code
          INTO v_currency
          FROM public.accounting_currency_catalog AS currency
         WHERE currency.currency_code = v_currency_code
           AND currency.is_current IS TRUE
           AND currency.is_platform_supported IS TRUE
           AND currency.iso_item_type = 'currency'
           AND currency.is_fund IS FALSE
           AND currency.minor_unit_exponent BETWEEN 0 AND 4
           AND (currency.valid_from IS NULL OR currency.valid_from <= CURRENT_DATE)
           AND (currency.valid_to IS NULL OR currency.valid_to >= CURRENT_DATE);

        IF NOT FOUND THEN
            RAISE EXCEPTION 'The selected currency is not a currently supported ISO currency in the BelieversMeet catalogue.'
                USING ERRCODE = '22023';
        END IF;

        IF NOT EXISTS (
            SELECT 1
              FROM public.accounting_church_currencies AS enabled_currency
             WHERE enabled_currency.church_id = p_church_id
               AND enabled_currency.currency_code = v_currency_code
               AND enabled_currency.is_enabled IS TRUE
        ) THEN
            RAISE EXCEPTION 'Enable this currency in the church Accounting currency settings before enabling Pesapal checkout.'
                USING ERRCODE = '55000';
        END IF;

        IF v_evidence IS NULL OR pg_catalog.length(v_evidence) NOT BETWEEN 3 AND 300 THEN
            RAISE EXCEPTION 'A written Pesapal merchant confirmation reference (3–300 characters) is required.'
                USING ERRCODE = '22023';
        END IF;
    ELSE
        IF NOT EXISTS (
            SELECT 1
              FROM private.church_pesapal_currency_capabilities AS existing
             WHERE existing.church_id = p_church_id
               AND existing.currency_code = v_currency_code
        ) THEN
            RAISE EXCEPTION 'This church has no recorded Pesapal currency capability to disable.'
                USING ERRCODE = 'P0002';
        END IF;
    END IF;

    SELECT pg_catalog.to_jsonb(existing)
      INTO v_before
      FROM private.church_pesapal_currency_capabilities AS existing
     WHERE existing.church_id = p_church_id
       AND existing.currency_code = v_currency_code
     FOR UPDATE;

    INSERT INTO private.church_pesapal_currency_capabilities (
        church_id,
        currency_code,
        is_enabled,
        evidence_reference,
        verified_by,
        verified_at,
        updated_by,
        change_reason
    ) VALUES (
        p_church_id,
        v_currency_code,
        p_is_enabled,
        CASE WHEN p_is_enabled THEN v_evidence ELSE NULL END,
        CASE WHEN p_is_enabled THEN v_actor ELSE NULL END,
        CASE WHEN p_is_enabled THEN pg_catalog.clock_timestamp() ELSE NULL END,
        v_actor,
        v_reason
    )
    ON CONFLICT (church_id, currency_code) DO UPDATE
       SET is_enabled = EXCLUDED.is_enabled,
           evidence_reference = CASE WHEN EXCLUDED.is_enabled THEN EXCLUDED.evidence_reference
                                     ELSE private.church_pesapal_currency_capabilities.evidence_reference END,
           verified_by = CASE WHEN EXCLUDED.is_enabled THEN EXCLUDED.verified_by
                              ELSE private.church_pesapal_currency_capabilities.verified_by END,
           verified_at = CASE WHEN EXCLUDED.is_enabled THEN EXCLUDED.verified_at
                              ELSE private.church_pesapal_currency_capabilities.verified_at END,
           updated_by = EXCLUDED.updated_by,
           change_reason = EXCLUDED.change_reason,
           updated_at = pg_catalog.clock_timestamp();

    SELECT pg_catalog.to_jsonb(current_capability)
      INTO v_after
      FROM private.church_pesapal_currency_capabilities AS current_capability
     WHERE current_capability.church_id = p_church_id
       AND current_capability.currency_code = v_currency_code;

    INSERT INTO private.church_pesapal_currency_capability_audit (
        church_id,
        currency_code,
        actor_user_id,
        action,
        reason,
        evidence_reference,
        before_snapshot,
        after_snapshot
    ) VALUES (
        p_church_id,
        v_currency_code,
        v_actor,
        CASE WHEN p_is_enabled THEN 'enabled' ELSE 'disabled' END,
        v_reason,
        CASE WHEN p_is_enabled THEN v_evidence ELSE NULL END,
        v_before,
        v_after
    );

    RETURN pg_catalog.jsonb_build_object(
        'church_id', p_church_id,
        'currency_code', v_currency_code,
        'is_enabled', p_is_enabled,
        'audit_recorded', true
    );
END;
$function$;

REVOKE ALL ON FUNCTION public.is_event_pesapal_currency_enabled(uuid, text)
    FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.is_event_pesapal_currency_enabled(uuid, text)
    TO service_role;

REVOKE ALL ON FUNCTION public.super_admin_list_church_pesapal_currency_capabilities(uuid)
    FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.super_admin_list_church_pesapal_currency_capabilities(uuid)
    TO authenticated;

REVOKE ALL ON FUNCTION public.super_admin_set_church_pesapal_currency_capability(uuid, text, boolean, text, text)
    FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.super_admin_set_church_pesapal_currency_capability(uuid, text, boolean, text, text)
    TO authenticated;

COMMENT ON FUNCTION public.is_event_pesapal_currency_enabled(uuid, text) IS
    'Service-role-only, fail-closed check for a verified currency on the receiving church own Pesapal merchant, current accounting currency enablement, approved church and active credentials.';

COMMIT;
