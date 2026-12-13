-- Service-role-only worker controls for the private notification delivery outbox.
-- No provider calls are made here; this only claims and settles queued work safely.

CREATE OR REPLACE FUNCTION public.claim_notification_delivery_batch(
    p_limit integer,
    p_lock_token uuid
)
RETURNS TABLE(
    outbox_id uuid,
    notification_id uuid,
    user_id uuid,
    channel text,
    attempt_number integer,
    lock_token uuid,
    email_address text,
    email_mode text,
    timezone_name text,
    notification_title text,
    notification_message text,
    notification_type text,
    notification_link text,
    push_devices jsonb
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_limit integer := COALESCE(p_limit, 0);
    v_role text := COALESCE(auth.jwt()->>'role', '');
BEGIN
    IF v_role <> 'service_role' THEN
        RAISE EXCEPTION 'Service role required.' USING ERRCODE = '42501';
    END IF;

    IF p_lock_token IS NULL OR v_limit < 1 OR v_limit > 100 THEN
        RAISE EXCEPTION 'A lock token and a batch size from 1 to 100 are required.' USING ERRCODE = '22023';
    END IF;

    UPDATE private.notification_delivery_outbox AS outbox
       SET status = CASE WHEN outbox.attempt_count >= outbox.max_attempts THEN 'failed' ELSE 'retry' END,
           next_attempt_at = pg_catalog.now(),
           locked_at = NULL,
           lock_token = NULL,
           last_error_code = 'worker_lock_expired',
           last_error_summary = 'The delivery worker did not complete before its lease expired.',
           updated_at = pg_catalog.now()
     WHERE outbox.status = 'processing'
       AND outbox.locked_at < pg_catalog.now() - INTERVAL '5 minutes';

    UPDATE private.notification_delivery_outbox AS outbox
       SET status = 'skipped',
           locked_at = NULL,
           lock_token = NULL,
           last_error_code = 'preference_or_destination_unavailable',
           last_error_summary = 'The user preference or destination is no longer eligible for this channel.',
           updated_at = pg_catalog.now()
     WHERE outbox.status IN ('queued','retry')
       AND NOT EXISTS (
           SELECT 1
           FROM private.notification_preferences AS prefs
           JOIN auth.users AS auth_user ON auth_user.id = prefs.user_id
           WHERE prefs.user_id = outbox.user_id
             AND (
                 (outbox.channel = 'email'
                    AND prefs.email_mode = 'immediate'
                    AND auth_user.email IS NOT NULL
                    AND auth_user.email_confirmed_at IS NOT NULL)
                 OR
                 (outbox.channel = 'email_digest'
                    AND prefs.email_mode IN ('daily_digest','weekly_digest')
                    AND auth_user.email IS NOT NULL
                    AND auth_user.email_confirmed_at IS NOT NULL)
                 OR
                 (outbox.channel = 'push'
                    AND prefs.push_enabled IS TRUE
                    AND EXISTS (
                        SELECT 1
                        FROM private.notification_push_subscriptions AS device
                        WHERE device.user_id = prefs.user_id
                          AND device.revoked_at IS NULL
                          AND (device.expires_at IS NULL OR device.expires_at > pg_catalog.now())
                    ))
             )
       );

    RETURN QUERY
    WITH candidates AS (
        SELECT outbox.id
        FROM private.notification_delivery_outbox AS outbox
        INNER JOIN private.notification_preferences AS prefs
            ON prefs.user_id = outbox.user_id
        INNER JOIN auth.users AS auth_user
            ON auth_user.id = outbox.user_id
        WHERE outbox.status IN ('queued','retry')
          AND outbox.next_attempt_at <= pg_catalog.now()
          AND outbox.attempt_count < outbox.max_attempts
          AND auth_user.email IS NOT NULL
          AND auth_user.email_confirmed_at IS NOT NULL
          AND (
              (outbox.channel = 'email' AND prefs.email_mode = 'immediate')
              OR
              (outbox.channel = 'email_digest'
                AND prefs.email_mode IN ('daily_digest','weekly_digest')
                AND (
                    outbox.status = 'retry'
                    OR (
                        prefs.email_mode = 'daily_digest'
                        AND (pg_catalog.now() AT TIME ZONE prefs.timezone_name)::time >= TIME '08:00'
                        AND (pg_catalog.now() AT TIME ZONE prefs.timezone_name)::time < TIME '09:00'
                    )
                    OR (
                        prefs.email_mode = 'weekly_digest'
                        AND EXTRACT(ISODOW FROM pg_catalog.now() AT TIME ZONE prefs.timezone_name) = 1
                        AND (pg_catalog.now() AT TIME ZONE prefs.timezone_name)::time >= TIME '08:00'
                        AND (pg_catalog.now() AT TIME ZONE prefs.timezone_name)::time < TIME '09:00'
                    )
                ))
              OR
              (outbox.channel = 'push'
                AND prefs.push_enabled IS TRUE
                AND EXISTS (
                    SELECT 1
                    FROM private.notification_push_subscriptions AS device
                    WHERE device.user_id = outbox.user_id
                      AND device.revoked_at IS NULL
                      AND (device.expires_at IS NULL OR device.expires_at > pg_catalog.now())
                ))
          )
        ORDER BY outbox.next_attempt_at, outbox.created_at, outbox.id
        FOR UPDATE OF outbox SKIP LOCKED
        LIMIT v_limit
    ),
    claimed AS (
        UPDATE private.notification_delivery_outbox AS outbox
           SET status = 'processing',
               attempt_count = outbox.attempt_count + 1,
               locked_at = pg_catalog.now(),
               lock_token = p_lock_token,
               updated_at = pg_catalog.now()
          FROM candidates
         WHERE outbox.id = candidates.id
        RETURNING outbox.*
    )
    SELECT
        claimed.id,
        claimed.notification_id,
        claimed.user_id,
        claimed.channel,
        claimed.attempt_count,
        p_lock_token,
        auth_user.email::text,
        prefs.email_mode,
        prefs.timezone_name,
        notification.title,
        notification.message,
        notification.type,
        notification.link,
        CASE
            WHEN claimed.channel = 'push' THEN COALESCE(device_payload.devices, '[]'::jsonb)
            ELSE '[]'::jsonb
        END
    FROM claimed
    INNER JOIN private.notification_preferences AS prefs
        ON prefs.user_id = claimed.user_id
    INNER JOIN auth.users AS auth_user
        ON auth_user.id = claimed.user_id
    INNER JOIN public.notifications AS notification
        ON notification.id = claimed.notification_id
       AND notification.user_id = claimed.user_id
    LEFT JOIN LATERAL (
        SELECT pg_catalog.jsonb_agg(
            pg_catalog.jsonb_build_object(
                'id', device.id,
                'endpoint', device.endpoint,
                'p256dh_key', device.p256dh_key,
                'auth_key', device.auth_key,
                'expires_at', device.expires_at
            )
        ) AS devices
        FROM private.notification_push_subscriptions AS device
        WHERE device.user_id = claimed.user_id
          AND device.revoked_at IS NULL
          AND (device.expires_at IS NULL OR device.expires_at > pg_catalog.now())
    ) AS device_payload ON true;
END;
$function$;

ALTER FUNCTION public.claim_notification_delivery_batch(integer, uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.claim_notification_delivery_batch(integer, uuid) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.claim_notification_delivery_batch(integer, uuid) TO service_role;
COMMENT ON FUNCTION public.claim_notification_delivery_batch(integer, uuid) IS
'Claims eligible notification jobs for a trusted worker only. Rechecks opt-in, confirmed email or active push devices, skips locked rows, recovers stale leases, and returns private subscription data only to service_role.';

CREATE OR REPLACE FUNCTION public.complete_notification_delivery(
    p_outbox_id uuid,
    p_lock_token uuid,
    p_outcome text,
    p_provider text DEFAULT NULL,
    p_provider_status_code integer DEFAULT NULL,
    p_error_code text DEFAULT NULL,
    p_error_summary text DEFAULT NULL
)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_role text := COALESCE(auth.jwt()->>'role', '');
    v_outbox private.notification_delivery_outbox%ROWTYPE;
    v_status text;
    v_next_attempt_at timestamptz;
    v_now timestamptz := pg_catalog.now();
    v_retry_delay_seconds integer;
BEGIN
    IF v_role <> 'service_role' THEN
        RAISE EXCEPTION 'Service role required.' USING ERRCODE = '42501';
    END IF;

    IF p_outbox_id IS NULL OR p_lock_token IS NULL OR p_outcome IS NULL
       OR p_outcome NOT IN ('sent','retry','failed','skipped') THEN
        RAISE EXCEPTION 'A valid outbox id, lock token and outcome are required.' USING ERRCODE = '22023';
    END IF;

    IF p_provider IS NOT NULL AND pg_catalog.length(p_provider) > 40 THEN
        RAISE EXCEPTION 'Provider name is too long.' USING ERRCODE = '22023';
    END IF;

    SELECT outbox.*
      INTO v_outbox
      FROM private.notification_delivery_outbox AS outbox
     WHERE outbox.id = p_outbox_id
       AND outbox.status = 'processing'
       AND outbox.lock_token = p_lock_token
     FOR UPDATE;

    IF NOT FOUND THEN
        RETURN false;
    END IF;

    v_status := CASE
        WHEN p_outcome = 'sent' THEN 'sent'
        WHEN p_outcome = 'skipped' THEN 'skipped'
        WHEN p_outcome = 'failed' THEN 'failed'
        WHEN v_outbox.attempt_count >= v_outbox.max_attempts THEN 'failed'
        ELSE 'retry'
    END;

    IF v_status = 'retry' THEN
        v_retry_delay_seconds := LEAST(
            21600,
            (60 * pg_catalog.power(2, GREATEST(v_outbox.attempt_count - 1, 0)))::integer
        );
        v_next_attempt_at := v_now + pg_catalog.make_interval(secs => v_retry_delay_seconds);
    ELSE
        v_next_attempt_at := v_now;
    END IF;

    INSERT INTO private.notification_delivery_attempts(
        outbox_id, attempt_number, channel, provider, outcome,
        provider_status_code, error_code, error_summary, started_at, finished_at
    )
    VALUES (
        v_outbox.id,
        v_outbox.attempt_count,
        v_outbox.channel,
        NULLIF(pg_catalog.left(pg_catalog.btrim(COALESCE(p_provider, '')), 40), ''),
        p_outcome,
        p_provider_status_code,
        NULLIF(pg_catalog.left(pg_catalog.btrim(COALESCE(p_error_code, '')), 80), ''),
        NULLIF(pg_catalog.left(pg_catalog.btrim(COALESCE(p_error_summary, '')), 500), ''),
        COALESCE(v_outbox.locked_at, v_now),
        v_now
    );

    UPDATE private.notification_delivery_outbox AS outbox
       SET status = v_status,
           next_attempt_at = v_next_attempt_at,
           locked_at = NULL,
           lock_token = NULL,
           last_error_code = CASE WHEN p_outcome IN ('retry','failed') THEN NULLIF(pg_catalog.left(pg_catalog.btrim(COALESCE(p_error_code, '')), 80), '') ELSE NULL END,
           last_error_summary = CASE WHEN p_outcome IN ('retry','failed') THEN NULLIF(pg_catalog.left(pg_catalog.btrim(COALESCE(p_error_summary, '')), 500), '') ELSE NULL END,
           updated_at = v_now
     WHERE outbox.id = v_outbox.id;

    RETURN true;
END;
$function$;

ALTER FUNCTION public.complete_notification_delivery(uuid, uuid, text, text, integer, text, text) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.complete_notification_delivery(uuid, uuid, text, text, integer, text, text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.complete_notification_delivery(uuid, uuid, text, text, integer, text, text) TO service_role;
COMMENT ON FUNCTION public.complete_notification_delivery(uuid, uuid, text, text, integer, text, text) IS
'Completes a worker-claimed notification job using its lock token, writes one safe attempt record, and applies bounded exponential retry for transient failures.';
