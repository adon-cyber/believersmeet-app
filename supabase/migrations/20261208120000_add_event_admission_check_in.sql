-- Event admission check-in for verified Paid tickets and explicitly Free coupons.
-- A manager must own the event. Check-ins are append-only and idempotent.
-- The table is not directly readable/writable by clients; use the secure RPC.

BEGIN;

CREATE TABLE IF NOT EXISTS public.event_admission_check_ins (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    event_id UUID NOT NULL REFERENCES public.events(id) ON DELETE RESTRICT,
    event_ticket_order_id UUID REFERENCES public.event_ticket_orders(id) ON DELETE RESTRICT,
    event_registration_id UUID REFERENCES public.event_registrations(id) ON DELETE RESTRICT,
    admission_type TEXT NOT NULL
        CHECK (admission_type IN ('paid_ticket', 'free_coupon')),
    admission_reference TEXT NOT NULL,
    checked_in_by UUID NOT NULL REFERENCES auth.users(id) ON DELETE RESTRICT,
    checked_in_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp(),
    created_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp(),
    CONSTRAINT event_admission_check_ins_one_source_chk CHECK (
        (event_ticket_order_id IS NOT NULL AND event_registration_id IS NULL)
        OR
        (event_ticket_order_id IS NULL AND event_registration_id IS NOT NULL)
    ),
    CONSTRAINT event_admission_check_ins_paid_type_chk CHECK (
        (admission_type = 'paid_ticket' AND event_ticket_order_id IS NOT NULL)
        OR
        (admission_type = 'free_coupon' AND event_registration_id IS NOT NULL)
    ),
    CONSTRAINT event_admission_check_ins_event_reference_key
        UNIQUE (event_id, admission_reference),
    CONSTRAINT event_admission_check_ins_ticket_order_key
        UNIQUE (event_ticket_order_id),
    CONSTRAINT event_admission_check_ins_registration_key
        UNIQUE (event_registration_id)
);

ALTER TABLE public.event_admission_check_ins ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON TABLE public.event_admission_check_ins FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.check_in_event_admission(
    p_event_id UUID,
    p_admission_reference TEXT
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_actor UUID := auth.uid();
    v_event RECORD;
    v_ticket RECORD;
    v_registration RECORD;
    v_existing RECORD;
    v_check_in RECORD;
    v_reference TEXT := pg_catalog.upper(pg_catalog.btrim(COALESCE(p_admission_reference, '')));
    v_admission_type TEXT;
    v_ticket_order_id UUID;
    v_registration_id UUID;
    v_inserted_rows INTEGER := 0;
BEGIN
    IF v_actor IS NULL OR NOT public.is_current_user_active() THEN
        RAISE EXCEPTION 'An active signed-in event administrator is required to check in admission.'
            USING ERRCODE = '42501';
    END IF;

    IF p_event_id IS NULL
       OR v_reference = ''
       OR pg_catalog.length(v_reference) > 128 THEN
        RAISE EXCEPTION 'Select an event and provide a valid ticket or coupon reference.'
            USING ERRCODE = '22023';
    END IF;

    SELECT e.id, e.title, e.pricing_type
      INTO v_event
      FROM public.events AS e
     WHERE e.id = p_event_id
       AND public.can_manage_event(e.id)
     FOR SHARE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'You are not authorised to check in attendees for this event.'
            USING ERRCODE = '42501';
    END IF;

    IF v_event.pricing_type = 'paid' THEN
        IF v_reference !~* '^BM-TICKET-[0-9a-f-]{36}$' THEN
            RAISE EXCEPTION 'Paid events require the issued BM-TICKET reference. Free coupons cannot be used for a Paid event.'
                USING ERRCODE = '22023';
        END IF;

        SELECT o.id, o.merchant_reference, o.payment_status, o.ticket_status,
               o.ticket_revoked_at
          INTO v_ticket
          FROM public.event_ticket_orders AS o
         WHERE o.event_id = p_event_id
           AND pg_catalog.upper(o.merchant_reference) = v_reference
         FOR SHARE;

        IF NOT FOUND THEN
            RAISE EXCEPTION 'No ticket order matches this reference for the selected event.'
                USING ERRCODE = 'P0002';
        END IF;

        IF v_ticket.payment_status IS DISTINCT FROM 'COMPLETED'
           OR v_ticket.ticket_status IS DISTINCT FROM 'ISSUED'
           OR v_ticket.ticket_revoked_at IS NOT NULL THEN
            RAISE EXCEPTION 'This paid ticket is not valid for admission. Payment must be completed, the ticket issued and the ticket not revoked.'
                USING ERRCODE = '55000';
        END IF;

        v_admission_type := 'paid_ticket';
        v_ticket_order_id := v_ticket.id;
    ELSIF v_event.pricing_type = 'free' THEN
        SELECT r.id, r.coupon_number, r.is_free, r.amount_paid
          INTO v_registration
          FROM public.event_registrations AS r
         WHERE r.event_id = p_event_id
           AND pg_catalog.upper(r.coupon_number) = v_reference
         FOR SHARE;

        IF NOT FOUND THEN
            RAISE EXCEPTION 'No Free-event coupon matches this reference for the selected event.'
                USING ERRCODE = 'P0002';
        END IF;

        IF v_registration.is_free IS DISTINCT FROM TRUE
           OR v_registration.amount_paid IS DISTINCT FROM 0 THEN
            RAISE EXCEPTION 'This registration is not a valid zero-value Free-event coupon.'
                USING ERRCODE = '55000';
        END IF;

        v_admission_type := 'free_coupon';
        v_registration_id := v_registration.id;
    ELSE
        RAISE EXCEPTION 'Admission check-in is unavailable until this event has an explicit Free or Paid price.'
            USING ERRCODE = '55000';
    END IF;

    INSERT INTO public.event_admission_check_ins (
        event_id,
        event_ticket_order_id,
        event_registration_id,
        admission_type,
        admission_reference,
        checked_in_by
    )
    VALUES (
        p_event_id,
        v_ticket_order_id,
        v_registration_id,
        v_admission_type,
        v_reference,
        v_actor
    )
    ON CONFLICT DO NOTHING;

    GET DIAGNOSTICS v_inserted_rows = ROW_COUNT;

    IF v_inserted_rows = 1 THEN
        SELECT ci.id, ci.checked_in_by, ci.checked_in_at
          INTO STRICT v_check_in
          FROM public.event_admission_check_ins AS ci
         WHERE ci.event_id = p_event_id
           AND ci.admission_reference = v_reference;

        RETURN pg_catalog.jsonb_build_object(
            'success', TRUE,
            'already_checked_in', FALSE,
            'event_id', p_event_id,
            'event_title', v_event.title,
            'admission_type', v_admission_type,
            'admission_reference', v_reference,
            'check_in_id', v_check_in.id,
            'checked_in_by', v_check_in.checked_in_by,
            'checked_in_at', v_check_in.checked_in_at
        );
    END IF;

    -- A duplicate scan is idempotent: report the original check-in and never
    -- create a second attendance record.
    SELECT ci.id, ci.admission_type, ci.checked_in_by, ci.checked_in_at
      INTO v_existing
      FROM public.event_admission_check_ins AS ci
     WHERE ci.event_id = p_event_id
       AND ci.admission_reference = v_reference
     FOR SHARE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'This admission source has already been checked in under another event reference.'
            USING ERRCODE = '23505';
    END IF;

    RETURN pg_catalog.jsonb_build_object(
        'success', TRUE,
        'already_checked_in', TRUE,
        'event_id', p_event_id,
        'event_title', v_event.title,
        'admission_type', v_existing.admission_type,
        'admission_reference', v_reference,
        'check_in_id', v_existing.id,
        'checked_in_by', v_existing.checked_in_by,
        'checked_in_at', v_existing.checked_in_at
    );
END;
$function$;

REVOKE ALL ON FUNCTION public.check_in_event_admission(UUID, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.check_in_event_admission(UUID, TEXT) TO authenticated;

COMMENT ON TABLE public.event_admission_check_ins
IS 'Append-only event admission check-ins for verified Paid tickets and explicit Free-event coupons.';

COMMENT ON FUNCTION public.check_in_event_admission(UUID, TEXT)
IS 'Checks in a valid Paid ticket or Free-event coupon for an event the authenticated user manages. Rejects pending, failed, revoked and legacy-unpriced admission; repeat check-ins return the original record idempotently.';

CREATE OR REPLACE FUNCTION public.get_event_admission_check_ins(
    p_event_id UUID
)
RETURNS TABLE (
    check_in_id UUID,
    admission_type TEXT,
    admission_reference TEXT,
    attendee_name TEXT,
    attendee_email TEXT,
    checked_in_by UUID,
    checked_in_by_name TEXT,
    checked_in_at TIMESTAMPTZ
)
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
    SELECT
        ci.id,
        ci.admission_type,
        ci.admission_reference,
        COALESCE(
            NULLIF(pg_catalog.btrim(paid_profile.full_name), ''),
            NULLIF(pg_catalog.btrim(free_profile.full_name), ''),
            'Attendee name not recorded'
        ),
        COALESCE(
            NULLIF(pg_catalog.btrim(paid_profile.email), ''),
            NULLIF(pg_catalog.btrim(free_profile.email), ''),
            'Attendee email not recorded'
        ),
        ci.checked_in_by,
        COALESCE(NULLIF(pg_catalog.btrim(checker.full_name), ''), 'Staff member'),
        ci.checked_in_at
      FROM public.event_admission_check_ins AS ci
      LEFT JOIN public.profiles AS checker
        ON checker.id = ci.checked_in_by
      LEFT JOIN public.event_ticket_orders AS o
        ON o.id = ci.event_ticket_order_id
      LEFT JOIN public.profiles AS paid_profile
        ON paid_profile.id = o.buyer_user_id
      LEFT JOIN public.event_registrations AS r
        ON r.id = ci.event_registration_id
      LEFT JOIN public.profiles AS free_profile
        ON free_profile.id = r.profile_id
     WHERE ci.event_id = p_event_id
       AND public.can_manage_event(p_event_id)
     ORDER BY ci.checked_in_at DESC, ci.id DESC
     LIMIT 100;
$function$;

REVOKE ALL ON FUNCTION public.get_event_admission_check_ins(UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_event_admission_check_ins(UUID) TO authenticated;

COMMENT ON FUNCTION public.get_event_admission_check_ins(UUID)
IS 'Returns the latest 100 admission check-ins, including attendee contact details, only to an authorised manager of the event. The underlying check-in table remains inaccessible directly to clients.';

COMMIT;
