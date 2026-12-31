-- Add branch-scoped event scheduling while preserving the existing M2
-- authorization path, private draft allowlist, EAT admission helper and
-- completed-ticket registration exception.
--
-- event_date is stored as midnight Africa/Kampala for the selected date.
-- event_start_time / event_end_time are Kampala local clock times.

BEGIN;

DO $preflight$
BEGIN
    IF current_user <> 'postgres' THEN
        RAISE EXCEPTION 'M2 branch event EAT schedule migration must be installed by postgres.';
    END IF;

    IF to_regclass('public.events') IS NULL
       OR to_regclass('private.event_drafts') IS NULL
       OR NOT EXISTS (
           SELECT 1 FROM information_schema.columns
            WHERE table_schema='public' AND table_name='events'
              AND column_name='event_start_time' AND data_type='time without time zone'
       )
       OR NOT EXISTS (
           SELECT 1 FROM information_schema.columns
            WHERE table_schema='public' AND table_name='events'
              AND column_name='event_end_time' AND data_type='time without time zone'
       ) THEN
        RAISE EXCEPTION 'The EAT event date/start/end columns and private event draft foundation are required.';
    END IF;

    IF to_regprocedure('public.create_event_with_capacity_for_branch_secure(uuid,text,text,timestamp with time zone,text,text,text,text,text,numeric,text,integer)') IS NULL
       OR to_regprocedure('public.save_event_draft_with_capacity_for_branch_secure(uuid,uuid,jsonb)') IS NULL
       OR to_regprocedure('public.publish_event_draft_with_capacity_for_branch_secure(uuid,uuid)') IS NULL THEN
        RAISE EXCEPTION 'The M2 branch-scoped event creation, capacity and draft RPCs are required.';
    END IF;

    IF to_regprocedure('private.event_ticket_admission_end_at(timestamp with time zone,time without time zone)') IS NULL
       OR to_regprocedure('public.check_event_active_before_registration()') IS NULL THEN
        RAISE EXCEPTION 'The EAT ticket admission boundary and registration trigger foundation are required.';
    END IF;
END;
$preflight$;

-- Direct publication: the existing M2 capacity-aware RPC remains the sole
-- authority for event-branch permissions, profile state, pricing and currency.
-- This wrapper adds only the two validated Kampala clock times.
CREATE OR REPLACE FUNCTION public.create_event_with_schedule_for_branch_secure(
    p_church_id uuid,
    p_title text,
    p_category text,
    p_event_date timestamptz,
    p_location text,
    p_description text,
    p_coupon_color text,
    p_image_url text,
    p_pricing_type text,
    p_ticket_price numeric,
    p_currency_code text,
    p_capacity integer,
    p_event_start_time time without time zone,
    p_event_end_time time without time zone
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_event_id uuid;
BEGIN
    IF p_event_date IS NULL
       OR p_event_start_time IS NULL
       OR p_event_end_time IS NULL
       OR p_event_end_time <= p_event_start_time THEN
        RAISE EXCEPTION 'Enter an event date, a start time and an end time later on the same day.'
            USING ERRCODE = '22023';
    END IF;

    v_event_id := public.create_event_with_capacity_for_branch_secure(
        p_church_id,
        p_title,
        p_category,
        p_event_date,
        p_location,
        p_description,
        p_coupon_color,
        p_image_url,
        p_pricing_type,
        p_ticket_price,
        p_currency_code,
        p_capacity
    );

    UPDATE public.events AS event_row
       SET event_start_time = p_event_start_time,
           event_end_time = p_event_end_time
     WHERE event_row.id = v_event_id
       AND event_row.church_id IS NOT DISTINCT FROM p_church_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'The new event could not be configured with its branch schedule.'
            USING ERRCODE = 'P0002';
    END IF;

    RETURN v_event_id;
END;
$function$;

ALTER FUNCTION public.create_event_with_schedule_for_branch_secure(
    uuid, text, text, timestamptz, text, text, text, text, text, numeric, text,
    integer, time without time zone, time without time zone
) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.create_event_with_schedule_for_branch_secure(
    uuid, text, text, timestamptz, text, text, text, text, text, numeric, text,
    integer, time without time zone, time without time zone
) FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.create_event_with_schedule_for_branch_secure(
    uuid, text, text, timestamptz, text, text, text, text, text, numeric, text,
    integer, time without time zone, time without time zone
) TO authenticated;

COMMENT ON FUNCTION public.create_event_with_schedule_for_branch_secure(
    uuid, text, text, timestamptz, text, text, text, text, text, numeric, text,
    integer, time without time zone, time without time zone
) IS
    'Creates an event only through the existing M2 branch-authorized capacity and pricing RPC, then stores validated Africa/Kampala start/end clock times in the same transaction.';

-- Draft creation/update: the M2 branch draft RPC still owns branch eligibility
-- and its explicit JSON allowlist. This wrapper adds only the validated schedule
-- fields after that secure allowlist has been applied.
CREATE OR REPLACE FUNCTION public.save_event_draft_with_schedule_for_branch_secure(
    p_church_id uuid,
    p_draft_id uuid,
    p_payload jsonb
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_start_time time without time zone;
    v_end_time time without time zone;
    v_draft_id uuid;
BEGIN
    IF p_payload IS NULL
       OR pg_catalog.jsonb_typeof(p_payload) IS DISTINCT FROM 'object' THEN
        RAISE EXCEPTION 'Event draft data must be a JSON object.'
            USING ERRCODE = '22023';
    END IF;

    BEGIN
        v_start_time := NULLIF(pg_catalog.btrim(COALESCE(p_payload->>'event_start_time', '')), '')::time;
        v_end_time := NULLIF(pg_catalog.btrim(COALESCE(p_payload->>'event_end_time', '')), '')::time;
    EXCEPTION
        WHEN invalid_text_representation OR datetime_field_overflow THEN
            RAISE EXCEPTION 'Enter valid event start and end times in Kampala time.'
                USING ERRCODE = '22023';
    END;

    IF v_start_time IS NULL
       OR v_end_time IS NULL
       OR v_end_time <= v_start_time THEN
        RAISE EXCEPTION 'Event drafts must include both times, with the end time later than the start time.'
            USING ERRCODE = '22023';
    END IF;

    v_draft_id := public.save_event_draft_with_capacity_for_branch_secure(
        p_church_id,
        p_draft_id,
        p_payload
    );

    UPDATE private.event_drafts AS draft
       SET payload = draft.payload || pg_catalog.jsonb_build_object(
               'event_start_time', v_start_time,
               'event_end_time', v_end_time
           ),
           updated_at = pg_catalog.clock_timestamp()
     WHERE draft.id = v_draft_id
       AND draft.church_id IS NOT DISTINCT FROM p_church_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'The event draft could not be updated with its validated Kampala schedule.'
            USING ERRCODE = '42501';
    END IF;

    RETURN v_draft_id;
END;
$function$;

ALTER FUNCTION public.save_event_draft_with_schedule_for_branch_secure(uuid, uuid, jsonb)
    OWNER TO postgres;
REVOKE ALL ON FUNCTION public.save_event_draft_with_schedule_for_branch_secure(uuid, uuid, jsonb)
    FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.save_event_draft_with_schedule_for_branch_secure(uuid, uuid, jsonb)
    TO authenticated;

COMMENT ON FUNCTION public.save_event_draft_with_schedule_for_branch_secure(uuid, uuid, jsonb) IS
    'Saves only through the M2 branch-scoped, allowlisted draft RPC and persists validated Africa/Kampala start/end clock times for the selected branch.';

-- Draft publication: lock and validate the requested branch draft, then delegate
-- to the existing M2 capacity-aware publication RPC. That existing function
-- rechecks branch authorization and creator/role eligibility before publication.
CREATE OR REPLACE FUNCTION public.publish_event_draft_with_schedule_for_branch_secure(
    p_church_id uuid,
    p_draft_id uuid
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_profile_id uuid;
    v_draft_church_id uuid;
    v_existing_created_by uuid;
    v_payload jsonb;
    v_start_time time without time zone;
    v_end_time time without time zone;
    v_event_id uuid;
BEGIN
    IF v_actor_id IS NULL OR p_draft_id IS NULL THEN
        RAISE EXCEPTION 'Authentication and a valid event draft are required.'
            USING ERRCODE = '42501';
    END IF;

    -- Check branch-level management authority before reading the protected
    -- draft payload. This mirrors the underlying M2 branch publish contract.
    SELECT profile.id
      INTO v_profile_id
      FROM public.profiles AS profile
     WHERE profile.id = v_actor_id
       AND profile.status = 'active'
       AND COALESCE(profile.is_blocked, false) = false;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'An active, unblocked profile is required.'
            USING ERRCODE = '42501';
    END IF;

    IF p_church_id IS NOT NULL THEN
        IF NOT public.can_create_event(p_church_id, NULL, v_actor_id, v_profile_id) THEN
            RAISE EXCEPTION 'You are not authorised to publish an event for this branch.'
                USING ERRCODE = '42501';
        END IF;
    ELSIF NOT public.is_super_admin() THEN
        RAISE EXCEPTION 'Only a Super Admin can publish a platform-wide event.'
            USING ERRCODE = '42501';
    END IF;

    SELECT draft.church_id, draft.created_by, draft.payload
      INTO v_draft_church_id, v_existing_created_by, v_payload
      FROM private.event_drafts AS draft
     WHERE draft.id = p_draft_id
     FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'The event draft was not found.'
            USING ERRCODE = 'P0002';
    END IF;

    IF v_draft_church_id IS DISTINCT FROM p_church_id
       OR (
            v_draft_church_id IS NULL
            AND v_existing_created_by IS DISTINCT FROM v_actor_id
       ) THEN
        RAISE EXCEPTION 'The selected branch does not match this event draft.'
            USING ERRCODE = '42501';
    END IF;

    BEGIN
        v_start_time := NULLIF(pg_catalog.btrim(COALESCE(v_payload->>'event_start_time', '')), '')::time;
        v_end_time := NULLIF(pg_catalog.btrim(COALESCE(v_payload->>'event_end_time', '')), '')::time;
    EXCEPTION
        WHEN invalid_text_representation OR datetime_field_overflow THEN
            RAISE EXCEPTION 'The saved event draft has an invalid Kampala schedule.'
                USING ERRCODE = '22023';
    END;

    IF v_start_time IS NULL
       OR v_end_time IS NULL
       OR v_end_time <= v_start_time THEN
        RAISE EXCEPTION 'Add an event start time and a later end time before publishing.'
            USING ERRCODE = '22023';
    END IF;

    v_event_id := public.publish_event_draft_with_capacity_for_branch_secure(
        p_church_id,
        p_draft_id
    );

    UPDATE public.events AS event_row
       SET event_start_time = v_start_time,
           event_end_time = v_end_time
     WHERE event_row.id = v_event_id
       AND event_row.church_id IS NOT DISTINCT FROM p_church_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'The published event could not be configured with its Kampala schedule.'
            USING ERRCODE = 'P0002';
    END IF;

    RETURN v_event_id;
END;
$function$;

ALTER FUNCTION public.publish_event_draft_with_schedule_for_branch_secure(uuid, uuid)
    OWNER TO postgres;
REVOKE ALL ON FUNCTION public.publish_event_draft_with_schedule_for_branch_secure(uuid, uuid)
    FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.publish_event_draft_with_schedule_for_branch_secure(uuid, uuid)
    TO authenticated;

COMMENT ON FUNCTION public.publish_event_draft_with_schedule_for_branch_secure(uuid, uuid) IS
    'Publishes only through the M2 branch-scoped capacity-aware RPC and publishes the saved Africa/Kampala schedule atomically.';

-- Registration closure must use the same Kampala next-midnight boundary as
-- free-coupon validity. Preserve the existing exception for a valid completed
-- and issued paid ticket order created before that boundary.
CREATE OR REPLACE FUNCTION public.check_event_active_before_registration()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    target_event_date timestamptz;
    event_deadline timestamptz;
    v_valid_ticket_order_id uuid;
BEGIN
    IF TG_OP = 'UPDATE'
       AND OLD.event_id IS NOT DISTINCT FROM NEW.event_id THEN
        RETURN NEW;
    END IF;

    SELECT event_row.event_date
      INTO target_event_date
      FROM public.events AS event_row
     WHERE event_row.id = NEW.event_id;

    IF NOT FOUND THEN
        RETURN NEW;
    END IF;

    event_deadline := private.event_ticket_admission_end_at(target_event_date, NULL);

    IF event_deadline IS NOT NULL
       AND pg_catalog.clock_timestamp() >= event_deadline THEN
        SELECT ticket_order.id
          INTO v_valid_ticket_order_id
          FROM public.event_ticket_orders AS ticket_order
          JOIN public.transactions AS transaction_row
            ON transaction_row.id = ticket_order.transaction_id
         WHERE ticket_order.id = NEW.event_ticket_order_id
           AND ticket_order.event_id = NEW.event_id
           AND ticket_order.buyer_user_id = NEW.profile_id
           AND NEW.user_id = ticket_order.buyer_user_id
           AND NEW.is_free IS FALSE
           AND NEW.coupon_number IS NULL
           AND NEW.amount_paid IS NOT DISTINCT FROM ticket_order.amount
           AND ticket_order.created_at < event_deadline
           AND ticket_order.payment_status = 'COMPLETED'
           AND ticket_order.ticket_status = 'ISSUED'
           AND transaction_row.status = 'COMPLETED'
           AND transaction_row.payment_type = 'event_ticket'
           AND (
                pg_catalog.lower(COALESCE(transaction_row.payment_method, '')) = 'pesapal'
                OR (
                    pg_catalog.lower(COALESCE(transaction_row.payment_method, '')) IN (
                        'cash', 'mobile_money', 'bank_transfer', 'cheque', 'pos_card', 'other'
                    )
                    AND EXISTS (
                        SELECT 1
                          FROM private.event_ticket_manual_payments AS manual_payment
                         WHERE manual_payment.order_id = ticket_order.id
                           AND manual_payment.transaction_id = transaction_row.id
                           AND manual_payment.status = 'approved'
                    )
                )
           )
           AND transaction_row.user_id = ticket_order.buyer_user_id
           AND transaction_row.merchant_reference = ticket_order.merchant_reference
           AND transaction_row.amount = ticket_order.amount
           AND pg_catalog.upper(COALESCE(transaction_row.currency, 'UGX')) = ticket_order.currency_code
         LIMIT 1;

        IF v_valid_ticket_order_id IS NULL THEN
            RAISE EXCEPTION 'Registration closed: This event has ended.';
        END IF;
    END IF;

    RETURN NEW;
END;
$function$;

ALTER FUNCTION public.check_event_active_before_registration() OWNER TO postgres;
COMMENT ON FUNCTION public.check_event_active_before_registration() IS
    'Closes new event registrations at midnight Africa/Kampala after the event date, while preserving registration sync for a previously created, fully paid and issued ticket order.';

COMMIT;
