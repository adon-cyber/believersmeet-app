-- P4.4: immutable, organization-authored learning pathways with branch publication,
-- prerequisite-aware milestones, self-owned progression and pathway achievements.
-- Candidate only. Do not apply to Staging or Production before release approval.

BEGIN;
SET LOCAL lock_timeout = '5s';
SET LOCAL statement_timeout = '120s';

DO $p44_preflight$
BEGIN
    IF to_regclass('private.discipleship_curricula') IS NULL
       OR to_regclass('private.discipleship_course_versions') IS NULL
       OR to_regclass('private.discipleship_branch_publications') IS NULL
       OR to_regclass('private.discipleship_enrolments') IS NULL
       OR to_regclass('private.discipleship_lesson_progress') IS NULL
       OR to_regclass('private.discipleship_assessment_definitions') IS NULL
       OR to_regclass('private.discipleship_assessment_attempts') IS NULL
       OR to_regclass('private.discipleship_audit_events') IS NULL
       OR to_regprocedure('private.discipleship_user_is_eligible_branch_member(uuid,uuid,uuid)') IS NULL
       OR to_regprocedure('private.discipleship_user_can_manage_branch(uuid,uuid,uuid)') IS NULL
       OR to_regprocedure('private.discipleship_user_can_manage_curriculum(uuid,uuid)') IS NULL
       OR to_regprocedure('public.enrol_myself_in_discipleship_course(uuid)') IS NULL
       OR NOT EXISTS (
            SELECT 1
              FROM pg_catalog.pg_constraint AS constraint_item
             WHERE constraint_item.conrelid = 'private.discipleship_branch_publications'::regclass
               AND constraint_item.conname = 'discipleship_branch_publications_certificate_scope_key'
       ) THEN
        RAISE EXCEPTION 'P4.4 requires the complete P4.0–P4.3-C Academy foundation.';
    END IF;
END;
$p44_preflight$;

CREATE TABLE private.discipleship_pathways (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    organization_id uuid NOT NULL
        REFERENCES public.church_organizations(id) ON DELETE RESTRICT,
    created_by uuid NOT NULL REFERENCES public.profiles(id) ON DELETE RESTRICT,
    created_at timestamptz NOT NULL DEFAULT pg_catalog.statement_timestamp(),
    CONSTRAINT discipleship_pathways_org_id_key UNIQUE (organization_id, id)
);

CREATE TABLE private.discipleship_pathway_versions (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    organization_id uuid NOT NULL,
    pathway_id uuid NOT NULL,
    version_number integer NOT NULL CHECK (version_number BETWEEN 1 AND 10000),
    pathway_title text NOT NULL
        CHECK (pg_catalog.char_length(pg_catalog.btrim(pathway_title)) BETWEEN 3 AND 160),
    pathway_summary text
        CHECK (pathway_summary IS NULL OR pg_catalog.char_length(pathway_summary) <= 2000),
    created_by uuid NOT NULL REFERENCES public.profiles(id) ON DELETE RESTRICT,
    created_at timestamptz NOT NULL DEFAULT pg_catalog.statement_timestamp(),
    CONSTRAINT discipleship_pathway_versions_pathway_fkey
        FOREIGN KEY (organization_id, pathway_id)
        REFERENCES private.discipleship_pathways (organization_id, id)
        ON DELETE RESTRICT,
    CONSTRAINT discipleship_pathway_versions_org_pathway_id_key
        UNIQUE (id, organization_id, pathway_id),
    CONSTRAINT discipleship_pathway_versions_number_key
        UNIQUE (organization_id, pathway_id, version_number)
);

CREATE TABLE private.discipleship_pathway_version_items (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    organization_id uuid NOT NULL,
    pathway_id uuid NOT NULL,
    pathway_version_id uuid NOT NULL,
    step_number integer NOT NULL CHECK (step_number BETWEEN 1 AND 20),
    milestone_title text NOT NULL
        CHECK (pg_catalog.char_length(pg_catalog.btrim(milestone_title)) BETWEEN 2 AND 160),
    curriculum_id uuid NOT NULL,
    course_version_id uuid NOT NULL,
    created_at timestamptz NOT NULL DEFAULT pg_catalog.statement_timestamp(),
    CONSTRAINT discipleship_pathway_version_items_version_fkey
        FOREIGN KEY (pathway_version_id, organization_id, pathway_id)
        REFERENCES private.discipleship_pathway_versions (id, organization_id, pathway_id)
        ON DELETE RESTRICT,
    CONSTRAINT discipleship_pathway_version_items_course_fkey
        FOREIGN KEY (organization_id, curriculum_id, course_version_id)
        REFERENCES private.discipleship_course_versions (organization_id, curriculum_id, id)
        ON DELETE RESTRICT,
    CONSTRAINT discipleship_pathway_version_items_step_key
        UNIQUE (pathway_version_id, step_number),
    CONSTRAINT discipleship_pathway_version_items_course_key
        UNIQUE (pathway_version_id, course_version_id),
    CONSTRAINT discipleship_pathway_version_items_scope_key
        UNIQUE (id, organization_id, pathway_version_id, step_number, curriculum_id, course_version_id)
);

CREATE TABLE private.discipleship_pathway_branch_publications (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    organization_id uuid NOT NULL,
    church_id uuid NOT NULL,
    pathway_id uuid NOT NULL,
    pathway_version_id uuid NOT NULL,
    publication_status text NOT NULL DEFAULT 'published'
        CHECK (publication_status IN ('published', 'archived')),
    created_by uuid NOT NULL REFERENCES public.profiles(id) ON DELETE RESTRICT,
    published_by uuid NOT NULL REFERENCES public.profiles(id) ON DELETE RESTRICT,
    published_at timestamptz NOT NULL DEFAULT pg_catalog.statement_timestamp(),
    archived_by uuid REFERENCES public.profiles(id) ON DELETE RESTRICT,
    archived_at timestamptz,
    created_at timestamptz NOT NULL DEFAULT pg_catalog.statement_timestamp(),
    CONSTRAINT discipleship_pathway_branch_publications_branch_fkey
        FOREIGN KEY (organization_id, church_id)
        REFERENCES public.church_organization_branches (organization_id, church_id)
        ON DELETE RESTRICT,
    CONSTRAINT discipleship_pathway_branch_publications_version_fkey
        FOREIGN KEY (pathway_version_id, organization_id, pathway_id)
        REFERENCES private.discipleship_pathway_versions (id, organization_id, pathway_id)
        ON DELETE RESTRICT,
    CONSTRAINT discipleship_pathway_branch_publications_scope_key
        UNIQUE (id, organization_id, church_id, pathway_version_id),
    CONSTRAINT discipleship_pathway_branch_publications_enrolment_scope_key
        UNIQUE (id, organization_id, church_id),
    CONSTRAINT discipleship_pathway_branch_publications_lifecycle_chk
        CHECK (
            (publication_status = 'published' AND archived_by IS NULL AND archived_at IS NULL)
            OR
            (publication_status = 'archived' AND archived_by IS NOT NULL AND archived_at IS NOT NULL)
        )
);

CREATE UNIQUE INDEX discipleship_pathway_branch_publications_one_current_idx
    ON private.discipleship_pathway_branch_publications
        (organization_id, church_id, pathway_id)
    WHERE publication_status = 'published';

CREATE TABLE private.discipleship_pathway_branch_publication_items (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    organization_id uuid NOT NULL,
    church_id uuid NOT NULL,
    pathway_publication_id uuid NOT NULL,
    pathway_version_id uuid NOT NULL,
    pathway_version_item_id uuid NOT NULL,
    step_number integer NOT NULL CHECK (step_number BETWEEN 1 AND 20),
    milestone_title text NOT NULL
        CHECK (pg_catalog.char_length(pg_catalog.btrim(milestone_title)) BETWEEN 2 AND 160),
    curriculum_id uuid NOT NULL,
    course_version_id uuid NOT NULL,
    course_publication_id uuid NOT NULL,
    created_at timestamptz NOT NULL DEFAULT pg_catalog.statement_timestamp(),
    CONSTRAINT discipleship_pathway_publication_items_pathway_fkey
        FOREIGN KEY (pathway_publication_id, organization_id, church_id, pathway_version_id)
        REFERENCES private.discipleship_pathway_branch_publications
            (id, organization_id, church_id, pathway_version_id)
        ON DELETE RESTRICT,
    CONSTRAINT discipleship_pathway_publication_items_version_item_fkey
        FOREIGN KEY (
            pathway_version_item_id, organization_id, pathway_version_id,
            step_number, curriculum_id, course_version_id
        )
        REFERENCES private.discipleship_pathway_version_items
            (id, organization_id, pathway_version_id, step_number, curriculum_id, course_version_id)
        ON DELETE RESTRICT,
    CONSTRAINT discipleship_pathway_publication_items_course_fkey
        FOREIGN KEY (organization_id, church_id, course_publication_id, curriculum_id, course_version_id)
        REFERENCES private.discipleship_branch_publications
            (organization_id, church_id, id, curriculum_id, course_version_id)
        ON DELETE RESTRICT,
    CONSTRAINT discipleship_pathway_publication_items_step_key
        UNIQUE (pathway_publication_id, step_number),
    CONSTRAINT discipleship_pathway_publication_items_course_key
        UNIQUE (pathway_publication_id, course_publication_id)
);

CREATE TABLE private.discipleship_pathway_enrolments (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    organization_id uuid NOT NULL,
    church_id uuid NOT NULL,
    pathway_publication_id uuid NOT NULL,
    learner_user_id uuid NOT NULL REFERENCES public.profiles(id) ON DELETE RESTRICT,
    enrolment_status text NOT NULL DEFAULT 'active'
        CHECK (enrolment_status IN ('active', 'completed')),
    enrolled_at timestamptz NOT NULL DEFAULT pg_catalog.statement_timestamp(),
    completed_at timestamptz,
    created_at timestamptz NOT NULL DEFAULT pg_catalog.statement_timestamp(),
    CONSTRAINT discipleship_pathway_enrolments_publication_fkey
        FOREIGN KEY (pathway_publication_id, organization_id, church_id)
        REFERENCES private.discipleship_pathway_branch_publications
            (id, organization_id, church_id)
        ON DELETE RESTRICT,
    CONSTRAINT discipleship_pathway_enrolments_publication_learner_key
        UNIQUE (pathway_publication_id, learner_user_id),
    CONSTRAINT discipleship_pathway_enrolments_scope_key
        UNIQUE (id, organization_id, church_id, pathway_publication_id, learner_user_id),
    CONSTRAINT discipleship_pathway_enrolments_event_scope_key
        UNIQUE (id, organization_id, church_id, pathway_publication_id),
    CONSTRAINT discipleship_pathway_enrolments_lifecycle_chk
        CHECK (
            (enrolment_status = 'active' AND completed_at IS NULL)
            OR (enrolment_status = 'completed' AND completed_at IS NOT NULL)
        )
);

CREATE INDEX discipleship_pathway_enrolments_learner_idx
    ON private.discipleship_pathway_enrolments (learner_user_id, enrolled_at DESC);

CREATE TABLE private.discipleship_pathway_achievements (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    organization_id uuid NOT NULL,
    church_id uuid NOT NULL,
    pathway_id uuid NOT NULL,
    pathway_version_id uuid NOT NULL,
    pathway_publication_id uuid NOT NULL,
    pathway_enrolment_id uuid NOT NULL,
    learner_user_id uuid NOT NULL REFERENCES public.profiles(id) ON DELETE RESTRICT,
    pathway_title text NOT NULL
        CHECK (pg_catalog.char_length(pg_catalog.btrim(pathway_title)) BETWEEN 3 AND 160),
    pathway_version_number integer NOT NULL CHECK (pathway_version_number BETWEEN 1 AND 10000),
    completed_at timestamptz NOT NULL,
    created_at timestamptz NOT NULL DEFAULT pg_catalog.statement_timestamp(),
    CONSTRAINT discipleship_pathway_achievements_enrolment_fkey
        FOREIGN KEY (
            pathway_enrolment_id, organization_id, church_id,
            pathway_publication_id, learner_user_id
        )
        REFERENCES private.discipleship_pathway_enrolments
            (id, organization_id, church_id, pathway_publication_id, learner_user_id)
        ON DELETE RESTRICT,
    CONSTRAINT discipleship_pathway_achievements_publication_fkey
        FOREIGN KEY (pathway_publication_id, organization_id, church_id, pathway_version_id)
        REFERENCES private.discipleship_pathway_branch_publications
            (id, organization_id, church_id, pathway_version_id)
        ON DELETE RESTRICT,
    CONSTRAINT discipleship_pathway_achievements_version_fkey
        FOREIGN KEY (pathway_version_id, organization_id, pathway_id)
        REFERENCES private.discipleship_pathway_versions
            (id, organization_id, pathway_id)
        ON DELETE RESTRICT,
    CONSTRAINT discipleship_pathway_achievements_one_per_enrolment_key
        UNIQUE (pathway_enrolment_id),
    CONSTRAINT discipleship_pathway_achievements_scope_key
        UNIQUE (id, organization_id, church_id, learner_user_id)
);

CREATE INDEX discipleship_pathway_achievements_learner_idx
    ON private.discipleship_pathway_achievements (learner_user_id, completed_at DESC);

CREATE TABLE private.discipleship_pathway_events (
    id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    organization_id uuid NOT NULL REFERENCES public.church_organizations(id) ON DELETE RESTRICT,
    church_id uuid,
    pathway_id uuid NOT NULL,
    pathway_version_id uuid NOT NULL,
    pathway_publication_id uuid,
    pathway_enrolment_id uuid,
    actor_user_id uuid REFERENCES public.profiles(id) ON DELETE SET NULL,
    event_type text NOT NULL
        CHECK (event_type IN ('version_created', 'published', 'enrolled', 'milestone_started', 'completed')),
    details jsonb NOT NULL DEFAULT '{}'::jsonb
        CHECK (
            pg_catalog.jsonb_typeof(details) = 'object'
            AND pg_catalog.octet_length(details::text) <= 2048
        ),
    occurred_at timestamptz NOT NULL DEFAULT pg_catalog.statement_timestamp(),
    CONSTRAINT discipleship_pathway_events_pathway_fkey
        FOREIGN KEY (organization_id, pathway_id)
        REFERENCES private.discipleship_pathways (organization_id, id)
        ON DELETE RESTRICT,
    CONSTRAINT discipleship_pathway_events_version_fkey
        FOREIGN KEY (pathway_version_id, organization_id, pathway_id)
        REFERENCES private.discipleship_pathway_versions (id, organization_id, pathway_id)
        ON DELETE RESTRICT,
    CONSTRAINT discipleship_pathway_events_branch_fkey
        FOREIGN KEY (organization_id, church_id)
        REFERENCES public.church_organization_branches (organization_id, church_id)
        ON DELETE RESTRICT,
    CONSTRAINT discipleship_pathway_events_publication_fkey
        FOREIGN KEY (pathway_publication_id, organization_id, church_id, pathway_version_id)
        REFERENCES private.discipleship_pathway_branch_publications
            (id, organization_id, church_id, pathway_version_id)
        ON DELETE RESTRICT,
    CONSTRAINT discipleship_pathway_events_enrolment_fkey
        FOREIGN KEY (
            pathway_enrolment_id, organization_id, church_id, pathway_publication_id
        )
        REFERENCES private.discipleship_pathway_enrolments
            (id, organization_id, church_id, pathway_publication_id)
        ON DELETE RESTRICT,
    CONSTRAINT discipleship_pathway_events_publication_requires_branch_chk
        CHECK (pathway_publication_id IS NULL OR church_id IS NOT NULL),
    CONSTRAINT discipleship_pathway_events_enrolment_requires_publication_chk
        CHECK (pathway_enrolment_id IS NULL OR pathway_publication_id IS NOT NULL)
);

ALTER TABLE private.discipleship_pathways ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.discipleship_pathway_versions ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.discipleship_pathway_version_items ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.discipleship_pathway_branch_publications ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.discipleship_pathway_branch_publication_items ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.discipleship_pathway_enrolments ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.discipleship_pathway_achievements ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.discipleship_pathway_events ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON TABLE
    private.discipleship_pathways,
    private.discipleship_pathway_versions,
    private.discipleship_pathway_version_items,
    private.discipleship_pathway_branch_publications,
    private.discipleship_pathway_branch_publication_items,
    private.discipleship_pathway_enrolments,
    private.discipleship_pathway_achievements,
    private.discipleship_pathway_events
FROM PUBLIC, anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION private.prevent_discipleship_pathway_record_mutation()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
BEGIN
    RAISE EXCEPTION 'Published pathway definitions and pathway evidence are immutable.'
        USING ERRCODE = '55000';
END;
$function$;

CREATE OR REPLACE FUNCTION private.guard_discipleship_pathway_publication_transition()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
BEGIN
    IF TG_OP = 'DELETE' THEN
        RAISE EXCEPTION 'Pathway branch publications cannot be deleted.'
            USING ERRCODE = '55000';
    END IF;

    IF OLD.publication_status <> 'published'
       OR NEW.publication_status <> 'archived'
       OR NEW.id IS DISTINCT FROM OLD.id
       OR NEW.organization_id IS DISTINCT FROM OLD.organization_id
       OR NEW.church_id IS DISTINCT FROM OLD.church_id
       OR NEW.pathway_id IS DISTINCT FROM OLD.pathway_id
       OR NEW.pathway_version_id IS DISTINCT FROM OLD.pathway_version_id
       OR NEW.created_by IS DISTINCT FROM OLD.created_by
       OR NEW.published_by IS DISTINCT FROM OLD.published_by
       OR NEW.published_at IS DISTINCT FROM OLD.published_at
       OR NEW.created_at IS DISTINCT FROM OLD.created_at
       OR NEW.archived_by IS NULL
       OR NEW.archived_at IS NULL THEN
        RAISE EXCEPTION 'A pathway branch publication can only be archived once with an actor and timestamp.'
            USING ERRCODE = '55000';
    END IF;
    RETURN NEW;
END;
$function$;

CREATE OR REPLACE FUNCTION private.guard_discipleship_pathway_enrolment_transition()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
BEGIN
    IF TG_OP = 'DELETE' THEN
        RAISE EXCEPTION 'Pathway enrolments cannot be deleted.'
            USING ERRCODE = '55000';
    END IF;

    IF OLD.enrolment_status <> 'active'
       OR NEW.enrolment_status <> 'completed'
       OR NEW.id IS DISTINCT FROM OLD.id
       OR NEW.organization_id IS DISTINCT FROM OLD.organization_id
       OR NEW.church_id IS DISTINCT FROM OLD.church_id
       OR NEW.pathway_publication_id IS DISTINCT FROM OLD.pathway_publication_id
       OR NEW.learner_user_id IS DISTINCT FROM OLD.learner_user_id
       OR NEW.enrolled_at IS DISTINCT FROM OLD.enrolled_at
       OR NEW.created_at IS DISTINCT FROM OLD.created_at
       OR NEW.completed_at IS NULL THEN
        RAISE EXCEPTION 'A pathway enrolment can only transition once to completed after every required milestone.'
            USING ERRCODE = '55000';
    END IF;
    RETURN NEW;
END;
$function$;

CREATE OR REPLACE FUNCTION private.discipleship_pathway_course_completion_met(
    p_course_publication_id uuid,
    p_learner_user_id uuid
)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
    SELECT EXISTS (
        SELECT 1
          FROM private.discipleship_enrolments AS enrolment
          JOIN private.discipleship_branch_publications AS publication
            ON publication.organization_id = enrolment.organization_id
           AND publication.church_id = enrolment.church_id
           AND publication.id = enrolment.publication_id
          LEFT JOIN private.discipleship_assessment_definitions AS definition
            ON definition.organization_id = publication.organization_id
           AND definition.curriculum_id = publication.curriculum_id
           AND definition.course_version_id = publication.course_version_id
         WHERE enrolment.publication_id = p_course_publication_id
           AND enrolment.learner_user_id = p_learner_user_id
           AND enrolment.enrolment_status = 'completed'
           AND (
                definition.id IS NULL
                OR (
                    SELECT attempt.passed
                      FROM private.discipleship_assessment_attempts AS attempt
                     WHERE attempt.enrolment_id = enrolment.id
                       AND attempt.assessment_definition_id = definition.id
                       AND attempt.attempt_status = 'submitted'
                     ORDER BY attempt.attempt_number DESC, attempt.submitted_at DESC
                     LIMIT 1
                ) IS TRUE
           )
    );
$function$;

CREATE OR REPLACE FUNCTION private.refresh_discipleship_pathway_enrolment(
    p_pathway_enrolment_id uuid
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_enrolment record;
    v_total integer;
    v_completed integer;
BEGIN
    SELECT
        enrolment.id,
        enrolment.organization_id,
        enrolment.church_id,
        enrolment.pathway_publication_id,
        enrolment.learner_user_id,
        enrolment.enrolment_status,
        publication.pathway_id,
        publication.pathway_version_id,
        version.pathway_title,
        version.version_number
      INTO v_enrolment
      FROM private.discipleship_pathway_enrolments AS enrolment
      JOIN private.discipleship_pathway_branch_publications AS publication
        ON publication.id = enrolment.pathway_publication_id
       AND publication.organization_id = enrolment.organization_id
       AND publication.church_id = enrolment.church_id
      JOIN private.discipleship_pathway_versions AS version
        ON version.id = publication.pathway_version_id
       AND version.organization_id = publication.organization_id
       AND version.pathway_id = publication.pathway_id
     WHERE enrolment.id = p_pathway_enrolment_id
     FOR UPDATE OF enrolment;

    IF NOT FOUND OR v_enrolment.enrolment_status <> 'active' THEN
        RETURN;
    END IF;

    SELECT
        pg_catalog.count(*)::integer,
        pg_catalog.count(*) FILTER (
            WHERE private.discipleship_pathway_course_completion_met(
                item.course_publication_id, v_enrolment.learner_user_id
            )
        )::integer
      INTO v_total, v_completed
      FROM private.discipleship_pathway_branch_publication_items AS item
     WHERE item.pathway_publication_id = v_enrolment.pathway_publication_id;

    IF v_total < 2 OR v_completed <> v_total THEN
        RETURN;
    END IF;

    UPDATE private.discipleship_pathway_enrolments
       SET enrolment_status = 'completed',
           completed_at = pg_catalog.statement_timestamp()
     WHERE id = v_enrolment.id
       AND enrolment_status = 'active';

    INSERT INTO private.discipleship_pathway_achievements (
        organization_id, church_id, pathway_id, pathway_version_id,
        pathway_publication_id, pathway_enrolment_id, learner_user_id,
        pathway_title, pathway_version_number, completed_at
    )
    VALUES (
        v_enrolment.organization_id, v_enrolment.church_id,
        v_enrolment.pathway_id, v_enrolment.pathway_version_id,
        v_enrolment.pathway_publication_id, v_enrolment.id,
        v_enrolment.learner_user_id, v_enrolment.pathway_title,
        v_enrolment.version_number,
        pg_catalog.statement_timestamp()
    )
    ON CONFLICT (pathway_enrolment_id) DO NOTHING;

    INSERT INTO private.discipleship_pathway_events (
        organization_id, church_id, pathway_id, pathway_version_id,
        pathway_publication_id, pathway_enrolment_id, actor_user_id,
        event_type, details
    )
    VALUES (
        v_enrolment.organization_id, v_enrolment.church_id,
        v_enrolment.pathway_id, v_enrolment.pathway_version_id,
        v_enrolment.pathway_publication_id, v_enrolment.id,
        v_enrolment.learner_user_id, 'completed',
        pg_catalog.jsonb_build_object(
            'completed_milestones', v_total,
            'total_milestones', v_total
        )
    );
END;
$function$;

CREATE OR REPLACE FUNCTION private.sync_discipleship_pathway_completion_from_course_enrolment()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_pathway_enrolment_id uuid;
BEGIN
    IF NEW.enrolment_status <> 'completed' THEN
        RETURN NEW;
    END IF;

    FOR v_pathway_enrolment_id IN
        SELECT DISTINCT pathway_enrolment.id
          FROM private.discipleship_pathway_enrolments AS pathway_enrolment
          JOIN private.discipleship_pathway_branch_publication_items AS item
            ON item.pathway_publication_id = pathway_enrolment.pathway_publication_id
           AND item.course_publication_id = NEW.publication_id
         WHERE pathway_enrolment.learner_user_id = NEW.learner_user_id
           AND pathway_enrolment.enrolment_status = 'active'
    LOOP
        PERFORM private.refresh_discipleship_pathway_enrolment(v_pathway_enrolment_id);
    END LOOP;

    RETURN NEW;
END;
$function$;

CREATE OR REPLACE FUNCTION private.sync_discipleship_pathway_completion_from_assessment_attempt()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_pathway_enrolment_id uuid;
    v_course_publication_id uuid;
BEGIN
    IF NEW.attempt_status <> 'submitted' THEN
        RETURN NEW;
    END IF;

    SELECT enrolment.publication_id
      INTO v_course_publication_id
      FROM private.discipleship_enrolments AS enrolment
     WHERE enrolment.id = NEW.enrolment_id;

    IF v_course_publication_id IS NULL THEN
        RETURN NEW;
    END IF;

    FOR v_pathway_enrolment_id IN
        SELECT DISTINCT pathway_enrolment.id
          FROM private.discipleship_pathway_enrolments AS pathway_enrolment
          JOIN private.discipleship_pathway_branch_publication_items AS item
            ON item.pathway_publication_id = pathway_enrolment.pathway_publication_id
           AND item.course_publication_id = v_course_publication_id
         WHERE pathway_enrolment.learner_user_id = NEW.learner_user_id
           AND pathway_enrolment.enrolment_status = 'active'
    LOOP
        PERFORM private.refresh_discipleship_pathway_enrolment(v_pathway_enrolment_id);
    END LOOP;

    RETURN NEW;
END;
$function$;

CREATE TRIGGER discipleship_pathways_immutable
BEFORE UPDATE OR DELETE ON private.discipleship_pathways
FOR EACH ROW EXECUTE FUNCTION private.prevent_discipleship_pathway_record_mutation();

CREATE TRIGGER discipleship_pathway_versions_immutable
BEFORE UPDATE OR DELETE ON private.discipleship_pathway_versions
FOR EACH ROW EXECUTE FUNCTION private.prevent_discipleship_pathway_record_mutation();

CREATE TRIGGER discipleship_pathway_version_items_immutable
BEFORE UPDATE OR DELETE ON private.discipleship_pathway_version_items
FOR EACH ROW EXECUTE FUNCTION private.prevent_discipleship_pathway_record_mutation();

CREATE TRIGGER discipleship_pathway_publication_items_immutable
BEFORE UPDATE OR DELETE ON private.discipleship_pathway_branch_publication_items
FOR EACH ROW EXECUTE FUNCTION private.prevent_discipleship_pathway_record_mutation();

CREATE TRIGGER discipleship_pathway_branch_publications_guard
BEFORE UPDATE OR DELETE ON private.discipleship_pathway_branch_publications
FOR EACH ROW EXECUTE FUNCTION private.guard_discipleship_pathway_publication_transition();

CREATE TRIGGER discipleship_pathway_enrolments_guard
BEFORE UPDATE OR DELETE ON private.discipleship_pathway_enrolments
FOR EACH ROW EXECUTE FUNCTION private.guard_discipleship_pathway_enrolment_transition();

CREATE TRIGGER discipleship_pathway_achievements_immutable
BEFORE UPDATE OR DELETE ON private.discipleship_pathway_achievements
FOR EACH ROW EXECUTE FUNCTION private.prevent_discipleship_pathway_record_mutation();

CREATE TRIGGER discipleship_pathway_events_immutable
BEFORE UPDATE OR DELETE ON private.discipleship_pathway_events
FOR EACH ROW EXECUTE FUNCTION private.prevent_discipleship_pathway_record_mutation();

CREATE TRIGGER discipleship_pathway_course_enrolment_completion_sync
AFTER INSERT OR UPDATE OF enrolment_status ON private.discipleship_enrolments
FOR EACH ROW EXECUTE FUNCTION private.sync_discipleship_pathway_completion_from_course_enrolment();

CREATE TRIGGER discipleship_pathway_assessment_completion_sync
AFTER INSERT OR UPDATE OF attempt_status ON private.discipleship_assessment_attempts
FOR EACH ROW EXECUTE FUNCTION private.sync_discipleship_pathway_completion_from_assessment_attempt();

CREATE OR REPLACE FUNCTION public.list_my_discipleship_pathway_course_options(
    p_organization_id uuid
)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_result jsonb;
BEGIN
    IF v_actor_id IS NULL
       OR p_organization_id IS NULL
       OR NOT private.discipleship_user_can_manage_curriculum(v_actor_id, p_organization_id) THEN
        RAISE EXCEPTION 'Only an organization owner or administrator may assemble a discipleship pathway.'
            USING ERRCODE = '42501';
    END IF;

    SELECT COALESCE(
        pg_catalog.jsonb_agg(
            pg_catalog.jsonb_build_object(
                'curriculum_id', curriculum.id,
                'curriculum_title', curriculum.title,
                'course_version_id', course_version.id,
                'course_title', course_version.course_title,
                'course_summary', course_version.course_summary,
                'version_number', course_version.version_number,
                'lesson_count', private.discipleship_course_lesson_count(course_version.content),
                'has_assessment', EXISTS (
                    SELECT 1
                      FROM private.discipleship_assessment_definitions AS definition
                     WHERE definition.organization_id = course_version.organization_id
                       AND definition.curriculum_id = course_version.curriculum_id
                       AND definition.course_version_id = course_version.id
                )
            )
            ORDER BY curriculum.title, course_version.course_title, course_version.version_number DESC
        ),
        '[]'::jsonb
    )
      INTO v_result
      FROM private.discipleship_course_versions AS course_version
      JOIN private.discipleship_curricula AS curriculum
        ON curriculum.organization_id = course_version.organization_id
       AND curriculum.id = course_version.curriculum_id
     WHERE course_version.organization_id = p_organization_id
       AND curriculum.curriculum_status = 'active';

    RETURN v_result;
END;
$function$;

CREATE OR REPLACE FUNCTION public.create_my_discipleship_pathway_version(
    p_organization_id uuid,
    p_pathway_id uuid,
    p_title text,
    p_summary text,
    p_steps jsonb
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_pathway_id uuid := p_pathway_id;
    v_pathway_version_id uuid;
    v_version_number integer;
    v_step jsonb;
    v_curriculum_id uuid;
    v_course_version_id uuid;
    v_step_title text;
    v_step_number integer := 0;
BEGIN
    IF v_actor_id IS NULL
       OR p_organization_id IS NULL
       OR p_title IS NULL
       OR pg_catalog.char_length(pg_catalog.btrim(p_title)) NOT BETWEEN 3 AND 160
       OR (p_summary IS NOT NULL AND pg_catalog.char_length(p_summary) > 2000)
       OR pg_catalog.jsonb_typeof(p_steps) IS DISTINCT FROM 'array'
       OR pg_catalog.jsonb_array_length(
            CASE WHEN pg_catalog.jsonb_typeof(p_steps) = 'array' THEN p_steps ELSE '[]'::jsonb END
          ) NOT BETWEEN 2 AND 20
       OR NOT private.discipleship_user_can_manage_curriculum(v_actor_id, p_organization_id) THEN
        RAISE EXCEPTION 'Provide a valid pathway title and 2–20 course milestones as an organization owner or administrator.'
            USING ERRCODE = '42501';
    END IF;

    IF v_pathway_id IS NULL THEN
        INSERT INTO private.discipleship_pathways (organization_id, created_by)
        VALUES (p_organization_id, v_actor_id)
        RETURNING id INTO v_pathway_id;
        v_version_number := 1;
    ELSE
        PERFORM 1
          FROM private.discipleship_pathways AS pathway
         WHERE pathway.id = v_pathway_id
           AND pathway.organization_id = p_organization_id
         FOR UPDATE;

        IF NOT FOUND THEN
            RAISE EXCEPTION 'The selected pathway does not belong to this organization.'
                USING ERRCODE = '42501';
        END IF;

        SELECT COALESCE(pg_catalog.max(version.version_number), 0) + 1
          INTO v_version_number
          FROM private.discipleship_pathway_versions AS version
         WHERE version.organization_id = p_organization_id
           AND version.pathway_id = v_pathway_id;

        IF v_version_number > 10000 THEN
            RAISE EXCEPTION 'The pathway has reached its maximum version number.'
                USING ERRCODE = '22003';
        END IF;
    END IF;

    INSERT INTO private.discipleship_pathway_versions (
        organization_id, pathway_id, version_number, pathway_title,
        pathway_summary, created_by
    )
    VALUES (
        p_organization_id, v_pathway_id, v_version_number,
        pg_catalog.btrim(p_title), NULLIF(pg_catalog.btrim(p_summary), ''),
        v_actor_id
    )
    RETURNING id INTO v_pathway_version_id;

    FOR v_step IN
        SELECT item.value
          FROM pg_catalog.jsonb_array_elements(p_steps) WITH ORDINALITY AS item(value, position)
         ORDER BY item.position
    LOOP
        v_step_number := v_step_number + 1;

        IF pg_catalog.jsonb_typeof(v_step) IS DISTINCT FROM 'object'
           OR NOT (v_step ? 'curriculum_id')
           OR NOT (v_step ? 'course_version_id')
           OR (
                CASE
                    WHEN pg_catalog.jsonb_typeof(v_step) = 'object'
                    THEN (SELECT pg_catalog.count(*)::integer FROM pg_catalog.jsonb_object_keys(v_step))
                    ELSE -1
                END
           ) NOT IN (2, 3) THEN
            RAISE EXCEPTION 'Each milestone must identify one exact curriculum and course version, with an optional title.'
                USING ERRCODE = '22023';
        END IF;

        v_curriculum_id := NULLIF(v_step->>'curriculum_id', '')::uuid;
        v_course_version_id := NULLIF(v_step->>'course_version_id', '')::uuid;
        v_step_title := NULLIF(pg_catalog.btrim(v_step->>'step_title'), '');

        IF v_curriculum_id IS NULL OR v_course_version_id IS NULL THEN
            RAISE EXCEPTION 'Every pathway milestone requires a curriculum and immutable course version.'
                USING ERRCODE = '22023';
        END IF;

        IF NOT EXISTS (
            SELECT 1
              FROM private.discipleship_course_versions AS course_version
              JOIN private.discipleship_curricula AS curriculum
                ON curriculum.organization_id = course_version.organization_id
               AND curriculum.id = course_version.curriculum_id
             WHERE course_version.organization_id = p_organization_id
               AND course_version.curriculum_id = v_curriculum_id
               AND course_version.id = v_course_version_id
               AND curriculum.curriculum_status = 'active'
        ) THEN
            RAISE EXCEPTION 'A pathway milestone must reference an exact course version in an active curriculum belonging to this organization.'
                USING ERRCODE = '23503';
        END IF;

        IF v_step_title IS NULL THEN
            SELECT course_version.course_title
              INTO v_step_title
              FROM private.discipleship_course_versions AS course_version
             WHERE course_version.organization_id = p_organization_id
               AND course_version.curriculum_id = v_curriculum_id
               AND course_version.id = v_course_version_id;
        END IF;

        IF pg_catalog.char_length(v_step_title) NOT BETWEEN 2 AND 160 THEN
            RAISE EXCEPTION 'A milestone title must contain between 2 and 160 characters.'
                USING ERRCODE = '22023';
        END IF;

        INSERT INTO private.discipleship_pathway_version_items (
            organization_id, pathway_id, pathway_version_id, step_number,
            milestone_title, curriculum_id, course_version_id
        )
        VALUES (
            p_organization_id, v_pathway_id, v_pathway_version_id,
            v_step_number, v_step_title, v_curriculum_id, v_course_version_id
        );
    END LOOP;

    INSERT INTO private.discipleship_pathway_events (
        organization_id, pathway_id, pathway_version_id, actor_user_id,
        event_type, details
    )
    VALUES (
        p_organization_id, v_pathway_id, v_pathway_version_id, v_actor_id,
        'version_created',
        pg_catalog.jsonb_build_object(
            'version_number', v_version_number,
            'milestone_count', v_step_number
        )
    );

    RETURN pg_catalog.jsonb_build_object(
        'status', 'created',
        'pathway_id', v_pathway_id,
        'pathway_version_id', v_pathway_version_id,
        'version_number', v_version_number,
        'milestone_count', v_step_number
    );
END;
$function$;

CREATE OR REPLACE FUNCTION public.publish_my_discipleship_pathway(
    p_pathway_version_id uuid,
    p_church_id uuid
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_organization_id uuid;
    v_version record;
    v_publication_id uuid;
    v_step_count integer;
    v_published_course_count integer;
    v_inserted integer;
BEGIN
    IF v_actor_id IS NULL OR p_pathway_version_id IS NULL OR p_church_id IS NULL THEN
        RAISE EXCEPTION 'Sign in and choose a pathway version and branch to publish.'
            USING ERRCODE = '42501';
    END IF;

    SELECT branch.organization_id
      INTO v_organization_id
      FROM public.church_organization_branches AS branch
     WHERE branch.church_id = p_church_id
       AND branch.branch_status = 'approved';

    IF v_organization_id IS NULL
       OR NOT private.discipleship_user_can_manage_branch(
            v_actor_id, v_organization_id, p_church_id
       ) THEN
        RAISE EXCEPTION 'Only an active Branch Admin or Discipleship Coordinator can publish a pathway to this exact branch.'
            USING ERRCODE = '42501';
    END IF;

    SELECT
        version.id,
        version.organization_id,
        version.pathway_id,
        version.version_number,
        version.pathway_title
      INTO v_version
      FROM private.discipleship_pathway_versions AS version
     WHERE version.id = p_pathway_version_id
       AND version.organization_id = v_organization_id
     FOR SHARE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'The selected pathway version is not available to this branch organization.'
            USING ERRCODE = '42501';
    END IF;

    SELECT pg_catalog.count(*)::integer
      INTO v_step_count
      FROM private.discipleship_pathway_version_items AS item
     WHERE item.pathway_version_id = v_version.id
       AND item.organization_id = v_version.organization_id;

    SELECT pg_catalog.count(*)::integer
      INTO v_published_course_count
      FROM private.discipleship_pathway_version_items AS item
      JOIN private.discipleship_branch_publications AS course_publication
        ON course_publication.organization_id = item.organization_id
       AND course_publication.church_id = p_church_id
       AND course_publication.curriculum_id = item.curriculum_id
       AND course_publication.course_version_id = item.course_version_id
       AND course_publication.publication_status = 'published'
      JOIN private.discipleship_curricula AS curriculum
        ON curriculum.organization_id = item.organization_id
       AND curriculum.id = item.curriculum_id
       AND curriculum.curriculum_status = 'active'
     WHERE item.pathway_version_id = v_version.id
       AND item.organization_id = v_version.organization_id;

    IF v_step_count < 2 OR v_step_count > 20
       OR v_published_course_count <> v_step_count THEN
        RAISE EXCEPTION 'Publish every exact course version in this pathway to the selected branch before publishing the pathway.'
            USING ERRCODE = '55000';
    END IF;

    UPDATE private.discipleship_pathway_branch_publications
       SET publication_status = 'archived',
           archived_by = v_actor_id,
           archived_at = pg_catalog.statement_timestamp()
     WHERE organization_id = v_version.organization_id
       AND church_id = p_church_id
       AND pathway_id = v_version.pathway_id
       AND publication_status = 'published';

    INSERT INTO private.discipleship_pathway_branch_publications (
        organization_id, church_id, pathway_id, pathway_version_id,
        publication_status, created_by, published_by, published_at
    )
    VALUES (
        v_version.organization_id, p_church_id, v_version.pathway_id,
        v_version.id, 'published', v_actor_id, v_actor_id,
        pg_catalog.statement_timestamp()
    )
    RETURNING id INTO v_publication_id;

    INSERT INTO private.discipleship_pathway_branch_publication_items (
        organization_id, church_id, pathway_publication_id, pathway_version_id,
        pathway_version_item_id, step_number, milestone_title, curriculum_id,
        course_version_id, course_publication_id
    )
    SELECT
        item.organization_id, p_church_id, v_publication_id, item.pathway_version_id,
        item.id, item.step_number, item.milestone_title, item.curriculum_id,
        item.course_version_id, course_publication.id
      FROM private.discipleship_pathway_version_items AS item
      JOIN private.discipleship_branch_publications AS course_publication
        ON course_publication.organization_id = item.organization_id
       AND course_publication.church_id = p_church_id
       AND course_publication.curriculum_id = item.curriculum_id
       AND course_publication.course_version_id = item.course_version_id
       AND course_publication.publication_status = 'published'
      JOIN private.discipleship_curricula AS curriculum
        ON curriculum.organization_id = item.organization_id
       AND curriculum.id = item.curriculum_id
       AND curriculum.curriculum_status = 'active'
     WHERE item.pathway_version_id = v_version.id
     ORDER BY item.step_number;

    GET DIAGNOSTICS v_inserted = ROW_COUNT;
    IF v_inserted <> v_step_count THEN
        RAISE EXCEPTION 'The pathway could not be bound to every exact branch course publication.'
            USING ERRCODE = '40001';
    END IF;

    INSERT INTO private.discipleship_pathway_events (
        organization_id, church_id, pathway_id, pathway_version_id,
        pathway_publication_id, actor_user_id, event_type, details
    )
    VALUES (
        v_version.organization_id, p_church_id, v_version.pathway_id,
        v_version.id, v_publication_id, v_actor_id, 'published',
        pg_catalog.jsonb_build_object(
            'version_number', v_version.version_number,
            'milestone_count', v_step_count
        )
    );

    RETURN pg_catalog.jsonb_build_object(
        'status', 'published',
        'pathway_publication_id', v_publication_id,
        'pathway_version_id', v_version.id,
        'pathway_title', v_version.pathway_title,
        'version_number', v_version.version_number,
        'milestone_count', v_step_count
    );
END;
$function$;

CREATE OR REPLACE FUNCTION public.list_my_discipleship_pathway_admin_workspace(
    p_organization_id uuid,
    p_church_id uuid
)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_result jsonb;
BEGIN
    IF v_actor_id IS NULL
       OR p_organization_id IS NULL
       OR p_church_id IS NULL
       OR NOT (
            private.discipleship_user_can_manage_curriculum(v_actor_id, p_organization_id)
            OR private.discipleship_user_can_manage_branch(v_actor_id, p_organization_id, p_church_id)
       ) THEN
        RAISE EXCEPTION 'You do not have pathway administration access for this organization and branch.'
            USING ERRCODE = '42501';
    END IF;

    IF NOT EXISTS (
        SELECT 1
          FROM public.church_organization_branches AS branch
         WHERE branch.organization_id = p_organization_id
           AND branch.church_id = p_church_id
           AND branch.branch_status = 'approved'
    ) THEN
        RAISE EXCEPTION 'The selected branch is not approved in this organization.'
            USING ERRCODE = '42501';
    END IF;

    SELECT COALESCE(
        pg_catalog.jsonb_agg(
            pg_catalog.jsonb_build_object(
                'pathway_id', pathway.id,
                'pathway_version_id', version.id,
                'version_number', version.version_number,
                'pathway_title', version.pathway_title,
                'pathway_summary', version.pathway_summary,
                'milestone_count', (
                    SELECT pg_catalog.count(*)::integer
                      FROM private.discipleship_pathway_version_items AS item
                     WHERE item.pathway_version_id = version.id
                ),
                'publication_status', publication.publication_status,
                'pathway_publication_id', publication.id,
                'published_at', publication.published_at,
                'created_at', version.created_at
            )
            ORDER BY pathway.id, version.version_number DESC
        ),
        '[]'::jsonb
    )
      INTO v_result
      FROM private.discipleship_pathways AS pathway
      JOIN private.discipleship_pathway_versions AS version
        ON version.organization_id = pathway.organization_id
       AND version.pathway_id = pathway.id
      LEFT JOIN private.discipleship_pathway_branch_publications AS publication
        ON publication.organization_id = pathway.organization_id
       AND publication.pathway_id = pathway.id
       AND publication.pathway_version_id = version.id
       AND publication.church_id = p_church_id
     WHERE pathway.organization_id = p_organization_id;

    RETURN v_result;
END;
$function$;

CREATE OR REPLACE FUNCTION public.list_my_discipleship_pathways(
    p_church_id uuid
)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_organization_id uuid;
    v_result jsonb;
BEGIN
    IF v_actor_id IS NULL OR p_church_id IS NULL THEN
        RAISE EXCEPTION 'Sign in and choose an active branch to view learning pathways.'
            USING ERRCODE = '42501';
    END IF;

    SELECT branch.organization_id
      INTO v_organization_id
      FROM public.church_organization_branches AS branch
     WHERE branch.church_id = p_church_id
       AND branch.branch_status = 'approved';

    IF v_organization_id IS NULL
       OR NOT private.discipleship_user_is_eligible_branch_member(
            v_actor_id, v_organization_id, p_church_id
       ) THEN
        RAISE EXCEPTION 'You must be an eligible member of this branch to view its learning pathways.'
            USING ERRCODE = '42501';
    END IF;

    SELECT COALESCE(
        pg_catalog.jsonb_agg(
            pg_catalog.jsonb_build_object(
                'pathway_publication_id', publication.id,
                'pathway_id', publication.pathway_id,
                'pathway_version_id', version.id,
                'pathway_title', version.pathway_title,
                'pathway_summary', version.pathway_summary,
                'version_number', version.version_number,
                'publication_status', publication.publication_status,
                'published_at', publication.published_at,
                'pathway_enrolment_id', pathway_enrolment.id,
                'pathway_enrolment_status', pathway_enrolment.enrolment_status,
                'enrolled_at', pathway_enrolment.enrolled_at,
                'completed_at', pathway_enrolment.completed_at,
                'total_milestones', (
                    SELECT pg_catalog.count(*)::integer
                      FROM private.discipleship_pathway_branch_publication_items AS item
                     WHERE item.pathway_publication_id = publication.id
                ),
                'completed_milestones', (
                    SELECT pg_catalog.count(*)::integer
                      FROM private.discipleship_pathway_branch_publication_items AS item
                     WHERE item.pathway_publication_id = publication.id
                       AND private.discipleship_pathway_course_completion_met(
                            item.course_publication_id, v_actor_id
                       )
                ),
                'steps', COALESCE((
                    SELECT pg_catalog.jsonb_agg(
                        pg_catalog.jsonb_build_object(
                            'step_number', item.step_number,
                            'milestone_title', item.milestone_title,
                            'course_publication_id', item.course_publication_id,
                            'course_version_id', course_version.id,
                            'course_title', course_version.course_title,
                            'course_version_number', course_version.version_number,
                            'course_enrolment_id', course_enrolment.id,
                            'course_enrolment_status', course_enrolment.enrolment_status,
                            'completed_lessons', COALESCE(course_progress.completed_lessons, 0),
                            'total_lessons', private.discipleship_course_lesson_count(course_version.content),
                            'milestone_completed', private.discipleship_pathway_course_completion_met(
                                item.course_publication_id, v_actor_id
                            ),
                            'prerequisites_met', NOT EXISTS (
                                SELECT 1
                                  FROM private.discipleship_pathway_branch_publication_items AS previous_item
                                 WHERE previous_item.pathway_publication_id = publication.id
                                   AND previous_item.step_number < item.step_number
                                   AND NOT private.discipleship_pathway_course_completion_met(
                                        previous_item.course_publication_id, v_actor_id
                                   )
                            )
                        )
                        ORDER BY item.step_number
                    )
                      FROM private.discipleship_pathway_branch_publication_items AS item
                      JOIN private.discipleship_course_versions AS course_version
                        ON course_version.organization_id = item.organization_id
                       AND course_version.curriculum_id = item.curriculum_id
                       AND course_version.id = item.course_version_id
                      LEFT JOIN LATERAL (
                          SELECT enrolment.id, enrolment.enrolment_status
                            FROM private.discipleship_enrolments AS enrolment
                           WHERE enrolment.publication_id = item.course_publication_id
                             AND enrolment.learner_user_id = v_actor_id
                           ORDER BY enrolment.enrolled_at DESC, enrolment.created_at DESC
                           LIMIT 1
                      ) AS course_enrolment ON true
                      LEFT JOIN LATERAL (
                          SELECT pg_catalog.count(*)::integer AS completed_lessons
                            FROM private.discipleship_lesson_progress AS progress
                           WHERE progress.enrolment_id = course_enrolment.id
                             AND progress.progress_status = 'completed'
                      ) AS course_progress ON true
                     WHERE item.pathway_publication_id = publication.id
                ), '[]'::jsonb)
            )
            ORDER BY version.pathway_title, version.version_number DESC
        ),
        '[]'::jsonb
    )
      INTO v_result
      FROM private.discipleship_pathway_branch_publications AS publication
      JOIN private.discipleship_pathway_versions AS version
        ON version.id = publication.pathway_version_id
       AND version.organization_id = publication.organization_id
       AND version.pathway_id = publication.pathway_id
      LEFT JOIN private.discipleship_pathway_enrolments AS pathway_enrolment
        ON pathway_enrolment.pathway_publication_id = publication.id
       AND pathway_enrolment.learner_user_id = v_actor_id
     WHERE publication.organization_id = v_organization_id
       AND publication.church_id = p_church_id
       AND (
            publication.publication_status = 'published'
            OR pathway_enrolment.id IS NOT NULL
       );

    RETURN v_result;
END;
$function$;

CREATE OR REPLACE FUNCTION public.enrol_myself_in_discipleship_pathway(
    p_pathway_publication_id uuid
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_publication record;
    v_enrolment_id uuid;
    v_status text;
    v_existing boolean := false;
BEGIN
    IF v_actor_id IS NULL OR p_pathway_publication_id IS NULL THEN
        RAISE EXCEPTION 'Sign in and choose a learning pathway.'
            USING ERRCODE = '42501';
    END IF;

    SELECT publication.organization_id, publication.church_id,
           publication.pathway_id, publication.pathway_version_id,
           publication.publication_status
      INTO v_publication
      FROM private.discipleship_pathway_branch_publications AS publication
     WHERE publication.id = p_pathway_publication_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'This pathway is not available to your active branch membership.'
            USING ERRCODE = '42501';
    END IF;

    IF NOT private.discipleship_user_is_eligible_branch_member(
        v_actor_id, v_publication.organization_id, v_publication.church_id
    ) THEN
        RAISE EXCEPTION 'This pathway is not available to your active branch membership.'
            USING ERRCODE = '42501';
    END IF;

    SELECT enrolment.id, enrolment.enrolment_status
      INTO v_enrolment_id, v_status
      FROM private.discipleship_pathway_enrolments AS enrolment
     WHERE enrolment.pathway_publication_id = p_pathway_publication_id
       AND enrolment.learner_user_id = v_actor_id;
    v_existing := FOUND;

    IF NOT FOUND THEN
        IF v_publication.publication_status <> 'published'
           OR EXISTS (
                SELECT 1
                  FROM private.discipleship_pathway_branch_publication_items AS item
                  JOIN private.discipleship_branch_publications AS course_publication
                    ON course_publication.id = item.course_publication_id
                  JOIN private.discipleship_curricula AS curriculum
                    ON curriculum.organization_id = item.organization_id
                   AND curriculum.id = item.curriculum_id
                 WHERE item.pathway_publication_id = p_pathway_publication_id
                   AND (course_publication.publication_status <> 'published'
                        OR curriculum.curriculum_status <> 'active')
           ) THEN
            RAISE EXCEPTION 'This pathway or one of its course milestones is no longer open for new enrolment.'
                USING ERRCODE = '55000';
        END IF;

        INSERT INTO private.discipleship_pathway_enrolments (
            organization_id, church_id, pathway_publication_id, learner_user_id
        )
        VALUES (
            v_publication.organization_id, v_publication.church_id,
            p_pathway_publication_id, v_actor_id
        )
        ON CONFLICT (pathway_publication_id, learner_user_id) DO NOTHING
        RETURNING id, enrolment_status INTO v_enrolment_id, v_status;

        IF v_enrolment_id IS NOT NULL THEN
            INSERT INTO private.discipleship_pathway_events (
                organization_id, church_id, pathway_id, pathway_version_id,
                pathway_publication_id, pathway_enrolment_id, actor_user_id,
                event_type, details
            )
            VALUES (
                v_publication.organization_id, v_publication.church_id,
                v_publication.pathway_id, v_publication.pathway_version_id,
                p_pathway_publication_id, v_enrolment_id, v_actor_id,
                'enrolled', '{}'::jsonb
            );
        ELSE
            SELECT enrolment.id, enrolment.enrolment_status
              INTO v_enrolment_id, v_status
              FROM private.discipleship_pathway_enrolments AS enrolment
             WHERE enrolment.pathway_publication_id = p_pathway_publication_id
               AND enrolment.learner_user_id = v_actor_id;
        END IF;
    END IF;

    PERFORM private.refresh_discipleship_pathway_enrolment(v_enrolment_id);

    SELECT enrolment.enrolment_status
      INTO v_status
      FROM private.discipleship_pathway_enrolments AS enrolment
     WHERE enrolment.id = v_enrolment_id;

    RETURN pg_catalog.jsonb_build_object(
        'status', CASE WHEN v_status = 'completed' THEN 'already_completed'
                       WHEN v_existing THEN 'already_enrolled'
                       ELSE 'enrolled' END,
        'pathway_enrolment_id', v_enrolment_id,
        'enrolment_status', v_status
    );
END;
$function$;

CREATE OR REPLACE FUNCTION public.start_my_discipleship_pathway_step(
    p_pathway_enrolment_id uuid,
    p_step_number integer
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_enrolment record;
    v_step record;
    v_course_enrolment_id uuid;
    v_course_enrolment_status text;
    v_result jsonb;
    v_new_enrolment boolean := false;
    v_pathway_status text;
BEGIN
    IF v_actor_id IS NULL
       OR p_pathway_enrolment_id IS NULL
       OR p_step_number IS NULL
       OR p_step_number NOT BETWEEN 1 AND 20 THEN
        RAISE EXCEPTION 'Choose a valid pathway milestone after signing in.'
            USING ERRCODE = '42501';
    END IF;

    SELECT
        pathway_enrolment.id,
        pathway_enrolment.organization_id,
        pathway_enrolment.church_id,
        pathway_enrolment.pathway_publication_id,
        pathway_enrolment.learner_user_id,
        pathway_enrolment.enrolment_status,
        publication.pathway_id,
        publication.pathway_version_id
      INTO v_enrolment
      FROM private.discipleship_pathway_enrolments AS pathway_enrolment
      JOIN private.discipleship_pathway_branch_publications AS publication
        ON publication.id = pathway_enrolment.pathway_publication_id
       AND publication.organization_id = pathway_enrolment.organization_id
       AND publication.church_id = pathway_enrolment.church_id
     WHERE pathway_enrolment.id = p_pathway_enrolment_id
       AND pathway_enrolment.learner_user_id = v_actor_id
     FOR SHARE OF pathway_enrolment;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'This pathway enrolment is not available to your active branch account.'
            USING ERRCODE = '42501';
    END IF;

    IF NOT private.discipleship_user_is_eligible_branch_member(
        v_actor_id, v_enrolment.organization_id, v_enrolment.church_id
    ) THEN
        RAISE EXCEPTION 'This pathway enrolment is not available to your active branch account.'
            USING ERRCODE = '42501';
    END IF;

    IF v_enrolment.enrolment_status <> 'active' THEN
        RAISE EXCEPTION 'This pathway has already been completed.'
            USING ERRCODE = '55000';
    END IF;

    SELECT item.step_number, item.milestone_title, item.course_publication_id
      INTO v_step
      FROM private.discipleship_pathway_branch_publication_items AS item
     WHERE item.pathway_publication_id = v_enrolment.pathway_publication_id
       AND item.step_number = p_step_number;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'This milestone is not part of your pathway.'
            USING ERRCODE = '42501';
    END IF;

    IF EXISTS (
        SELECT 1
          FROM private.discipleship_pathway_branch_publication_items AS previous_item
         WHERE previous_item.pathway_publication_id = v_enrolment.pathway_publication_id
           AND previous_item.step_number < p_step_number
           AND NOT private.discipleship_pathway_course_completion_met(
                previous_item.course_publication_id, v_actor_id
           )
    ) THEN
        RAISE EXCEPTION 'Complete every earlier pathway milestone, including its latest required assessment, before starting this step.'
            USING ERRCODE = '55000';
    END IF;

    SELECT course_enrolment.id, course_enrolment.enrolment_status
      INTO v_course_enrolment_id, v_course_enrolment_status
      FROM private.discipleship_enrolments AS course_enrolment
     WHERE course_enrolment.publication_id = v_step.course_publication_id
       AND course_enrolment.learner_user_id = v_actor_id
       AND course_enrolment.enrolment_status IN ('active', 'completed')
     ORDER BY course_enrolment.enrolled_at DESC, course_enrolment.created_at DESC
     LIMIT 1;

    IF v_course_enrolment_id IS NULL THEN
        v_result := public.enrol_myself_in_discipleship_course(v_step.course_publication_id);
        v_course_enrolment_id := (v_result->>'enrolment_id')::uuid;
        v_course_enrolment_status := v_result->>'enrolment_status';
        v_new_enrolment := v_result->>'status' = 'enrolled';
    END IF;

    IF v_new_enrolment THEN
        INSERT INTO private.discipleship_pathway_events (
            organization_id, church_id, pathway_id, pathway_version_id,
            pathway_publication_id, pathway_enrolment_id, actor_user_id,
            event_type, details
        )
        VALUES (
            v_enrolment.organization_id, v_enrolment.church_id,
            v_enrolment.pathway_id, v_enrolment.pathway_version_id,
            v_enrolment.pathway_publication_id, v_enrolment.id, v_actor_id,
            'milestone_started',
            pg_catalog.jsonb_build_object(
                'step_number', p_step_number,
                'course_enrolment_id', v_course_enrolment_id
            )
        );
    END IF;

    PERFORM private.refresh_discipleship_pathway_enrolment(v_enrolment.id);

    SELECT enrolment.enrolment_status
      INTO v_pathway_status
      FROM private.discipleship_pathway_enrolments AS enrolment
     WHERE enrolment.id = v_enrolment.id;

    RETURN pg_catalog.jsonb_build_object(
        'status', COALESCE(v_result->>'status', 'already_enrolled'),
        'pathway_enrolment_id', v_enrolment.id,
        'course_enrolment_id', v_course_enrolment_id,
        'course_enrolment_status', v_course_enrolment_status,
        'pathway_enrolment_status', v_pathway_status,
        'milestone_title', v_step.milestone_title,
        'step_number', p_step_number
    );
END;
$function$;

-- Internal helpers and event trigger functions are never browser-callable.
REVOKE ALL ON FUNCTION private.prevent_discipleship_pathway_record_mutation() FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION private.guard_discipleship_pathway_publication_transition() FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION private.guard_discipleship_pathway_enrolment_transition() FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION private.discipleship_pathway_course_completion_met(uuid,uuid) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION private.refresh_discipleship_pathway_enrolment(uuid) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION private.sync_discipleship_pathway_completion_from_course_enrolment() FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION private.sync_discipleship_pathway_completion_from_assessment_attempt() FROM PUBLIC, anon, authenticated, service_role;

REVOKE ALL ON FUNCTION public.list_my_discipleship_pathway_course_options(uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.create_my_discipleship_pathway_version(uuid,uuid,text,text,jsonb) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.publish_my_discipleship_pathway(uuid,uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.list_my_discipleship_pathway_admin_workspace(uuid,uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.list_my_discipleship_pathways(uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.enrol_myself_in_discipleship_pathway(uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.start_my_discipleship_pathway_step(uuid,integer) FROM PUBLIC, anon;

GRANT EXECUTE ON FUNCTION public.list_my_discipleship_pathway_course_options(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.create_my_discipleship_pathway_version(uuid,uuid,text,text,jsonb) TO authenticated;
GRANT EXECUTE ON FUNCTION public.publish_my_discipleship_pathway(uuid,uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.list_my_discipleship_pathway_admin_workspace(uuid,uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.list_my_discipleship_pathways(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.enrol_myself_in_discipleship_pathway(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.start_my_discipleship_pathway_step(uuid,integer) TO authenticated;

COMMIT;

SELECT 'P4.4 Discipleship Pathways PostgreSQL migration applied.' AS result;
