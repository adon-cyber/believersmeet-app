CREATE OR REPLACE FUNCTION public.claim_notification_delivery_batch_for_channels(
    p_limit integer,
    p_lock_token uuid,
    p_channels text[]
)
RETURNS TABLE(
    outbox_id uuid, notification_id uuid, user_id uuid, channel text,
    attempt_number integer, lock_token uuid, email_address text,
    email_mode text, timezone_name text, notification_title text,
    notification_message text, notification_type text, notification_link text,
    push_devices jsonb
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_limit integer := COALESCE(p_limit, 0);
BEGIN
    IF p_lock_token IS NULL OR v_limit < 1 OR v_limit > 100 THEN
        RAISE EXCEPTION 'A lock token and a batch size from 1 to 100 are required.' USING ERRCODE = '22023';
    END IF;
    IF p_channels IS NULL OR pg_catalog.cardinality(p_channels) = 0
       OR EXISTS (
           SELECT 1 FROM pg_catalog.unnest(p_channels) AS requested(channel)
           WHERE requested.channel NOT IN ('email','email_digest','push')
       ) THEN
        RAISE EXCEPTION 'Choose at least one supported delivery channel.' USING ERRCODE = '22023';
    END IF;

    UPDATE private.notification_delivery_outbox AS outbox
       SET status = CASE WHEN outbox.attempt_count >= outbox.max_attempts THEN 'failed' ELSE 'retry' END,
           next_attempt_at = pg_catalog.now(), locked_at = NULL, lock_token = NULL,
           last_error_code = 'worker_lock_expired',
           last_error_summary = 'The delivery worker did not complete before its lease expired.',
           updated_at = pg_catalog.now()
     WHERE outbox.status = 'processing'
       AND outbox.locked_at < pg_catalog.now() - INTERVAL '5 minutes';

    UPDATE private.notification_delivery_outbox AS outbox
       SET status = 'skipped', locked_at = NULL, lock_token = NULL,
           last_error_code = 'preference_or_destination_unavailable',
           last_error_summary = 'The user preference or destination is no longer eligible for this channel.',
           updated_at = pg_catalog.now()
     WHERE outbox.status IN ('queued','retry')
       AND outbox.channel = ANY(p_channels)
       AND NOT EXISTS (
           SELECT 1 FROM private.notification_preferences AS prefs
           JOIN auth.users AS auth_user ON auth_user.id = prefs.user_id
           WHERE prefs.user_id = outbox.user_id
             AND (
                 (outbox.channel = 'email' AND prefs.email_mode = 'immediate'
                    AND auth_user.email IS NOT NULL AND auth_user.email_confirmed_at IS NOT NULL)
                 OR
                 (outbox.channel = 'email_digest' AND prefs.email_mode IN ('daily_digest','weekly_digest')
                    AND auth_user.email IS NOT NULL AND auth_user.email_confirmed_at IS NOT NULL)
                 OR
                 (outbox.channel = 'push' AND prefs.push_enabled IS TRUE AND EXISTS (
                     SELECT 1 FROM private.notification_push_subscriptions AS device
                     WHERE device.user_id = prefs.user_id AND device.revoked_at IS NULL
                       AND (device.expires_at IS NULL OR device.expires_at > pg_catalog.now())
                 ))
             )
       );

    RETURN QUERY
    WITH candidates AS (
        SELECT outbox.id
        FROM private.notification_delivery_outbox AS outbox
        JOIN private.notification_preferences AS prefs ON prefs.user_id = outbox.user_id
        JOIN auth.users AS auth_user ON auth_user.id = outbox.user_id
        WHERE outbox.status IN ('queued','retry')
          AND outbox.channel = ANY(p_channels)
          AND outbox.next_attempt_at <= pg_catalog.now()
          AND outbox.attempt_count < outbox.max_attempts
          AND (
              (outbox.channel IN ('email','email_digest')
                 AND auth_user.email IS NOT NULL AND auth_user.email_confirmed_at IS NOT NULL)
              OR outbox.channel = 'push'
          )
          AND (
              (outbox.channel = 'email' AND prefs.email_mode = 'immediate')
              OR
              (outbox.channel = 'email_digest' AND prefs.email_mode IN ('daily_digest','weekly_digest')
                 AND (
                     outbox.status = 'retry'
                     OR (prefs.email_mode = 'daily_digest'
                         AND (pg_catalog.now() AT TIME ZONE prefs.timezone_name)::time >= TIME '08:00'
                         AND (pg_catalog.now() AT TIME ZONE prefs.timezone_name)::time < TIME '09:00')
                     OR (prefs.email_mode = 'weekly_digest'
                         AND EXTRACT(ISODOW FROM pg_catalog.now() AT TIME ZONE prefs.timezone_name) = 1
                         AND (pg_catalog.now() AT TIME ZONE prefs.timezone_name)::time >= TIME '08:00'
                         AND (pg_catalog.now() AT TIME ZONE prefs.timezone_name)::time < TIME '09:00')
                 ))
              OR
              (outbox.channel = 'push' AND prefs.push_enabled IS TRUE AND EXISTS (
                  SELECT 1 FROM private.notification_push_subscriptions AS device
                  WHERE device.user_id = prefs.user_id AND device.revoked_at IS NULL
                    AND (device.expires_at IS NULL OR device.expires_at > pg_catalog.now())
              ))
          )
        ORDER BY outbox.next_attempt_at, outbox.created_at, outbox.id
        FOR UPDATE OF outbox SKIP LOCKED
        LIMIT v_limit
    ),
    claimed AS (
        UPDATE private.notification_delivery_outbox AS outbox
           SET status = 'processing', attempt_count = outbox.attempt_count + 1,
               locked_at = pg_catalog.now(), lock_token = p_lock_token, updated_at = pg_catalog.now()
          FROM candidates
         WHERE outbox.id = candidates.id
        RETURNING outbox.*
    )
    SELECT
        claimed.id, claimed.notification_id, claimed.user_id, claimed.channel,
        claimed.attempt_count, p_lock_token, auth_user.email::text,
        prefs.email_mode, prefs.timezone_name, notification.title, notification.message,
        notification.type, notification.link,
        CASE WHEN claimed.channel = 'push' THEN COALESCE(device_payload.devices, '[]'::jsonb) ELSE '[]'::jsonb END
    FROM claimed
    JOIN private.notification_preferences AS prefs ON prefs.user_id = claimed.user_id
    JOIN auth.users AS auth_user ON auth_user.id = claimed.user_id
    JOIN public.notifications AS notification
      ON notification.id = claimed.notification_id AND notification.user_id = claimed.user_id
    LEFT JOIN LATERAL (
        SELECT pg_catalog.jsonb_agg(pg_catalog.jsonb_build_object(
            'id',device.id,'endpoint',device.endpoint,'p256dh_key',device.p256dh_key,
            'auth_key',device.auth_key,'expires_at',device.expires_at
        )) AS devices
        FROM private.notification_push_subscriptions AS device
        WHERE device.user_id = claimed.user_id AND device.revoked_at IS NULL
          AND (device.expires_at IS NULL OR device.expires_at > pg_catalog.now())
    ) AS device_payload ON true;
END;
$function$;

ALTER FUNCTION public.claim_notification_delivery_batch_for_channels(integer, uuid, text[]) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.claim_notification_delivery_batch_for_channels(integer, uuid, text[]) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.claim_notification_delivery_batch_for_channels(integer, uuid, text[]) TO service_role;

CREATE OR REPLACE FUNCTION public.revoke_notification_push_device_for_worker(p_subscription_id uuid)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_rows integer;
BEGIN
    IF p_subscription_id IS NULL THEN
        RETURN false;
    END IF;

    UPDATE private.notification_push_subscriptions AS device
       SET endpoint = NULL, p256dh_key = NULL, auth_key = NULL,
           revoked_at = pg_catalog.now(), last_seen_at = pg_catalog.now()
     WHERE device.id = p_subscription_id AND device.revoked_at IS NULL;

    GET DIAGNOSTICS v_rows = ROW_COUNT;
    RETURN v_rows = 1;
END;
$function$;

ALTER FUNCTION public.revoke_notification_push_device_for_worker(uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.revoke_notification_push_device_for_worker(uuid) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.revoke_notification_push_device_for_worker(uuid) TO service_role;

COMMENT ON FUNCTION public.claim_notification_delivery_batch_for_channels(integer, uuid, text[]) IS
'Service-role-only channel-aware delivery claim. Skips provider channels that are not configured without consuming their queued jobs, rechecks opt-in, destinations and digest windows, and claims rows with SKIP LOCKED.';
COMMENT ON FUNCTION public.revoke_notification_push_device_for_worker(uuid) IS
'Service-role-only cleanup for push subscriptions permanently rejected by the browser push service (404/410). Clears endpoint and key material.';
