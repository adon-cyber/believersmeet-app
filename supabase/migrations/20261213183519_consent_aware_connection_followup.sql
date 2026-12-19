-- BelieversMeet — consent-aware visitor/member connection follow-up.
-- Extends existing assigned new-believer / prayer-guidance requests.
-- Does not duplicate Leadership Inbox, copy prayer/counselling details, or
-- expose contact notes to users who are not the assigned Pastor/Deacon.

BEGIN;

ALTER TABLE public.church_request_assignments
    ADD COLUMN IF NOT EXISTS next_follow_up_at timestamptz,
    ADD COLUMN IF NOT EXISTS last_contact_at timestamptz,
    ADD COLUMN IF NOT EXISTS follow_up_outcome text;

ALTER TABLE public.church_request_assignments
    DROP CONSTRAINT IF EXISTS church_request_assignments_follow_up_outcome_check;

ALTER TABLE public.church_request_assignments
    ADD CONSTRAINT church_request_assignments_follow_up_outcome_check
    CHECK (
        follow_up_outcome IS NULL OR follow_up_outcome IN (
            'awaiting_contact',
            'attempted_no_answer',
            'contacted',
            'meeting_scheduled',
            'referred',
            'follow_up_required',
            'completed',
            'declined',
            'invalid_contact',
            'not_interested'
        )
    );

CREATE INDEX IF NOT EXISTS church_request_assignments_follow_up_due_idx
    ON public.church_request_assignments(recipient_profile_id,next_follow_up_at)
    WHERE next_follow_up_at IS NOT NULL
      AND assignment_status IN ('assigned','contacted');

CREATE TABLE IF NOT EXISTS private.church_request_followup_log (
    id uuid PRIMARY KEY DEFAULT pg_catalog.gen_random_uuid(),
    church_id uuid NOT NULL REFERENCES public.churches(id) ON DELETE CASCADE,
    assignment_id uuid NOT NULL REFERENCES public.church_request_assignments(id) ON DELETE CASCADE,
    request_type text NOT NULL CHECK (request_type IN ('new_believer','prayer_guidance')),
    request_id uuid NOT NULL,
    actor_profile_id uuid REFERENCES public.profiles(id) ON DELETE SET NULL,
    action_type text NOT NULL CHECK (action_type IN (
        'follow_up_scheduled',
        'contact_attempted',
        'contacted',
        'meeting_scheduled',
        'referred',
        'completed',
        'declined'
    )),
    contact_method text CHECK (
        contact_method IS NULL OR contact_method IN ('phone','email','in_person','message','other')
    ),
    outcome text CHECK (
        outcome IS NULL OR outcome IN (
            'awaiting_contact',
            'attempted_no_answer',
            'contacted',
            'meeting_scheduled',
            'referred',
            'follow_up_required',
            'completed',
            'declined',
            'invalid_contact',
            'not_interested'
        )
    ),
    next_follow_up_at timestamptz,
    operational_note text CHECK (operational_note IS NULL OR pg_catalog.length(operational_note)<=500),
    created_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp()
);

CREATE INDEX IF NOT EXISTS church_request_followup_log_assignment_idx
    ON private.church_request_followup_log(assignment_id,created_at DESC);

ALTER TABLE private.church_request_followup_log ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE private.church_request_followup_log FROM PUBLIC,anon,authenticated,service_role;

COMMENT ON TABLE private.church_request_followup_log IS
    'Private operational follow-up audit for consented new-believer and prayer-guidance connection assignments. Never store confidential prayer/counselling narratives here.';

CREATE OR REPLACE FUNCTION public.get_my_leadership_followup_overview()
RETURNS TABLE(
    assignment_id uuid,
    next_follow_up_at timestamptz,
    last_contact_at timestamptz,
    follow_up_outcome text,
    contact_attempt_count bigint,
    last_followup_action text,
    last_followup_note text,
    last_followup_at timestamptz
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
            USING ERRCODE='42501';
    END IF;

    SELECT p.role
      INTO v_role
      FROM public.profiles p
     WHERE p.id=v_actor_id
       AND p.status='active'
       AND COALESCE(p.is_blocked,false) IS FALSE;

    IF NOT FOUND OR v_role NOT IN ('pastor','deacon') THEN
        RAISE EXCEPTION 'An active Pastor or Deacon account is required.'
            USING ERRCODE='42501';
    END IF;

    RETURN QUERY
    SELECT
        a.id,
        a.next_follow_up_at,
        a.last_contact_at,
        a.follow_up_outcome,
        (
            SELECT pg_catalog.count(*)
              FROM private.church_request_followup_log l
             WHERE l.assignment_id=a.id
               AND l.action_type IN ('contact_attempted','contacted','meeting_scheduled')
        )::bigint,
        latest.action_type,
        latest.operational_note,
        latest.created_at
    FROM public.church_request_assignments a
    JOIN public.conversion_requests cr
      ON cr.id=a.request_id AND cr.church_id=a.church_id
    LEFT JOIN LATERAL (
        SELECT l.action_type,l.operational_note,l.created_at
          FROM private.church_request_followup_log l
         WHERE l.assignment_id=a.id
         ORDER BY l.created_at DESC,l.id DESC
         LIMIT 1
    ) latest ON true
    WHERE a.recipient_profile_id=v_actor_id
      AND a.request_type IN ('new_believer','prayer_guidance')
      AND cr.consent_given IS TRUE
      AND public.can_view_assigned_church_request(a.church_id,a.request_type,a.request_id)
    ORDER BY a.next_follow_up_at NULLS LAST,a.assigned_at DESC;
END;
$function$;

CREATE OR REPLACE FUNCTION public.record_my_leadership_followup(
    p_assignment_id uuid,
    p_action text,
    p_next_follow_up_at timestamptz DEFAULT NULL,
    p_contact_method text DEFAULT NULL,
    p_outcome text DEFAULT NULL,
    p_operational_note text DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_assignment public.church_request_assignments%ROWTYPE;
    v_role text;
    v_note text := NULLIF(pg_catalog.btrim(COALESCE(p_operational_note,'')),'');
    v_outcome text := NULLIF(pg_catalog.btrim(COALESCE(p_outcome,'')),'');
    v_contact_method text := NULLIF(pg_catalog.lower(pg_catalog.btrim(COALESCE(p_contact_method,''))),'');
    v_action_type text;
    v_next_follow_up timestamptz;
    v_last_contact timestamptz;
    v_assignment_status text;
BEGIN
    IF v_actor_id IS NULL THEN
        RAISE EXCEPTION 'Authentication is required.'
            USING ERRCODE='42501';
    END IF;

    SELECT p.role
      INTO v_role
      FROM public.profiles p
     WHERE p.id=v_actor_id
       AND p.status='active'
       AND COALESCE(p.is_blocked,false) IS FALSE;

    IF NOT FOUND OR v_role NOT IN ('pastor','deacon') THEN
        RAISE EXCEPTION 'An active Pastor or Deacon account is required.'
            USING ERRCODE='42501';
    END IF;

    SELECT a.* INTO v_assignment
      FROM public.church_request_assignments a
     WHERE a.id=p_assignment_id
       AND a.recipient_profile_id=v_actor_id
     FOR UPDATE;

    IF NOT FOUND
       OR v_assignment.request_type NOT IN ('new_believer','prayer_guidance')
       OR v_assignment.assignment_status NOT IN ('assigned','contacted')
       OR NOT public.can_view_assigned_church_request(
            v_assignment.church_id,v_assignment.request_type,v_assignment.request_id
       )
       OR NOT EXISTS (
            SELECT 1 FROM public.conversion_requests cr
             WHERE cr.id=v_assignment.request_id
               AND cr.church_id=v_assignment.church_id
               AND cr.consent_given IS TRUE
       ) THEN
        RAISE EXCEPTION 'This connection request is unavailable or is not assigned to your account.'
            USING ERRCODE='42501';
    END IF;

    IF p_action IS NULL OR p_action NOT IN (
        'schedule','contact_attempt','contacted','meeting_scheduled','referred','completed','declined'
    ) THEN
        RAISE EXCEPTION 'Choose a valid follow-up action.'
            USING ERRCODE='22023';
    END IF;

    IF v_note IS NOT NULL AND pg_catalog.length(v_note)>500 THEN
        RAISE EXCEPTION 'Operational notes may not exceed 500 characters.'
            USING ERRCODE='22023';
    END IF;

    IF p_next_follow_up_at IS NOT NULL
       AND (p_next_follow_up_at<=pg_catalog.clock_timestamp()
            OR p_next_follow_up_at>pg_catalog.clock_timestamp()+interval '365 days') THEN
        RAISE EXCEPTION 'The next follow-up date must be in the future and within 365 days.'
            USING ERRCODE='22023';
    END IF;

    IF p_action='schedule' AND p_next_follow_up_at IS NULL THEN
        RAISE EXCEPTION 'Choose a future follow-up date.'
            USING ERRCODE='22023';
    END IF;

    IF p_action IN ('contact_attempt','contacted','meeting_scheduled')
       AND (v_contact_method IS NULL OR v_contact_method NOT IN ('phone','email','in_person','message','other')) THEN
        RAISE EXCEPTION 'Choose the contact method used.'
            USING ERRCODE='22023';
    END IF;

    IF p_action='contact_attempt'
       AND (v_outcome IS NULL OR v_outcome NOT IN ('attempted_no_answer','invalid_contact','follow_up_required')) THEN
        RAISE EXCEPTION 'Choose an outcome for the contact attempt.'
            USING ERRCODE='22023';
    END IF;

    IF p_action='contacted'
       AND (v_outcome IS NULL OR v_outcome NOT IN ('contacted','follow_up_required','not_interested')) THEN
        RAISE EXCEPTION 'Choose an outcome for the successful contact.'
            USING ERRCODE='22023';
    END IF;

    IF p_action='meeting_scheduled'
       AND (v_outcome IS DISTINCT FROM 'meeting_scheduled' OR p_next_follow_up_at IS NULL) THEN
        RAISE EXCEPTION 'A meeting requires a meeting outcome and a future date.'
            USING ERRCODE='22023';
    END IF;

    IF p_action='referred' THEN
        v_outcome := 'referred';
    ELSIF p_action='completed' THEN
        v_outcome := 'completed';
    ELSIF p_action='declined' THEN
        v_outcome := 'declined';
    ELSIF p_action='schedule' THEN
        v_outcome := 'awaiting_contact';
    END IF;

    v_action_type := CASE p_action
        WHEN 'schedule' THEN 'follow_up_scheduled'
        WHEN 'contact_attempt' THEN 'contact_attempted'
        ELSE p_action
    END;

    v_assignment_status := CASE
        WHEN p_action IN ('completed','declined') OR (p_action='contacted' AND v_outcome='not_interested') THEN 'closed'
        WHEN p_action IN ('contact_attempt','contacted','meeting_scheduled','referred') THEN 'contacted'
        ELSE v_assignment.assignment_status
    END;

    v_next_follow_up := CASE
        WHEN p_action IN ('completed','declined') OR (p_action='contacted' AND v_outcome='not_interested') THEN NULL
        WHEN p_next_follow_up_at IS NOT NULL THEN p_next_follow_up_at
        ELSE v_assignment.next_follow_up_at
    END;

    v_last_contact := CASE
        WHEN p_action IN ('contact_attempt','contacted','meeting_scheduled','referred')
            THEN pg_catalog.clock_timestamp()
        ELSE v_assignment.last_contact_at
    END;

    UPDATE public.church_request_assignments
       SET assignment_status=v_assignment_status,
           next_follow_up_at=v_next_follow_up,
           last_contact_at=v_last_contact,
           follow_up_outcome=v_outcome
     WHERE id=v_assignment.id;

    INSERT INTO private.church_request_followup_log(
        church_id,assignment_id,request_type,request_id,actor_profile_id,
        action_type,contact_method,outcome,next_follow_up_at,operational_note
    )
    VALUES(
        v_assignment.church_id,v_assignment.id,v_assignment.request_type,
        v_assignment.request_id,v_actor_id,v_action_type,v_contact_method,
        v_outcome,v_next_follow_up,v_note
    );

    RETURN pg_catalog.jsonb_build_object(
        'assignment_id',v_assignment.id,
        'action',p_action,
        'assignment_status',v_assignment_status,
        'next_follow_up_at',v_next_follow_up,
        'last_contact_at',v_last_contact,
        'follow_up_outcome',v_outcome
    );
END;
$function$;

ALTER FUNCTION public.get_my_leadership_followup_overview() OWNER TO postgres;
ALTER FUNCTION public.record_my_leadership_followup(uuid,text,timestamptz,text,text,text) OWNER TO postgres;

REVOKE ALL ON FUNCTION public.get_my_leadership_followup_overview()
    FROM PUBLIC,anon,authenticated,service_role;
REVOKE ALL ON FUNCTION public.record_my_leadership_followup(uuid,text,timestamptz,text,text,text)
    FROM PUBLIC,anon,authenticated,service_role;

GRANT EXECUTE ON FUNCTION public.get_my_leadership_followup_overview()
    TO authenticated;
GRANT EXECUTE ON FUNCTION public.record_my_leadership_followup(uuid,text,timestamptz,text,text,text)
    TO authenticated;

COMMIT;

;
