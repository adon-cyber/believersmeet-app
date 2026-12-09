-- Singles Corner engineering hardening tranche 1.
-- Manual and discovery blocks share a single authenticated RPC. Report limits
-- are enforced by a trigger so both that RPC and direct table inserts share
-- the same serialized, per-reporter rolling window. Profile fields and the
-- voluntary faith declaration are saved in one database transaction.

BEGIN;

-- -----------------------------------------------------------------------------
-- Unified blocking: remove the direct insert path and accept either an opaque
-- discovery ID or the known member ID supplied by the manual safety form.
-- -----------------------------------------------------------------------------

REVOKE INSERT ON TABLE public.singles_blocks
    FROM PUBLIC, anon, authenticated;
REVOKE INSERT (blocker_user_id, blocked_user_id)
    ON public.singles_blocks FROM PUBLIC, anon, authenticated;
DROP POLICY IF EXISTS singles_blocks_insert_own ON public.singles_blocks;

DROP FUNCTION IF EXISTS public.block_singles_member(uuid);

CREATE FUNCTION public.block_singles_member(
    p_target_id uuid,
    p_target_is_discovery_id boolean
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_user_id uuid := auth.uid();
    v_target_id uuid;
BEGIN
    IF v_user_id IS NULL THEN
        RAISE EXCEPTION 'Authentication is required.' USING ERRCODE = '42501';
    END IF;
    IF p_target_id IS NULL OR p_target_is_discovery_id IS NULL THEN
        RAISE EXCEPTION 'Choose a member to block.' USING ERRCODE = '22023';
    END IF;

    IF p_target_is_discovery_id THEN
        SELECT settings.user_id
          INTO v_target_id
          FROM private.singles_discovery_settings AS settings
         WHERE settings.discovery_public_id = p_target_id;
    ELSE
        v_target_id := p_target_id;
        PERFORM 1 FROM auth.users AS target WHERE target.id = v_target_id;
        IF NOT FOUND THEN
            v_target_id := NULL;
        END IF;
    END IF;

    IF v_target_id IS NULL OR v_target_id = v_user_id THEN
        RAISE EXCEPTION 'Member could not be blocked.' USING ERRCODE = 'P0002';
    END IF;

    -- Match the pair lock used by record_singles_interest so a like cannot
    -- race with either manual or discovery-card blocking.
    PERFORM pg_catalog.pg_advisory_xact_lock(
        pg_catalog.hashtextextended(
            LEAST(v_user_id::text, v_target_id::text) || ':' ||
            GREATEST(v_user_id::text, v_target_id::text),
            0
        )
    );

    INSERT INTO public.singles_blocks(blocker_user_id, blocked_user_id)
    VALUES (v_user_id, v_target_id)
    ON CONFLICT (blocker_user_id, blocked_user_id) DO NOTHING;

    UPDATE private.singles_matches
       SET match_state = 'ended',
           ended_at = pg_catalog.clock_timestamp(),
           ended_by = v_user_id,
           end_reason = 'blocked'
     WHERE match_state = 'active'
       AND user_low_id = LEAST(v_user_id, v_target_id)
       AND user_high_id = GREATEST(v_user_id, v_target_id);
EXCEPTION
    WHEN SQLSTATE '42501' OR SQLSTATE '22023' OR SQLSTATE 'P0002' THEN
        RAISE;
    WHEN OTHERS THEN
        RAISE LOG 'Singles block operation failed (SQLSTATE=%)', SQLSTATE;
        RAISE EXCEPTION 'We could not block that member. Please try again.'
            USING ERRCODE = 'P0001';
END;
$function$;

ALTER FUNCTION public.block_singles_member(uuid, boolean) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.block_singles_member(uuid, boolean)
    FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.block_singles_member(uuid, boolean)
    TO authenticated;

-- -----------------------------------------------------------------------------
-- Rate-limit every authenticated report insert, including the RPC and direct
-- table route. A reporter-scoped advisory lock serializes concurrent inserts.
-- Safety reporting intentionally has no discovery-consent or profile-eligibility
-- requirement.
-- -----------------------------------------------------------------------------

CREATE OR REPLACE FUNCTION private.singles_enforce_report_rate_limit()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_recent_reports integer;
BEGIN
    IF v_actor_id IS NULL OR NEW.reporter_user_id IS DISTINCT FROM v_actor_id THEN
        RAISE EXCEPTION 'Authenticated report ownership is required.'
            USING ERRCODE = '42501';
    END IF;

    PERFORM pg_catalog.pg_advisory_xact_lock(
        pg_catalog.hashtextextended('singles-report:' || v_actor_id::text, 1)
    );

    SELECT pg_catalog.count(*)::integer
      INTO v_recent_reports
      FROM public.singles_reports AS report_row
     WHERE report_row.reporter_user_id = v_actor_id
       AND report_row.created_at >= NEW.created_at - INTERVAL '24 hours';

    IF v_recent_reports >= 10 THEN
        RAISE LOG 'Singles report rate limit reached (SQLSTATE=P4290)';
        RAISE EXCEPTION 'You have reached the safety report limit for the last 24 hours. Try again later.'
            USING ERRCODE = 'P4290';
    END IF;

    RETURN NEW;
EXCEPTION
    WHEN SQLSTATE '42501' OR SQLSTATE 'P4290' THEN
        RAISE;
    WHEN OTHERS THEN
        RAISE LOG 'Singles report insert check failed (SQLSTATE=%)', SQLSTATE;
        RAISE EXCEPTION 'We could not submit that safety report. Please try again.'
            USING ERRCODE = 'P0001';
END;
$function$;

ALTER FUNCTION private.singles_enforce_report_rate_limit() OWNER TO postgres;
REVOKE ALL ON FUNCTION private.singles_enforce_report_rate_limit()
    FROM PUBLIC, anon, authenticated, service_role;

DROP TRIGGER IF EXISTS singles_reports_rate_limit ON public.singles_reports;
CREATE TRIGGER singles_reports_rate_limit
    BEFORE INSERT ON public.singles_reports
    FOR EACH ROW EXECUTE FUNCTION private.singles_enforce_report_rate_limit();

CREATE OR REPLACE FUNCTION public.report_singles_member(
    p_discovery_id uuid,
    p_reason text,
    p_details text DEFAULT NULL
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_user_id uuid := auth.uid();
    v_target_id uuid;
    v_report_id uuid;
BEGIN
    IF v_user_id IS NULL THEN
        RAISE EXCEPTION 'Authentication is required.' USING ERRCODE = '42501';
    END IF;
    IF p_reason IS NULL OR p_reason NOT IN (
        'fake_profile', 'underage_concern', 'harassment',
        'scam_or_financial_request', 'inappropriate_content', 'other'
    ) THEN
        RAISE EXCEPTION 'Choose a valid report reason.' USING ERRCODE = '22023';
    END IF;
    IF p_details IS NOT NULL AND pg_catalog.length(p_details) > 3000 THEN
        RAISE EXCEPTION 'Report details must be 3000 characters or fewer.' USING ERRCODE = '22023';
    END IF;

    SELECT settings.user_id
      INTO v_target_id
      FROM private.singles_discovery_settings AS settings
     WHERE settings.discovery_public_id = p_discovery_id;

    IF NOT FOUND OR v_target_id = v_user_id THEN
        RAISE EXCEPTION 'Member could not be reported.' USING ERRCODE = 'P0002';
    END IF;

    -- No discovery consent or profile eligibility check belongs here: members
    -- must be able to report a known safety concern even when discovery is off.
    INSERT INTO public.singles_reports(reporter_user_id, reported_user_id, reason, details)
    VALUES (v_user_id, v_target_id, p_reason, NULLIF(pg_catalog.btrim(p_details), ''))
    RETURNING id INTO v_report_id;

    RETURN v_report_id;
EXCEPTION
    WHEN SQLSTATE '42501' OR SQLSTATE '22023' OR SQLSTATE 'P0002' OR SQLSTATE 'P4290' THEN
        RAISE;
    WHEN OTHERS THEN
        RAISE LOG 'Singles report RPC failed (SQLSTATE=%)', SQLSTATE;
        RAISE EXCEPTION 'We could not submit that safety report. Please try again.'
            USING ERRCODE = 'P0001';
END;
$function$;

ALTER FUNCTION public.report_singles_member(uuid, text, text) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.report_singles_member(uuid, text, text)
    FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.report_singles_member(uuid, text, text)
    TO authenticated;

-- -----------------------------------------------------------------------------
-- Atomically save profile fields and the separate voluntary faith declaration.
-- Existing table triggers continue to enforce account, age, consent, ownership
-- and lifecycle rules. The faith declaration remains unavailable as a direct
-- browser-table write.
-- -----------------------------------------------------------------------------

CREATE FUNCTION public.save_singles_profile(
    p_display_name text,
    p_gender_identity text,
    p_relationship_intention text,
    p_bio text,
    p_occupation text,
    p_interests text[],
    p_country_code text,
    p_region text,
    p_district text,
    p_christian_declaration boolean
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_user_id uuid := auth.uid();
    v_profile_status text;
BEGIN
    IF v_user_id IS NULL THEN
        RAISE EXCEPTION 'Authentication is required.' USING ERRCODE = '42501';
    END IF;
    IF p_christian_declaration IS NULL THEN
        RAISE EXCEPTION 'Choose whether to affirm the voluntary Christian declaration.'
            USING ERRCODE = '22023';
    END IF;

    SELECT profile_row.profile_status
      INTO v_profile_status
      FROM public.singles_profiles AS profile_row
     WHERE profile_row.user_id = v_user_id
     FOR UPDATE;

    IF FOUND AND v_profile_status NOT IN ('draft', 'active', 'paused') THEN
        RAISE EXCEPTION 'Your profile cannot be edited while it is under review or suspended.'
            USING ERRCODE = '42501';
    END IF;

    INSERT INTO public.singles_profiles (
        user_id, display_name, gender_identity, relationship_intention,
        christian_declaration, bio, occupation, interests, country_code,
        region, district
    ) VALUES (
        v_user_id, p_display_name, p_gender_identity, p_relationship_intention,
        false, p_bio, p_occupation, COALESCE(p_interests, ARRAY[]::text[]),
        p_country_code, p_region, p_district
    )
    ON CONFLICT (user_id) DO UPDATE
       SET display_name = EXCLUDED.display_name,
           gender_identity = EXCLUDED.gender_identity,
           relationship_intention = EXCLUDED.relationship_intention,
           bio = EXCLUDED.bio,
           occupation = EXCLUDED.occupation,
           interests = EXCLUDED.interests,
           country_code = EXCLUDED.country_code,
           region = EXCLUDED.region,
           district = EXCLUDED.district,
           updated_at = pg_catalog.clock_timestamp();

    -- This call is part of the same SQL transaction. A consent or profile guard
    -- failure rolls back the profile-field write as well.
    PERFORM public.set_singles_christian_declaration(p_christian_declaration);
EXCEPTION
    WHEN SQLSTATE '42501' OR SQLSTATE '22023' OR SQLSTATE 'P0002' THEN
        RAISE;
    WHEN OTHERS THEN
        RAISE LOG 'Singles profile save failed (SQLSTATE=%)', SQLSTATE;
        RAISE EXCEPTION 'Your Singles profile could not be saved. Please try again.'
            USING ERRCODE = 'P0001';
END;
$function$;

ALTER FUNCTION public.save_singles_profile(text, text, text, text, text, text[], text, text, text, boolean)
    OWNER TO postgres;
REVOKE ALL ON FUNCTION public.save_singles_profile(text, text, text, text, text, text[], text, text, text, boolean)
    FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.save_singles_profile(text, text, text, text, text, text[], text, text, text, boolean)
    TO authenticated;

COMMIT;
