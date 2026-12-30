-- Fellowship Connect member-level blocking and reporting.
-- User blocks are separate from Super Admin account suspension. They hide the
-- pair from each other's directory and prevent connection requests/direct chat
-- through the existing blocks-aware security functions.
CREATE OR REPLACE FUNCTION public.block_fellowship_member(p_target_user_id uuid)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
BEGIN
    IF v_actor_id IS NULL THEN
        RAISE EXCEPTION 'Authentication is required.' USING ERRCODE = '42501';
    END IF;
    IF p_target_user_id IS NULL OR p_target_user_id = v_actor_id THEN
        RAISE EXCEPTION 'Choose another member to block.' USING ERRCODE = '22023';
    END IF;

    PERFORM 1
      FROM public.profiles AS actor
     WHERE actor.id = v_actor_id
       AND actor.status = 'active'
       AND COALESCE(actor.is_blocked, false) = false;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Your account is not currently able to block members.' USING ERRCODE = '42501';
    END IF;

    PERFORM 1
      FROM public.profiles AS target
     WHERE target.id = p_target_user_id
       AND target.status = 'active'
       AND COALESCE(target.is_blocked, false) = false;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'This member is not available to block.' USING ERRCODE = 'P0002';
    END IF;

    PERFORM pg_catalog.pg_advisory_xact_lock(
        pg_catalog.hashtextextended(
            LEAST(v_actor_id::text, p_target_user_id::text) || ':' ||
            GREATEST(v_actor_id::text, p_target_user_id::text),
            0
        )
    );

    INSERT INTO public.blocks (blocker_id, blocked_id)
    VALUES (v_actor_id, p_target_user_id)
    ON CONFLICT (blocker_id, blocked_id) DO NOTHING;

    -- End any existing cross-church relationship. Unblocking does not silently
    -- restore an accepted connection; a fresh request is required.
    UPDATE public.connections
       SET status = 'rejected',
           updated_at = pg_catalog.clock_timestamp()
     WHERE (
         (requester_id = v_actor_id AND recipient_id = p_target_user_id)
         OR
         (requester_id = p_target_user_id AND recipient_id = v_actor_id)
     )
       AND status IN ('pending', 'accepted');
EXCEPTION
    WHEN SQLSTATE '42501' OR SQLSTATE '22023' OR SQLSTATE 'P0002' THEN
        RAISE;
    WHEN OTHERS THEN
        RAISE LOG 'Fellowship member block failed (SQLSTATE=%)', SQLSTATE;
        RAISE EXCEPTION 'We could not block this member. Please try again.' USING ERRCODE = 'P0001';
END;
$function$;

ALTER FUNCTION public.block_fellowship_member(uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.block_fellowship_member(uuid)
    FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.block_fellowship_member(uuid) TO authenticated;

CREATE OR REPLACE FUNCTION public.unblock_fellowship_member(p_target_user_id uuid)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
BEGIN
    IF v_actor_id IS NULL THEN
        RAISE EXCEPTION 'Authentication is required.' USING ERRCODE = '42501';
    END IF;
    IF p_target_user_id IS NULL OR p_target_user_id = v_actor_id THEN
        RAISE EXCEPTION 'Choose a valid member to unblock.' USING ERRCODE = '22023';
    END IF;

    DELETE FROM public.blocks
     WHERE blocker_id = v_actor_id
       AND blocked_id = p_target_user_id;
END;
$function$;

ALTER FUNCTION public.unblock_fellowship_member(uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.unblock_fellowship_member(uuid)
    FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.unblock_fellowship_member(uuid) TO authenticated;

CREATE OR REPLACE FUNCTION public.list_my_blocked_fellowship_members()
RETURNS TABLE (
    blocked_user_id uuid,
    full_name text,
    avatar_url text,
    church_name text,
    blocked_at timestamptz
)
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
    SELECT
        target.id,
        COALESCE(NULLIF(target.full_name, ''), 'BelieversMeet member'),
        target.avatar_url,
        COALESCE(church.name, 'Approved church member'),
        block_row.created_at
    FROM public.blocks AS block_row
    INNER JOIN public.profiles AS actor
        ON actor.id = block_row.blocker_id
    INNER JOIN public.profiles AS target
        ON target.id = block_row.blocked_id
    LEFT JOIN public.church_directory AS church
        ON church.id = target.church_id
    WHERE auth.uid() IS NOT NULL
      AND actor.id = auth.uid()
      AND actor.status = 'active'
      AND COALESCE(actor.is_blocked, false) = false
    ORDER BY block_row.created_at DESC, target.id;
$function$;

ALTER FUNCTION public.list_my_blocked_fellowship_members() OWNER TO postgres;
REVOKE ALL ON FUNCTION public.list_my_blocked_fellowship_members()
    FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.list_my_blocked_fellowship_members() TO authenticated;

CREATE OR REPLACE FUNCTION public.report_fellowship_member(
    p_target_user_id uuid,
    p_reason text,
    p_details text DEFAULT NULL
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_report_id uuid;
    v_recent_count integer;
BEGIN
    IF v_actor_id IS NULL THEN
        RAISE EXCEPTION 'Authentication is required.' USING ERRCODE = '42501';
    END IF;
    IF p_target_user_id IS NULL OR p_target_user_id = v_actor_id THEN
        RAISE EXCEPTION 'Choose another member to report.' USING ERRCODE = '22023';
    END IF;
    IF p_reason IS NULL OR p_reason NOT IN (
        'Harassment or bullying',
        'Threats or intimidation',
        'Impersonation or fake profile',
        'Scam or financial solicitation',
        'Inappropriate content',
        'Spam or unwanted contact',
        'Other safety concern'
    ) THEN
        RAISE EXCEPTION 'Choose a valid report reason.' USING ERRCODE = '22023';
    END IF;
    IF p_details IS NOT NULL AND pg_catalog.length(p_details) > 3000 THEN
        RAISE EXCEPTION 'Report details must be 3,000 characters or fewer.' USING ERRCODE = '22023';
    END IF;

    PERFORM 1
      FROM public.profiles AS actor
     WHERE actor.id = v_actor_id
       AND actor.status = 'active'
       AND COALESCE(actor.is_blocked, false) = false;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Your account is not currently able to submit reports.' USING ERRCODE = '42501';
    END IF;

    PERFORM 1
      FROM public.profiles AS target
     WHERE target.id = p_target_user_id;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'This member could not be found.' USING ERRCODE = 'P0002';
    END IF;

    -- Serialize per-reporter submissions to enforce the rolling 24-hour limit.
    PERFORM pg_catalog.pg_advisory_xact_lock(
        pg_catalog.hashtextextended('fellowship-report:' || v_actor_id::text, 1)
    );

    SELECT pg_catalog.count(*)::integer
      INTO v_recent_count
      FROM public.violations AS prior
     WHERE prior.reporter_id = v_actor_id
       AND prior.created_at >= pg_catalog.clock_timestamp() - INTERVAL '24 hours';

    IF v_recent_count >= 10 THEN
        RAISE EXCEPTION 'You have reached the safety report limit for the last 24 hours. Please try again later.'
            USING ERRCODE = 'P4290';
    END IF;

    INSERT INTO public.violations (
        reporter_id, reported_user_id, reason, details, status
    ) VALUES (
        v_actor_id,
        p_target_user_id,
        'Fellowship Connect: ' || p_reason,
        NULLIF(pg_catalog.btrim(p_details), ''),
        'pending'
    )
    RETURNING id INTO v_report_id;

    -- Notify only the allowlisted platform administrators. The notification
    -- intentionally contains no reporter or reported-member identity; report
    -- details remain inside the Super Admin-only moderation RPC.
    INSERT INTO public.notifications (
        user_id, title, message, is_read, type, actor_id, link
    )
    SELECT
        platform_admin.user_id,
        'New member safety report',
        'A member safety report is waiting for review in the moderation workspace.',
        false,
        'member_safety_report',
        v_actor_id,
        '/super-admin.html#terms-violation-reports-section'
    FROM private.platform_admins AS platform_admin
    INNER JOIN public.profiles AS admin_profile
        ON admin_profile.id = platform_admin.user_id
       AND admin_profile.status = 'active'
       AND COALESCE(admin_profile.is_blocked, false) = false;

    RETURN v_report_id;
EXCEPTION
    WHEN SQLSTATE '42501' OR SQLSTATE '22023' OR SQLSTATE 'P0002' OR SQLSTATE 'P4290' THEN
        RAISE;
    WHEN OTHERS THEN
        RAISE LOG 'Fellowship member report failed (SQLSTATE=%)', SQLSTATE;
        RAISE EXCEPTION 'We could not submit this report. Please try again.' USING ERRCODE = 'P0001';
END;
$function$;

ALTER FUNCTION public.report_fellowship_member(uuid, text, text) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.report_fellowship_member(uuid, text, text)
    FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.report_fellowship_member(uuid, text, text) TO authenticated;

COMMENT ON FUNCTION public.block_fellowship_member(uuid)
IS 'Creates a member-controlled block. Existing cross-church connections are ended and must be requested again after unblocking.';
COMMENT ON FUNCTION public.unblock_fellowship_member(uuid)
IS 'Removes only the current member block and never restores the previous cross-church connection.';
COMMENT ON FUNCTION public.list_my_blocked_fellowship_members()
IS 'Returns non-sensitive profile details only for members blocked by the authenticated caller.';
COMMENT ON FUNCTION public.report_fellowship_member(uuid, text, text)
IS 'Submits a member safety report to the existing Super Admin violations queue with a per-reporter 10-per-24-hour limit.';
