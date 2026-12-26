-- P2.2: appointment scheduling, consent-safe reminders and restricted follow-up notes.
-- All records are children of the existing P2.1 request and inherit its retention lifecycle.
-- Browser access is RPC-only; private notes are visible only to an actively assigned Pastor.

BEGIN;

CREATE TABLE IF NOT EXISTS public.pastoral_care_appointments (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    church_id uuid NOT NULL REFERENCES public.churches(id) ON DELETE CASCADE,
    request_id uuid NOT NULL REFERENCES public.pastoral_care_requests(id) ON DELETE CASCADE,
    requester_profile_id uuid REFERENCES public.profiles(id) ON DELETE SET NULL,
    pastor_profile_id uuid REFERENCES public.profiles(id) ON DELETE SET NULL,
    starts_at timestamptz NOT NULL,
    duration_minutes integer NOT NULL DEFAULT 30
        CHECK (duration_minutes BETWEEN 15 AND 180 AND duration_minutes % 15 = 0),
    timezone_name text NOT NULL,
    status text NOT NULL DEFAULT 'proposed'
        CHECK (status IN ('proposed', 'confirmed', 'declined', 'completed', 'cancelled', 'no_show')),
    created_by_profile_id uuid REFERENCES public.profiles(id) ON DELETE SET NULL,
    member_responded_at timestamptz,
    closed_at timestamptz,
    created_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp(),
    updated_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp(),
    CONSTRAINT pastoral_care_appointment_timezone_check
        CHECK (pg_catalog.length(pg_catalog.btrim(timezone_name)) BETWEEN 1 AND 80)
);

CREATE UNIQUE INDEX IF NOT EXISTS pastoral_care_appointments_one_active_request_idx
    ON public.pastoral_care_appointments(request_id)
    WHERE status IN ('proposed', 'confirmed');
CREATE INDEX IF NOT EXISTS pastoral_care_appointments_pastor_time_idx
    ON public.pastoral_care_appointments(pastor_profile_id, starts_at)
    WHERE status IN ('proposed', 'confirmed');
CREATE INDEX IF NOT EXISTS pastoral_care_appointments_request_idx
    ON public.pastoral_care_appointments(request_id, created_at DESC);

CREATE TABLE IF NOT EXISTS public.pastoral_care_follow_up_notes (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    church_id uuid NOT NULL REFERENCES public.churches(id) ON DELETE CASCADE,
    request_id uuid NOT NULL REFERENCES public.pastoral_care_requests(id) ON DELETE CASCADE,
    appointment_id uuid REFERENCES public.pastoral_care_appointments(id) ON DELETE SET NULL,
    author_profile_id uuid REFERENCES public.profiles(id) ON DELETE SET NULL,
    note_type text NOT NULL CHECK (note_type IN ('contact_attempt', 'visit_outcome', 'next_step')),
    note_text text NOT NULL CHECK (pg_catalog.length(pg_catalog.btrim(note_text)) BETWEEN 10 AND 2000),
    created_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp()
);
CREATE INDEX IF NOT EXISTS pastoral_care_follow_up_notes_request_idx
    ON public.pastoral_care_follow_up_notes(request_id, created_at DESC);

CREATE TABLE IF NOT EXISTS public.pastoral_care_appointment_reminders (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    appointment_id uuid NOT NULL REFERENCES public.pastoral_care_appointments(id) ON DELETE CASCADE,
    recipient_profile_id uuid REFERENCES public.profiles(id) ON DELETE SET NULL,
    reminder_minutes integer NOT NULL CHECK (reminder_minutes IN (60, 1440)),
    due_at timestamptz NOT NULL,
    status text NOT NULL DEFAULT 'queued' CHECK (status IN ('queued', 'sent', 'skipped')),
    notification_id uuid REFERENCES public.notifications(id) ON DELETE SET NULL,
    sent_at timestamptz,
    created_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp(),
    CONSTRAINT pastoral_care_appointment_reminder_unique
        UNIQUE (appointment_id, recipient_profile_id, reminder_minutes)
);
CREATE INDEX IF NOT EXISTS pastoral_care_appointment_reminders_due_idx
    ON public.pastoral_care_appointment_reminders(due_at, id)
    WHERE status = 'queued';

-- Audit metadata is retained beyond case-content deletion. Never copy note text,
-- request category, requester name, contact detail or appointment message here.
CREATE TABLE IF NOT EXISTS public.pastoral_care_workflow_events (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    church_id uuid NOT NULL REFERENCES public.churches(id) ON DELETE CASCADE,
    request_id uuid NOT NULL,
    appointment_id uuid,
    actor_profile_id uuid,
    event_type text NOT NULL CHECK (event_type IN (
        'appointment_proposed', 'appointment_confirmed', 'appointment_declined',
        'appointment_completed', 'appointment_cancelled', 'appointment_no_show',
        'note_added', 'reminder_sent'
    )),
    occurred_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp()
);
CREATE INDEX IF NOT EXISTS pastoral_care_workflow_events_request_idx
    ON public.pastoral_care_workflow_events(church_id, request_id, occurred_at DESC);

ALTER TABLE public.pastoral_care_appointments ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.pastoral_care_follow_up_notes ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.pastoral_care_appointment_reminders ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.pastoral_care_workflow_events ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON TABLE
    public.pastoral_care_appointments,
    public.pastoral_care_follow_up_notes,
    public.pastoral_care_appointment_reminders,
    public.pastoral_care_workflow_events
FROM PUBLIC, anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION public.get_my_pastoral_care_appointments()
RETURNS TABLE (
    appointment_id uuid,
    request_id uuid,
    category text,
    starts_at timestamptz,
    duration_minutes integer,
    timezone_name text,
    appointment_status text,
    counterpart_name text,
    actor_side text,
    can_respond boolean,
    can_update_status boolean
)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_role text;
    v_church_id uuid;
BEGIN
    IF v_actor_id IS NULL THEN
        RAISE EXCEPTION 'Authentication is required.' USING ERRCODE = '42501';
    END IF;

    SELECT p.role, p.church_id
      INTO v_role, v_church_id
      FROM public.profiles AS p
      JOIN public.churches AS c ON c.id = p.church_id AND c.status = 'approved'
     WHERE p.id = v_actor_id
       AND p.status = 'active'
       AND COALESCE(p.is_blocked, false) IS FALSE;

    IF NOT FOUND OR v_role NOT IN ('member', 'pastor') OR v_church_id IS NULL THEN
        RAISE EXCEPTION 'An active member or assigned Pastor in an approved church is required.'
            USING ERRCODE = '42501';
    END IF;

    RETURN QUERY
    SELECT a.id,
           a.request_id,
           r.category,
           a.starts_at,
           a.duration_minutes,
           a.timezone_name,
           a.status,
           CASE WHEN v_role = 'member'
                THEN COALESCE(pastor.full_name, 'Appointed Pastor')
                ELSE COALESCE(requester.full_name, 'Member')
           END::text,
           CASE WHEN v_role = 'member' THEN 'member' ELSE 'pastor' END::text,
           (v_role = 'member' AND a.requester_profile_id = v_actor_id
                AND a.status = 'proposed' AND r.status IN ('assigned', 'contacted')) AS can_respond,
           (v_role = 'pastor' AND a.pastor_profile_id = v_actor_id
                AND a.status IN ('proposed', 'confirmed')
                AND public.can_view_assigned_pastoral_care_request(a.request_id)) AS can_update_status
      FROM public.pastoral_care_appointments AS a
      JOIN public.pastoral_care_requests AS r
        ON r.id = a.request_id AND r.church_id = a.church_id
      LEFT JOIN public.profiles AS requester
        ON requester.id = a.requester_profile_id
      LEFT JOIN public.profiles AS pastor
        ON pastor.id = a.pastor_profile_id
     WHERE a.church_id = v_church_id
       AND (
            (v_role = 'member'
                AND a.requester_profile_id = v_actor_id
                AND r.requester_profile_id = v_actor_id)
            OR
            (v_role = 'pastor'
                AND a.pastor_profile_id = v_actor_id
                AND public.can_view_assigned_pastoral_care_request(a.request_id))
       )
     ORDER BY a.starts_at DESC, a.id;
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
      JOIN public.profiles AS p
        ON p.id = v_actor_id
       AND p.church_id = r.church_id
       AND p.role = 'pastor'
       AND p.status = 'active'
       AND COALESCE(p.is_blocked, false) IS FALSE
      JOIN public.churches AS c
        ON c.id = r.church_id AND c.status = 'approved'
     WHERE r.id = p_request_id
       AND r.status IN ('assigned', 'contacted')
       AND r.requester_profile_id IS NOT NULL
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
       AND member.church_id = a.church_id
       AND member.role = 'member'
       AND member.status = 'active'
       AND COALESCE(member.is_blocked, false) IS FALSE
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
      JOIN public.profiles AS pastor
        ON pastor.id = v_actor_id
       AND pastor.church_id = r.church_id
       AND pastor.role = 'pastor'
       AND pastor.status = 'active'
       AND COALESCE(pastor.is_blocked, false) IS FALSE
      JOIN public.churches AS church
        ON church.id = r.church_id AND church.status = 'approved'
     WHERE a.id = p_appointment_id
       AND a.pastor_profile_id = v_actor_id
       AND a.status IN ('proposed', 'confirmed')
       AND r.status IN ('assigned', 'contacted')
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
      JOIN public.profiles AS pastor
        ON pastor.id = v_actor_id
       AND pastor.church_id = r.church_id
       AND pastor.role = 'pastor'
       AND pastor.status = 'active'
       AND COALESCE(pastor.is_blocked, false) IS FALSE
      JOIN public.churches AS church
        ON church.id = r.church_id AND church.status = 'approved'
     WHERE r.id = p_request_id
       AND r.status IN ('assigned', 'contacted')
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
      JOIN public.profiles AS pastor
        ON pastor.id = v_actor_id
       AND pastor.church_id = request_row.church_id
       AND pastor.role = 'pastor'
       AND pastor.status = 'active'
       AND COALESCE(pastor.is_blocked, false) IS FALSE
      JOIN public.churches AS church
        ON church.id = request_row.church_id AND church.status = 'approved'
     WHERE assignment.request_id = p_request_id
       AND assignment.recipient_profile_id = v_actor_id
       AND assignment.assignment_status IN ('assigned', 'contacted')
       AND request_row.status IN ('assigned', 'contacted')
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

CREATE OR REPLACE FUNCTION public.audit_pastoral_care_appointment_change()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_event_type text;
BEGIN
    IF TG_OP = 'INSERT' THEN
        v_event_type := 'appointment_proposed';
    ELSE
        v_event_type := CASE NEW.status
            WHEN 'confirmed' THEN 'appointment_confirmed'
            WHEN 'declined' THEN 'appointment_declined'
            WHEN 'completed' THEN 'appointment_completed'
            WHEN 'cancelled' THEN 'appointment_cancelled'
            WHEN 'no_show' THEN 'appointment_no_show'
            ELSE NULL
        END;
        IF NEW.status IS NOT DISTINCT FROM OLD.status THEN
            RETURN NEW;
        END IF;
    END IF;

    IF v_event_type IS NOT NULL THEN
        INSERT INTO public.pastoral_care_workflow_events (
            church_id, request_id, appointment_id, actor_profile_id, event_type
        )
        VALUES (
            NEW.church_id, NEW.request_id, NEW.id, auth.uid(), v_event_type
        );
    END IF;
    RETURN NEW;
END;
$function$;

CREATE OR REPLACE FUNCTION public.audit_pastoral_care_follow_up_note()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
BEGIN
    INSERT INTO public.pastoral_care_workflow_events (
        church_id, request_id, appointment_id, actor_profile_id, event_type
    )
    VALUES (
        NEW.church_id, NEW.request_id, NEW.appointment_id, NEW.author_profile_id, 'note_added'
    );
    RETURN NEW;
END;
$function$;

CREATE OR REPLACE FUNCTION public.cancel_pastoral_care_appointments_on_assignment_close()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
BEGIN
    IF NEW.assignment_status = 'closed'
       AND OLD.assignment_status IN ('assigned', 'contacted') THEN
        UPDATE public.pastoral_care_appointments AS appointment
           SET status = 'cancelled',
               closed_at = pg_catalog.clock_timestamp(),
               updated_at = pg_catalog.clock_timestamp()
         WHERE appointment.request_id = NEW.request_id
           AND appointment.pastor_profile_id = NEW.recipient_profile_id
           AND appointment.status IN ('proposed', 'confirmed');
    END IF;
    RETURN NEW;
END;
$function$;

CREATE OR REPLACE FUNCTION public.cancel_pastoral_care_appointments_on_request_close()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
BEGIN
    IF NEW.status IN ('closed', 'withdrawn')
       AND OLD.status IN ('submitted', 'assigned', 'contacted') THEN
        UPDATE public.pastoral_care_appointments AS appointment
           SET status = 'cancelled',
               closed_at = pg_catalog.clock_timestamp(),
               updated_at = pg_catalog.clock_timestamp()
         WHERE appointment.request_id = NEW.id
           AND appointment.status IN ('proposed', 'confirmed');
    END IF;
    RETURN NEW;
END;
$function$;

CREATE OR REPLACE FUNCTION public.skip_pastoral_care_appointment_reminders()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
BEGIN
    IF NEW.status NOT IN ('proposed', 'confirmed') THEN
        UPDATE public.pastoral_care_appointment_reminders
           SET status = 'skipped'
         WHERE appointment_id = NEW.id
           AND status = 'queued';
    END IF;
    RETURN NEW;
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
                    AND recipient.role = 'member'
                    AND recipient.church_id = appointment.church_id)
               OR
               (reminder.recipient_profile_id = appointment.pastor_profile_id
                    AND recipient.role = 'pastor'
                    AND recipient.church_id = appointment.church_id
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
                   AND recipient.church_id = appointment.church_id
                   AND recipient.status = 'active'
                   AND COALESCE(recipient.is_blocked, false) IS FALSE
                   AND (
                        (recipient.role = 'member'
                            AND recipient.id = appointment.requester_profile_id
                            AND request_row.requester_profile_id = recipient.id)
                        OR
                        (recipient.role = 'pastor'
                            AND recipient.id = appointment.pastor_profile_id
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

-- Appointment reminders are in-app notifications first. The existing notification
-- enqueue trigger may deliver the same generic message through email/push only where
-- the user's notification preferences explicitly permit those channels.

DROP TRIGGER IF EXISTS trg_pastoral_care_appointment_audit_insert ON public.pastoral_care_appointments;
CREATE TRIGGER trg_pastoral_care_appointment_audit_insert
AFTER INSERT ON public.pastoral_care_appointments
FOR EACH ROW EXECUTE FUNCTION public.audit_pastoral_care_appointment_change();

DROP TRIGGER IF EXISTS trg_pastoral_care_appointment_audit_status ON public.pastoral_care_appointments;
CREATE TRIGGER trg_pastoral_care_appointment_audit_status
AFTER UPDATE OF status ON public.pastoral_care_appointments
FOR EACH ROW EXECUTE FUNCTION public.audit_pastoral_care_appointment_change();

DROP TRIGGER IF EXISTS trg_pastoral_care_appointment_reminder_cleanup ON public.pastoral_care_appointments;
CREATE TRIGGER trg_pastoral_care_appointment_reminder_cleanup
AFTER UPDATE OF status ON public.pastoral_care_appointments
FOR EACH ROW EXECUTE FUNCTION public.skip_pastoral_care_appointment_reminders();

DROP TRIGGER IF EXISTS trg_pastoral_care_follow_up_note_audit ON public.pastoral_care_follow_up_notes;
CREATE TRIGGER trg_pastoral_care_follow_up_note_audit
AFTER INSERT ON public.pastoral_care_follow_up_notes
FOR EACH ROW EXECUTE FUNCTION public.audit_pastoral_care_follow_up_note();

DROP TRIGGER IF EXISTS trg_pastoral_care_appointment_assignment_close ON public.pastoral_care_assignments;
CREATE TRIGGER trg_pastoral_care_appointment_assignment_close
AFTER UPDATE OF assignment_status ON public.pastoral_care_assignments
FOR EACH ROW EXECUTE FUNCTION public.cancel_pastoral_care_appointments_on_assignment_close();

DROP TRIGGER IF EXISTS trg_pastoral_care_appointment_request_close ON public.pastoral_care_requests;
CREATE TRIGGER trg_pastoral_care_appointment_request_close
AFTER UPDATE OF status ON public.pastoral_care_requests
FOR EACH ROW EXECUTE FUNCTION public.cancel_pastoral_care_appointments_on_request_close();

-- Keep internal trigger/worker functions unreachable from every API role.
ALTER FUNCTION public.audit_pastoral_care_appointment_change() OWNER TO postgres;
ALTER FUNCTION public.audit_pastoral_care_follow_up_note() OWNER TO postgres;
ALTER FUNCTION public.cancel_pastoral_care_appointments_on_assignment_close() OWNER TO postgres;
ALTER FUNCTION public.cancel_pastoral_care_appointments_on_request_close() OWNER TO postgres;
ALTER FUNCTION public.skip_pastoral_care_appointment_reminders() OWNER TO postgres;
ALTER FUNCTION public.run_pastoral_care_appointment_reminder_job() OWNER TO postgres;

REVOKE ALL ON FUNCTION public.audit_pastoral_care_appointment_change() FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.audit_pastoral_care_follow_up_note() FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.cancel_pastoral_care_appointments_on_assignment_close() FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.cancel_pastoral_care_appointments_on_request_close() FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.skip_pastoral_care_appointment_reminders() FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.run_pastoral_care_appointment_reminder_job() FROM PUBLIC, anon, authenticated, service_role;

REVOKE ALL ON FUNCTION public.get_my_pastoral_care_appointments() FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.schedule_my_pastoral_care_appointment(uuid, timestamptz, integer, text) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.respond_to_my_pastoral_care_appointment(uuid, text) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.update_my_pastoral_care_appointment_status(uuid, text) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.add_my_pastoral_care_follow_up_note(uuid, text, text, uuid) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.get_my_pastoral_care_follow_up_notes(uuid) FROM PUBLIC, anon, authenticated, service_role;

GRANT EXECUTE ON FUNCTION public.get_my_pastoral_care_appointments() TO authenticated;
GRANT EXECUTE ON FUNCTION public.schedule_my_pastoral_care_appointment(uuid, timestamptz, integer, text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.respond_to_my_pastoral_care_appointment(uuid, text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.update_my_pastoral_care_appointment_status(uuid, text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.add_my_pastoral_care_follow_up_note(uuid, text, text, uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.get_my_pastoral_care_follow_up_notes(uuid) TO authenticated;

SELECT cron.schedule(
    'believersmeet-pastoral-care-appointment-reminders',
    '*/15 * * * *',
    'SELECT public.run_pastoral_care_appointment_reminder_job();'
);

COMMENT ON TABLE public.pastoral_care_appointments IS
    'Appointment scheduling for a P2.1 request. Member sees and responds only to their own proposed appointment; only the currently assigned Pastor can propose or manage it.';
COMMENT ON TABLE public.pastoral_care_follow_up_notes IS
    'Restricted append-only operational follow-up notes for adult, non-clinical pastoral care. Only a currently assigned active Pastor can read or add notes; requester, Deacon, Church Admin and platform administrators have no note RPC.';
COMMENT ON TABLE public.pastoral_care_appointment_reminders IS
    'Idempotent 24-hour and 1-hour reminder queue for confirmed appointments. The worker sends generic notification wording only and respects optional email/push preferences through the existing notification outbox.';
COMMENT ON TABLE public.pastoral_care_workflow_events IS
    'Metadata-only P2.2 audit history. No case narrative, appointment text, notes, contact detail or clinical/safeguarding content is stored.';
COMMENT ON FUNCTION public.run_pastoral_care_appointment_reminder_job() IS
    'Database-owner-only 15-minute reminder worker. Sends generic notifications only for future confirmed appointments to active requester and currently assigned Pastor recipients.';

COMMIT;
