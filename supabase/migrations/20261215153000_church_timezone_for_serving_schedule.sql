-- BelieversMeet: explicit church-local timezone for serving schedules.
-- Candidate migration only; do not apply to shared Staging until review/approval.

BEGIN;

ALTER TABLE public.churches
    ADD COLUMN IF NOT EXISTS timezone_name text;

-- Preserve the timezone already selected during Accounting initialization.
UPDATE public.churches AS c
   SET timezone_name = s.timezone_name
  FROM public.accounting_settings AS s
 WHERE s.church_id = c.id
   AND c.timezone_name IS NULL
   AND NULLIF(pg_catalog.btrim(s.timezone_name), '') IS NOT NULL
   AND EXISTS (
       SELECT 1
       FROM pg_catalog.pg_timezone_names AS tz
       WHERE tz.name = s.timezone_name
   );

COMMENT ON COLUMN public.churches.timezone_name IS
    'IANA timezone used to interpret church-local event and volunteer schedule entry.';


-- Expose only approved church timezones through the existing safe directory view.
-- The base churches table remains protected by its current RLS policies.
CREATE OR REPLACE VIEW public.church_directory
WITH (security_barrier = true, security_invoker = true)
AS
SELECT
    id,
    name,
    location,
    description,
    created_at,
    latitude,
    longitude,
    address,
    logo_url,
    live_stream_id,
    is_live,
    timezone_name
FROM public.churches
WHERE status = 'approved';

GRANT SELECT (timezone_name)
    ON TABLE public.churches TO anon, authenticated;

-- Carry the approved church timezone to volunteer boards without exposing
-- additional church records or bypassing the invoker views' underlying RLS.
CREATE OR REPLACE VIEW public.church_volunteer_roster
WITH (security_barrier = true, security_invoker = true)
AS
SELECT
    r.id,
    r.title,
    r.description,
    r.event_date,
    r.church_id,
    r.max_capacity,
    r.is_active,
    r.role,
    r.starts_at,
    r.event_id,
    cd.timezone_name
FROM public.volunteer_roster AS r
LEFT JOIN public.church_directory AS cd
    ON cd.id = r.church_id
WHERE r.event_id IS NULL OR public.can_view_event(r.event_id);

CREATE TABLE IF NOT EXISTS public.church_timezone_audit (
    id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    church_id uuid NOT NULL REFERENCES public.churches(id) ON DELETE CASCADE,
    actor_user_id uuid REFERENCES public.profiles(id) ON DELETE SET NULL,
    old_timezone_name text,
    new_timezone_name text NOT NULL,
    changed_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp()
);

ALTER TABLE public.church_timezone_audit ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE public.church_timezone_audit
    FROM PUBLIC, anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION public.get_church_timezone(
    p_church_id uuid
)
RETURNS text
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_timezone text;
BEGIN
    IF p_church_id IS NULL
       OR NOT public.can_manage_church_content(p_church_id) THEN
        RAISE EXCEPTION 'You are not authorised to read this church timezone.'
            USING ERRCODE = '42501';
    END IF;

    SELECT c.timezone_name
      INTO v_timezone
      FROM public.churches AS c
     WHERE c.id = p_church_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'The selected church could not be found.'
            USING ERRCODE = 'P0002';
    END IF;

    RETURN v_timezone;
END;
$function$;

ALTER FUNCTION public.get_church_timezone(uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.get_church_timezone(uuid)
    FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.get_church_timezone(uuid)
    TO authenticated;

CREATE OR REPLACE FUNCTION public.set_church_timezone(
    p_church_id uuid,
    p_timezone_name text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_new_timezone text := NULLIF(pg_catalog.btrim(p_timezone_name), '');
    v_old_timezone text;
BEGIN
    IF p_church_id IS NULL
       OR NOT public.can_manage_church_content(p_church_id) THEN
        RAISE EXCEPTION 'Only an authorised Church Admin may update this church timezone.'
            USING ERRCODE = '42501';
    END IF;

    IF v_new_timezone IS NULL OR pg_catalog.char_length(v_new_timezone) > 128 THEN
        RAISE EXCEPTION 'Enter a valid IANA timezone name, for example Africa/Kampala.'
            USING ERRCODE = '22023';
    END IF;

    IF NOT EXISTS (
        SELECT 1
        FROM pg_catalog.pg_timezone_names AS tz
        WHERE tz.name = v_new_timezone
    ) THEN
        RAISE EXCEPTION 'The timezone name is not recognised. Use an IANA timezone such as Africa/Kampala or Europe/London.'
            USING ERRCODE = '22023';
    END IF;

    SELECT c.timezone_name
      INTO v_old_timezone
      FROM public.churches AS c
     WHERE c.id = p_church_id
     FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'The selected church could not be found.'
            USING ERRCODE = 'P0002';
    END IF;

    IF v_old_timezone IS DISTINCT FROM v_new_timezone THEN
        UPDATE public.churches
           SET timezone_name = v_new_timezone
         WHERE id = p_church_id;

        INSERT INTO public.church_timezone_audit (
            church_id, actor_user_id, old_timezone_name, new_timezone_name
        )
        VALUES (
            p_church_id, auth.uid(), v_old_timezone, v_new_timezone
        );
    END IF;

    RETURN pg_catalog.jsonb_build_object(
        'church_id', p_church_id,
        'timezone_name', v_new_timezone,
        'changed', v_old_timezone IS DISTINCT FROM v_new_timezone
    );
END;
$function$;

ALTER FUNCTION public.set_church_timezone(uuid, text) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.set_church_timezone(uuid, text)
    FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.set_church_timezone(uuid, text)
    TO authenticated;

COMMIT;
