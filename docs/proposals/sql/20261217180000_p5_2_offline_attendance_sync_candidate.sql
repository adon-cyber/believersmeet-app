-- P5.2 candidate only: first-time offline manager attendance marks.
-- Source-only; intentionally outside supabase/migrations until reviewed and approved.
-- Staging verification (read-only, 2026-12-17) confirmed the attendance tables,
-- authorization helpers, and attendance_marked audit action used below.
-- Policy: five-minute client clock tolerance; sync by 15 minutes after the
-- configured check-in close. A closed session is replayable only when its
-- session_opened/session_closed audit timestamps bracket the offline action.

BEGIN;

CREATE TABLE private.church_attendance_sync_receipts (
    operation_id uuid PRIMARY KEY,
    actor_user_id uuid NOT NULL,
    church_id uuid NOT NULL
        REFERENCES public.churches(id) ON DELETE RESTRICT,
    session_id uuid NOT NULL
        REFERENCES private.church_attendance_sessions(id) ON DELETE RESTRICT,
    operation_type text NOT NULL
        CHECK (operation_type = 'attendance_first_mark_v1'),
    payload_version smallint NOT NULL DEFAULT 1
        CHECK (payload_version = 1),
    payload jsonb NOT NULL,
    payload_hash text NOT NULL
        CHECK (payload_hash ~ '^[0-9a-f]{64}$'),
    result jsonb,
    created_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp(),
    completed_at timestamptz,
    CONSTRAINT church_attendance_sync_receipts_completion_chk
        CHECK ((result IS NULL) = (completed_at IS NULL))
);

-- Keep ownership aligned with the existing private attendance tables.
ALTER TABLE private.church_attendance_sync_receipts OWNER TO postgres;

ALTER TABLE private.church_attendance_sync_receipts
    ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON TABLE private.church_attendance_sync_receipts
    FROM PUBLIC, anon, authenticated, service_role;

CREATE INDEX church_attendance_sync_receipts_created_at_idx
    ON private.church_attendance_sync_receipts (created_at);

CREATE OR REPLACE FUNCTION public.attendance_sync_first_mark(
    p_operation_id uuid,
    p_session_id uuid,
    p_expected_church_id uuid,
    p_profile_id uuid,
    p_status text,
    p_client_created_at timestamptz
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_actor uuid := auth.uid();
    v_payload jsonb;
    v_payload_hash text;
    v_receipt private.church_attendance_sync_receipts%ROWTYPE;
    v_session private.church_attendance_sessions%ROWTYPE;
    v_now timestamptz;
    v_last_opened_at timestamptz;
    v_last_closed_at timestamptz;
    v_record_id uuid;
    v_result jsonb;
BEGIN
    IF v_actor IS NULL THEN
        RAISE EXCEPTION 'A signed-in account is required.'
            USING ERRCODE = '42501';
    END IF;

    IF p_operation_id IS NULL
       OR p_session_id IS NULL
       OR p_expected_church_id IS NULL
       OR p_profile_id IS NULL
       OR p_client_created_at IS NULL
       OR p_status IS NULL
       OR p_status NOT IN ('present', 'late', 'excused', 'absent')
    THEN
        RAISE EXCEPTION 'Invalid offline attendance operation.'
            USING ERRCODE = '22023';
    END IF;

    -- Canonical UTC timestamp makes the payload fingerprint independent of
    -- the session TimeZone used by the original request and its retry.
    v_payload := pg_catalog.jsonb_build_object(
        'version', 1,
        'session_id', p_session_id,
        'expected_church_id', p_expected_church_id,
        'profile_id', p_profile_id,
        'attendance_status', p_status,
        'client_created_at_utc',
            pg_catalog.to_char(
                pg_catalog.timezone('UTC', p_client_created_at),
                'YYYY-MM-DD"T"HH24:MI:SS.US"Z"'
            )
    );

    v_payload_hash := pg_catalog.encode(
        extensions.digest(
            pg_catalog.convert_to(v_payload::text, 'UTF8'),
            'sha256'
        ),
        'hex'
    );

    -- Serialize this operation UUID even when retries target different sessions.
    -- Hash collisions only add harmless serialization; full payload binding below
    -- remains the actual identity check.
    PERFORM pg_catalog.pg_advisory_xact_lock(
        pg_catalog.hashtextextended(p_operation_id::text, 0)
    );

    SELECT r.*
      INTO v_receipt
      FROM private.church_attendance_sync_receipts r
     WHERE r.operation_id = p_operation_id
     FOR UPDATE;

    IF FOUND THEN
        IF v_receipt.actor_user_id IS DISTINCT FROM v_actor
           OR v_receipt.church_id IS DISTINCT FROM p_expected_church_id
           OR v_receipt.session_id IS DISTINCT FROM p_session_id
           OR v_receipt.operation_type IS DISTINCT FROM 'attendance_first_mark_v1'
           OR v_receipt.payload_version IS DISTINCT FROM 1
           OR v_receipt.payload IS DISTINCT FROM v_payload
           OR v_receipt.payload_hash IS DISTINCT FROM v_payload_hash
        THEN
            RETURN pg_catalog.jsonb_build_object(
                'status', 'conflict',
                'code', 'operation_id_reused',
                'operation_id', p_operation_id
            );
        END IF;

        IF v_receipt.result IS NULL OR v_receipt.completed_at IS NULL THEN
            RAISE EXCEPTION 'Attendance operation receipt is incomplete.'
                USING ERRCODE = '55000';
        END IF;

        RETURN pg_catalog.jsonb_build_object(
            'status', 'already_applied',
            'operation_id', p_operation_id,
            'original_result', v_receipt.result
        );
    END IF;

    -- Lock the session before roster and attendance checks. Existing online
    -- attendance marking and lifecycle RPCs also lock this row.
    SELECT s.*
      INTO v_session
      FROM private.church_attendance_sessions s
     WHERE s.id = p_session_id
     FOR UPDATE;

    IF NOT FOUND THEN
        RETURN pg_catalog.jsonb_build_object(
            'status', 'rejected', 'code', 'session_not_found'
        );
    END IF;

    -- Check authority before revealing whether the expected church matches.
    IF NOT private.can_manage_attendance(
        v_session.church_id, v_session.group_id, v_session.session_type
    ) THEN
        RETURN pg_catalog.jsonb_build_object(
            'status', 'rejected', 'code', 'not_authorized'
        );
    END IF;

    IF v_session.church_id IS DISTINCT FROM p_expected_church_id THEN
        RETURN pg_catalog.jsonb_build_object(
            'status', 'rejected', 'code', 'church_scope_mismatch'
        );
    END IF;

    IF NOT private.attendance_profile_in_session(p_session_id, p_profile_id) THEN
        RETURN pg_catalog.jsonb_build_object(
            'status', 'rejected', 'code', 'target_not_eligible'
        );
    END IF;

    -- A close that occurred after the offline action is replayable during the
    -- grace period; scheduled and cancelled sessions are never replay targets.
    IF v_session.status NOT IN ('open', 'closed') THEN
        RETURN pg_catalog.jsonb_build_object(
            'status', 'rejected', 'code', 'session_not_replayable'
        );
    END IF;

    v_now := pg_catalog.clock_timestamp();

    IF v_now < v_session.checkin_opens_at - interval '5 minutes'
       OR v_now > v_session.checkin_closes_at + interval '15 minutes'
       OR p_client_created_at < v_session.checkin_opens_at - interval '5 minutes'
       OR p_client_created_at > v_session.checkin_closes_at + interval '5 minutes'
       OR p_client_created_at > v_now + interval '5 minutes'
       OR p_client_created_at < v_now - interval '24 hours'
    THEN
        RETURN pg_catalog.jsonb_build_object(
            'status', 'rejected', 'code', 'outside_sync_window'
        );
    END IF;

    SELECT
        pg_catalog.max(a.created_at) FILTER (WHERE a.action = 'session_opened'),
        pg_catalog.max(a.created_at) FILTER (WHERE a.action = 'session_closed')
      INTO v_last_opened_at, v_last_closed_at
      FROM private.church_attendance_audit_log a
     WHERE a.session_id = p_session_id;

    -- Require the client action to belong to the currently audited lifecycle.
    IF v_last_opened_at IS NULL
       OR p_client_created_at < v_last_opened_at - interval '5 minutes'
       OR (v_session.status = 'open'
           AND v_last_closed_at IS NOT NULL
           AND v_last_closed_at >= v_last_opened_at)
       OR (v_session.status = 'closed'
           AND (v_last_closed_at IS NULL
                OR v_last_closed_at < v_last_opened_at
                OR p_client_created_at > v_last_closed_at + interval '5 minutes'))
    THEN
        RETURN pg_catalog.jsonb_build_object(
            'status', 'rejected', 'code', 'outside_session_lifecycle'
        );
    END IF;

    -- Only validated first deliveries create a receipt. An exception later in
    -- this function rolls back the receipt, attendance row and audit event.
    INSERT INTO private.church_attendance_sync_receipts (
        operation_id, actor_user_id, church_id, session_id,
        operation_type, payload_version, payload, payload_hash
    )
    VALUES (
        p_operation_id, v_actor, v_session.church_id, p_session_id,
        'attendance_first_mark_v1', 1, v_payload, v_payload_hash
    );

    SELECT r.id
      INTO v_record_id
      FROM private.church_attendance_records r
     WHERE r.session_id = p_session_id
       AND r.profile_id = p_profile_id
     FOR UPDATE;

    IF FOUND THEN
        v_result := pg_catalog.jsonb_build_object(
            'status', 'conflict',
            'code', 'attendance_already_exists',
            'operation_id', p_operation_id
        );

        UPDATE private.church_attendance_sync_receipts
           SET result = v_result,
               completed_at = pg_catalog.clock_timestamp()
         WHERE operation_id = p_operation_id;

        RETURN v_result;
    END IF;

    INSERT INTO private.church_attendance_records (
        session_id, church_id, profile_id, attendance_status,
        checkin_method, marked_by, marked_at, updated_at
    )
    VALUES (
        p_session_id, v_session.church_id, p_profile_id, p_status,
        'manual', v_actor, v_now, v_now
    )
    ON CONFLICT (session_id, profile_id) DO NOTHING
    RETURNING id INTO v_record_id;

    IF v_record_id IS NULL THEN
        v_result := pg_catalog.jsonb_build_object(
            'status', 'conflict',
            'code', 'attendance_already_exists',
            'operation_id', p_operation_id
        );

        UPDATE private.church_attendance_sync_receipts
           SET result = v_result,
               completed_at = pg_catalog.clock_timestamp()
         WHERE operation_id = p_operation_id;

        RETURN v_result;
    END IF;

    INSERT INTO private.church_attendance_audit_log (
        church_id, session_id, record_id, target_profile_id,
        actor_user_id, action, new_value, reason
    )
    VALUES (
        v_session.church_id, p_session_id, v_record_id, p_profile_id,
        v_actor, 'attendance_marked',
        pg_catalog.jsonb_build_object(
            'attendance_status', p_status,
            'checkin_method', 'manual'
        ),
        'Offline first-time attendance sync'
    );

    v_result := pg_catalog.jsonb_build_object(
        'status', 'applied',
        'operation_id', p_operation_id,
        'session_id', p_session_id,
        'attendance_record_id', v_record_id,
        'attendance_status', p_status
    );

    UPDATE private.church_attendance_sync_receipts
       SET result = v_result,
           completed_at = pg_catalog.clock_timestamp()
     WHERE operation_id = p_operation_id;

    RETURN v_result;
END;
$function$;

-- SECURITY DEFINER must run with the same trusted owner as the attendance helpers.
ALTER FUNCTION public.attendance_sync_first_mark(
    uuid, uuid, uuid, uuid, text, timestamptz
) OWNER TO postgres;

REVOKE ALL ON FUNCTION public.attendance_sync_first_mark(
    uuid, uuid, uuid, uuid, text, timestamptz
) FROM PUBLIC, anon, authenticated, service_role;

GRANT EXECUTE ON FUNCTION public.attendance_sync_first_mark(
    uuid, uuid, uuid, uuid, text, timestamptz
) TO authenticated;

COMMENT ON FUNCTION public.attendance_sync_first_mark(
    uuid, uuid, uuid, uuid, text, timestamptz
) IS
'Idempotently syncs a manager first-time manual attendance mark created offline; revalidates permissions, roster, session lifecycle and server-time window, and never overwrites an existing mark.';

COMMIT;
