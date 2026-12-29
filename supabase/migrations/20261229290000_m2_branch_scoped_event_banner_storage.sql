-- M2.4-F2C: public event banner bucket with branch-scoped write access.
-- This migration replaces only the draft-save function's path validator and
-- creates the events bucket and upload/delete policies.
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
 AND CASE
  WHEN split_part(name,'_',1)='platform' THEN public.is_super_admin()
  ELSE public.can_create_event(split_part(name,'_',1)::uuid,NULL,auth.uid(),auth.uid())
 END
);

DROP POLICY IF EXISTS event_banners_authorized_delete ON storage.objects;
CREATE POLICY event_banners_authorized_delete
ON storage.objects FOR DELETE TO authenticated
USING (
 bucket_id='events'
 AND name ~* '^([0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}|platform)_([0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12})_[0-9]{1,16}_[A-Za-z0-9._-]{1,180}$'
 AND CASE
  WHEN split_part(name,'_',1)='platform' THEN public.is_super_admin()
  ELSE public.can_create_event(split_part(name,'_',1)::uuid,NULL,auth.uid(),auth.uid())
 END
);

COMMIT;
