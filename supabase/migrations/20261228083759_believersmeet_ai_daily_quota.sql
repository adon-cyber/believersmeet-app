-- BelieversMeet AI daily request quota.
-- Quota is enforced in Postgres so concurrent requests cannot exceed the limit.
-- Usage rows remain private; authenticated users receive only their own
-- allow/remaining response through the zero-argument RPC.

BEGIN;

DO $preflight$
BEGIN
    IF to_regclass('private.believersmeet_ai_usage') IS NOT NULL
       OR to_regprocedure('public.consume_believersmeet_ai_quota()') IS NOT NULL THEN
        RAISE EXCEPTION 'BelieversMeet AI quota objects already exist; refusing to replace them.';
    END IF;

    IF to_regprocedure('public.is_current_user_active()') IS NULL THEN
        RAISE EXCEPTION 'The active-user authorization helper is required before installing the AI quota.';
    END IF;
END;
$preflight$;

CREATE TABLE private.believersmeet_ai_usage (
    user_id uuid NOT NULL
        REFERENCES auth.users(id) ON DELETE CASCADE,
    usage_date date NOT NULL,
    request_count integer NOT NULL DEFAULT 0,
    created_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp(),
    updated_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp(),
    CONSTRAINT believersmeet_ai_usage_pk PRIMARY KEY (user_id, usage_date),
    CONSTRAINT believersmeet_ai_usage_count_check
        CHECK (request_count BETWEEN 0 AND 25)
);

ALTER TABLE private.believersmeet_ai_usage OWNER TO postgres;
ALTER TABLE private.believersmeet_ai_usage ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE private.believersmeet_ai_usage
    FROM PUBLIC, anon, authenticated, service_role;

COMMENT ON TABLE private.believersmeet_ai_usage IS
    'Private per-user BelieversMeet AI usage counters by Africa/Kampala calendar date. Clients cannot read or modify usage rows directly.';

CREATE OR REPLACE FUNCTION public.consume_believersmeet_ai_quota()
RETURNS jsonb
LANGUAGE plpgsql
VOLATILE
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_user_id uuid := auth.uid();
    v_usage_date date := (pg_catalog.clock_timestamp() AT TIME ZONE 'Africa/Kampala')::date;
    v_daily_limit constant integer := 25;
    v_request_count integer;
BEGIN
    IF v_user_id IS NULL OR NOT public.is_current_user_active() THEN
        RAISE EXCEPTION 'An active signed-in account is required to use BelieversMeet AI.'
            USING ERRCODE = '42501';
    END IF;

    INSERT INTO private.believersmeet_ai_usage AS current_usage (
        user_id,
        usage_date,
        request_count,
        created_at,
        updated_at
    )
    VALUES (
        v_user_id,
        v_usage_date,
        1,
        pg_catalog.clock_timestamp(),
        pg_catalog.clock_timestamp()
    )
    ON CONFLICT (user_id, usage_date)
    DO UPDATE
       SET request_count = current_usage.request_count + 1,
           updated_at = pg_catalog.clock_timestamp()
     WHERE current_usage.request_count < v_daily_limit
    RETURNING request_count INTO v_request_count;

    IF NOT FOUND THEN
        SELECT current_usage.request_count
          INTO v_request_count
          FROM private.believersmeet_ai_usage AS current_usage
         WHERE current_usage.user_id = v_user_id
           AND current_usage.usage_date = v_usage_date;

        RETURN pg_catalog.jsonb_build_object(
            'allowed', FALSE,
            'remaining', 0,
            'daily_limit', v_daily_limit,
            'usage_date', v_usage_date
        );
    END IF;

    RETURN pg_catalog.jsonb_build_object(
        'allowed', TRUE,
        'remaining', v_daily_limit - v_request_count,
        'daily_limit', v_daily_limit,
        'usage_date', v_usage_date
    );
END;
$function$;

ALTER FUNCTION public.consume_believersmeet_ai_quota() OWNER TO postgres;
REVOKE ALL ON FUNCTION public.consume_believersmeet_ai_quota()
    FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.consume_believersmeet_ai_quota()
    TO authenticated;

COMMENT ON FUNCTION public.consume_believersmeet_ai_quota() IS
    'Atomically reserves one of 25 daily BelieversMeet AI requests for the active authenticated user. The quota resets at midnight Africa/Kampala and the usage counter is never exposed to the client.';

COMMIT;