-- BelieversMeet M2.4-E2: branch-scoped Pastoral Care assignments and privacy.
-- Primary-branch pointer changes do not close explicit Pastor assignments in
-- other branches. Branch departure/role loss is branch-local; global blocking
-- or deactivation closes access across all branches.
-- Candidate only; PostgreSQL 17 runtime acceptance remains required.

BEGIN;
SET LOCAL lock_timeout='5s';
SET LOCAL statement_timeout='90s';

DO $preflight$
BEGIN
 IF to_regclass('public.branch_memberships') IS NULL
    OR to_regclass('public.branch_role_assignments') IS NULL
    OR to_regclass('public.pastoral_care_requests') IS NULL
    OR to_regclass('public.pastoral_care_assignments') IS NULL
    OR to_regclass('public.pastoral_care_routes') IS NULL
    OR to_regclass('public.pastoral_care_appointments') IS NULL
    OR to_regclass('public.pastoral_care_follow_up_notes') IS NULL THEN
  RAISE EXCEPTION 'M2.4-E2 requires branch roles and P2 Pastoral Care objects.';
 END IF;
END;
$preflight$;

CREATE OR REPLACE FUNCTION private.m2_pastoral_care_branch_member_is_active(p_user_id uuid,p_church_id uuid)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
 SELECT p_user_id IS NOT NULL AND p_church_id IS NOT NULL AND EXISTS (
  SELECT 1 FROM public.profiles p
  JOIN public.churches c ON c.id=p_church_id
  JOIN public.branch_memberships bm ON bm.user_id=p.id AND bm.church_id=c.id
  WHERE p.id=p_user_id AND p.status='active'
    AND COALESCE(p.is_blocked,false) IS FALSE AND c.status='approved'
    AND bm.membership_status='active'
    AND bm.profile_status_snapshot='active'
    AND bm.profile_is_blocked_snapshot IS FALSE
 );
$function$;

CREATE OR REPLACE FUNCTION private.m2_pastoral_care_user_has_branch_role(p_user_id uuid,p_church_id uuid,p_role_code text)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
 SELECT private.m2_pastoral_care_branch_member_is_active(p_user_id,p_church_id)
   AND p_role_code IN ('pastor','branch_admin')
   AND EXISTS (
     SELECT 1 FROM public.branch_role_assignments bra
      WHERE bra.user_id=p_user_id AND bra.church_id=p_church_id
        AND bra.role_code=pg_catalog.btrim(p_role_code)
        AND bra.assignment_status='active' AND bra.revoked_at IS NULL
   );
$function$;

CREATE OR REPLACE FUNCTION private.m2_pastoral_care_close_branch_access(
 p_user_id uuid,p_church_id uuid,p_close_requester_cases boolean,p_actor_id uuid
)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE v_route record;
BEGIN
 IF p_user_id IS NULL OR p_church_id IS NULL THEN RETURN; END IF;
 WITH removed AS (
  UPDATE public.pastoral_care_routes route
     SET is_active=false,updated_at=pg_catalog.clock_timestamp()
   WHERE route.pastor_profile_id=p_user_id AND route.church_id=p_church_id
     AND route.is_active IS TRUE
  RETURNING route.church_id,route.pastor_profile_id
 )
 INSERT INTO public.pastoral_care_route_audit(church_id,recipient_profile_id,action,actor_id)
 SELECT church_id,pastor_profile_id,'removed',p_actor_id FROM removed;

 UPDATE public.pastoral_care_assignments
    SET assignment_status='closed'
  WHERE recipient_profile_id=p_user_id AND church_id=p_church_id
    AND assignment_status IN ('assigned','contacted');

 IF p_close_requester_cases IS TRUE THEN
  WITH closed_requests AS (
   UPDATE public.pastoral_care_requests r
      SET status='closed',updated_at=pg_catalog.clock_timestamp(),
          retention_expires_at=pg_catalog.clock_timestamp()
             + pg_catalog.make_interval(days=>r.retention_days_snapshot)
    WHERE r.requester_profile_id=p_user_id AND r.church_id=p_church_id
      AND r.status IN ('submitted','assigned','contacted')
   RETURNING r.id
  )
  UPDATE public.pastoral_care_assignments a SET assignment_status='closed'
   FROM closed_requests r
   WHERE a.request_id=r.id AND a.church_id=p_church_id
     AND a.assignment_status IN ('assigned','contacted');
 END IF;

 UPDATE public.pastoral_care_intake_policies policy
    SET is_enabled=false,updated_by=p_actor_id,updated_at=pg_catalog.clock_timestamp()
  WHERE policy.church_id=p_church_id AND policy.is_enabled IS TRUE
    AND NOT EXISTS (
      SELECT 1 FROM public.pastoral_care_routes route
       WHERE route.church_id=policy.church_id AND route.is_active IS TRUE
         AND private.m2_pastoral_care_user_has_branch_role(route.pastor_profile_id,route.church_id,'pastor')
    );
END;
$function$;

CREATE OR REPLACE FUNCTION private.m2_pastoral_care_branch_membership_cleanup()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
 IF TG_OP='DELETE' THEN
  PERFORM private.m2_pastoral_care_close_branch_access(OLD.user_id,OLD.church_id,true,auth.uid());
  RETURN OLD;
 END IF;
 IF NEW.membership_status IS DISTINCT FROM 'active'
    AND OLD.membership_status IS DISTINCT FROM NEW.membership_status THEN
  PERFORM private.m2_pastoral_care_close_branch_access(NEW.user_id,NEW.church_id,true,auth.uid());
 END IF;
 RETURN NEW;
END;
$function$;

CREATE OR REPLACE FUNCTION private.m2_pastoral_care_branch_role_cleanup()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE v_user_id uuid; v_church_id uuid; v_role_code text; v_status text;
BEGIN
 IF TG_OP='DELETE' THEN
  v_user_id:=OLD.user_id; v_church_id:=OLD.church_id;
  v_role_code:=OLD.role_code; v_status:='revoked';
 ELSE
  v_user_id:=NEW.user_id; v_church_id:=NEW.church_id;
  v_role_code:=NEW.role_code; v_status:=NEW.assignment_status;
 END IF;
 IF v_role_code='pastor' AND v_status IS DISTINCT FROM 'active'
    AND NOT private.m2_pastoral_care_user_has_branch_role(v_user_id,v_church_id,'pastor') THEN
  PERFORM private.m2_pastoral_care_close_branch_access(v_user_id,v_church_id,false,auth.uid());
 END IF;
 IF TG_OP='DELETE' THEN RETURN OLD; END IF;
 RETURN NEW;
END;
$function$;

CREATE OR REPLACE FUNCTION private.m2_pastoral_care_global_profile_cleanup(p_user_id uuid,p_actor_id uuid)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
 IF p_user_id IS NULL THEN RETURN; END IF;
 WITH revoked AS (
  UPDATE public.pastoral_care_routes route
     SET is_active=false,updated_at=pg_catalog.clock_timestamp()
   WHERE route.pastor_profile_id=p_user_id AND route.is_active IS TRUE
  RETURNING route.church_id,route.pastor_profile_id
 )
 INSERT INTO public.pastoral_care_route_audit(church_id,recipient_profile_id,action,actor_id)
 SELECT church_id,pastor_profile_id,'removed',p_actor_id FROM revoked;

 UPDATE public.pastoral_care_assignments
    SET assignment_status='closed'
  WHERE recipient_profile_id=p_user_id AND assignment_status IN ('assigned','contacted');

 WITH closed_requests AS (
  UPDATE public.pastoral_care_requests r
     SET status='closed',updated_at=pg_catalog.clock_timestamp(),
         retention_expires_at=pg_catalog.clock_timestamp()
            + pg_catalog.make_interval(days=>r.retention_days_snapshot)
   WHERE r.requester_profile_id=p_user_id
     AND r.status IN ('submitted','assigned','contacted')
  RETURNING r.id
 )
 UPDATE public.pastoral_care_assignments a SET assignment_status='closed'
  FROM closed_requests r
  WHERE a.request_id=r.id AND a.assignment_status IN ('assigned','contacted');

 UPDATE public.pastoral_care_intake_policies policy
    SET is_enabled=false,updated_by=p_actor_id,updated_at=pg_catalog.clock_timestamp()
  WHERE policy.is_enabled IS TRUE
    AND NOT EXISTS (
     SELECT 1 FROM public.pastoral_care_routes route
      WHERE route.church_id=policy.church_id AND route.is_active IS TRUE
        AND private.m2_pastoral_care_user_has_branch_role(route.pastor_profile_id,route.church_id,'pastor')
    );
END;
$function$;


CREATE OR REPLACE FUNCTION public.can_view_assigned_pastoral_care_request(p_request_id uuid)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
 SELECT auth.uid() IS NOT NULL AND p_request_id IS NOT NULL AND EXISTS (
  SELECT 1 FROM public.pastoral_care_assignments a
  JOIN public.pastoral_care_requests r ON r.id=a.request_id AND r.church_id=a.church_id
  JOIN public.churches c ON c.id=r.church_id
  WHERE a.request_id=p_request_id AND a.recipient_profile_id=auth.uid()
    AND a.assignment_status IN ('assigned','contacted')
    AND r.status IN ('assigned','contacted') AND c.status='approved'
    AND private.m2_pastoral_care_user_has_branch_role(auth.uid(),r.church_id,'pastor')
 );
$function$;

CREATE OR REPLACE FUNCTION public.can_manage_pastoral_care_configuration(p_church_id uuid)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
 SELECT auth.uid() IS NOT NULL AND p_church_id IS NOT NULL
  AND private.m2_pastoral_care_user_has_branch_role(auth.uid(),p_church_id,'branch_admin');
$function$;

CREATE OR REPLACE FUNCTION public.get_pastoral_care_route_roster(p_church_id uuid)
RETURNS TABLE(profile_id uuid,full_name text)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
 IF p_church_id IS NULL OR NOT public.can_manage_pastoral_care_configuration(p_church_id) THEN
  RAISE EXCEPTION 'Only an authorized Branch Admin may view this branch Pastoral Care roster.' USING ERRCODE='42501';
 END IF;
 RETURN QUERY
 SELECT p.id,p.full_name::text FROM public.branch_memberships bm
 JOIN public.profiles p ON p.id=bm.user_id
 WHERE bm.church_id=p_church_id AND bm.membership_status='active'
   AND bm.profile_status_snapshot='active' AND bm.profile_is_blocked_snapshot IS FALSE
   AND p.status='active' AND COALESCE(p.is_blocked,false) IS FALSE
   AND private.m2_pastoral_care_user_has_branch_role(p.id,p_church_id,'pastor')
 ORDER BY p.full_name NULLS LAST,p.id;
END;
$function$;

CREATE OR REPLACE FUNCTION public.get_pastoral_care_route_roster()
RETURNS TABLE(profile_id uuid,full_name text)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE v_church_id uuid;
BEGIN
 SELECT p.church_id INTO v_church_id FROM public.profiles p
  WHERE p.id=auth.uid() AND p.status='active' AND COALESCE(p.is_blocked,false) IS FALSE;
 IF v_church_id IS NULL OR NOT public.can_manage_pastoral_care_configuration(v_church_id) THEN
  RAISE EXCEPTION 'An active Branch Admin membership is required to view this roster.' USING ERRCODE='42501';
 END IF;
 RETURN QUERY SELECT * FROM public.get_pastoral_care_route_roster(v_church_id);
END;
$function$;

CREATE OR REPLACE FUNCTION public.get_pastoral_care_routes(p_church_id uuid)
RETURNS TABLE (
    pastor_profile_id uuid,
    full_name text
)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
BEGIN
    IF p_church_id IS NULL
       OR NOT public.can_manage_pastoral_care_configuration(p_church_id) THEN
        RAISE EXCEPTION 'Not authorized to view pastoral-care routes for this church.'
            USING ERRCODE = '42501';
    END IF;

    RETURN QUERY
    SELECT r.pastor_profile_id, p.full_name::text
      FROM public.pastoral_care_routes AS r
      JOIN public.profiles AS p ON p.id = r.pastor_profile_id
     WHERE r.church_id = p_church_id
       AND r.is_active IS TRUE
       AND p.status = 'active'
       AND COALESCE(p.is_blocked, false) IS FALSE
       AND private.m2_pastoral_care_user_has_branch_role(p.id,p_church_id,'pastor')
     ORDER BY p.full_name NULLS LAST;
END;
$function$;

CREATE OR REPLACE FUNCTION public.set_pastoral_care_routes(
    p_church_id uuid,
    p_pastor_profile_ids uuid[]
)
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_profile_id uuid;
    v_route_count integer := 0;
    v_church_status text;
    v_changed public.pastoral_care_routes%ROWTYPE;
BEGIN
    IF auth.uid() IS NULL OR p_church_id IS NULL THEN
        RAISE EXCEPTION 'Authentication and church are required.'
            USING ERRCODE = '22023';
    END IF;

    IF NOT public.can_manage_pastoral_care_configuration(p_church_id) THEN
        RAISE EXCEPTION 'Only an authorized Church Admin may configure pastoral-care routes.'
            USING ERRCODE = '42501';
    END IF;

    SELECT c.status INTO v_church_status
      FROM public.churches AS c
     WHERE c.id = p_church_id;

    IF v_church_status IS DISTINCT FROM 'approved' THEN
        RAISE EXCEPTION 'Pastoral-care routes require an approved church.'
            USING ERRCODE = '42501';
    END IF;

    IF COALESCE(pg_catalog.cardinality(p_pastor_profile_ids), 0) > 25 THEN
        RAISE EXCEPTION 'A church may assign at most 25 Pastors to pastoral care.'
            USING ERRCODE = '22023';
    END IF;

    IF EXISTS (
        SELECT 1
          FROM pg_catalog.unnest(COALESCE(p_pastor_profile_ids, ARRAY[]::uuid[])) AS selected(profile_id)
         GROUP BY selected.profile_id
        HAVING pg_catalog.count(*) > 1
    ) THEN
        RAISE EXCEPTION 'A Pastor may be selected only once.'
            USING ERRCODE = '22023';
    END IF;

    IF EXISTS (
        SELECT 1
          FROM pg_catalog.unnest(COALESCE(p_pastor_profile_ids, ARRAY[]::uuid[])) AS selected(profile_id)
          LEFT JOIN public.profiles AS p
            ON p.id = selected.profile_id
           AND p.status = 'active'
           AND COALESCE(p.is_blocked, false) IS FALSE
           AND private.m2_pastoral_care_user_has_branch_role(p.id,p_church_id,'pastor')
         WHERE p.id IS NULL
    ) THEN
        RAISE EXCEPTION 'Every recipient must be an active, unblocked Pastor in this church.'
            USING ERRCODE = '42501';
    END IF;

    WITH removed AS (
        UPDATE public.pastoral_care_routes AS r
           SET is_active = false,
               updated_at = pg_catalog.clock_timestamp()
         WHERE r.church_id = p_church_id
           AND r.is_active IS TRUE
           AND NOT (
               r.pastor_profile_id = ANY(
                   COALESCE(p_pastor_profile_ids, ARRAY[]::uuid[])
               )
           )
        RETURNING r.church_id, r.pastor_profile_id
    )
    INSERT INTO public.pastoral_care_route_audit (
        church_id, recipient_profile_id, action, actor_id
    )
    SELECT removed.church_id, removed.pastor_profile_id, 'removed', auth.uid()
      FROM removed;

    FOREACH v_profile_id IN ARRAY COALESCE(p_pastor_profile_ids, ARRAY[]::uuid[])
    LOOP
        INSERT INTO public.pastoral_care_routes AS existing (
            church_id, pastor_profile_id, is_active, created_by, updated_at
        )
        VALUES (
            p_church_id, v_profile_id, true, auth.uid(), pg_catalog.clock_timestamp()
        )
        ON CONFLICT (church_id, pastor_profile_id) DO UPDATE
           SET is_active = true,
               updated_at = pg_catalog.clock_timestamp()
         WHERE existing.is_active IS FALSE
        RETURNING * INTO v_changed;

        IF FOUND THEN
            INSERT INTO public.pastoral_care_route_audit (
                church_id, recipient_profile_id, action, actor_id
            )
            VALUES (p_church_id, v_profile_id, 'assigned', auth.uid());

            INSERT INTO public.pastoral_care_events (
                church_id, request_id, actor_id, event_type
            )
            SELECT r.church_id, r.id, auth.uid(), 'route_assigned'
              FROM public.pastoral_care_requests AS r
             WHERE r.church_id = p_church_id
               AND r.status IN ('submitted', 'assigned', 'contacted');
        END IF;

        v_route_count := v_route_count + 1;
    END LOOP;

    -- Revoke access for removed recipients; retain request history.
    UPDATE public.pastoral_care_assignments AS a
       SET assignment_status = 'closed'
     WHERE a.church_id = p_church_id
       AND a.assignment_status IN ('assigned', 'contacted')
       AND NOT EXISTS (
           SELECT 1 FROM public.pastoral_care_routes AS r
            WHERE r.church_id = a.church_id
              AND r.pastor_profile_id = a.recipient_profile_id
              AND r.is_active IS TRUE
       )
       AND EXISTS (
           SELECT 1 FROM public.pastoral_care_requests AS request_row
            WHERE request_row.id = a.request_id
              AND request_row.status IN ('submitted', 'assigned', 'contacted')
       );

    -- Newly configured Pastors receive an assignment snapshot for each open
    -- request. Closed historical assignments can be reactivated only while
    -- the underlying request remains open.
    INSERT INTO public.pastoral_care_assignments AS existing (
        church_id, request_id, recipient_profile_id, assignment_status, assigned_at
    )
    SELECT r.church_id, r.id, route.pastor_profile_id, 'assigned', pg_catalog.clock_timestamp()
      FROM public.pastoral_care_requests AS r
      JOIN public.pastoral_care_routes AS route
        ON route.church_id = r.church_id
       AND route.is_active IS TRUE
      JOIN public.profiles AS p
        ON p.id = route.pastor_profile_id
       AND p.status = 'active'
       AND COALESCE(p.is_blocked, false) IS FALSE
       AND private.m2_pastoral_care_user_has_branch_role(p.id,r.church_id,'pastor')
     WHERE r.church_id = p_church_id
       AND r.status IN ('submitted', 'assigned', 'contacted')
    ON CONFLICT (church_id, request_id, recipient_profile_id) DO UPDATE
       SET assignment_status = 'assigned',
           assigned_at = pg_catalog.clock_timestamp()
     WHERE existing.assignment_status = 'closed';

    UPDATE public.pastoral_care_requests AS r
       SET status = 'assigned',
           updated_at = pg_catalog.clock_timestamp()
     WHERE r.church_id = p_church_id
       AND r.status = 'submitted'
       AND EXISTS (
           SELECT 1 FROM public.pastoral_care_assignments AS a
            WHERE a.request_id = r.id
              AND a.assignment_status IN ('assigned', 'contacted')
       );

    -- Intake cannot remain enabled without at least one eligible Pastor.
    -- Requiring a fresh Admin enable action after the last route is removed
    -- prevents members submitting requests into an unattended queue.
    IF NOT EXISTS (
        SELECT 1
          FROM public.pastoral_care_routes AS route
          JOIN public.profiles AS pastor
            ON pastor.id = route.pastor_profile_id
           AND pastor.status = 'active'
           AND COALESCE(pastor.is_blocked, false) IS FALSE
           AND private.m2_pastoral_care_user_has_branch_role(pastor.id,p_church_id,'pastor')
         WHERE route.church_id = p_church_id
           AND route.is_active IS TRUE
    ) THEN
        UPDATE public.pastoral_care_intake_policies AS policy
           SET is_enabled = false,
               updated_by = auth.uid(),
               updated_at = pg_catalog.clock_timestamp()
         WHERE policy.church_id = p_church_id
           AND policy.is_enabled IS TRUE;
    END IF;

    RETURN v_route_count;
END;
$function$;

CREATE OR REPLACE FUNCTION public.set_pastoral_care_intake_policy(
    p_church_id uuid,
    p_is_enabled boolean,
    p_consent_version text DEFAULT NULL,
    p_consent_text text DEFAULT NULL,
    p_retention_days integer DEFAULT NULL
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_church_status text;
    v_existing_consent_version text;
    v_existing_consent_text text;
    v_existing_retention_days integer;
    v_existing_policy_found boolean := false;
BEGIN
    IF auth.uid() IS NULL
       OR p_church_id IS NULL
       OR p_is_enabled IS NULL THEN
        RAISE EXCEPTION 'Authentication, church and an enabled/disabled choice are required.'
            USING ERRCODE = '22023';
    END IF;

    IF NOT public.can_manage_pastoral_care_configuration(p_church_id) THEN
        RAISE EXCEPTION 'Only an authorized Church Admin may configure pastoral-care intake.'
            USING ERRCODE = '42501';
    END IF;

    SELECT c.status INTO v_church_status
      FROM public.churches AS c
     WHERE c.id = p_church_id;

    IF v_church_status IS DISTINCT FROM 'approved' THEN
        RAISE EXCEPTION 'Pastoral-care intake can only be configured for an approved church.'
            USING ERRCODE = '42501';
    END IF;

    IF p_is_enabled IS TRUE AND (
        p_consent_version IS NULL
        OR pg_catalog.length(pg_catalog.btrim(p_consent_version)) NOT BETWEEN 1 AND 64
        OR p_consent_text IS NULL
        OR pg_catalog.length(pg_catalog.btrim(p_consent_text)) NOT BETWEEN 60 AND 2000
        OR p_retention_days IS NULL
        OR p_retention_days NOT BETWEEN 30 AND 3650
    ) THEN
        RAISE EXCEPTION 'Enabling intake requires a consent version, clear consent notice and retention period of 30–3650 days.'
            USING ERRCODE = '22023';
    END IF;

    IF p_is_enabled IS TRUE THEN
        SELECT policy.consent_version, policy.consent_text, policy.retention_days
          INTO v_existing_consent_version, v_existing_consent_text, v_existing_retention_days
          FROM public.pastoral_care_intake_policies AS policy
         WHERE policy.church_id = p_church_id
         FOR UPDATE;

        v_existing_policy_found := FOUND;

        IF v_existing_policy_found
           AND (
               v_existing_consent_text IS DISTINCT FROM pg_catalog.btrim(p_consent_text)
               OR v_existing_retention_days IS DISTINCT FROM p_retention_days
           )
           AND v_existing_consent_version IS NOT DISTINCT FROM pg_catalog.btrim(p_consent_version) THEN
            RAISE EXCEPTION 'Changing the privacy notice or retention period requires a new consent version.'
                USING ERRCODE = '22023';
        END IF;
    END IF;

    IF p_is_enabled IS TRUE AND NOT EXISTS (
        SELECT 1
          FROM public.pastoral_care_routes AS route
          JOIN public.profiles AS pastor
            ON pastor.id = route.pastor_profile_id
           AND pastor.status = 'active'
           AND COALESCE(pastor.is_blocked, false) IS FALSE
           AND private.m2_pastoral_care_user_has_branch_role(pastor.id,p_church_id,'pastor')
         WHERE route.church_id = p_church_id
           AND route.is_active IS TRUE
    ) THEN
        RAISE EXCEPTION 'Assign at least one active, unblocked Pastor before enabling pastoral-care intake.'
            USING ERRCODE = '55000';
    END IF;

    IF p_is_enabled IS TRUE
       AND NOT public.is_pastoral_care_retention_ready() THEN
        RAISE EXCEPTION 'The scheduled retention purge is not configured or has not completed successfully in the last 48 hours.'
            USING ERRCODE = '55000';
    END IF;

    INSERT INTO public.pastoral_care_intake_policies AS existing (
        church_id, is_enabled, consent_version, consent_text,
        retention_days, updated_by, updated_at
    )
    VALUES (
        p_church_id,
        p_is_enabled,
        CASE WHEN p_is_enabled THEN pg_catalog.btrim(p_consent_version) ELSE NULL END,
        CASE WHEN p_is_enabled THEN pg_catalog.btrim(p_consent_text) ELSE NULL END,
        CASE WHEN p_is_enabled THEN p_retention_days ELSE NULL END,
        auth.uid(),
        pg_catalog.clock_timestamp()
    )
    ON CONFLICT (church_id) DO UPDATE
       SET is_enabled = EXCLUDED.is_enabled,
           consent_version = CASE WHEN EXCLUDED.is_enabled THEN EXCLUDED.consent_version ELSE existing.consent_version END,
           consent_text = CASE WHEN EXCLUDED.is_enabled THEN EXCLUDED.consent_text ELSE existing.consent_text END,
           retention_days = CASE WHEN EXCLUDED.is_enabled THEN EXCLUDED.retention_days ELSE existing.retention_days END,
           updated_by = EXCLUDED.updated_by,
           updated_at = EXCLUDED.updated_at;
END;
$function$;

CREATE OR REPLACE FUNCTION public.get_pastoral_care_intake_policy(p_church_id uuid)
RETURNS TABLE(is_enabled boolean,consent_version text,consent_text text,retention_days integer)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
 IF p_church_id IS NULL OR NOT private.m2_pastoral_care_branch_member_is_active(auth.uid(),p_church_id) THEN
  RAISE EXCEPTION 'An active member of this approved branch is required.' USING ERRCODE='42501';
 END IF;
 RETURN QUERY
 SELECT (COALESCE(s.is_enabled,false) AND public.is_pastoral_care_retention_ready()),
        CASE WHEN s.is_enabled AND public.is_pastoral_care_retention_ready() THEN s.consent_version ELSE NULL END,
        CASE WHEN s.is_enabled AND public.is_pastoral_care_retention_ready() THEN s.consent_text ELSE NULL END,
        CASE WHEN s.is_enabled AND public.is_pastoral_care_retention_ready() THEN s.retention_days ELSE NULL END
 FROM (SELECT p_church_id AS church_id) current_branch
 LEFT JOIN public.pastoral_care_intake_policies s ON s.church_id=current_branch.church_id;
END;
$function$;

CREATE OR REPLACE FUNCTION public.get_pastoral_care_intake_policy()
RETURNS TABLE(is_enabled boolean,consent_version text,consent_text text,retention_days integer)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE v_church_id uuid;
BEGIN
 SELECT p.church_id INTO v_church_id FROM public.profiles p
  WHERE p.id=auth.uid() AND p.status='active' AND COALESCE(p.is_blocked,false) IS FALSE;
 IF v_church_id IS NULL THEN RAISE EXCEPTION 'An active church member account is required.' USING ERRCODE='42501'; END IF;
 RETURN QUERY SELECT * FROM public.get_pastoral_care_intake_policy(v_church_id);
END;
$function$;

CREATE OR REPLACE FUNCTION public.submit_pastoral_care_request(p_church_id uuid,
    p_category text,
    p_consent_version text
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_church_id uuid;
    v_church_status text;
    v_policy public.pastoral_care_intake_policies%ROWTYPE;
    v_request_id uuid;
    v_assignment_count integer;
BEGIN
    IF v_actor_id IS NULL THEN
        RAISE EXCEPTION 'Authentication is required.'
            USING ERRCODE = '42501';
    END IF;

    IF p_category IS NULL OR p_category NOT IN (
        'home_visit', 'bereavement_support', 'practical_support', 'pastoral_follow_up'
    ) THEN
        RAISE EXCEPTION 'Choose one of the available pastoral-care request categories.'
            USING ERRCODE = '22023';
    END IF;

    SELECT p_church_id, c.status
      INTO v_church_id, v_church_status
      FROM public.profiles AS p
      JOIN public.branch_memberships AS bm ON bm.user_id=p.id AND bm.church_id=p_church_id
      JOIN public.churches AS c ON c.id=p_church_id
     WHERE p.id=v_actor_id AND p.status='active'
       AND COALESCE(p.is_blocked,false) IS FALSE
       AND bm.membership_status='active'
       AND bm.profile_status_snapshot='active'
       AND bm.profile_is_blocked_snapshot IS FALSE;

    IF NOT FOUND OR v_church_id IS NULL
       OR v_church_status IS DISTINCT FROM 'approved' THEN
        RAISE EXCEPTION 'An active membership in an approved church is required.'
            USING ERRCODE = '42501';
    END IF;

    SELECT * INTO v_policy
      FROM public.pastoral_care_intake_policies AS policy
     WHERE policy.church_id = v_church_id
       AND policy.is_enabled IS TRUE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Pastoral-care requests are not enabled by your church yet.'
            USING ERRCODE = '55000';
    END IF;

    IF NOT public.is_pastoral_care_retention_ready() THEN
        RAISE EXCEPTION 'Pastoral-care intake is unavailable because the scheduled retention service is not healthy.'
            USING ERRCODE = '55000';
    END IF;

    IF p_consent_version IS DISTINCT FROM v_policy.consent_version THEN
        RAISE EXCEPTION 'Please review and accept the current pastoral-care privacy notice.'
            USING ERRCODE = '22023';
    END IF;

    IF NOT EXISTS (
        SELECT 1
          FROM public.pastoral_care_routes AS route
          JOIN public.profiles AS pastor
            ON pastor.id = route.pastor_profile_id
           AND pastor.status = 'active'
           AND COALESCE(pastor.is_blocked, false) IS FALSE
           AND private.m2_pastoral_care_user_has_branch_role(pastor.id,v_church_id,'pastor')
         WHERE route.church_id = v_church_id
           AND route.is_active IS TRUE
    ) THEN
        RAISE EXCEPTION 'Your church has not configured an eligible pastoral-care recipient yet.'
            USING ERRCODE = '55000';
    END IF;

    INSERT INTO public.pastoral_care_requests (
        church_id, requester_profile_id, category, status, consent_version,
        consent_text_snapshot, retention_days_snapshot, consented_at
    )
    VALUES (
        v_church_id, v_actor_id, p_category, 'submitted',
        v_policy.consent_version, v_policy.consent_text, v_policy.retention_days,
        pg_catalog.clock_timestamp()
    )
    RETURNING id INTO v_request_id;

    INSERT INTO public.pastoral_care_assignments (
        church_id, request_id, recipient_profile_id, assignment_status
    )
    SELECT v_church_id, v_request_id, route.pastor_profile_id, 'assigned'
      FROM public.pastoral_care_routes AS route
      JOIN public.profiles AS pastor
        ON pastor.id = route.pastor_profile_id
       AND pastor.status = 'active'
       AND COALESCE(pastor.is_blocked, false) IS FALSE
       AND private.m2_pastoral_care_user_has_branch_role(pastor.id,v_church_id,'pastor')
     WHERE route.church_id = v_church_id
       AND route.is_active IS TRUE
    ON CONFLICT (church_id, request_id, recipient_profile_id) DO NOTHING;

    GET DIAGNOSTICS v_assignment_count = ROW_COUNT;
    IF v_assignment_count = 0 THEN
        RAISE EXCEPTION 'No eligible Pastor could receive this request. Please contact your Church Admin.'
            USING ERRCODE = '55000';
    END IF;

    UPDATE public.pastoral_care_requests
       SET status = 'assigned',
           updated_at = pg_catalog.clock_timestamp()
     WHERE id = v_request_id;

    INSERT INTO public.pastoral_care_events (
        church_id, request_id, actor_id, event_type
    )
    VALUES (v_church_id, v_request_id, v_actor_id, 'submitted');

    RETURN v_request_id;
END;
$function$;

CREATE OR REPLACE FUNCTION public.submit_pastoral_care_request(p_category text,p_consent_version text)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE v_church_id uuid;
BEGIN
 SELECT p.church_id INTO v_church_id FROM public.profiles p
  WHERE p.id=auth.uid() AND p.status='active' AND COALESCE(p.is_blocked,false) IS FALSE;
 IF v_church_id IS NULL THEN RAISE EXCEPTION 'An active branch membership is required.' USING ERRCODE='42501'; END IF;
 RETURN public.submit_pastoral_care_request(v_church_id,p_category,p_consent_version);
END;
$function$;

CREATE OR REPLACE FUNCTION public.get_my_pastoral_care_requests()
RETURNS TABLE (
    request_id uuid,
    category text,
    request_status text,
    submitted_at timestamptz,
    can_withdraw boolean
)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
BEGIN
    IF v_actor_id IS NULL OR NOT EXISTS (
        SELECT 1 FROM public.profiles AS p
         WHERE p.id = v_actor_id
           AND p.status = 'active'
           AND COALESCE(p.is_blocked, false) IS FALSE
    ) THEN
        RAISE EXCEPTION 'An active, unblocked member account is required.'
            USING ERRCODE = '42501';
    END IF;

    RETURN QUERY
    SELECT r.id, r.category, r.status, r.submitted_at,
           (r.status IN ('submitted', 'assigned', 'contacted')) AS can_withdraw
      FROM public.pastoral_care_requests AS r
      JOIN public.profiles AS p
        ON p.id = r.requester_profile_id
       AND p.id = v_actor_id
       AND private.m2_pastoral_care_branch_member_is_active(v_actor_id,r.church_id)
       AND p.status = 'active'
       AND COALESCE(p.is_blocked, false) IS FALSE
     ORDER BY r.submitted_at DESC, r.id;
END;
$function$;

CREATE OR REPLACE FUNCTION public.withdraw_my_pastoral_care_request(
    p_request_id uuid
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_church_id uuid;
    v_status text;
    v_retention_days integer;
    v_rows integer;
BEGIN
    IF v_actor_id IS NULL OR p_request_id IS NULL THEN
        RAISE EXCEPTION 'Authentication and a request are required.'
            USING ERRCODE = '22023';
    END IF;

    SELECT r.church_id, r.status, r.retention_days_snapshot
      INTO v_church_id, v_status, v_retention_days
      FROM public.pastoral_care_requests AS r
      JOIN public.profiles AS p
        ON p.id = r.requester_profile_id
       AND p.id = v_actor_id
       AND private.m2_pastoral_care_branch_member_is_active(v_actor_id,r.church_id)
       AND p.status = 'active'
       AND COALESCE(p.is_blocked, false) IS FALSE
     WHERE r.id = p_request_id
     FOR UPDATE OF r;

    IF NOT FOUND OR v_status NOT IN ('submitted', 'assigned', 'contacted') THEN
        RAISE EXCEPTION 'This request is unavailable or can no longer be withdrawn.'
            USING ERRCODE = '42501';
    END IF;

    UPDATE public.pastoral_care_requests
       SET status = 'withdrawn',
           updated_at = pg_catalog.clock_timestamp(),
           retention_expires_at = pg_catalog.clock_timestamp()
               + pg_catalog.make_interval(days => v_retention_days)
     WHERE id = p_request_id
       AND requester_profile_id = v_actor_id
       AND status IN ('submitted', 'assigned', 'contacted');

    GET DIAGNOSTICS v_rows = ROW_COUNT;
    IF v_rows <> 1 THEN
        RAISE EXCEPTION 'The request changed before it could be withdrawn.'
            USING ERRCODE = '55000';
    END IF;

    UPDATE public.pastoral_care_assignments
       SET assignment_status = 'closed'
     WHERE request_id = p_request_id
       AND assignment_status IN ('assigned', 'contacted');

    INSERT INTO public.pastoral_care_events (
        church_id, request_id, actor_id, event_type
    )
    VALUES (v_church_id, p_request_id, v_actor_id, 'withdrawn');
END;
$function$;

CREATE OR REPLACE FUNCTION public.get_my_pastoral_care_inbox()
RETURNS TABLE (
    assignment_id uuid,
    request_id uuid,
    church_id uuid,
    church_name text,
    requester_name text,
    category text,
    request_status text,
    assignment_status text,
    submitted_at timestamptz,
    assigned_at timestamptz
)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_role text;
BEGIN
    IF v_actor_id IS NULL THEN
        RAISE EXCEPTION 'Authentication is required.'
            USING ERRCODE = '42501';
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM public.profiles p
         WHERE p.id=v_actor_id AND p.status='active'
           AND COALESCE(p.is_blocked,false) IS FALSE
    ) OR NOT EXISTS (
        SELECT 1 FROM public.branch_role_assignments bra
         WHERE bra.user_id=v_actor_id AND bra.role_code='pastor'
           AND bra.assignment_status='active' AND bra.revoked_at IS NULL
    ) THEN
        RAISE EXCEPTION 'Only an active Pastor assigned to a branch may access this queue.'
            USING ERRCODE = '42501';
    END IF;

    RETURN QUERY
    SELECT a.id, r.id, r.church_id, c.name::text,
           COALESCE(NULLIF(requester.full_name, ''), 'Member')::text,
           r.category, r.status, a.assignment_status, r.submitted_at, a.assigned_at
      FROM public.pastoral_care_assignments AS a
      JOIN public.pastoral_care_requests AS r
        ON r.id = a.request_id AND r.church_id = a.church_id
      JOIN public.churches AS c ON c.id = r.church_id
      LEFT JOIN public.profiles AS requester
        ON requester.id = r.requester_profile_id
     WHERE a.recipient_profile_id = v_actor_id
       AND a.assignment_status IN ('assigned', 'contacted')
       AND private.m2_pastoral_care_user_has_branch_role(
           v_actor_id,
           r.church_id,
           'pastor'
       )
       AND public.can_view_assigned_pastoral_care_request(r.id)
     ORDER BY r.submitted_at DESC, a.id;
END;
$function$;

CREATE OR REPLACE FUNCTION public.sync_pastoral_care_profile_eligibility()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
 IF NEW.status IS DISTINCT FROM 'active' OR COALESCE(NEW.is_blocked,false) IS TRUE THEN
  PERFORM private.m2_pastoral_care_global_profile_cleanup(NEW.id,COALESCE(auth.uid(),NEW.id));
 END IF;
 RETURN NEW;
END;
$function$;

CREATE OR REPLACE FUNCTION public.close_pastoral_care_requests_on_profile_delete()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
BEGIN
    -- Revoke the deleted Pastor's active routes and close their assignments
    -- before foreign-key cascades remove profile-linked rows. Assignment events
    -- and route audit rows remain available without case narrative.
    WITH revoked_routes AS (
        UPDATE public.pastoral_care_routes AS route
           SET is_active = false,
               updated_at = pg_catalog.clock_timestamp()
         WHERE route.pastor_profile_id = OLD.id
           AND route.is_active IS TRUE
        RETURNING route.church_id, route.pastor_profile_id
    )
    INSERT INTO public.pastoral_care_route_audit (
        church_id, recipient_profile_id, action, actor_id
    )
    SELECT revoked_routes.church_id, revoked_routes.pastor_profile_id,
           'removed', auth.uid()
      FROM revoked_routes;

    UPDATE public.pastoral_care_assignments AS assignment
       SET assignment_status = 'closed'
     WHERE assignment.recipient_profile_id = OLD.id
       AND assignment.assignment_status IN ('assigned', 'contacted');

    UPDATE public.pastoral_care_intake_policies AS policy
       SET is_enabled = false,
           updated_by = auth.uid(),
           updated_at = pg_catalog.clock_timestamp()
     WHERE policy.is_enabled IS TRUE
       AND NOT EXISTS (
           SELECT 1
             FROM public.pastoral_care_routes AS route
             JOIN public.profiles AS pastor
               ON pastor.id = route.pastor_profile_id
              AND pastor.status = 'active'
              AND COALESCE(pastor.is_blocked, false) IS FALSE
              AND private.m2_pastoral_care_user_has_branch_role(pastor.id,route.church_id,'pastor')
            WHERE route.church_id = policy.church_id
              AND route.is_active IS TRUE
       );

    -- Profile deletion must not leave an active request visible to its former
    -- church team. An open request is anonymized and queued for configured purge.
    WITH closed_requests AS (
        UPDATE public.pastoral_care_requests AS r
           SET requester_profile_id = NULL,
               status = 'closed',
               updated_at = pg_catalog.clock_timestamp(),
               retention_expires_at = pg_catalog.clock_timestamp()
                   + pg_catalog.make_interval(days => r.retention_days_snapshot)
         WHERE r.requester_profile_id = OLD.id
           AND r.status IN ('submitted', 'assigned', 'contacted')
        RETURNING r.id
    )
    UPDATE public.pastoral_care_assignments AS a
       SET assignment_status = 'closed'
      FROM closed_requests AS closed
     WHERE a.request_id = closed.id
       AND a.assignment_status IN ('assigned', 'contacted');

    RETURN OLD;
END;
$function$;

CREATE OR REPLACE FUNCTION public.get_my_pastoral_care_appointments()
RETURNS TABLE(appointment_id uuid,request_id uuid,category text,starts_at timestamptz,
 duration_minutes integer,timezone_name text,appointment_status text,counterpart_name text,
 actor_side text,can_respond boolean,can_update_status boolean)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE v_actor_id uuid:=auth.uid();
BEGIN
 IF v_actor_id IS NULL OR NOT EXISTS (
  SELECT 1 FROM public.profiles p WHERE p.id=v_actor_id AND p.status='active'
   AND COALESCE(p.is_blocked,false) IS FALSE
 ) THEN RAISE EXCEPTION 'An active, unblocked account is required.' USING ERRCODE='42501'; END IF;
 RETURN QUERY
 SELECT a.id,a.request_id,r.category,a.starts_at,a.duration_minutes,a.timezone_name,a.status,
   CASE WHEN a.requester_profile_id=v_actor_id THEN COALESCE(pastor.full_name,'Appointed Pastor')
        ELSE COALESCE(requester.full_name,'Member') END::text,
   CASE WHEN a.requester_profile_id=v_actor_id THEN 'member' ELSE 'pastor' END::text,
   (a.requester_profile_id=v_actor_id
     AND private.m2_pastoral_care_branch_member_is_active(v_actor_id,a.church_id)
     AND a.status='proposed' AND r.status IN ('assigned','contacted')),
   (a.pastor_profile_id=v_actor_id AND a.status IN ('proposed','confirmed')
     AND public.can_view_assigned_pastoral_care_request(a.request_id))
 FROM public.pastoral_care_appointments a
 JOIN public.pastoral_care_requests r ON r.id=a.request_id AND r.church_id=a.church_id
 LEFT JOIN public.profiles requester ON requester.id=a.requester_profile_id
 LEFT JOIN public.profiles pastor ON pastor.id=a.pastor_profile_id
 WHERE (a.requester_profile_id=v_actor_id AND r.requester_profile_id=v_actor_id
     AND private.m2_pastoral_care_branch_member_is_active(v_actor_id,a.church_id))
    OR (a.pastor_profile_id=v_actor_id AND public.can_view_assigned_pastoral_care_request(a.request_id))
 ORDER BY a.starts_at DESC,a.id;
END;
$function$;

CREATE OR REPLACE FUNCTION public.schedule_my_pastoral_care_appointment(
    p_request_id uuid,
    p_starts_at timestamptz,
    p_duration_minutes integer DEFAULT 30,
    p_timezone_name text DEFAULT 'Africa/Kampala'
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_church_id uuid;
    v_requester_id uuid;
    v_appointment_id uuid;
    v_now timestamptz := pg_catalog.clock_timestamp();
BEGIN
    IF v_actor_id IS NULL OR p_request_id IS NULL OR p_starts_at IS NULL THEN
        RAISE EXCEPTION 'Authentication, request and appointment time are required.'
            USING ERRCODE = '22023';
    END IF;
    IF p_duration_minutes IS NULL OR p_duration_minutes NOT BETWEEN 15 AND 180
       OR p_duration_minutes % 15 <> 0 THEN
        RAISE EXCEPTION 'Choose an appointment duration from 15 to 180 minutes in 15-minute increments.'
            USING ERRCODE = '22023';
    END IF;
    IF p_starts_at < v_now + interval '10 minutes'
       OR p_starts_at > v_now + interval '365 days' THEN
        RAISE EXCEPTION 'Choose an appointment time at least 10 minutes from now and within the next year.'
            USING ERRCODE = '22023';
    END IF;
    IF p_timezone_name IS NULL OR pg_catalog.length(pg_catalog.btrim(p_timezone_name)) > 80
       OR NOT EXISTS (SELECT 1 FROM pg_catalog.pg_timezone_names z WHERE z.name = p_timezone_name) THEN
        RAISE EXCEPTION 'Choose a valid IANA time zone.'
            USING ERRCODE = '22023';
    END IF;

    IF NOT public.can_view_assigned_pastoral_care_request(p_request_id) THEN
        RAISE EXCEPTION 'Only the currently assigned Pastor may schedule this appointment.'
            USING ERRCODE = '42501';
    END IF;

    SELECT r.church_id, r.requester_profile_id
      INTO v_church_id, v_requester_id
      FROM public.pastoral_care_requests AS r
      JOIN public.pastoral_care_assignments AS assignment
        ON assignment.request_id = r.id
       AND assignment.church_id = r.church_id
       AND assignment.recipient_profile_id = v_actor_id
       AND assignment.assignment_status IN ('assigned', 'contacted')
      JOIN public.churches AS c
        ON c.id = r.church_id AND c.status = 'approved'
     WHERE r.id = p_request_id
       AND r.status IN ('assigned', 'contacted')
       AND r.requester_profile_id IS NOT NULL
       AND private.m2_pastoral_care_user_has_branch_role(v_actor_id,r.church_id,'pastor')
     FOR UPDATE OF r, assignment;

    IF NOT FOUND OR v_requester_id IS NULL THEN
        RAISE EXCEPTION 'This request is no longer eligible for an appointment.'
            USING ERRCODE = '55000';
    END IF;

    -- Serialize appointments for one Pastor and reject overlapping confirmed/proposed slots.
    PERFORM pg_catalog.pg_advisory_xact_lock(
        pg_catalog.hashtextextended(v_actor_id::text, 0)
    );

    IF EXISTS (
        SELECT 1
          FROM public.pastoral_care_appointments AS existing
         WHERE existing.pastor_profile_id = v_actor_id
           AND existing.status IN ('proposed', 'confirmed')
           AND pg_catalog.tstzrange(
                   existing.starts_at,
                   existing.starts_at + pg_catalog.make_interval(mins => existing.duration_minutes),
                   '[)'
               ) && pg_catalog.tstzrange(
                   p_starts_at,
                   p_starts_at + pg_catalog.make_interval(mins => p_duration_minutes),
                   '[)'
               )
    ) THEN
        RAISE EXCEPTION 'This Pastor already has another proposed or confirmed appointment during that time.'
            USING ERRCODE = '23P01';
    END IF;

    INSERT INTO public.pastoral_care_appointments (
        church_id, request_id, requester_profile_id, pastor_profile_id,
        starts_at, duration_minutes, timezone_name, status, created_by_profile_id
    )
    VALUES (
        v_church_id, p_request_id, v_requester_id, v_actor_id,
        p_starts_at, p_duration_minutes, pg_catalog.btrim(p_timezone_name), 'proposed', v_actor_id
    )
    RETURNING id INTO v_appointment_id;

    INSERT INTO public.pastoral_care_appointment_reminders (
        appointment_id, recipient_profile_id, reminder_minutes, due_at, status
    )
    SELECT v_appointment_id, recipients.profile_id, reminders.offset_minutes,
           p_starts_at - pg_catalog.make_interval(mins => reminders.offset_minutes),
           CASE
               WHEN reminders.offset_minutes = 1440
                    AND p_starts_at <= v_now + interval '24 hours' THEN 'skipped'
               WHEN reminders.offset_minutes = 60
                    AND p_starts_at <= v_now + interval '60 minutes' THEN 'skipped'
               ELSE 'queued'
           END
      FROM (VALUES (v_requester_id), (v_actor_id)) AS recipients(profile_id)
      CROSS JOIN (VALUES (1440), (60)) AS reminders(offset_minutes)
    ON CONFLICT (appointment_id, recipient_profile_id, reminder_minutes) DO NOTHING;

    INSERT INTO public.notifications (
        user_id, title, message, is_read, type, actor_id, church_id, link
    )
    VALUES (
        v_requester_id,
        'Pastoral Care appointment proposed',
        'A Pastor has proposed a time for your private Pastoral Care appointment. Sign in to review the details.',
        false,
        'pastoral_care',
        v_actor_id,
        v_church_id,
        '/pastoral-care.html'
    );

    RETURN v_appointment_id;
END;
$function$;

CREATE OR REPLACE FUNCTION public.respond_to_my_pastoral_care_appointment(
    p_appointment_id uuid,
    p_response text
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_pastor_id uuid;
    v_church_id uuid;
    v_request_id uuid;
    v_starts_at timestamptz;
    v_status text;
BEGIN
    IF v_actor_id IS NULL OR p_appointment_id IS NULL
       OR p_response IS NULL OR p_response NOT IN ('confirm', 'decline') THEN
        RAISE EXCEPTION 'Choose a valid appointment and confirm or decline response.'
            USING ERRCODE = '22023';
    END IF;

    SELECT a.pastor_profile_id, a.church_id, a.request_id, a.starts_at, a.status
      INTO v_pastor_id, v_church_id, v_request_id, v_starts_at, v_status
      FROM public.pastoral_care_appointments AS a
      JOIN public.pastoral_care_requests AS r
        ON r.id = a.request_id AND r.church_id = a.church_id
      JOIN public.profiles AS member
        ON member.id = a.requester_profile_id
       AND member.id = v_actor_id
       AND member.status = 'active'
       AND COALESCE(member.is_blocked, false) IS FALSE
      JOIN public.branch_memberships AS member_branch
        ON member_branch.user_id=member.id AND member_branch.church_id=a.church_id
       AND member_branch.membership_status='active'
       AND member_branch.profile_status_snapshot='active'
       AND member_branch.profile_is_blocked_snapshot IS FALSE
      JOIN public.churches AS c
        ON c.id = a.church_id AND c.status = 'approved'
     WHERE a.id = p_appointment_id
       AND r.requester_profile_id = v_actor_id
       AND r.status IN ('assigned', 'contacted')
       AND a.status = 'proposed'
     FOR UPDATE OF a, r;

    IF NOT FOUND OR v_starts_at <= pg_catalog.clock_timestamp() THEN
        RAISE EXCEPTION 'This appointment is unavailable or no longer awaiting your response.'
            USING ERRCODE = '42501';
    END IF;

    UPDATE public.pastoral_care_appointments
       SET status = CASE WHEN p_response = 'confirm' THEN 'confirmed' ELSE 'declined' END,
           member_responded_at = pg_catalog.clock_timestamp(),
           closed_at = CASE WHEN p_response = 'decline' THEN pg_catalog.clock_timestamp() ELSE NULL END,
           updated_at = pg_catalog.clock_timestamp()
     WHERE id = p_appointment_id
       AND requester_profile_id = v_actor_id
       AND status = 'proposed';

    INSERT INTO public.notifications (
        user_id, title, message, is_read, type, actor_id, church_id, link
    )
    VALUES (
        v_pastor_id,
        'Pastoral Care appointment response',
        'A member has responded to a proposed Pastoral Care appointment. Sign in to review the appointment details.',
        false,
        'pastoral_care',
        v_actor_id,
        v_church_id,
        '/pastoral-care.html'
    );
END;
$function$;

CREATE OR REPLACE FUNCTION public.update_my_pastoral_care_appointment_status(
    p_appointment_id uuid,
    p_new_status text
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_request_id uuid;
    v_requester_id uuid;
    v_church_id uuid;
    v_starts_at timestamptz;
    v_status text;
BEGIN
    IF v_actor_id IS NULL OR p_appointment_id IS NULL
       OR p_new_status IS NULL OR p_new_status NOT IN ('completed', 'cancelled', 'no_show') THEN
        RAISE EXCEPTION 'Choose a valid appointment status.'
            USING ERRCODE = '22023';
    END IF;

    SELECT a.request_id, a.requester_profile_id, a.church_id, a.starts_at, a.status
      INTO v_request_id, v_requester_id, v_church_id, v_starts_at, v_status
      FROM public.pastoral_care_appointments AS a
      JOIN public.pastoral_care_requests AS r
        ON r.id = a.request_id AND r.church_id = a.church_id
      JOIN public.pastoral_care_assignments AS assignment
        ON assignment.request_id = r.id
       AND assignment.church_id = r.church_id
       AND assignment.recipient_profile_id = v_actor_id
       AND assignment.assignment_status IN ('assigned', 'contacted')
      JOIN public.churches AS church
        ON church.id = r.church_id AND church.status = 'approved'
     WHERE a.id = p_appointment_id
       AND a.pastor_profile_id = v_actor_id
       AND a.status IN ('proposed', 'confirmed')
       AND r.status IN ('assigned', 'contacted')
       AND private.m2_pastoral_care_user_has_branch_role(v_actor_id,r.church_id,'pastor')
     FOR UPDATE OF a, r, assignment;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Only the currently assigned Pastor may update this appointment.'
            USING ERRCODE = '42501';
    END IF;

    IF NOT FOUND OR v_status NOT IN ('proposed', 'confirmed') THEN
        RAISE EXCEPTION 'This appointment is already closed.'
            USING ERRCODE = '55000';
    END IF;
    IF p_new_status = 'completed'
       AND (v_status IS DISTINCT FROM 'confirmed' OR v_starts_at > pg_catalog.clock_timestamp()) THEN
        RAISE EXCEPTION 'Only a confirmed appointment can be completed at or after its scheduled start.'
            USING ERRCODE = '22023';
    END IF;
    IF p_new_status = 'no_show'
       AND (v_status IS DISTINCT FROM 'confirmed'
            OR v_starts_at + interval '15 minutes' > pg_catalog.clock_timestamp()) THEN
        RAISE EXCEPTION 'A confirmed appointment can be marked no-show only 15 minutes after its scheduled start.'
            USING ERRCODE = '22023';
    END IF;

    UPDATE public.pastoral_care_appointments
       SET status = p_new_status,
           closed_at = pg_catalog.clock_timestamp(),
           updated_at = pg_catalog.clock_timestamp()
     WHERE id = p_appointment_id;

    INSERT INTO public.notifications (
        user_id, title, message, is_read, type, actor_id, church_id, link
    )
    VALUES (
        v_requester_id,
        CASE WHEN p_new_status = 'completed' THEN 'Pastoral Care appointment completed'
             WHEN p_new_status = 'no_show' THEN 'Pastoral Care appointment update'
             ELSE 'Pastoral Care appointment cancelled' END,
        'There is an update to your private Pastoral Care appointment. Sign in to review the details.',
        false,
        'pastoral_care',
        v_actor_id,
        v_church_id,
        '/pastoral-care.html'
    );
END;
$function$;

CREATE OR REPLACE FUNCTION public.add_my_pastoral_care_follow_up_note(
    p_request_id uuid,
    p_note_type text,
    p_note_text text,
    p_appointment_id uuid DEFAULT NULL
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_church_id uuid;
    v_note_id uuid;
BEGIN
    IF v_actor_id IS NULL OR p_request_id IS NULL THEN
        RAISE EXCEPTION 'Authentication and request are required.'
            USING ERRCODE = '42501';
    END IF;
    IF p_note_type IS NULL OR p_note_type NOT IN ('contact_attempt', 'visit_outcome', 'next_step')
       OR p_note_text IS NULL
       OR pg_catalog.length(pg_catalog.btrim(p_note_text)) NOT BETWEEN 10 AND 2000 THEN
        RAISE EXCEPTION 'Choose a note type and enter 10 to 2,000 characters of operational follow-up only.'
            USING ERRCODE = '22023';
    END IF;
    SELECT r.church_id
      INTO v_church_id
      FROM public.pastoral_care_requests AS r
      JOIN public.pastoral_care_assignments AS assignment
        ON assignment.request_id = r.id
       AND assignment.church_id = r.church_id
       AND assignment.recipient_profile_id = v_actor_id
       AND assignment.assignment_status IN ('assigned', 'contacted')
      JOIN public.churches AS church
        ON church.id = r.church_id AND church.status = 'approved'
     WHERE r.id = p_request_id
       AND r.status IN ('assigned', 'contacted')
       AND private.m2_pastoral_care_user_has_branch_role(v_actor_id,r.church_id,'pastor')
     FOR UPDATE OF r, assignment;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'This request is no longer open.'
            USING ERRCODE = '55000';
    END IF;

    IF p_appointment_id IS NOT NULL AND NOT EXISTS (
        SELECT 1 FROM public.pastoral_care_appointments AS a
         WHERE a.id = p_appointment_id
           AND a.request_id = p_request_id
           AND a.church_id = v_church_id
           AND a.pastor_profile_id = v_actor_id
    ) THEN
        RAISE EXCEPTION 'The appointment does not belong to this assigned request.'
            USING ERRCODE = '42501';
    END IF;

    INSERT INTO public.pastoral_care_follow_up_notes (
        church_id, request_id, appointment_id, author_profile_id, note_type, note_text
    )
    VALUES (
        v_church_id, p_request_id, p_appointment_id, v_actor_id, p_note_type, pg_catalog.btrim(p_note_text)
    )
    RETURNING id INTO v_note_id;

    RETURN v_note_id;
END;
$function$;

CREATE OR REPLACE FUNCTION public.get_my_pastoral_care_follow_up_notes(p_request_id uuid)
RETURNS TABLE (
    note_id uuid,
    appointment_id uuid,
    note_type text,
    note_text text,
    created_at timestamptz,
    author_name text
)
LANGUAGE plpgsql
VOLATILE
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
BEGIN
    IF v_actor_id IS NULL OR p_request_id IS NULL THEN
        RAISE EXCEPTION 'Authentication and request are required.'
            USING ERRCODE = '42501';
    END IF;

    -- Lock the exact active assignment while returning notes so revocation cannot
    -- race the authorization check and expose a stale Pastor's note history.
    PERFORM assignment.id
      FROM public.pastoral_care_assignments AS assignment
      JOIN public.pastoral_care_requests AS request_row
        ON request_row.id = assignment.request_id
       AND request_row.church_id = assignment.church_id
      JOIN public.churches AS church
        ON church.id = request_row.church_id AND church.status = 'approved'
     WHERE assignment.request_id = p_request_id
       AND assignment.recipient_profile_id = v_actor_id
       AND assignment.assignment_status IN ('assigned', 'contacted')
       AND request_row.status IN ('assigned', 'contacted')
       AND private.m2_pastoral_care_user_has_branch_role(v_actor_id,request_row.church_id,'pastor')
     FOR SHARE OF assignment, request_row;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Only the currently assigned Pastor may read follow-up notes for this request.'
            USING ERRCODE = '42501';
    END IF;

    RETURN QUERY
    SELECT note.id, note.appointment_id, note.note_type, note.note_text, note.created_at,
           COALESCE(author.full_name, 'Pastoral Care team')::text
      FROM public.pastoral_care_follow_up_notes AS note
      LEFT JOIN public.profiles AS author ON author.id = note.author_profile_id
     WHERE note.request_id = p_request_id
     ORDER BY note.created_at DESC, note.id;
END;
$function$;

CREATE OR REPLACE FUNCTION public.run_pastoral_care_appointment_reminder_job()
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_reminder record;
    v_notification_id uuid;
    v_processed integer := 0;
BEGIN
    -- The Cron job runs as postgres. The function is not executable by any
    -- application role or service-role key and never returns appointment data.
    FOR v_reminder IN
        SELECT reminder.id AS reminder_id,
               reminder.appointment_id,
               reminder.recipient_profile_id,
               reminder.reminder_minutes,
               appointment.church_id,
               appointment.starts_at
          FROM public.pastoral_care_appointment_reminders AS reminder
          JOIN public.pastoral_care_appointments AS appointment
            ON appointment.id = reminder.appointment_id
          JOIN public.pastoral_care_requests AS request_row
            ON request_row.id = appointment.request_id
           AND request_row.church_id = appointment.church_id
          JOIN public.profiles AS recipient
            ON recipient.id = reminder.recipient_profile_id
           AND recipient.status = 'active'
           AND COALESCE(recipient.is_blocked, false) IS FALSE
          JOIN public.churches AS church
            ON church.id = appointment.church_id AND church.status = 'approved'
         WHERE reminder.status = 'queued'
           AND reminder.due_at <= pg_catalog.clock_timestamp()
           AND appointment.status = 'confirmed'
           AND appointment.starts_at > pg_catalog.clock_timestamp()
           AND request_row.status IN ('assigned', 'contacted')
           AND request_row.retention_expires_at IS NULL
           AND (
               (reminder.recipient_profile_id = appointment.requester_profile_id
                    AND private.m2_pastoral_care_branch_member_is_active(recipient.id,appointment.church_id))
               OR
               (reminder.recipient_profile_id = appointment.pastor_profile_id
                    AND private.m2_pastoral_care_user_has_branch_role(recipient.id,appointment.church_id,'pastor')
                    AND EXISTS (
                        SELECT 1
                          FROM public.pastoral_care_assignments AS assignment
                         WHERE assignment.request_id = appointment.request_id
                           AND assignment.church_id = appointment.church_id
                           AND assignment.recipient_profile_id = appointment.pastor_profile_id
                           AND assignment.assignment_status IN ('assigned', 'contacted')
                    ))
           )
           AND NOT (
                reminder.reminder_minutes = 1440
                AND appointment.starts_at <= pg_catalog.clock_timestamp() + interval '2 hours'
           )
         ORDER BY reminder.due_at, reminder.id
         LIMIT 100
         FOR UPDATE OF reminder SKIP LOCKED
    LOOP
        INSERT INTO public.notifications (
            user_id, title, message, is_read, type, actor_id, church_id, link
        )
        VALUES (
            v_reminder.recipient_profile_id,
            'Pastoral Care appointment reminder',
            'You have a Pastoral Care appointment coming up. Sign in to review the time and details.',
            false,
            'pastoral_care',
            NULL,
            v_reminder.church_id,
            '/pastoral-care.html'
        )
        RETURNING id INTO v_notification_id;

        UPDATE public.pastoral_care_appointment_reminders
           SET status = 'sent',
               notification_id = v_notification_id,
               sent_at = pg_catalog.clock_timestamp()
         WHERE id = v_reminder.reminder_id
           AND status = 'queued';

        INSERT INTO public.pastoral_care_workflow_events (
            church_id, request_id, appointment_id, actor_profile_id, event_type
        )
        SELECT v_reminder.church_id, appointment.request_id, v_reminder.appointment_id,
               NULL, 'reminder_sent'
          FROM public.pastoral_care_appointments AS appointment
         WHERE appointment.id = v_reminder.appointment_id;

        v_processed := v_processed + 1;
    END LOOP;

    -- Mark due reminders as skipped when their appointment or exact role/assignment
    -- is no longer eligible. Proposed appointments remain queued until the member responds.
    UPDATE public.pastoral_care_appointment_reminders AS reminder
       SET status = 'skipped'
      FROM public.pastoral_care_appointments AS appointment
      LEFT JOIN public.pastoral_care_requests AS request_row
        ON request_row.id = appointment.request_id
     WHERE reminder.appointment_id = appointment.id
       AND reminder.status = 'queued'
       AND reminder.due_at <= pg_catalog.clock_timestamp()
       AND (
            appointment.status IN ('declined', 'cancelled', 'completed', 'no_show')
            OR appointment.starts_at <= pg_catalog.clock_timestamp()
            OR request_row.status IN ('closed', 'withdrawn')
            OR (reminder.reminder_minutes = 1440
                AND appointment.starts_at <= pg_catalog.clock_timestamp() + interval '2 hours')
            OR NOT EXISTS (
                SELECT 1
                  FROM public.profiles AS recipient
                 WHERE recipient.id = reminder.recipient_profile_id
                   AND recipient.status = 'active'
                   AND COALESCE(recipient.is_blocked, false) IS FALSE
                   AND (
                        (recipient.id = appointment.requester_profile_id
                            AND request_row.requester_profile_id = recipient.id
                            AND private.m2_pastoral_care_branch_member_is_active(recipient.id,appointment.church_id))
                        OR
                        (recipient.id = appointment.pastor_profile_id
                            AND private.m2_pastoral_care_user_has_branch_role(recipient.id,appointment.church_id,'pastor')
                            AND EXISTS (
                                SELECT 1
                                  FROM public.pastoral_care_assignments AS assignment
                                 WHERE assignment.request_id = appointment.request_id
                                   AND assignment.church_id = appointment.church_id
                                   AND assignment.recipient_profile_id = recipient.id
                                   AND assignment.assignment_status IN ('assigned', 'contacted')
                            ))
                   )
            )
       );

    RETURN v_processed;
END;
$function$;

CREATE OR REPLACE FUNCTION public.sync_pastoral_care_profile_eligibility()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
 IF NEW.status IS DISTINCT FROM 'active' OR COALESCE(NEW.is_blocked,false) IS TRUE THEN
  PERFORM private.m2_pastoral_care_global_profile_cleanup(NEW.id,COALESCE(auth.uid(),NEW.id));
 END IF;
 RETURN NEW;
END;
$function$;

DROP TRIGGER IF EXISTS m2_pastoral_care_branch_membership_update ON public.branch_memberships;
CREATE TRIGGER m2_pastoral_care_branch_membership_update
AFTER UPDATE OF membership_status ON public.branch_memberships
FOR EACH ROW EXECUTE FUNCTION private.m2_pastoral_care_branch_membership_cleanup();
DROP TRIGGER IF EXISTS m2_pastoral_care_branch_membership_delete ON public.branch_memberships;
CREATE TRIGGER m2_pastoral_care_branch_membership_delete
AFTER DELETE ON public.branch_memberships
FOR EACH ROW EXECUTE FUNCTION private.m2_pastoral_care_branch_membership_cleanup();
DROP TRIGGER IF EXISTS m2_pastoral_care_branch_role_update ON public.branch_role_assignments;
CREATE TRIGGER m2_pastoral_care_branch_role_update
AFTER UPDATE OF assignment_status ON public.branch_role_assignments
FOR EACH ROW EXECUTE FUNCTION private.m2_pastoral_care_branch_role_cleanup();
DROP TRIGGER IF EXISTS m2_pastoral_care_branch_role_delete ON public.branch_role_assignments;
CREATE TRIGGER m2_pastoral_care_branch_role_delete
AFTER DELETE ON public.branch_role_assignments
FOR EACH ROW EXECUTE FUNCTION private.m2_pastoral_care_branch_role_cleanup();

DROP TRIGGER IF EXISTS pastoral_care_profile_eligibility_sync ON public.profiles;
CREATE TRIGGER pastoral_care_profile_eligibility_sync
AFTER UPDATE OF role,church_id,status,is_blocked ON public.profiles
FOR EACH ROW EXECUTE FUNCTION public.sync_pastoral_care_profile_eligibility();

ALTER FUNCTION private.m2_pastoral_care_branch_member_is_active(uuid,uuid) OWNER TO postgres;
ALTER FUNCTION private.m2_pastoral_care_user_has_branch_role(uuid,uuid,text) OWNER TO postgres;
ALTER FUNCTION private.m2_pastoral_care_close_branch_access(uuid,uuid,boolean,uuid) OWNER TO postgres;
ALTER FUNCTION private.m2_pastoral_care_branch_membership_cleanup() OWNER TO postgres;
ALTER FUNCTION private.m2_pastoral_care_branch_role_cleanup() OWNER TO postgres;
ALTER FUNCTION private.m2_pastoral_care_global_profile_cleanup(uuid,uuid) OWNER TO postgres;

REVOKE ALL ON FUNCTION private.m2_pastoral_care_branch_member_is_active(uuid,uuid) FROM PUBLIC,anon,authenticated,service_role;
REVOKE ALL ON FUNCTION private.m2_pastoral_care_user_has_branch_role(uuid,uuid,text) FROM PUBLIC,anon,authenticated,service_role;
REVOKE ALL ON FUNCTION private.m2_pastoral_care_close_branch_access(uuid,uuid,boolean,uuid) FROM PUBLIC,anon,authenticated,service_role;
REVOKE ALL ON FUNCTION private.m2_pastoral_care_branch_membership_cleanup() FROM PUBLIC,anon,authenticated,service_role;
REVOKE ALL ON FUNCTION private.m2_pastoral_care_branch_role_cleanup() FROM PUBLIC,anon,authenticated,service_role;
REVOKE ALL ON FUNCTION private.m2_pastoral_care_global_profile_cleanup(uuid,uuid) FROM PUBLIC,anon,authenticated,service_role;

ALTER FUNCTION public.sync_pastoral_care_profile_eligibility() OWNER TO postgres;
ALTER FUNCTION public.can_view_assigned_pastoral_care_request(uuid) OWNER TO postgres;
ALTER FUNCTION public.can_manage_pastoral_care_configuration(uuid) OWNER TO postgres;

REVOKE ALL ON FUNCTION public.get_pastoral_care_route_roster(uuid) FROM PUBLIC,anon,authenticated,service_role;
GRANT EXECUTE ON FUNCTION public.get_pastoral_care_route_roster(uuid) TO authenticated;
REVOKE ALL ON FUNCTION public.get_pastoral_care_intake_policy(uuid) FROM PUBLIC,anon,authenticated,service_role;
GRANT EXECUTE ON FUNCTION public.get_pastoral_care_intake_policy(uuid) TO authenticated;
REVOKE ALL ON FUNCTION public.submit_pastoral_care_request(uuid,text,text) FROM PUBLIC,anon,authenticated,service_role;
GRANT EXECUTE ON FUNCTION public.submit_pastoral_care_request(uuid,text,text) TO authenticated;

COMMIT;
