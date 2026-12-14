-- Private notification preferences, browser-push devices and delivery queue.
-- External dispatch remains disabled until sender/VAPID credentials and a worker exist.

CREATE TABLE private.notification_preferences (
    user_id uuid PRIMARY KEY REFERENCES auth.users(id) ON DELETE CASCADE,
    email_mode text NOT NULL DEFAULT 'off'
        CHECK (email_mode IN ('off','immediate','daily_digest','weekly_digest')),
    push_enabled boolean NOT NULL DEFAULT false,
    timezone_name text NOT NULL DEFAULT 'UTC',
    created_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
    updated_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
    CONSTRAINT notification_preferences_timezone_nonempty CHECK (
        pg_catalog.length(pg_catalog.btrim(timezone_name)) BETWEEN 1 AND 80
    )
);
ALTER TABLE private.notification_preferences ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE private.notification_preferences FROM PUBLIC, anon, authenticated, service_role;
COMMENT ON TABLE private.notification_preferences IS
'Private per-user preferences for optional email and browser-push delivery. The in-app notification inbox remains canonical.';

CREATE TABLE private.notification_push_subscriptions (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
    endpoint text,
    endpoint_sha256 text NOT NULL UNIQUE,
    p256dh_key text,
    auth_key text,
    user_agent text,
    expires_at timestamptz,
    created_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
    last_seen_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
    revoked_at timestamptz,
    CONSTRAINT notification_push_subscription_user_agent_length CHECK (
        user_agent IS NULL OR pg_catalog.length(user_agent) <= 200
    ),
    CONSTRAINT notification_push_subscription_active_keys CHECK (
        revoked_at IS NOT NULL OR
        (endpoint IS NOT NULL AND p256dh_key IS NOT NULL AND auth_key IS NOT NULL)
    )
);
ALTER TABLE private.notification_push_subscriptions ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE private.notification_push_subscriptions FROM PUBLIC, anon, authenticated, service_role;
CREATE INDEX notification_push_subscriptions_user_active_idx
    ON private.notification_push_subscriptions(user_id, last_seen_at DESC)
    WHERE revoked_at IS NULL;
COMMENT ON TABLE private.notification_push_subscriptions IS
'Private browser-push endpoint and encryption keys. Never expose endpoint or key material to the Data API or another user.';

CREATE TABLE private.notification_delivery_outbox (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    notification_id uuid NOT NULL REFERENCES public.notifications(id) ON DELETE CASCADE,
    user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
    channel text NOT NULL CHECK (channel IN ('email','email_digest','push')),
    status text NOT NULL DEFAULT 'queued'
        CHECK (status IN ('queued','processing','sent','retry','failed','skipped')),
    attempt_count integer NOT NULL DEFAULT 0 CHECK (attempt_count >= 0),
    max_attempts integer NOT NULL DEFAULT 5 CHECK (max_attempts BETWEEN 1 AND 10),
    next_attempt_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
    locked_at timestamptz,
    lock_token uuid,
    last_error_code text,
    last_error_summary text,
    created_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
    updated_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
    CONSTRAINT notification_delivery_outbox_event_channel_unique UNIQUE(notification_id, channel),
    CONSTRAINT notification_delivery_outbox_error_length CHECK (
        last_error_summary IS NULL OR pg_catalog.length(last_error_summary) <= 500
    )
);
ALTER TABLE private.notification_delivery_outbox ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE private.notification_delivery_outbox FROM PUBLIC, anon, authenticated, service_role;
CREATE INDEX notification_delivery_outbox_ready_idx
    ON private.notification_delivery_outbox(next_attempt_at, created_at)
    WHERE status IN ('queued','retry');
CREATE INDEX notification_delivery_outbox_user_status_idx
    ON private.notification_delivery_outbox(user_id, status, created_at DESC);
COMMENT ON TABLE private.notification_delivery_outbox IS
'Private idempotent email, email-digest and push delivery queue. Workers must re-check current user preference and provider configuration immediately before dispatch.';

CREATE TABLE private.notification_delivery_attempts (
    id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    outbox_id uuid NOT NULL REFERENCES private.notification_delivery_outbox(id) ON DELETE CASCADE,
    attempt_number integer NOT NULL CHECK (attempt_number >= 1),
    channel text NOT NULL CHECK (channel IN ('email','email_digest','push')),
    provider text,
    outcome text NOT NULL CHECK (outcome IN ('sent','failed','retry','skipped')),
    provider_status_code integer,
    error_code text,
    error_summary text,
    started_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
    finished_at timestamptz,
    CONSTRAINT notification_delivery_attempts_unique UNIQUE(outbox_id, attempt_number),
    CONSTRAINT notification_delivery_attempts_error_length CHECK (
        error_summary IS NULL OR pg_catalog.length(error_summary) <= 500
    )
);
ALTER TABLE private.notification_delivery_attempts ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE private.notification_delivery_attempts FROM PUBLIC, anon, authenticated, service_role;
CREATE INDEX notification_delivery_attempts_outbox_idx
    ON private.notification_delivery_attempts(outbox_id, attempt_number DESC);
COMMENT ON TABLE private.notification_delivery_attempts IS
'Append-only safe metadata for delivery attempts. Do not store provider payloads, email bodies, push endpoints, subscription keys or access tokens here.';

CREATE OR REPLACE FUNCTION private.enqueue_notification_deliveries()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_email_mode text;
    v_push_enabled boolean;
BEGIN
    IF NEW.user_id IS NULL THEN
        RETURN NEW;
    END IF;

    SELECT prefs.email_mode, prefs.push_enabled
      INTO v_email_mode, v_push_enabled
      FROM private.notification_preferences AS prefs
     WHERE prefs.user_id = NEW.user_id;

    IF NOT FOUND THEN
        RETURN NEW;
    END IF;

    IF v_email_mode = 'immediate' THEN
        INSERT INTO private.notification_delivery_outbox(notification_id, user_id, channel)
        VALUES (NEW.id, NEW.user_id, 'email')
        ON CONFLICT (notification_id, channel) DO NOTHING;
    ELSIF v_email_mode IN ('daily_digest','weekly_digest') THEN
        INSERT INTO private.notification_delivery_outbox(notification_id, user_id, channel)
        VALUES (NEW.id, NEW.user_id, 'email_digest')
        ON CONFLICT (notification_id, channel) DO NOTHING;
    END IF;

    IF v_push_enabled IS TRUE THEN
        INSERT INTO private.notification_delivery_outbox(notification_id, user_id, channel)
        VALUES (NEW.id, NEW.user_id, 'push')
        ON CONFLICT (notification_id, channel) DO NOTHING;
    END IF;

    RETURN NEW;
END;
$function$;
ALTER FUNCTION private.enqueue_notification_deliveries() OWNER TO postgres;
REVOKE ALL ON FUNCTION private.enqueue_notification_deliveries() FROM PUBLIC, anon, authenticated, service_role;

DROP TRIGGER IF EXISTS trg_notification_delivery_enqueue ON public.notifications;
CREATE TRIGGER trg_notification_delivery_enqueue
AFTER INSERT ON public.notifications
FOR EACH ROW
EXECUTE FUNCTION private.enqueue_notification_deliveries();

CREATE OR REPLACE FUNCTION public.get_my_notification_preferences()
RETURNS TABLE(email_mode text, push_enabled boolean, timezone_name text)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_user_id uuid := auth.uid();
BEGIN
    IF v_user_id IS NULL THEN
        RAISE EXCEPTION 'Authentication required.' USING ERRCODE = '42501';
    END IF;

    INSERT INTO private.notification_preferences(user_id)
    VALUES (v_user_id)
    ON CONFLICT (user_id) DO NOTHING;

    RETURN QUERY
    SELECT prefs.email_mode, prefs.push_enabled, prefs.timezone_name
    FROM private.notification_preferences AS prefs
    WHERE prefs.user_id = v_user_id;
END;
$function$;
ALTER FUNCTION public.get_my_notification_preferences() OWNER TO postgres;
REVOKE ALL ON FUNCTION public.get_my_notification_preferences() FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.get_my_notification_preferences() TO authenticated;
COMMENT ON FUNCTION public.get_my_notification_preferences() IS
'Returns only the signed-in account notification preferences; does not expose email addresses or push subscription data.';

CREATE OR REPLACE FUNCTION public.update_my_notification_preferences(
    p_email_mode text,
    p_push_enabled boolean,
    p_timezone_name text
)
RETURNS TABLE(email_mode text, push_enabled boolean, timezone_name text)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_user_id uuid := auth.uid();
    v_timezone text := NULLIF(pg_catalog.btrim(COALESCE(p_timezone_name, '')), '');
BEGIN
    IF v_user_id IS NULL THEN
        RAISE EXCEPTION 'Authentication required.' USING ERRCODE = '42501';
    END IF;

    IF p_email_mode IS NULL OR p_email_mode NOT IN ('off','immediate','daily_digest','weekly_digest') THEN
        RAISE EXCEPTION 'Choose a valid email delivery preference.' USING ERRCODE = '22023';
    END IF;

    IF p_push_enabled IS NULL THEN
        RAISE EXCEPTION 'Choose whether optional browser push is enabled.' USING ERRCODE = '22023';
    END IF;

    IF v_timezone IS NULL OR pg_catalog.length(v_timezone) > 80
       OR NOT EXISTS (
           SELECT 1 FROM pg_catalog.pg_timezone_names AS zones WHERE zones.name = v_timezone
       ) THEN
        RAISE EXCEPTION 'Choose a valid time zone, for example Africa/Kampala.' USING ERRCODE = '22023';
    END IF;

    INSERT INTO private.notification_preferences(user_id, email_mode, push_enabled, timezone_name, updated_at)
    VALUES (v_user_id, p_email_mode, p_push_enabled, v_timezone, pg_catalog.now())
    ON CONFLICT (user_id) DO UPDATE
       SET email_mode = EXCLUDED.email_mode,
           push_enabled = EXCLUDED.push_enabled,
           timezone_name = EXCLUDED.timezone_name,
           updated_at = pg_catalog.now();

    RETURN QUERY
    SELECT prefs.email_mode, prefs.push_enabled, prefs.timezone_name
    FROM private.notification_preferences AS prefs
    WHERE prefs.user_id = v_user_id;
END;
$function$;
ALTER FUNCTION public.update_my_notification_preferences(text, boolean, text) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.update_my_notification_preferences(text, boolean, text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.update_my_notification_preferences(text, boolean, text) TO authenticated;
COMMENT ON FUNCTION public.update_my_notification_preferences(text, boolean, text) IS
'Saves the signed-in account optional email/push preferences and digest time zone. External dispatch remains opt-in and is not enabled by this function.';

CREATE OR REPLACE FUNCTION public.register_my_notification_push_device(
    p_endpoint text,
    p_p256dh_key text,
    p_auth_key text,
    p_expires_at timestamptz DEFAULT NULL,
    p_user_agent text DEFAULT NULL
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_user_id uuid := auth.uid();
    v_endpoint text := NULLIF(pg_catalog.btrim(COALESCE(p_endpoint, '')), '');
    v_endpoint_hash text;
    v_subscription_id uuid;
    v_push_enabled boolean;
    v_active_count integer;
BEGIN
    IF v_user_id IS NULL THEN
        RAISE EXCEPTION 'Authentication required.' USING ERRCODE = '42501';
    END IF;

    IF v_endpoint IS NULL OR pg_catalog.length(v_endpoint) > 2048
       OR v_endpoint !~ '^https://[^[:space:]]+$'
       OR p_p256dh_key IS NULL OR pg_catalog.length(p_p256dh_key) NOT BETWEEN 80 AND 120
       OR p_p256dh_key !~ '^[A-Za-z0-9_-]+$'
       OR p_auth_key IS NULL OR pg_catalog.length(p_auth_key) NOT BETWEEN 16 AND 64
       OR p_auth_key !~ '^[A-Za-z0-9_-]+$'
       OR (p_expires_at IS NOT NULL AND p_expires_at <= pg_catalog.now()) THEN
        RAISE EXCEPTION 'The browser push subscription is invalid or expired.' USING ERRCODE = '22023';
    END IF;

    SELECT prefs.push_enabled INTO v_push_enabled
    FROM private.notification_preferences AS prefs
    WHERE prefs.user_id = v_user_id;

    IF v_push_enabled IS DISTINCT FROM true THEN
        RAISE EXCEPTION 'Enable browser push preferences before registering this device.' USING ERRCODE = '42501';
    END IF;

    v_endpoint_hash := pg_catalog.encode(extensions.digest(v_endpoint, 'sha256'), 'hex');

    SELECT pg_catalog.count(*)::integer INTO v_active_count
    FROM private.notification_push_subscriptions AS existing
    WHERE existing.user_id = v_user_id
      AND existing.revoked_at IS NULL
      AND existing.endpoint_sha256 <> v_endpoint_hash;

    IF v_active_count >= 10 THEN
        RAISE EXCEPTION 'A maximum of 10 active browser devices is allowed per account.' USING ERRCODE = '22023';
    END IF;

    INSERT INTO private.notification_push_subscriptions(
        user_id, endpoint, endpoint_sha256, p256dh_key, auth_key,
        user_agent, expires_at, last_seen_at, revoked_at
    )
    VALUES (
        v_user_id, v_endpoint, v_endpoint_hash, p_p256dh_key, p_auth_key,
        pg_catalog.left(NULLIF(pg_catalog.btrim(COALESCE(p_user_agent, '')), ''), 200),
        p_expires_at, pg_catalog.now(), NULL
    )
    ON CONFLICT (endpoint_sha256) DO UPDATE
       SET user_id = EXCLUDED.user_id,
           endpoint = EXCLUDED.endpoint,
           p256dh_key = EXCLUDED.p256dh_key,
           auth_key = EXCLUDED.auth_key,
           user_agent = EXCLUDED.user_agent,
           expires_at = EXCLUDED.expires_at,
           last_seen_at = pg_catalog.now(),
           revoked_at = NULL
    RETURNING id INTO v_subscription_id;

    RETURN v_subscription_id;
END;
$function$;
ALTER FUNCTION public.register_my_notification_push_device(text, text, text, timestamptz, text) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.register_my_notification_push_device(text, text, text, timestamptz, text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.register_my_notification_push_device(text, text, text, timestamptz, text) TO authenticated;
COMMENT ON FUNCTION public.register_my_notification_push_device(text, text, text, timestamptz, text) IS
'Registers or refreshes one browser push device for the signed-in user. Endpoint and encryption keys are stored only in the private schema and never returned.';

CREATE OR REPLACE FUNCTION public.list_my_notification_push_devices()
RETURNS TABLE(id uuid, user_agent text, created_at timestamptz, last_seen_at timestamptz, expires_at timestamptz)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_user_id uuid := auth.uid();
BEGIN
    IF v_user_id IS NULL THEN
        RAISE EXCEPTION 'Authentication required.' USING ERRCODE = '42501';
    END IF;

    RETURN QUERY
    SELECT device.id, device.user_agent, device.created_at, device.last_seen_at, device.expires_at
    FROM private.notification_push_subscriptions AS device
    WHERE device.user_id = v_user_id
      AND device.revoked_at IS NULL
    ORDER BY device.last_seen_at DESC;
END;
$function$;
ALTER FUNCTION public.list_my_notification_push_devices() OWNER TO postgres;
REVOKE ALL ON FUNCTION public.list_my_notification_push_devices() FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.list_my_notification_push_devices() TO authenticated;

CREATE OR REPLACE FUNCTION public.revoke_my_notification_push_device(p_subscription_id uuid)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_user_id uuid := auth.uid();
    v_rows integer;
BEGIN
    IF v_user_id IS NULL THEN
        RAISE EXCEPTION 'Authentication required.' USING ERRCODE = '42501';
    END IF;

    UPDATE private.notification_push_subscriptions AS device
       SET endpoint = NULL,
           p256dh_key = NULL,
           auth_key = NULL,
           revoked_at = pg_catalog.now(),
           last_seen_at = pg_catalog.now()
     WHERE device.id = p_subscription_id
       AND device.user_id = v_user_id
       AND device.revoked_at IS NULL;

    GET DIAGNOSTICS v_rows = ROW_COUNT;
    RETURN v_rows = 1;
END;
$function$;
ALTER FUNCTION public.revoke_my_notification_push_device(uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.revoke_my_notification_push_device(uuid) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.revoke_my_notification_push_device(uuid) TO authenticated;
