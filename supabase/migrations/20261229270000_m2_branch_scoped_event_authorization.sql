-- BelieversMeet M2.4-F2A: branch-scoped Event Manager permissions and volunteer administration.
-- Keeps legacy primary-branch admin behavior, cross-church individual invitations,
-- Super Admin access and separate Finance approval gates intact.
BEGIN;

DO $preflight$
BEGIN
 IF to_regprocedure('private.m2_finance_branch_member_is_active(uuid,uuid)') IS NULL
    OR to_regprocedure('private.m2_finance_user_has_branch_role(uuid,uuid,text)') IS NULL
    OR to_regprocedure('private.church_has_subscription_entitlement(uuid,timestamp with time zone)') IS NULL
    OR to_regprocedure('public.is_super_admin()') IS NULL THEN
  RAISE EXCEPTION 'M2.4-F2A requires M2.4-E branch membership, role and entitlement helpers.';
 END IF;
 IF to_regclass('public.events') IS NULL OR to_regclass('public.profiles') IS NULL
    OR to_regclass('public.churches') IS NULL OR to_regclass('public.branch_memberships') IS NULL
    OR to_regclass('public.branch_role_assignments') IS NULL OR to_regclass('public.event_invitations') IS NULL
    OR to_regclass('public.volunteer_roster') IS NULL OR to_regclass('public.volunteer_signups') IS NULL THEN
  RAISE EXCEPTION 'M2.4-F2A is missing event, invitation, volunteer or branch objects.';
 END IF;
END;
$preflight$;

-- The sole branch-level event-management predicate. Organization roles do not
-- grant event management; only active Branch Admin/Event Manager assignments do.
CREATE OR REPLACE FUNCTION public.can_manage_branch_events(p_church_id uuid)
RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
 SELECT p_church_id IS NOT NULL
    AND EXISTS (
      SELECT 1 FROM public.churches c
       WHERE c.id=p_church_id AND c.status='approved'
    )
    AND (
      public.is_super_admin()
      OR (
        private.m2_finance_branch_member_is_active(auth.uid(),p_church_id)
        AND EXISTS (
          SELECT 1 FROM public.branch_memberships bm
           WHERE bm.user_id=auth.uid()
             AND bm.church_id=p_church_id
             AND bm.membership_status='active'
             AND bm.is_approved IS TRUE
        )
        AND (
          (
            (
              private.m2_finance_user_has_branch_role(auth.uid(),p_church_id,'branch_admin')
              OR private.m2_finance_user_has_branch_role(auth.uid(),p_church_id,'event_manager')
            )
            AND private.church_has_subscription_entitlement(
              p_church_id,pg_catalog.statement_timestamp()
            )
          )
          OR EXISTS (
            SELECT 1 FROM public.profiles actor
             WHERE actor.id=auth.uid()
               AND actor.church_id=p_church_id
               AND actor.role='admin'
               AND actor.status='active'
               AND COALESCE(actor.is_blocked,false) IS FALSE
               AND actor.is_approved IS TRUE
          )
          OR EXISTS (
            SELECT 1 FROM public.profiles actor
             WHERE actor.id=auth.uid()
               AND actor.church_id=p_church_id
               AND actor.role='church_admin'
               AND actor.status='active'
               AND COALESCE(actor.is_blocked,false) IS FALSE
               AND public.can_manage_church_content(p_church_id)
          )
        )
      )
    );
$function$;

ALTER FUNCTION public.can_manage_branch_events(uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.can_manage_branch_events(uuid)
 FROM PUBLIC,anon,authenticated,service_role;
GRANT EXECUTE ON FUNCTION public.can_manage_branch_events(uuid) TO authenticated;
COMMENT ON FUNCTION public.can_manage_branch_events(uuid) IS
 'Allows the signed-in Branch Admin or Event Manager to manage events and volunteer rosters only in that exact active, approved and entitled branch; Super Admin remains platform-wide.';

-- Legacy function is called throughout ticket issuance, coupon management,
-- invitations, check-in, delivery confirmation and attendee-photo storage.
-- Preserve legacy admin/church_admin primary-branch rules while adding
-- explicitly assigned Branch Admin/Event Manager authority in church_id or
-- host_church_id. A role in another branch grants nothing here.
CREATE OR REPLACE FUNCTION public.can_manage_event(p_event_id uuid)
RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
 SELECT p_event_id IS NOT NULL
    AND (
      public.is_super_admin()
      OR EXISTS (
        SELECT 1
          FROM public.events e
         WHERE e.id=p_event_id
           AND (
             public.can_manage_branch_events(e.church_id)
             OR public.can_manage_branch_events(e.host_church_id)
             OR EXISTS (
               SELECT 1
                 FROM public.profiles actor
                WHERE actor.id=auth.uid()
                  AND actor.role='admin'
                  AND actor.status='active'
                  AND COALESCE(actor.is_blocked,false) IS FALSE
                  AND actor.is_approved IS TRUE
                  AND actor.church_id IS NOT NULL
                  AND (
                    e.church_id=actor.church_id
                    OR e.host_church_id=actor.church_id
                  )
             )
             OR EXISTS (
               SELECT 1
                 FROM public.profiles actor
                WHERE actor.id=auth.uid()
                  AND actor.role='church_admin'
                  AND actor.status='active'
                  AND COALESCE(actor.is_blocked,false) IS FALSE
                  AND actor.church_id IS NOT NULL
                  AND public.can_manage_church_content(actor.church_id)
                  AND (
                    e.church_id=actor.church_id
                    OR e.host_church_id=actor.church_id
                  )
             )
           )
      )
    );
$function$;

-- Event creation remains tied to a real branch and the authenticated creator.
-- Platform Super Admin retains the original bypass.
CREATE OR REPLACE FUNCTION public.can_create_event(
 p_church_id uuid,p_host_church_id uuid,p_created_by uuid,p_user_id uuid
)
RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
 SELECT public.is_super_admin()
    OR (
      auth.uid() IS NOT NULL
      AND p_church_id IS NOT NULL
      AND (p_host_church_id IS NULL OR p_host_church_id=p_church_id)
      AND (p_created_by IS NULL OR p_created_by=auth.uid())
      AND (p_user_id IS NULL OR p_user_id=auth.uid())
      AND (
        public.can_manage_branch_events(p_church_id)
        OR EXISTS (
          SELECT 1 FROM public.profiles actor
           WHERE actor.id=auth.uid()
             AND actor.role='admin'
             AND actor.status='active'
             AND COALESCE(actor.is_blocked,false) IS FALSE
             AND actor.is_approved IS TRUE
             AND actor.church_id=p_church_id
        )
        OR EXISTS (
          SELECT 1 FROM public.profiles actor
           WHERE actor.id=auth.uid()
             AND actor.role='church_admin'
             AND actor.status='active'
             AND COALESCE(actor.is_blocked,false) IS FALSE
             AND actor.church_id=p_church_id
             AND public.can_manage_church_content(p_church_id)
        )
      )
    );
$function$;

-- Event visibility follows active, approved branch memberships, not the
-- profile's one primary church pointer. Public events and individual invites
-- remain valid access routes.
CREATE OR REPLACE FUNCTION public.can_view_event(p_event_id uuid)
RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
 SELECT EXISTS (
   SELECT 1 FROM public.events e
    WHERE e.id=p_event_id
      AND (
        public.is_super_admin()
        OR (e.church_id IS NULL AND e.host_church_id IS NULL)
        OR EXISTS (
          SELECT 1
            FROM public.branch_memberships bm
            JOIN public.profiles viewer ON viewer.id=bm.user_id
           WHERE viewer.id=auth.uid()
             AND viewer.status='active'
             AND COALESCE(viewer.is_blocked,false) IS FALSE
             AND bm.membership_status='active'
             AND bm.is_approved IS TRUE
             AND bm.profile_status_snapshot='active'
             AND bm.profile_is_blocked_snapshot IS FALSE
             AND private.m2_finance_branch_member_is_active(viewer.id,bm.church_id)
             AND (
               bm.church_id=e.church_id
               OR bm.church_id=e.host_church_id
               OR e.invited_church_ids @> ARRAY[bm.church_id]
             )
        )
        OR EXISTS (
          SELECT 1
            FROM public.event_invitations ei
            JOIN public.profiles invited_viewer ON invited_viewer.id=ei.member_id
           WHERE ei.event_id=e.id
             AND ei.member_id=auth.uid()
             AND ei.status='invited'
             AND invited_viewer.status='active'
             AND COALESCE(invited_viewer.is_blocked,false) IS FALSE
        )
      )
 );
$function$;

-- Member search for venue-ticket issuance must search actual members of the
-- event's receiving branch, even when their profiles.church_id points elsewhere.
-- Cross-church individual event invitation search is deliberately not changed.
CREATE OR REPLACE FUNCTION public.search_event_ticket_members(p_event_id uuid,p_search text)
RETURNS TABLE(member_id uuid,full_name text,email text,username text,church_name text)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
 v_query text:=pg_catalog.btrim(COALESCE(p_search,''));
 v_church_id uuid;
BEGIN
 IF auth.uid() IS NULL OR p_event_id IS NULL THEN
  RAISE EXCEPTION 'Authentication and an event are required.' USING ERRCODE='42501';
 END IF;
 IF NOT public.can_manage_event(p_event_id) THEN
  RAISE EXCEPTION 'Only an authorised event manager may search attendees for a venue ticket.' USING ERRCODE='42501';
 END IF;
 SELECT e.church_id INTO v_church_id FROM public.events e WHERE e.id=p_event_id;
 IF NOT FOUND OR v_church_id IS NULL THEN
  RAISE EXCEPTION 'The event revenue-recipient church was not found.' USING ERRCODE='P0002';
 END IF;
 IF pg_catalog.length(v_query) NOT BETWEEN 3 AND 80 THEN
  RAISE EXCEPTION 'Enter at least three characters to search for a member.' USING ERRCODE='22023';
 END IF;
 RETURN QUERY
 SELECT p.id,
        COALESCE(NULLIF(pg_catalog.btrim(p.full_name),''),NULLIF(pg_catalog.btrim(p.display_name),''),p.username,'Member'),
        p.email,p.username,COALESCE(cd.name,'Church not listed')
   FROM public.branch_memberships bm
   JOIN public.profiles p ON p.id=bm.user_id
   LEFT JOIN public.church_directory cd ON cd.id=v_church_id
  WHERE bm.church_id=v_church_id
    AND bm.membership_status='active'
    AND bm.is_approved IS TRUE
    AND private.m2_finance_branch_member_is_active(p.id,v_church_id)
    AND p.status='active'
    AND COALESCE(p.is_blocked,false) IS FALSE
    AND (
      p.full_name ILIKE '%'||v_query||'%'
      OR p.display_name ILIKE '%'||v_query||'%'
      OR p.username ILIKE '%'||v_query||'%'
      OR p.email ILIKE '%'||v_query||'%'
    )
  ORDER BY CASE WHEN p.full_name ILIKE v_query||'%' THEN 0 ELSE 1 END,
           COALESCE(p.full_name,p.username,p.email)
  LIMIT 12;
END;
$function$;

-- The Events workspace consumes this list to let a user choose a branch in
-- which they actually hold event-management authority. Super Admin sees all
-- approved branches; legacy admins retain only their existing primary branch.
CREATE OR REPLACE FUNCTION public.list_my_event_management_branches()
RETURNS TABLE(church_id uuid,church_name text,is_primary boolean,role_codes text[])
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE v_actor uuid:=auth.uid();
BEGIN
 IF v_actor IS NULL OR NOT EXISTS (
   SELECT 1 FROM public.profiles p
    WHERE p.id=v_actor AND p.status='active' AND COALESCE(p.is_blocked,false) IS FALSE
 ) THEN
  RAISE EXCEPTION 'An active, unblocked account is required.' USING ERRCODE='42501';
 END IF;

 IF public.is_super_admin() THEN
  RETURN QUERY
  SELECT c.id,c.name,(c.id=(SELECT p.church_id FROM public.profiles p WHERE p.id=v_actor)),
         ARRAY['super_admin']::text[]
    FROM public.churches c
   WHERE c.status='approved'
   ORDER BY (c.id=(SELECT p.church_id FROM public.profiles p WHERE p.id=v_actor)) DESC,c.name;
  RETURN;
 END IF;

 RETURN QUERY
 WITH eligible AS (
   SELECT bm.church_id,
          pg_catalog.array_agg(DISTINCT bra.role_code ORDER BY bra.role_code) AS role_codes
     FROM public.branch_memberships bm
     JOIN public.branch_role_assignments bra
       ON bra.user_id=bm.user_id AND bra.church_id=bm.church_id
    WHERE bm.user_id=v_actor
      AND bm.membership_status='active'
      AND bm.is_approved IS TRUE
      AND bm.profile_status_snapshot='active'
      AND bm.profile_is_blocked_snapshot IS FALSE
      AND bra.assignment_status='active'
      AND bra.revoked_at IS NULL
      AND bra.role_code IN ('branch_admin','event_manager')
      AND private.m2_finance_branch_member_is_active(v_actor,bm.church_id)
      AND private.church_has_subscription_entitlement(bm.church_id,pg_catalog.statement_timestamp())
    GROUP BY bm.church_id
 )
 SELECT c.id,c.name,(c.id=(SELECT p.church_id FROM public.profiles p WHERE p.id=v_actor)),
        eligible.role_codes
   FROM eligible
   JOIN public.churches c ON c.id=eligible.church_id AND c.status='approved'
 UNION
 SELECT c.id,c.name,true,ARRAY['legacy_admin']::text[]
   FROM public.profiles p
   JOIN public.churches c ON c.id=p.church_id AND c.status='approved'
  WHERE p.id=v_actor
    AND p.role='admin'
    AND p.is_approved IS TRUE
    AND private.m2_finance_branch_member_is_active(v_actor,c.id)
    AND private.church_has_subscription_entitlement(c.id,pg_catalog.statement_timestamp())
 UNION
 SELECT c.id,c.name,true,ARRAY['legacy_church_admin']::text[]
   FROM public.profiles p
   JOIN public.churches c ON c.id=p.church_id AND c.status='approved'
  WHERE p.id=v_actor
    AND p.role='church_admin'
    AND public.can_manage_church_content(c.id)
 ORDER BY 3 DESC,2;
END;
$function$;

ALTER FUNCTION public.can_manage_event(uuid) OWNER TO postgres;
ALTER FUNCTION public.can_create_event(uuid,uuid,uuid,uuid) OWNER TO postgres;
ALTER FUNCTION public.can_view_event(uuid) OWNER TO postgres;
ALTER FUNCTION public.search_event_ticket_members(uuid,text) OWNER TO postgres;
ALTER FUNCTION public.list_my_event_management_branches() OWNER TO postgres;

REVOKE ALL ON FUNCTION public.can_manage_event(uuid) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.can_manage_event(uuid) TO authenticated;
REVOKE ALL ON FUNCTION public.can_create_event(uuid,uuid,uuid,uuid) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.can_create_event(uuid,uuid,uuid,uuid) TO authenticated;
REVOKE ALL ON FUNCTION public.can_view_event(uuid) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.can_view_event(uuid) TO authenticated;
REVOKE ALL ON FUNCTION public.search_event_ticket_members(uuid,text) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.search_event_ticket_members(uuid,text) TO authenticated;
REVOKE ALL ON FUNCTION public.list_my_event_management_branches() FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.list_my_event_management_branches() TO authenticated;

-- Volunteer participants keep public active-slot visibility and own signup
-- controls. Only the manager predicates move from Church Admin to branch role.
DROP POLICY IF EXISTS volunteer_roster_authenticated_select ON public.volunteer_roster;
CREATE POLICY volunteer_roster_authenticated_select
ON public.volunteer_roster FOR SELECT TO authenticated
USING (
 church_id IS NOT NULL
 AND (
   (
     is_active IS TRUE
     AND is_archived IS FALSE
     AND (
       event_date IS NULL
       OR event_date >= (pg_catalog.statement_timestamp() AT TIME ZONE 'Africa/Kampala')::date
     )
     AND public.is_approved_public_church(church_id)
   )
   OR public.can_manage_branch_events(church_id)
 )
);

DROP POLICY IF EXISTS volunteer_roster_manager_insert ON public.volunteer_roster;
CREATE POLICY volunteer_roster_manager_insert
ON public.volunteer_roster FOR INSERT TO authenticated
WITH CHECK (church_id IS NOT NULL AND public.can_manage_branch_events(church_id));

DROP POLICY IF EXISTS volunteer_roster_manager_delete ON public.volunteer_roster;
CREATE POLICY volunteer_roster_manager_delete
ON public.volunteer_roster FOR DELETE TO authenticated
USING (church_id IS NOT NULL AND public.can_manage_branch_events(church_id));

DROP POLICY IF EXISTS volunteer_signups_manager_select ON public.volunteer_signups;
CREATE POLICY volunteer_signups_manager_select
ON public.volunteer_signups FOR SELECT TO authenticated
USING (
 EXISTS (
   SELECT 1 FROM public.volunteer_roster r
    WHERE r.id=volunteer_signups.slot_id
      AND public.can_manage_branch_events(r.church_id)
 )
);

-- Keep own signup SELECT/INSERT/DELETE policies untouched.

CREATE OR REPLACE FUNCTION public.get_admin_volunteer_roster(p_church_id uuid)
RETURNS TABLE(
 id uuid,title text,event_date date,description text,assigned_user_id uuid,
 created_at timestamptz,event_id uuid,church_id uuid,max_capacity integer,is_active boolean
)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
 SELECT r.id,r.title,r.event_date,r.description,r.assigned_user_id,r.created_at,
        r.event_id,r.church_id,r.max_capacity,r.is_active
   FROM public.volunteer_roster r
  WHERE (p_church_id IS NULL OR r.church_id=p_church_id)
    AND (
      (p_church_id IS NOT NULL AND public.can_manage_branch_events(p_church_id))
      OR (p_church_id IS NULL AND public.is_super_admin())
    )
  ORDER BY r.event_date ASC;
$function$;

CREATE OR REPLACE FUNCTION public.get_admin_church_volunteer_signups(p_church_id uuid)
RETURNS TABLE(
 id uuid,slot_id uuid,user_id uuid,full_name text,user_email text,phone text,
 created_at timestamptz,slot_title text,slot_name text
)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
 SELECT s.id,s.slot_id,s.user_id,
        COALESCE(p.full_name,s.full_name,s.user_email,'Volunteer'),
        COALESCE(p.email,s.user_email,s.email),
        COALESCE(p.phone,s.phone),
        s.created_at,COALESCE(s.slot_title,s.slot_name,r.title),
        COALESCE(s.slot_name,s.slot_title,r.title)
   FROM public.volunteer_signups s
   JOIN public.volunteer_roster r ON r.id=s.slot_id
   LEFT JOIN public.profiles p ON p.id=s.user_id
  WHERE (p_church_id IS NULL OR r.church_id=p_church_id)
    AND (
      (p_church_id IS NOT NULL AND public.can_manage_branch_events(p_church_id))
      OR (p_church_id IS NULL AND public.is_super_admin())
    )
  ORDER BY s.created_at DESC;
$function$;

CREATE OR REPLACE FUNCTION public.get_admin_slot_volunteer_signups(p_slot_id uuid)
RETURNS TABLE(
 id uuid,slot_id uuid,user_id uuid,full_name text,user_email text,phone text,
 created_at timestamptz,slot_title text,slot_name text
)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
 SELECT s.id,s.slot_id,s.user_id,
        COALESCE(p.full_name,s.full_name,s.user_email,'Volunteer'),
        COALESCE(p.email,s.user_email,s.email),
        COALESCE(p.phone,s.phone),
        s.created_at,COALESCE(s.slot_title,s.slot_name,r.title),
        COALESCE(s.slot_name,s.slot_title,r.title)
   FROM public.volunteer_signups s
   JOIN public.volunteer_roster r ON r.id=s.slot_id
   LEFT JOIN public.profiles p ON p.id=s.user_id
  WHERE r.id=p_slot_id
    AND public.can_manage_branch_events(r.church_id)
  ORDER BY s.created_at DESC;
$function$;

ALTER FUNCTION public.get_admin_volunteer_roster(uuid) OWNER TO postgres;
ALTER FUNCTION public.get_admin_church_volunteer_signups(uuid) OWNER TO postgres;
ALTER FUNCTION public.get_admin_slot_volunteer_signups(uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.get_admin_volunteer_roster(uuid) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.get_admin_volunteer_roster(uuid) TO authenticated;
REVOKE ALL ON FUNCTION public.get_admin_church_volunteer_signups(uuid) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.get_admin_church_volunteer_signups(uuid) TO authenticated;
REVOKE ALL ON FUNCTION public.get_admin_slot_volunteer_signups(uuid) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.get_admin_slot_volunteer_signups(uuid) TO authenticated;

COMMIT;
