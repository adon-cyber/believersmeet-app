-- BelieversMeet: allow at most two active Supabase Auth sessions per account.
-- The newest two recently active sessions are retained across all devices/IPs.
-- Older and already-expired sessions are removed from auth.sessions; refresh tokens
-- cascade-delete with their parent session. The IP/user-agent values remain owned
-- by Supabase Auth and are not copied into a public table.

BEGIN;

CREATE OR REPLACE FUNCTION private.enforce_two_active_auth_sessions()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
BEGIN
    IF NEW.user_id IS NULL THEN
        RETURN NEW;
    END IF;

    -- Serialize concurrent logins for this user so two simultaneous sign-ins
    -- cannot both observe fewer than two sessions and leave three active.
    PERFORM pg_catalog.pg_advisory_xact_lock(
        pg_catalog.hashtextextended(NEW.user_id::text, 20261211)
    );

    DELETE FROM auth.sessions AS old_session
     WHERE old_session.user_id = NEW.user_id
       AND old_session.id NOT IN (
            SELECT retained.id
              FROM auth.sessions AS retained
             WHERE retained.user_id = NEW.user_id
               AND (
                   retained.not_after IS NULL
                   OR retained.not_after > pg_catalog.statement_timestamp()
               )
             ORDER BY
                 COALESCE(
                     retained.refreshed_at AT TIME ZONE 'UTC',
                     retained.created_at
                 ) DESC NULLS LAST,
                 retained.created_at DESC NULLS LAST,
                 retained.id DESC
             LIMIT 2
       );

    RETURN NEW;
END;
$function$;

REVOKE ALL ON FUNCTION private.enforce_two_active_auth_sessions()
    FROM PUBLIC, anon, authenticated, service_role;

DROP TRIGGER IF EXISTS trg_believersmeet_two_auth_sessions
    ON auth.sessions;

CREATE TRIGGER trg_believersmeet_two_auth_sessions
AFTER INSERT ON auth.sessions
FOR EACH ROW
EXECUTE FUNCTION private.enforce_two_active_auth_sessions();

-- Bring existing accounts into policy. The Staging project currently has only
-- one active session, so this is a no-op there.
WITH ranked_active_sessions AS (
    SELECT
        s.id,
        pg_catalog.row_number() OVER (
            PARTITION BY s.user_id
            ORDER BY
                COALESCE(s.refreshed_at AT TIME ZONE 'UTC', s.created_at) DESC NULLS LAST,
                s.created_at DESC NULLS LAST,
                s.id DESC
        ) AS session_rank
    FROM auth.sessions AS s
    WHERE s.not_after IS NULL
       OR s.not_after > pg_catalog.statement_timestamp()
)
DELETE FROM auth.sessions AS s
USING ranked_active_sessions AS ranked
WHERE ranked.id = s.id
  AND ranked.session_rank > 2;

COMMIT;

COMMENT ON FUNCTION private.enforce_two_active_auth_sessions()
IS 'BelieversMeet session policy: retain at most the two most recently active Supabase Auth sessions per user. Older sessions and their refresh tokens are revoked on a new login.';
