-- Capture only an optional, finite referral-source category at account creation.
-- The data is private and exposed to Super Admins only as aggregate counts.
CREATE TABLE IF NOT EXISTS private.signup_attributions (
    user_id uuid PRIMARY KEY REFERENCES auth.users(id) ON DELETE CASCADE,
    account_type text NOT NULL
        CHECK (account_type IN ('member','church')),
    referral_source text NOT NULL
        CHECK (referral_source IN (
            'social_media',
            'friend_family',
            'church_or_ministry',
            'search_engine',
            'event_conference',
            'online_advertisement',
            'website_article',
            'other',
            'prefer_not_to_say'
        )),
    created_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp()
);

ALTER TABLE private.signup_attributions ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE private.signup_attributions FROM PUBLIC, anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION private.capture_signup_attribution()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_source text := NULLIF(pg_catalog.btrim(COALESCE(NEW.raw_user_meta_data ->> 'referral_source','')), '');
    v_account_type text := CASE
        WHEN NEW.raw_user_meta_data ->> 'account_identity_type' = 'church' THEN 'church'
        ELSE 'member'
    END;
BEGIN
    IF v_source IS NULL OR v_source NOT IN (
        'social_media',
        'friend_family',
        'church_or_ministry',
        'search_engine',
        'event_conference',
        'online_advertisement',
        'website_article',
        'other',
        'prefer_not_to_say'
    ) THEN
        RETURN NEW;
    END IF;

    INSERT INTO private.signup_attributions(user_id, account_type, referral_source)
    VALUES (NEW.id, v_account_type, v_source)
    ON CONFLICT (user_id) DO NOTHING;

    RETURN NEW;
EXCEPTION
    WHEN OTHERS THEN
        -- Referral reporting must never prevent a user from creating an account.
        RAISE WARNING 'Signup referral attribution was not recorded: %', SQLERRM;
        RETURN NEW;
END;
$function$;

ALTER FUNCTION private.capture_signup_attribution() OWNER TO postgres;
REVOKE ALL ON FUNCTION private.capture_signup_attribution() FROM PUBLIC, anon, authenticated, service_role;

DROP TRIGGER IF EXISTS on_auth_user_signup_attribution ON auth.users;
CREATE TRIGGER on_auth_user_signup_attribution
AFTER INSERT ON auth.users
FOR EACH ROW
EXECUTE FUNCTION private.capture_signup_attribution();

CREATE OR REPLACE FUNCTION public.super_admin_get_signup_attribution_summary(
    p_days integer DEFAULT 90
)
RETURNS TABLE (
    account_type text,
    referral_source text,
    signup_count bigint,
    latest_signup_at timestamptz
)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_days integer := LEAST(GREATEST(COALESCE(p_days, 90), 1), 3650);
BEGIN
    IF auth.uid() IS NULL OR NOT public.is_super_admin() THEN
        RAISE EXCEPTION 'Super Admin access is required.'
            USING ERRCODE = '42501';
    END IF;

    RETURN QUERY
    SELECT
        a.account_type,
        a.referral_source,
        pg_catalog.count(*)::bigint,
        pg_catalog.max(a.created_at)
    FROM private.signup_attributions a
    WHERE a.created_at >= pg_catalog.clock_timestamp() - (v_days * INTERVAL '1 day')
    GROUP BY a.account_type, a.referral_source
    ORDER BY a.account_type, pg_catalog.count(*) DESC, a.referral_source;
END;
$function$;

ALTER FUNCTION public.super_admin_get_signup_attribution_summary(integer) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.super_admin_get_signup_attribution_summary(integer) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.super_admin_get_signup_attribution_summary(integer) TO authenticated;

COMMENT ON TABLE private.signup_attributions IS
'Optional account referral source categories. Direct reads are denied; allowlisted Super Admins receive aggregate-only reporting.';
COMMENT ON FUNCTION private.capture_signup_attribution() IS
'Copies a validated referral category from Auth user metadata to private storage. Referral metadata is never used for authorization.';
COMMENT ON FUNCTION public.super_admin_get_signup_attribution_summary(integer) IS
'Returns aggregate signup counts by account type and referral category. Does not expose user IDs or individual records.';
