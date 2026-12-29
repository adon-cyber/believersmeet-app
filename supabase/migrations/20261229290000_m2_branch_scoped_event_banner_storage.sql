-- M2.4-F2C: secure public event banner bucket with branch-scoped writes.
-- Banner URLs remain public for attendee event pages; upload and delete are
-- restricted to authorized managers of the exact owning branch.
BEGIN;

DO $preflight$
BEGIN
 IF to_regprocedure('public.can_create_event(uuid,uuid,uuid,uuid)') IS NULL
    OR to_regprocedure('public.save_event_draft_for_branch_secure(uuid,uuid,jsonb)') IS NULL
    OR to_regprocedure('public.is_super_admin()') IS NULL THEN
  RAISE EXCEPTION 'M2.4-F2C requires the branch-aware event draft and authorization functions.';
 END IF;
 IF to_regclass('storage.buckets') IS NULL OR to_regclass('storage.objects') IS NULL THEN
  RAISE EXCEPTION 'Supabase Storage tables are not available.';
 END IF;
END;
$preflight$;

CREATE OR REPLACE FUNCTION public.save_event_draft_for_branch_secure(p_church_id uuid, p_draft_id uuid, p_payload jsonb)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_profile_id uuid;
    v_church_id uuid;
    v_existing_church_id uuid;
    v_existing_created_by uuid;
    v_draft_id uuid;
    v_payload jsonb;
    v_title text;
    v_category text;
    v_event_date text;
    v_location text;
    v_description text;
    v_coupon_color text;
    v_image_url text;
    v_image_path text;
    v_pricing_type text;
    v_ticket_price text;
    v_currency_code text;
BEGIN
    IF v_actor_id IS NULL THEN
        RAISE EXCEPTION 'Authentication is required to save an event draft.'
            USING ERRCODE = '42501';
    END IF;

    IF p_payload IS NULL OR pg_catalog.jsonb_typeof(p_payload) <> 'object' THEN
        RAISE EXCEPTION 'Event draft data must be a JSON object.'
            USING ERRCODE = '22023';
    END IF;

    SELECT profile.id INTO v_profile_id
      FROM public.profiles AS profile
     WHERE profile.id = v_actor_id
       AND profile.status = 'active'
       AND COALESCE(profile.is_blocked, false) = false;

    v_church_id := p_church_id;

    IF NOT FOUND OR NOT public.can_create_event(v_church_id, NULL, v_actor_id, v_profile_id) THEN
        RAISE EXCEPTION 'You are not authorised to save an event draft for this church.'
            USING ERRCODE = '42501';
    END IF;

    -- Rebuild the JSON from an explicit allowlist. Never persist arbitrary client keys.
    v_title := NULLIF(pg_catalog.btrim(COALESCE(p_payload->>'title', '')), '');
    v_category := NULLIF(pg_catalog.btrim(COALESCE(p_payload->>'category', '')), '');
    v_event_date := NULLIF(pg_catalog.btrim(COALESCE(p_payload->>'event_date', '')), '');
    v_location := NULLIF(pg_catalog.btrim(COALESCE(p_payload->>'location', '')), '');
    v_description := NULLIF(pg_catalog.btrim(COALESCE(p_payload->>'description', '')), '');
    v_coupon_color := COALESCE(NULLIF(pg_catalog.btrim(COALESCE(p_payload->>'coupon_color', '')), ''), '#2563eb');
    v_image_url := NULLIF(pg_catalog.btrim(COALESCE(p_payload->>'image_url', '')), '');
    v_image_path := NULLIF(pg_catalog.btrim(COALESCE(p_payload->>'image_path', '')), '');
    v_pricing_type := NULLIF(pg_catalog.lower(pg_catalog.btrim(COALESCE(p_payload->>'pricing_type', ''))), '');
    v_ticket_price := NULLIF(pg_catalog.btrim(COALESCE(p_payload->>'ticket_price', '')), '');
    v_currency_code := NULLIF(pg_catalog.upper(pg_catalog.btrim(COALESCE(p_payload->>'currency_code', ''))), '');

    IF v_category IS NOT NULL
       AND v_category NOT IN ('Fellowship', 'Bible Study', 'Singles Meetup', 'Conference', 'Outreach') THEN
        RAISE EXCEPTION 'Select a valid event category.'
            USING ERRCODE = '22023';
    END IF;

    IF v_coupon_color !~ '^#[0-9A-Fa-f]{6}$' THEN
        RAISE EXCEPTION 'Coupon color must be a six-digit hexadecimal color.'
            USING ERRCODE = '22023';
    END IF;

    IF v_image_url IS NOT NULL AND v_image_url !~ '^https?://' THEN
        RAISE EXCEPTION 'Event image URL must use HTTP or HTTPS.'
            USING ERRCODE = '22023';
    END IF;

    IF v_image_path IS NOT NULL AND v_image_path !~* '^events/([0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}|platform)_([0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12})_[0-9]{1,16}_[A-Za-z0-9._-]{1,180}$' THEN
        RAISE EXCEPTION 'Event banner storage path is invalid.'
            USING ERRCODE = '22023';
    END IF;

    IF v_pricing_type IS NOT NULL AND v_pricing_type NOT IN ('free', 'paid') THEN
        RAISE EXCEPTION 'Choose whether this event is Free or Paid.'
            USING ERRCODE = '22023';
    END IF;

    IF v_currency_code IS NOT NULL THEN
        IF v_currency_code !~ '^[A-Z]{3}$' THEN
            RAISE EXCEPTION 'Choose a valid ISO event currency.'
                USING ERRCODE = '22023';
        END IF;

        IF v_church_id IS NOT NULL THEN
            PERFORM 1
              FROM public.accounting_church_currencies AS enabled
              JOIN public.accounting_currency_catalog AS currency
                ON currency.currency_code = enabled.currency_code
             WHERE enabled.church_id = v_church_id
               AND enabled.currency_code = v_currency_code
               AND enabled.is_enabled IS TRUE
               AND currency.is_current IS TRUE
               AND currency.is_platform_supported IS TRUE
               AND currency.iso_item_type = 'currency'
               AND currency.is_fund IS FALSE
               AND currency.minor_unit_exponent BETWEEN 0 AND 6
               AND (currency.valid_from IS NULL OR currency.valid_from <= CURRENT_DATE)
               AND (currency.valid_to IS NULL OR currency.valid_to >= CURRENT_DATE);
        ELSIF public.is_super_admin() THEN
            PERFORM 1
              FROM public.accounting_currency_catalog AS currency
             WHERE currency.currency_code = v_currency_code
               AND currency.is_current IS TRUE
               AND currency.is_platform_supported IS TRUE
               AND currency.iso_item_type = 'currency'
               AND currency.is_fund IS FALSE
               AND currency.minor_unit_exponent BETWEEN 0 AND 6
               AND (currency.valid_from IS NULL OR currency.valid_from <= CURRENT_DATE)
               AND (currency.valid_to IS NULL OR currency.valid_to >= CURRENT_DATE);
        END IF;

        IF NOT FOUND THEN
            RAISE EXCEPTION 'Currency % is not currently enabled and supported for this event creator.', v_currency_code
                USING ERRCODE = '22023';
        END IF;
    END IF;

    v_payload := pg_catalog.jsonb_strip_nulls(pg_catalog.jsonb_build_object(
        'title', v_title,
        'category', v_category,
        'event_date', v_event_date,
        'location', v_location,
        'description', v_description,
        'coupon_color', v_coupon_color,
        'image_url', v_image_url,
        'image_path', v_image_path,
        'pricing_type', v_pricing_type,
        'ticket_price', v_ticket_price,
        'currency_code', v_currency_code
    ));

    IF p_draft_id IS NULL THEN
        INSERT INTO private.event_drafts (church_id, created_by, payload)
        VALUES (v_church_id, v_actor_id, v_payload)
        RETURNING id INTO v_draft_id;
    ELSE
        SELECT draft.church_id, draft.created_by
          INTO v_existing_church_id, v_existing_created_by
          FROM private.event_drafts AS draft
         WHERE draft.id = p_draft_id
         FOR UPDATE;

        IF NOT FOUND THEN
            RAISE EXCEPTION 'The event draft was not found.'
                USING ERRCODE = 'P0002';
        END IF;

        IF NOT (
            (
                v_existing_church_id IS NOT NULL
                AND v_existing_church_id = v_church_id
                AND public.can_create_event(v_existing_church_id, NULL, v_actor_id, v_profile_id)
            )
            OR (
                v_existing_church_id IS NULL
                AND v_church_id IS NULL
                AND v_existing_created_by = v_actor_id
                AND public.is_super_admin()
            )
        ) THEN
            RAISE EXCEPTION 'You are not authorised to edit this event draft.'
                USING ERRCODE = '42501';
        END IF;

        UPDATE private.event_drafts
           SET payload = v_payload,
               updated_at = pg_catalog.clock_timestamp()
         WHERE id = p_draft_id
        RETURNING id INTO v_draft_id;
    END IF;

    RETURN v_draft_id;
END;
$function$
;

CREATE OR REPLACE FUNCTION public.list_event_drafts_for_branch_secure(p_church_id uuid)
 RETURNS TABLE(id uuid, payload jsonb, created_at timestamp with time zone, updated_at timestamp with time zone)
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_profile_id uuid;
    v_church_id uuid;
    v_is_super_admin boolean;
BEGIN
    IF v_actor_id IS NULL THEN
        RAISE EXCEPTION 'Authentication is required to list event drafts.'
            USING ERRCODE = '42501';
    END IF;

    SELECT profile.id INTO v_profile_id
      FROM public.profiles AS profile
     WHERE profile.id = v_actor_id
       AND profile.status = 'active'
       AND COALESCE(profile.is_blocked, false) = false;

    v_church_id := p_church_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'An active, unblocked profile is required.'
            USING ERRCODE = '42501';
    END IF;

    v_is_super_admin := public.is_super_admin();

    IF NOT v_is_super_admin
       AND NOT public.can_create_event(v_church_id, NULL, v_actor_id, v_profile_id) THEN
        RAISE EXCEPTION 'You are not authorised to list event drafts.'
            USING ERRCODE = '42501';
    END IF;

    RETURN QUERY
    SELECT draft.id, draft.church_id, draft.payload, draft.created_at, draft.updated_at
      FROM private.event_drafts AS draft
     WHERE (
         (draft.church_id = v_church_id AND v_church_id IS NOT NULL)
         OR (
             draft.church_id IS NULL
             AND draft.created_by = v_actor_id
             AND v_is_super_admin IS TRUE
         )
     )
     ORDER BY draft.updated_at DESC;
END;
$function$
;;

CREATE OR REPLACE FUNCTION public.delete_event_draft_for_branch_secure(p_church_id uuid, p_draft_id uuid)
 RETURNS text
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_profile_id uuid;
    v_church_id uuid;
    v_existing_church_id uuid;
    v_existing_created_by uuid;
    v_image_path text;
BEGIN
    IF v_actor_id IS NULL OR p_draft_id IS NULL THEN
        RAISE EXCEPTION 'Authentication and a valid event draft are required.'
            USING ERRCODE = '42501';
    END IF;

    SELECT profile.id INTO v_profile_id
      FROM public.profiles AS profile
     WHERE profile.id = v_actor_id
       AND profile.status = 'active'
       AND COALESCE(profile.is_blocked, false) = false;

    v_church_id := p_church_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'An active, unblocked profile is required.'
            USING ERRCODE = '42501';
    END IF;

    SELECT draft.church_id, draft.created_by, draft.payload->>'image_path'
      INTO v_existing_church_id, v_existing_created_by, v_image_path
      FROM private.event_drafts AS draft
     WHERE draft.id = p_draft_id
     FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'The event draft was not found.'
            USING ERRCODE = 'P0002';
    END IF;

    IF NOT (
        (
            v_existing_church_id IS NOT NULL
            AND v_existing_church_id = v_church_id
            AND public.can_create_event(v_existing_church_id, NULL, v_actor_id, v_profile_id)
        )
        OR (
            v_existing_church_id IS NULL
            AND v_church_id IS NULL
            AND v_existing_created_by = v_actor_id
            AND public.is_super_admin()
        )
    ) THEN
        RAISE EXCEPTION 'You are not authorised to delete this event draft.'
            USING ERRCODE = '42501';
    END IF;

    DELETE FROM private.event_drafts WHERE id = p_draft_id;
    RETURN v_image_path;
END;
$function$
;

CREATE OR REPLACE FUNCTION public.publish_event_draft_for_branch_secure(p_church_id uuid, p_draft_id uuid)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_profile_id uuid;
    v_church_id uuid;
    v_existing_church_id uuid;
    v_existing_created_by uuid;
    v_payload jsonb;
    v_title text;
    v_category text;
    v_event_date timestamptz;
    v_location text;
    v_description text;
    v_coupon_color text;
    v_image_url text;
    v_pricing_type text;
    v_ticket_price numeric;
    v_currency_code text;
    v_event_id uuid;
BEGIN
    IF v_actor_id IS NULL OR p_draft_id IS NULL THEN
        RAISE EXCEPTION 'Authentication and a valid event draft are required.'
            USING ERRCODE = '42501';
    END IF;

    SELECT profile.id INTO v_profile_id
      FROM public.profiles AS profile
     WHERE profile.id = v_actor_id
       AND profile.status = 'active'
       AND COALESCE(profile.is_blocked, false) = false;

    v_church_id := p_church_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'An active, unblocked profile is required.'
            USING ERRCODE = '42501';
    END IF;

    SELECT draft.church_id, draft.created_by, draft.payload
      INTO v_existing_church_id, v_existing_created_by, v_payload
      FROM private.event_drafts AS draft
     WHERE draft.id = p_draft_id
     FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'The event draft was not found.'
            USING ERRCODE = 'P0002';
    END IF;

    IF NOT (
        (
            v_existing_church_id IS NOT NULL
            AND v_existing_church_id = v_church_id
            AND public.can_create_event(v_existing_church_id, NULL, v_actor_id, v_profile_id)
        )
        OR (
            v_existing_church_id IS NULL
            AND v_church_id IS NULL
            AND v_existing_created_by = v_actor_id
            AND public.is_super_admin()
        )
    ) THEN
        RAISE EXCEPTION 'You are not authorised to publish this event draft.'
            USING ERRCODE = '42501';
    END IF;

    v_title := NULLIF(pg_catalog.btrim(COALESCE(v_payload->>'title', '')), '');
    v_category := NULLIF(pg_catalog.btrim(COALESCE(v_payload->>'category', '')), '');
    v_location := NULLIF(pg_catalog.btrim(COALESCE(v_payload->>'location', '')), '');
    v_description := NULLIF(pg_catalog.btrim(COALESCE(v_payload->>'description', '')), '');
    v_coupon_color := COALESCE(NULLIF(pg_catalog.btrim(COALESCE(v_payload->>'coupon_color', '')), ''), '#2563eb');
    v_image_url := NULLIF(pg_catalog.btrim(COALESCE(v_payload->>'image_url', '')), '');
    v_pricing_type := pg_catalog.lower(pg_catalog.btrim(COALESCE(v_payload->>'pricing_type', '')));
    v_currency_code := pg_catalog.upper(pg_catalog.btrim(COALESCE(v_payload->>'currency_code', '')));

    IF v_title IS NULL OR v_location IS NULL OR v_description IS NULL
       OR v_category IS NULL OR v_category NOT IN ('Fellowship', 'Bible Study', 'Singles Meetup', 'Conference', 'Outreach') THEN
        RAISE EXCEPTION 'Complete the event title, category, location and description before publishing.'
            USING ERRCODE = '22023';
    END IF;

    BEGIN
        v_event_date := NULLIF(pg_catalog.btrim(COALESCE(v_payload->>'event_date', '')), '')::timestamptz;
    EXCEPTION
        WHEN invalid_datetime_format OR datetime_field_overflow THEN
            RAISE EXCEPTION 'Enter a valid event date and time before publishing.'
                USING ERRCODE = '22023';
    END;

    IF v_event_date IS NULL THEN
        RAISE EXCEPTION 'Enter an event date and time before publishing.'
            USING ERRCODE = '22023';
    END IF;

    IF v_pricing_type NOT IN ('free', 'paid') THEN
        RAISE EXCEPTION 'Choose whether this event is Free or Paid before publishing.'
            USING ERRCODE = '22023';
    END IF;

    IF v_currency_code !~ '^[A-Z]{3}$' THEN
        RAISE EXCEPTION 'Choose an event ticket currency before publishing.'
            USING ERRCODE = '22023';
    END IF;

    IF v_pricing_type = 'free' THEN
        v_ticket_price := 0;
    ELSE
        IF COALESCE(v_payload->>'ticket_price', '') !~ '^([0-9]{1,16})(\.[0-9]{1,6})?$' THEN
            RAISE EXCEPTION 'Enter a valid positive ticket price before publishing.'
                USING ERRCODE = '22023';
        END IF;
        v_ticket_price := (v_payload->>'ticket_price')::numeric;
        IF v_ticket_price <= 0 THEN
            RAISE EXCEPTION 'A Paid event must have a ticket price greater than zero.'
                USING ERRCODE = '22023';
        END IF;
    END IF;

    v_event_id := public.create_event_for_branch_secure(
        v_church_id,
        v_title,
        v_category,
        v_event_date,
        v_location,
        v_description,
        v_coupon_color,
        v_image_url,
        v_pricing_type,
        v_ticket_price,
        v_currency_code
    );

    DELETE FROM private.event_drafts WHERE id = p_draft_id;
    RETURN v_event_id;
END;
$function$
;;

CREATE OR REPLACE FUNCTION public.save_event_draft_with_capacity_for_branch_secure(p_church_id uuid,p_draft_id uuid,p_payload jsonb)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE v_capacity integer; v_draft_id uuid;
BEGIN
 IF p_payload IS NULL OR pg_catalog.jsonb_typeof(p_payload) IS DISTINCT FROM 'object' THEN
  RAISE EXCEPTION 'Event draft data must be a JSON object.' USING ERRCODE='22023';
 END IF;
 v_capacity:=private.parse_event_capacity(p_payload->>'capacity');
 v_draft_id:=public.save_event_draft_for_branch_secure(p_church_id,p_draft_id,p_payload);
 UPDATE private.event_drafts d SET payload=d.payload||pg_catalog.jsonb_build_object('capacity',v_capacity),
   updated_at=pg_catalog.clock_timestamp()
  WHERE d.id=v_draft_id AND d.church_id IS NOT DISTINCT FROM p_church_id AND d.created_by=auth.uid();
 IF NOT FOUND THEN RAISE EXCEPTION 'The event draft could not be updated with its validated capacity.' USING ERRCODE='42501'; END IF;
 RETURN v_draft_id;
END;
$function$;

ALTER FUNCTION public.save_event_draft_for_branch_secure(uuid,uuid,jsonb) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.save_event_draft_for_branch_secure(uuid,uuid,jsonb)
 FROM PUBLIC,anon,authenticated,service_role;
GRANT EXECUTE ON FUNCTION public.save_event_draft_for_branch_secure(uuid,uuid,jsonb)
 TO authenticated;

INSERT INTO storage.buckets(id,name,public,file_size_limit,allowed_mime_types)
VALUES('events','events',true,5242880,ARRAY['image/jpeg','image/png','image/webp','image/gif']::text[])
ON CONFLICT(id) DO UPDATE
SET name=EXCLUDED.name,public=true,file_size_limit=EXCLUDED.file_size_limit,
    allowed_mime_types=EXCLUDED.allowed_mime_types;

DROP POLICY IF EXISTS event_banners_authorized_upload ON storage.objects;
CREATE POLICY event_banners_authorized_upload
ON storage.objects FOR INSERT TO authenticated
WITH CHECK (
 bucket_id='events'
 AND name ~* '^([0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}|platform)_([0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12})_[0-9]{1,16}_[A-Za-z0-9._-]{1,180}$'
 AND split_part(name,'_',2)=auth.uid()::text
 AND (
  (split_part(name,'_',1)='platform' AND public.is_super_admin())
  OR (split_part(name,'_',1)<>'platform'
      AND public.can_create_event(split_part(name,'_',1)::uuid,NULL,auth.uid(),auth.uid()))
 )
);

DROP POLICY IF EXISTS event_banners_authorized_delete ON storage.objects;
CREATE POLICY event_banners_authorized_delete
ON storage.objects FOR DELETE TO authenticated
USING (
 bucket_id='events'
 AND name ~* '^([0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}|platform)_([0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12})_[0-9]{1,16}_[A-Za-z0-9._-]{1,180}$'
 AND (
  (split_part(name,'_',1)='platform' AND public.is_super_admin())
  OR (split_part(name,'_',1)<>'platform'
      AND public.can_create_event(split_part(name,'_',1)::uuid,NULL,auth.uid(),auth.uid()))
 )
);

COMMIT;
