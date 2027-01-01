-- BelieversMeet Discipleship & Spiritual Growth: private branch-scoped pathways.
-- Candidate only. No Staging or Production migration is authorized by this file.
-- Member progress is self-managed and never exposed to branch leaders or AI search.
-- Reflection prompts are curriculum text only; the product does not store private reflection notes.

BEGIN;
SET LOCAL lock_timeout = '5s';
SET LOCAL statement_timeout = '90s';

DO $preflight$
BEGIN
    IF to_regclass('public.churches') IS NULL
       OR to_regclass('public.profiles') IS NULL
       OR to_regclass('public.branch_memberships') IS NULL
       OR to_regclass('public.branch_role_assignments') IS NULL THEN
        RAISE EXCEPTION 'Discipleship requires the M2 church, profile and branch-role foundations.';
    END IF;
    IF to_regprocedure('private.m2_finance_branch_member_is_active(uuid,uuid)') IS NULL
       OR to_regprocedure('private.m2_finance_user_has_branch_role(uuid,uuid,text)') IS NULL
       OR to_regprocedure('private.church_has_subscription_entitlement(uuid,timestamp with time zone)') IS NULL THEN
        RAISE EXCEPTION 'Discipleship requires the existing M2 branch authorization and entitlement helpers.';
    END IF;
END;
$preflight$;

CREATE TABLE private.discipleship_pathways (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    church_id uuid NOT NULL REFERENCES public.churches(id) ON DELETE RESTRICT,
    title text NOT NULL,
    description text NOT NULL DEFAULT '',
    status text NOT NULL DEFAULT 'draft'
        CHECK (status IN ('draft', 'published', 'archived')),
    created_by uuid NOT NULL REFERENCES public.profiles(id) ON DELETE RESTRICT,
    updated_by uuid NOT NULL REFERENCES public.profiles(id) ON DELETE RESTRICT,
    created_at timestamptz NOT NULL DEFAULT pg_catalog.statement_timestamp(),
    updated_at timestamptz NOT NULL DEFAULT pg_catalog.statement_timestamp(),
    published_at timestamptz,
    CONSTRAINT discipleship_pathways_title_length
        CHECK (pg_catalog.length(pg_catalog.btrim(title)) BETWEEN 3 AND 120),
    CONSTRAINT discipleship_pathways_description_length
        CHECK (pg_catalog.length(description) <= 2000),
    CONSTRAINT discipleship_pathways_id_church_key UNIQUE (id, church_id)
);

CREATE TABLE private.discipleship_pathway_steps (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    pathway_id uuid NOT NULL REFERENCES private.discipleship_pathways(id) ON DELETE CASCADE,
    step_order integer NOT NULL CHECK (step_order BETWEEN 1 AND 200),
    step_type text NOT NULL
        CHECK (step_type IN ('scripture', 'teaching', 'practice', 'reflection')),
    title text NOT NULL,
    description text NOT NULL DEFAULT '',
    scripture_reference text,
    created_at timestamptz NOT NULL DEFAULT pg_catalog.statement_timestamp(),
    updated_at timestamptz NOT NULL DEFAULT pg_catalog.statement_timestamp(),
    CONSTRAINT discipleship_steps_title_length
        CHECK (pg_catalog.length(pg_catalog.btrim(title)) BETWEEN 2 AND 120),
    CONSTRAINT discipleship_steps_description_length
        CHECK (pg_catalog.length(description) <= 2000),
    CONSTRAINT discipleship_steps_scripture_length
        CHECK (scripture_reference IS NULL OR pg_catalog.length(scripture_reference) <= 200),
    CONSTRAINT discipleship_steps_unique_order UNIQUE (pathway_id, step_order),
    CONSTRAINT discipleship_steps_id_pathway_key UNIQUE (id, pathway_id)
);

CREATE TABLE private.discipleship_enrollments (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    pathway_id uuid NOT NULL,
    church_id uuid NOT NULL,
    member_profile_id uuid NOT NULL REFERENCES public.profiles(id) ON DELETE RESTRICT,
    status text NOT NULL DEFAULT 'active'
        CHECK (status IN ('active', 'completed', 'withdrawn')),
    enrolled_at timestamptz NOT NULL DEFAULT pg_catalog.statement_timestamp(),
    completed_at timestamptz,
    updated_at timestamptz NOT NULL DEFAULT pg_catalog.statement_timestamp(),
    CONSTRAINT discipleship_enrollments_pathway_fkey
        FOREIGN KEY (pathway_id, church_id)
        REFERENCES private.discipleship_pathways(id, church_id) ON DELETE RESTRICT,
    CONSTRAINT discipleship_enrollments_one_member_per_pathway
        UNIQUE (pathway_id, member_profile_id),
    CONSTRAINT discipleship_enrollments_id_pathway_key UNIQUE (id, pathway_id)
);

CREATE TABLE private.discipleship_step_progress (
    enrollment_id uuid NOT NULL,
    pathway_id uuid NOT NULL,
    step_id uuid NOT NULL,
    is_completed boolean NOT NULL DEFAULT false,
    completed_at timestamptz,
    updated_at timestamptz NOT NULL DEFAULT pg_catalog.statement_timestamp(),
    PRIMARY KEY (enrollment_id, step_id),
    CONSTRAINT discipleship_progress_enrollment_fkey
        FOREIGN KEY (enrollment_id, pathway_id)
        REFERENCES private.discipleship_enrollments(id, pathway_id) ON DELETE CASCADE,
    CONSTRAINT discipleship_progress_step_fkey
        FOREIGN KEY (step_id, pathway_id)
        REFERENCES private.discipleship_pathway_steps(id, pathway_id) ON DELETE RESTRICT,
    CONSTRAINT discipleship_progress_completion_consistency
        CHECK ((is_completed AND completed_at IS NOT NULL) OR (NOT is_completed AND completed_at IS NULL))
);

CREATE INDEX discipleship_pathways_branch_status_idx
    ON private.discipleship_pathways(church_id, status, created_at DESC);
CREATE INDEX discipleship_steps_pathway_order_idx
    ON private.discipleship_pathway_steps(pathway_id, step_order);
CREATE INDEX discipleship_enrollments_member_branch_idx
    ON private.discipleship_enrollments(member_profile_id, church_id, status);
CREATE INDEX discipleship_progress_enrollment_idx
    ON private.discipleship_step_progress(enrollment_id, is_completed);

ALTER TABLE private.discipleship_pathways ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.discipleship_pathway_steps ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.discipleship_enrollments ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.discipleship_step_progress ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON TABLE
    private.discipleship_pathways,
    private.discipleship_pathway_steps,
    private.discipleship_enrollments,
    private.discipleship_step_progress
FROM PUBLIC, anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION private.discipleship_can_manage_branch(
    p_user_id uuid,
    p_church_id uuid
)
RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
    SELECT p_user_id IS NOT NULL
       AND p_church_id IS NOT NULL
       AND private.church_has_subscription_entitlement(p_church_id, pg_catalog.statement_timestamp())
       AND (
            private.m2_finance_user_has_branch_role(p_user_id, p_church_id, 'branch_admin')
            OR private.m2_finance_user_has_branch_role(p_user_id, p_church_id, 'pastor')
       );
$function$;

CREATE OR REPLACE FUNCTION private.discipleship_can_participate(
    p_user_id uuid,
    p_church_id uuid
)
RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
    SELECT p_user_id IS NOT NULL
       AND p_church_id IS NOT NULL
       AND private.m2_finance_branch_member_is_active(p_user_id, p_church_id)
       AND private.church_has_subscription_entitlement(p_church_id, pg_catalog.statement_timestamp());
$function$;

CREATE OR REPLACE FUNCTION public.discipleship_list_pathways(p_church_id uuid)
RETURNS TABLE (
    pathway_id uuid,
    title text,
    description text,
    step_count integer,
    enrollment_id uuid,
    enrollment_status text
)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
    IF auth.uid() IS NULL
       OR NOT private.discipleship_can_participate(auth.uid(), p_church_id) THEN
        RAISE EXCEPTION 'An active, entitled membership in this branch is required to view discipleship pathways.'
            USING ERRCODE = '42501';
    END IF;

    RETURN QUERY
    SELECT p.id, p.title, p.description,
           (SELECT pg_catalog.count(*)::integer
              FROM private.discipleship_pathway_steps AS step
             WHERE step.pathway_id = p.id),
           enrollment.id, enrollment.status
      FROM private.discipleship_pathways AS p
      LEFT JOIN private.discipleship_enrollments AS enrollment
        ON enrollment.pathway_id = p.id
       AND enrollment.member_profile_id = auth.uid()
     WHERE p.church_id = p_church_id
       AND (
            p.status = 'published'
            OR (enrollment.id IS NOT NULL AND enrollment.status <> 'withdrawn')
       )
     ORDER BY p.published_at DESC NULLS LAST, p.created_at DESC, p.id;
END;
$function$;

CREATE OR REPLACE FUNCTION public.discipleship_list_managed_pathways(p_church_id uuid)
RETURNS TABLE (
    pathway_id uuid,
    title text,
    description text,
    pathway_status text,
    step_count integer,
    created_at timestamptz,
    published_at timestamptz
)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
    IF auth.uid() IS NULL
       OR NOT private.discipleship_can_manage_branch(auth.uid(), p_church_id) THEN
        RAISE EXCEPTION 'Only an authorized Branch Admin or Pastor may manage this branch''s discipleship pathways.'
            USING ERRCODE = '42501';
    END IF;

    RETURN QUERY
    SELECT p.id, p.title, p.description, p.status,
           (SELECT pg_catalog.count(*)::integer
              FROM private.discipleship_pathway_steps AS step
             WHERE step.pathway_id = p.id),
           p.created_at, p.published_at
      FROM private.discipleship_pathways AS p
     WHERE p.church_id = p_church_id
     ORDER BY p.updated_at DESC, p.id;
END;
$function$;

CREATE OR REPLACE FUNCTION public.discipleship_create_pathway(
    p_church_id uuid,
    p_title text,
    p_description text DEFAULT ''
)
RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
    v_pathway_id uuid;
    v_title text := pg_catalog.btrim(COALESCE(p_title, ''));
    v_description text := COALESCE(p_description, '');
BEGIN
    IF auth.uid() IS NULL
       OR NOT private.discipleship_can_manage_branch(auth.uid(), p_church_id) THEN
        RAISE EXCEPTION 'Only an authorized Branch Admin or Pastor may create a discipleship pathway in this branch.'
            USING ERRCODE = '42501';
    END IF;
    IF pg_catalog.length(v_title) NOT BETWEEN 3 AND 120
       OR pg_catalog.length(v_description) > 2000 THEN
        RAISE EXCEPTION 'Pathway title must be 3–120 characters and description at most 2000 characters.'
            USING ERRCODE = '22023';
    END IF;

    INSERT INTO private.discipleship_pathways (
        church_id, title, description, created_by, updated_by
    ) VALUES (
        p_church_id, v_title, v_description, auth.uid(), auth.uid()
    )
    RETURNING id INTO v_pathway_id;

    RETURN v_pathway_id;
END;
$function$;

CREATE OR REPLACE FUNCTION public.discipleship_add_pathway_step(
    p_pathway_id uuid,
    p_step_order integer,
    p_step_type text,
    p_title text,
    p_description text DEFAULT '',
    p_scripture_reference text DEFAULT NULL
)
RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
    v_church_id uuid;
    v_step_id uuid;
    v_title text := pg_catalog.btrim(COALESCE(p_title, ''));
    v_type text := pg_catalog.lower(pg_catalog.btrim(COALESCE(p_step_type, '')));
    v_description text := COALESCE(p_description, '');
    v_scripture text := NULLIF(pg_catalog.btrim(COALESCE(p_scripture_reference, '')), '');
BEGIN
    SELECT p.church_id INTO v_church_id
      FROM private.discipleship_pathways AS p
     WHERE p.id = p_pathway_id AND p.status = 'draft';

    IF NOT FOUND OR auth.uid() IS NULL
       OR NOT private.discipleship_can_manage_branch(auth.uid(), v_church_id) THEN
        RAISE EXCEPTION 'Only an authorized Branch Admin or Pastor may add steps to a draft pathway.'
            USING ERRCODE = '42501';
    END IF;
    IF p_step_order IS NULL OR p_step_order NOT BETWEEN 1 AND 200
       OR v_type NOT IN ('scripture', 'teaching', 'practice', 'reflection')
       OR pg_catalog.length(v_title) NOT BETWEEN 2 AND 120
       OR pg_catalog.length(v_description) > 2000
       OR (v_scripture IS NOT NULL AND pg_catalog.length(v_scripture) > 200) THEN
        RAISE EXCEPTION 'Provide a valid step order, type, title, description and optional scripture reference.'
            USING ERRCODE = '22023';
    END IF;

    INSERT INTO private.discipleship_pathway_steps (
        pathway_id, step_order, step_type, title, description, scripture_reference
    ) VALUES (
        p_pathway_id, p_step_order, v_type, v_title, v_description, v_scripture
    )
    RETURNING id INTO v_step_id;

    UPDATE private.discipleship_pathways
       SET updated_by = auth.uid(), updated_at = pg_catalog.statement_timestamp()
     WHERE id = p_pathway_id;

    RETURN v_step_id;
END;
$function$;

CREATE OR REPLACE FUNCTION public.discipleship_publish_pathway(p_pathway_id uuid)
RETURNS boolean
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
    v_church_id uuid;
    v_step_count integer;
BEGIN
    SELECT p.church_id INTO v_church_id
      FROM private.discipleship_pathways AS p
     WHERE p.id = p_pathway_id AND p.status = 'draft'
     FOR UPDATE;

    IF NOT FOUND OR auth.uid() IS NULL
       OR NOT private.discipleship_can_manage_branch(auth.uid(), v_church_id) THEN
        RAISE EXCEPTION 'Only an authorized Branch Admin or Pastor may publish a draft pathway.'
            USING ERRCODE = '42501';
    END IF;

    SELECT pg_catalog.count(*)::integer INTO v_step_count
      FROM private.discipleship_pathway_steps
     WHERE pathway_id = p_pathway_id;

    IF v_step_count = 0 THEN
        RAISE EXCEPTION 'Add at least one pathway step before publishing.'
            USING ERRCODE = '22023';
    END IF;

    UPDATE private.discipleship_pathways
       SET status = 'published',
           published_at = pg_catalog.statement_timestamp(),
           updated_by = auth.uid(),
           updated_at = pg_catalog.statement_timestamp()
     WHERE id = p_pathway_id;

    RETURN true;
END;
$function$;

CREATE OR REPLACE FUNCTION public.discipleship_join_pathway(p_pathway_id uuid)
RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
    v_church_id uuid;
    v_enrollment_id uuid;
    v_existing_status text;
BEGIN
    SELECT p.church_id INTO v_church_id
      FROM private.discipleship_pathways AS p
     WHERE p.id = p_pathway_id AND p.status = 'published';

    IF NOT FOUND OR auth.uid() IS NULL
       OR NOT private.discipleship_can_participate(auth.uid(), v_church_id) THEN
        RAISE EXCEPTION 'This published pathway is not available to your active branch membership.'
            USING ERRCODE = '42501';
    END IF;

    INSERT INTO private.discipleship_enrollments (
        pathway_id, church_id, member_profile_id
    ) VALUES (
        p_pathway_id, v_church_id, auth.uid()
    )
    ON CONFLICT (pathway_id, member_profile_id) DO NOTHING;

    SELECT e.id, e.status INTO v_enrollment_id, v_existing_status
      FROM private.discipleship_enrollments AS e
     WHERE e.pathway_id = p_pathway_id
       AND e.member_profile_id = auth.uid();

    IF v_existing_status = 'withdrawn' THEN
        RAISE EXCEPTION 'This pathway enrollment was withdrawn and cannot be restarted automatically.'
            USING ERRCODE = '42501';
    END IF;

    RETURN v_enrollment_id;
END;
$function$;

CREATE OR REPLACE FUNCTION public.discipleship_get_my_pathway_progress(p_enrollment_id uuid)
RETURNS TABLE (
    pathway_id uuid,
    pathway_title text,
    enrollment_status text,
    step_id uuid,
    step_order integer,
    step_type text,
    step_title text,
    step_description text,
    scripture_reference text,
    is_completed boolean,
    completed_at timestamptz
)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
    v_church_id uuid;
    v_member_id uuid;
BEGIN
    SELECT e.church_id, e.member_profile_id
      INTO v_church_id, v_member_id
      FROM private.discipleship_enrollments AS e
     WHERE e.id = p_enrollment_id;

    IF NOT FOUND OR auth.uid() IS NULL OR v_member_id <> auth.uid()
       OR NOT private.discipleship_can_participate(auth.uid(), v_church_id) THEN
        RAISE EXCEPTION 'Only the enrolled, active branch member may view personal discipleship progress.'
            USING ERRCODE = '42501';
    END IF;

    RETURN QUERY
    SELECT p.id, p.title, e.status, step.id, step.step_order,
           step.step_type, step.title, step.description, step.scripture_reference,
           COALESCE(progress.is_completed, false), progress.completed_at
      FROM private.discipleship_enrollments AS e
      JOIN private.discipleship_pathways AS p ON p.id = e.pathway_id
      JOIN private.discipleship_pathway_steps AS step ON step.pathway_id = p.id
      LEFT JOIN private.discipleship_step_progress AS progress
        ON progress.enrollment_id = e.id AND progress.step_id = step.id
     WHERE e.id = p_enrollment_id
       AND e.member_profile_id = auth.uid()
       AND e.status <> 'withdrawn'
     ORDER BY step.step_order, step.id;
END;
$function$;

CREATE OR REPLACE FUNCTION public.discipleship_set_my_step_progress(
    p_enrollment_id uuid,
    p_step_id uuid,
    p_is_completed boolean
)
RETURNS text
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
    v_church_id uuid;
    v_pathway_id uuid;
    v_member_id uuid;
    v_status text;
BEGIN
    IF p_is_completed IS NULL THEN
        RAISE EXCEPTION 'A completed or not-completed choice is required.' USING ERRCODE = '22023';
    END IF;

    SELECT e.church_id, e.pathway_id, e.member_profile_id, e.status
      INTO v_church_id, v_pathway_id, v_member_id, v_status
      FROM private.discipleship_enrollments AS e
     WHERE e.id = p_enrollment_id
     FOR UPDATE;

    IF NOT FOUND OR auth.uid() IS NULL OR v_member_id <> auth.uid()
       OR v_status = 'withdrawn'
       OR NOT private.discipleship_can_participate(auth.uid(), v_church_id)
       OR NOT EXISTS (
            SELECT 1 FROM private.discipleship_pathway_steps AS step
             WHERE step.id = p_step_id AND step.pathway_id = v_pathway_id
       ) THEN
        RAISE EXCEPTION 'Only the enrolled member may update progress for a step in their own pathway.'
            USING ERRCODE = '42501';
    END IF;

    INSERT INTO private.discipleship_step_progress (
        enrollment_id, pathway_id, step_id, is_completed, completed_at, updated_at
    ) VALUES (
        p_enrollment_id, v_pathway_id, p_step_id, p_is_completed,
        CASE WHEN p_is_completed THEN pg_catalog.statement_timestamp() ELSE NULL END,
        pg_catalog.statement_timestamp()
    )
    ON CONFLICT (enrollment_id, step_id) DO UPDATE
       SET is_completed = EXCLUDED.is_completed,
           completed_at = CASE
                WHEN EXCLUDED.is_completed THEN COALESCE(private.discipleship_step_progress.completed_at, pg_catalog.statement_timestamp())
                ELSE NULL
           END,
           updated_at = pg_catalog.statement_timestamp();

    IF NOT EXISTS (
        SELECT 1
          FROM private.discipleship_pathway_steps AS step
          LEFT JOIN private.discipleship_step_progress AS progress
            ON progress.enrollment_id = p_enrollment_id
           AND progress.step_id = step.id
         WHERE step.pathway_id = v_pathway_id
           AND COALESCE(progress.is_completed, false) IS FALSE
    ) THEN
        UPDATE private.discipleship_enrollments
           SET status = 'completed',
               completed_at = COALESCE(completed_at, pg_catalog.statement_timestamp()),
               updated_at = pg_catalog.statement_timestamp()
         WHERE id = p_enrollment_id;
        RETURN 'completed';
    END IF;

    UPDATE private.discipleship_enrollments
       SET status = 'active',
           completed_at = NULL,
           updated_at = pg_catalog.statement_timestamp()
     WHERE id = p_enrollment_id;

    RETURN 'active';
END;
$function$;

ALTER FUNCTION private.discipleship_can_manage_branch(uuid, uuid) OWNER TO postgres;
ALTER FUNCTION private.discipleship_can_participate(uuid, uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION private.discipleship_can_manage_branch(uuid, uuid)
    FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION private.discipleship_can_participate(uuid, uuid)
    FROM PUBLIC, anon, authenticated, service_role;

ALTER FUNCTION public.discipleship_list_pathways(uuid) OWNER TO postgres;
ALTER FUNCTION public.discipleship_list_managed_pathways(uuid) OWNER TO postgres;
ALTER FUNCTION public.discipleship_create_pathway(uuid, text, text) OWNER TO postgres;
ALTER FUNCTION public.discipleship_add_pathway_step(uuid, integer, text, text, text, text) OWNER TO postgres;
ALTER FUNCTION public.discipleship_publish_pathway(uuid) OWNER TO postgres;
ALTER FUNCTION public.discipleship_join_pathway(uuid) OWNER TO postgres;
ALTER FUNCTION public.discipleship_get_my_pathway_progress(uuid) OWNER TO postgres;
ALTER FUNCTION public.discipleship_set_my_step_progress(uuid, uuid, boolean) OWNER TO postgres;

REVOKE ALL ON FUNCTION public.discipleship_list_pathways(uuid)
    FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.discipleship_list_managed_pathways(uuid)
    FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.discipleship_create_pathway(uuid, text, text)
    FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.discipleship_add_pathway_step(uuid, integer, text, text, text, text)
    FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.discipleship_publish_pathway(uuid)
    FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.discipleship_join_pathway(uuid)
    FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.discipleship_get_my_pathway_progress(uuid)
    FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.discipleship_set_my_step_progress(uuid, uuid, boolean)
    FROM PUBLIC, anon, authenticated, service_role;

GRANT EXECUTE ON FUNCTION public.discipleship_list_pathways(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.discipleship_list_managed_pathways(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.discipleship_create_pathway(uuid, text, text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.discipleship_add_pathway_step(uuid, integer, text, text, text, text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.discipleship_publish_pathway(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.discipleship_join_pathway(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.discipleship_get_my_pathway_progress(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.discipleship_set_my_step_progress(uuid, uuid, boolean) TO authenticated;

COMMENT ON TABLE private.discipleship_pathways IS
    'Private branch-scoped discipleship curriculum. Published curriculum is exposed only through guarded RPCs.';
COMMENT ON TABLE private.discipleship_pathway_steps IS
    'Private pathway curriculum steps. Reflection descriptions are prompts only; no personal reflection content is stored.';
COMMENT ON TABLE private.discipleship_enrollments IS
    'Private member-to-pathway enrollments. Only the enrolled member can retrieve their enrollment and progress through RPCs.';
COMMENT ON TABLE private.discipleship_step_progress IS
    'Private personal step completion. No branch leader, organization role or general member search RPC exposes individual progress.';

COMMIT;
