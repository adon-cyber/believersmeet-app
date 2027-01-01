-- P4.2-B: branch-scoped discipleship cohorts and explicit facilitators.
-- Reuses public.groups / public.group_members as the canonical Small Groups
-- identity and membership source. No group roster is copied into Academy.
-- Candidate only: do not apply to Staging or Production before release review.

BEGIN;
SET LOCAL lock_timeout = '5s';
SET LOCAL statement_timeout = '90s';

DO $p42b_preflight$
BEGIN
    IF to_regclass('public.groups') IS NULL
       OR to_regclass('public.group_members') IS NULL
       OR to_regclass('public.profiles') IS NULL
       OR to_regclass('public.churches') IS NULL
       OR to_regclass('public.church_organization_branches') IS NULL
       OR to_regclass('private.discipleship_branch_publications') IS NULL
       OR to_regclass('private.discipleship_enrolments') IS NULL
       OR to_regclass('private.discipleship_audit_events') IS NULL
       OR to_regprocedure('private.discipleship_user_is_eligible_branch_member(uuid,uuid,uuid)') IS NULL
       OR to_regprocedure('private.discipleship_user_can_manage_branch(uuid,uuid,uuid)') IS NULL
       OR to_regprocedure('public.list_my_discipleship_courses(uuid)') IS NULL THEN
        RAISE EXCEPTION 'P4.2-B requires the M2 Groups, P4.0, P4.1 and P4.2-A foundations.';
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM information_schema.columns
         WHERE table_schema = 'public' AND table_name = 'groups'
           AND column_name IN ('id', 'church_id', 'name', 'created_by',
                               'leader_user_id', 'group_admin_user_id')
         GROUP BY table_schema, table_name
        HAVING pg_catalog.count(*) = 6
    ) OR NOT EXISTS (
        SELECT 1 FROM information_schema.columns
         WHERE table_schema = 'public' AND table_name = 'group_members'
           AND column_name IN ('group_id', 'user_id', 'status')
         GROUP BY table_schema, table_name
        HAVING pg_catalog.count(*) = 3
    ) THEN
        RAISE EXCEPTION 'P4.2-B requires the verified Small Groups identity and approved-membership columns.';
    END IF;

END;
$p42b_preflight$;

CREATE TABLE private.discipleship_cohorts (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    organization_id uuid NOT NULL,
    church_id uuid NOT NULL,
    publication_id uuid NOT NULL,
    group_id uuid,
    group_id_snapshot uuid,
    group_link_required boolean NOT NULL DEFAULT false,
    title text NOT NULL
        CHECK (pg_catalog.char_length(pg_catalog.btrim(title)) BETWEEN 2 AND 160),
    description text
        CHECK (description IS NULL OR pg_catalog.char_length(description) <= 2000),
    starts_at timestamptz,
    ends_at timestamptz,
    cohort_status text NOT NULL DEFAULT 'open'
        CHECK (cohort_status IN ('open', 'closed')),
    created_by uuid NOT NULL REFERENCES public.profiles(id) ON DELETE RESTRICT,
    created_at timestamptz NOT NULL DEFAULT pg_catalog.statement_timestamp(),
    updated_at timestamptz NOT NULL DEFAULT pg_catalog.statement_timestamp(),
    closed_at timestamptz,
    CONSTRAINT discipleship_cohorts_branch_fkey
        FOREIGN KEY (organization_id, church_id)
        REFERENCES public.church_organization_branches (organization_id, church_id)
        ON DELETE RESTRICT,
    CONSTRAINT discipleship_cohorts_publication_fkey
        FOREIGN KEY (organization_id, church_id, publication_id)
        REFERENCES private.discipleship_branch_publications
            (organization_id, church_id, id)
        ON DELETE RESTRICT,
    CONSTRAINT discipleship_cohorts_group_fkey
        FOREIGN KEY (group_id)
        REFERENCES public.groups(id)
        ON DELETE SET NULL,
    CONSTRAINT discipleship_cohorts_org_branch_id_key
        UNIQUE (organization_id, church_id, id),
    CONSTRAINT discipleship_cohorts_group_snapshot_chk
        CHECK (
            (group_id IS NULL AND group_id_snapshot IS NULL AND group_link_required = false)
            OR
            (group_id IS NOT NULL AND group_id_snapshot = group_id AND group_link_required = true)
            OR
            (group_id IS NULL AND group_id_snapshot IS NOT NULL AND group_link_required = true
                AND cohort_status = 'closed')
        ),
    CONSTRAINT discipleship_cohorts_close_state_chk
        CHECK (
            (cohort_status = 'open' AND closed_at IS NULL)
            OR (cohort_status = 'closed' AND closed_at IS NOT NULL)
        ),
    CONSTRAINT discipleship_cohorts_schedule_chk
        CHECK (starts_at IS NULL OR ends_at IS NULL OR ends_at > starts_at)
);

CREATE TABLE private.discipleship_cohort_participants (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    organization_id uuid NOT NULL,
    church_id uuid NOT NULL,
    cohort_id uuid NOT NULL,
    participant_user_id uuid NOT NULL REFERENCES public.profiles(id) ON DELETE RESTRICT,
    participant_status text NOT NULL DEFAULT 'active'
        CHECK (participant_status IN ('active', 'left')),
    joined_at timestamptz NOT NULL DEFAULT pg_catalog.statement_timestamp(),
    left_at timestamptz,
    CONSTRAINT discipleship_cohort_participants_cohort_fkey
        FOREIGN KEY (organization_id, church_id, cohort_id)
        REFERENCES private.discipleship_cohorts (organization_id, church_id, id)
        ON DELETE RESTRICT,
    CONSTRAINT discipleship_cohort_participants_lifecycle_chk
        CHECK (
            (participant_status = 'active' AND left_at IS NULL)
            OR (participant_status = 'left' AND left_at IS NOT NULL)
        )
);

CREATE UNIQUE INDEX discipleship_cohort_participants_one_active_idx
    ON private.discipleship_cohort_participants (cohort_id, participant_user_id)
    WHERE participant_status = 'active';

CREATE INDEX discipleship_cohorts_branch_status_created_idx
    ON private.discipleship_cohorts (organization_id, church_id, cohort_status, created_at DESC);

CREATE INDEX discipleship_cohorts_publication_idx
    ON private.discipleship_cohorts (publication_id, cohort_status);

CREATE INDEX discipleship_cohort_participants_branch_user_idx
    ON private.discipleship_cohort_participants
        (organization_id, church_id, participant_user_id, participant_status);

CREATE TABLE private.discipleship_cohort_facilitator_assignments (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    organization_id uuid NOT NULL,
    church_id uuid NOT NULL,
    cohort_id uuid NOT NULL,
    facilitator_user_id uuid NOT NULL REFERENCES public.profiles(id) ON DELETE RESTRICT,
    assignment_status text NOT NULL DEFAULT 'active'
        CHECK (assignment_status IN ('active', 'revoked')),
    assigned_by uuid NOT NULL REFERENCES public.profiles(id) ON DELETE RESTRICT,
    assigned_at timestamptz NOT NULL DEFAULT pg_catalog.statement_timestamp(),
    revoked_by uuid REFERENCES public.profiles(id) ON DELETE RESTRICT,
    revoked_at timestamptz,
    reason text
        CHECK (reason IS NULL OR pg_catalog.char_length(reason) <= 500),
    CONSTRAINT discipleship_cohort_facilitators_cohort_fkey
        FOREIGN KEY (organization_id, church_id, cohort_id)
        REFERENCES private.discipleship_cohorts (organization_id, church_id, id)
        ON DELETE RESTRICT,
    CONSTRAINT discipleship_cohort_facilitators_lifecycle_chk
        CHECK (
            (assignment_status = 'active' AND revoked_by IS NULL AND revoked_at IS NULL)
            OR (assignment_status = 'revoked' AND revoked_by IS NOT NULL AND revoked_at IS NOT NULL)
        )
);

CREATE UNIQUE INDEX discipleship_cohort_facilitators_one_active_idx
    ON private.discipleship_cohort_facilitator_assignments
        (cohort_id, facilitator_user_id)
    WHERE assignment_status = 'active';

CREATE INDEX discipleship_cohort_facilitators_user_status_idx
    ON private.discipleship_cohort_facilitator_assignments
        (facilitator_user_id, church_id, assignment_status);

ALTER TABLE private.discipleship_cohorts ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.discipleship_cohort_participants ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.discipleship_cohort_facilitator_assignments ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON TABLE
    private.discipleship_cohorts,
    private.discipleship_cohort_participants,
    private.discipleship_cohort_facilitator_assignments
FROM PUBLIC, anon, authenticated, service_role;

-- Preserve every existing P4.0/P4.1/P4.2 audit action and append the P4.2-B
-- cohort lifecycle events. Audit rows remain immutable under the P4.0 trigger.
ALTER TABLE private.discipleship_audit_events
    DROP CONSTRAINT IF EXISTS discipleship_audit_events_action_check;

ALTER TABLE private.discipleship_audit_events
    ADD CONSTRAINT discipleship_audit_events_action_check
    CHECK (action IN (
        'coordinator_granted',
        'coordinator_suspended',
        'coordinator_reactivated',
        'coordinator_revoked',
        'curriculum_created',
        'curriculum_activated',
        'curriculum_archived',
        'course_version_created',
        'branch_publication_created',
        'branch_course_published',
        'branch_course_archived',
        'learner_enrolled',
        'lesson_completed',
        'enrolment_withdrawn',
        'mentor_assigned',
        'mentor_consent_granted',
        'mentor_consent_revoked',
        'certificate_issued',
        'certificate_revoked',
        'cohort_created',
        'cohort_closed',
        'cohort_facilitator_assigned',
        'cohort_facilitator_revoked',
        'cohort_joined',
        'cohort_left',
        'cohort_group_unlinked'
    ));

-- Validate every group reference against the same branch. This is a database
-- trigger, not merely a UI check, and prevents a cross-branch group link.
CREATE OR REPLACE FUNCTION private.validate_discipleship_cohort_group_scope()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
BEGIN
    IF NEW.group_id IS NOT NULL THEN
        IF NOT EXISTS (
            SELECT 1
              FROM public.groups AS small_group
              JOIN public.churches AS church
                ON church.id = small_group.church_id
             WHERE small_group.id = NEW.group_id
               AND small_group.church_id = NEW.church_id
               AND church.status = 'approved'
        ) THEN
            RAISE EXCEPTION 'A cohort can only link to a Small Group in the same approved branch.'
                USING ERRCODE = '23514';
        END IF;
        NEW.group_id_snapshot := NEW.group_id;
        NEW.group_link_required := true;
    ELSIF NEW.group_id_snapshot IS NOT NULL THEN
        NEW.group_link_required := true;
    ELSE
        NEW.group_link_required := false;
    END IF;

    RETURN NEW;
END;
$function$;

ALTER FUNCTION private.validate_discipleship_cohort_group_scope() OWNER TO postgres;
REVOKE ALL ON FUNCTION private.validate_discipleship_cohort_group_scope()
    FROM PUBLIC, anon, authenticated, service_role;

CREATE TRIGGER discipleship_cohorts_validate_group_scope
BEFORE INSERT OR UPDATE OF group_id, group_id_snapshot, church_id, group_link_required
ON private.discipleship_cohorts
FOR EACH ROW
EXECUTE FUNCTION private.validate_discipleship_cohort_group_scope();

-- If a linked Small Group is deleted or moved to another branch, close the
-- cohort, unlink the live FK, preserve the historical group ID, and audit it.
CREATE OR REPLACE FUNCTION private.unlink_discipleship_cohorts_before_group_change()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_reason text;
BEGIN
    IF TG_OP = 'UPDATE' AND OLD.church_id IS NOT DISTINCT FROM NEW.church_id THEN
        RETURN NEW;
    END IF;

    v_reason := CASE WHEN TG_OP = 'DELETE' THEN 'group_deleted' ELSE 'group_branch_changed' END;

    WITH affected AS (
        UPDATE private.discipleship_cohorts AS cohort
           SET group_id = NULL,
               cohort_status = 'closed',
               closed_at = COALESCE(cohort.closed_at, pg_catalog.statement_timestamp()),
               updated_at = pg_catalog.statement_timestamp()
         WHERE cohort.group_id = OLD.id
         RETURNING cohort.organization_id, cohort.church_id, cohort.id
    )
    INSERT INTO private.discipleship_audit_events (
        organization_id, church_id, actor_user_id, curriculum_id,
        publication_id, action, details
    )
    SELECT affected.organization_id,
           affected.church_id,
           auth.uid(),
           publication.curriculum_id,
           affected_publication.publication_id,
           'cohort_group_unlinked',
           pg_catalog.jsonb_build_object(
               'cohort_id', affected.id,
               'group_id', OLD.id,
               'reason', v_reason
           )
      FROM affected
      JOIN private.discipleship_cohorts AS affected_publication
        ON affected_publication.id = affected.id
       AND affected_publication.organization_id = affected.organization_id
       AND affected_publication.church_id = affected.church_id
      JOIN private.discipleship_branch_publications AS publication
        ON publication.id = affected_publication.publication_id
       AND publication.organization_id = affected.organization_id
       AND publication.church_id = affected.church_id;

    IF TG_OP = 'DELETE' THEN
        RETURN OLD;
    END IF;
    RETURN NEW;
END;
$function$;

ALTER FUNCTION private.unlink_discipleship_cohorts_before_group_change() OWNER TO postgres;
REVOKE ALL ON FUNCTION private.unlink_discipleship_cohorts_before_group_change()
    FROM PUBLIC, anon, authenticated, service_role;

CREATE TRIGGER discipleship_cohorts_unlink_before_group_delete
BEFORE DELETE ON public.groups
FOR EACH ROW
EXECUTE FUNCTION private.unlink_discipleship_cohorts_before_group_change();

CREATE TRIGGER discipleship_cohorts_unlink_before_group_branch_change
BEFORE UPDATE OF church_id ON public.groups
FOR EACH ROW
EXECUTE FUNCTION private.unlink_discipleship_cohorts_before_group_change();

-- Closing/archive of the course delivery source also closes cohorts. Existing
-- P4.1 enrolments/progress are untouched and remain available to their owners.
CREATE OR REPLACE FUNCTION private.close_discipleship_cohorts_for_publication_archive()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_reason text;
BEGIN
    IF OLD.publication_status IS NOT DISTINCT FROM NEW.publication_status
       OR NEW.publication_status <> 'archived' THEN
        RETURN NEW;
    END IF;

    WITH affected AS (
        UPDATE private.discipleship_cohorts AS cohort
           SET cohort_status = 'closed',
               closed_at = COALESCE(cohort.closed_at, pg_catalog.statement_timestamp()),
               updated_at = pg_catalog.statement_timestamp()
         WHERE cohort.publication_id = NEW.id
           AND cohort.organization_id = NEW.organization_id
           AND cohort.church_id = NEW.church_id
           AND cohort.cohort_status = 'open'
         RETURNING cohort.id, cohort.organization_id, cohort.church_id
    )
    INSERT INTO private.discipleship_audit_events (
        organization_id, church_id, actor_user_id, curriculum_id,
        publication_id, action, details
    )
    SELECT affected.organization_id,
           affected.church_id,
           auth.uid(),
           NEW.curriculum_id,
           NEW.id,
           'cohort_closed',
           pg_catalog.jsonb_build_object('cohort_id', affected.id, 'reason', 'publication_archived')
      FROM affected;

    RETURN NEW;
END;
$function$;

CREATE OR REPLACE FUNCTION private.close_discipleship_cohorts_for_curriculum_archive()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
BEGIN
    IF OLD.curriculum_status IS NOT DISTINCT FROM NEW.curriculum_status
       OR NEW.curriculum_status <> 'archived' THEN
        RETURN NEW;
    END IF;

    WITH affected AS (
        UPDATE private.discipleship_cohorts AS cohort
           SET cohort_status = 'closed',
               closed_at = COALESCE(cohort.closed_at, pg_catalog.statement_timestamp()),
               updated_at = pg_catalog.statement_timestamp()
          FROM private.discipleship_branch_publications AS publication
         WHERE cohort.publication_id = publication.id
           AND cohort.organization_id = publication.organization_id
           AND cohort.church_id = publication.church_id
           AND publication.curriculum_id = NEW.id
           AND publication.organization_id = NEW.organization_id
           AND cohort.cohort_status = 'open'
         RETURNING cohort.id, cohort.organization_id, cohort.church_id,
                   cohort.publication_id
    )
    INSERT INTO private.discipleship_audit_events (
        organization_id, church_id, actor_user_id, curriculum_id,
        publication_id, action, details
    )
    SELECT affected.organization_id,
           affected.church_id,
           auth.uid(),
           NEW.id,
           affected.publication_id,
           'cohort_closed',
           pg_catalog.jsonb_build_object('cohort_id', affected.id, 'reason', 'curriculum_archived')
      FROM affected;

    RETURN NEW;
END;
$function$;

ALTER FUNCTION private.close_discipleship_cohorts_for_publication_archive() OWNER TO postgres;
ALTER FUNCTION private.close_discipleship_cohorts_for_curriculum_archive() OWNER TO postgres;
REVOKE ALL ON FUNCTION private.close_discipleship_cohorts_for_publication_archive()
    FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION private.close_discipleship_cohorts_for_curriculum_archive()
    FROM PUBLIC, anon, authenticated, service_role;

CREATE TRIGGER discipleship_cohorts_close_on_publication_archive
AFTER UPDATE OF publication_status ON private.discipleship_branch_publications
FOR EACH ROW
EXECUTE FUNCTION private.close_discipleship_cohorts_for_publication_archive();

CREATE TRIGGER discipleship_cohorts_close_on_curriculum_archive
AFTER UPDATE OF curriculum_status ON private.discipleship_curricula
FOR EACH ROW
EXECUTE FUNCTION private.close_discipleship_cohorts_for_curriculum_archive();

-- Participation requires current approved Small Group membership, not merely
-- a creator/leader/Admin relationship. A member removed from the group loses
-- cohort access immediately; their Academy course record remains separate.
CREATE OR REPLACE FUNCTION private.discipleship_user_is_eligible_cohort_participant(
    p_user_id uuid,
    p_cohort_id uuid
)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
    SELECT p_user_id IS NOT NULL
       AND p_cohort_id IS NOT NULL
       AND EXISTS (
            SELECT 1
              FROM private.discipleship_cohorts AS cohort
             WHERE cohort.id = p_cohort_id
               AND cohort.cohort_status = 'open'
               AND private.discipleship_user_is_eligible_branch_member(
                    p_user_id, cohort.organization_id, cohort.church_id
               )
               AND (
                    cohort.group_link_required IS FALSE
                    OR (
                        cohort.group_id IS NOT NULL
                        AND EXISTS (
                            SELECT 1
                              FROM public.groups AS small_group
                              JOIN public.churches AS church
                                ON church.id = small_group.church_id
                              JOIN public.group_members AS group_member
                                ON group_member.group_id = small_group.id
                             WHERE small_group.id = cohort.group_id
                               AND small_group.church_id = cohort.church_id
                               AND church.status = 'approved'
                               AND group_member.user_id = p_user_id
                               AND group_member.status = 'approved'
                        )
                    )
               )
       );
$function$;

-- Facilitators are never inferred from Small Group leadership. This helper
-- checks an explicit cohort assignment AND current branch/group eligibility.
-- A designated Small Group person can be selected by an Academy manager, but
-- must still receive an explicit facilitator assignment for this cohort.
CREATE OR REPLACE FUNCTION private.discipleship_user_is_eligible_cohort_facilitator(
    p_user_id uuid,
    p_cohort_id uuid
)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
    SELECT p_user_id IS NOT NULL
       AND p_cohort_id IS NOT NULL
       AND EXISTS (
            SELECT 1
              FROM private.discipleship_cohorts AS cohort
              JOIN private.discipleship_cohort_facilitator_assignments AS assignment
                ON assignment.organization_id = cohort.organization_id
               AND assignment.church_id = cohort.church_id
               AND assignment.cohort_id = cohort.id
               AND assignment.facilitator_user_id = p_user_id
               AND assignment.assignment_status = 'active'
              JOIN public.churches AS church
                ON church.id = cohort.church_id
               AND church.status = 'approved'
             WHERE cohort.id = p_cohort_id
               AND cohort.cohort_status = 'open'
               AND private.discipleship_user_is_eligible_branch_member(
                    p_user_id, cohort.organization_id, cohort.church_id
               )
               AND (
                    cohort.group_link_required IS FALSE
                    OR (
                        cohort.group_id IS NOT NULL
                        AND EXISTS (
                            SELECT 1
                              FROM public.groups AS small_group
                             WHERE small_group.id = cohort.group_id
                               AND small_group.church_id = cohort.church_id
                               AND (
                                    EXISTS (
                                        SELECT 1
                                          FROM public.group_members AS group_member
                                         WHERE group_member.group_id = small_group.id
                                           AND group_member.user_id = p_user_id
                                           AND group_member.status = 'approved'
                                    )
                                    OR p_user_id IN (
                                        small_group.created_by,
                                        small_group.leader_user_id,
                                        small_group.group_admin_user_id
                                    )
                               )
                        )
                    )
               )
       );
$function$;

REVOKE ALL ON FUNCTION private.discipleship_user_is_eligible_cohort_participant(uuid,uuid)
    FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION private.discipleship_user_is_eligible_cohort_facilitator(uuid,uuid)
    FROM PUBLIC, anon, authenticated, service_role;

-- Group options exposed to an Academy manager are intentionally narrow.
CREATE OR REPLACE FUNCTION public.list_my_discipleship_cohort_groups(p_church_id uuid)
RETURNS TABLE(group_id uuid, group_name text)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_organization_id uuid;
    v_actor_id uuid := auth.uid();
BEGIN
    IF v_actor_id IS NULL OR p_church_id IS NULL THEN
        RAISE EXCEPTION 'Sign in and select an approved branch.'
            USING ERRCODE = '42501';
    END IF;

    SELECT branch.organization_id
      INTO v_organization_id
      FROM public.church_organization_branches AS branch
      JOIN public.churches AS church ON church.id = branch.church_id
     WHERE branch.church_id = p_church_id
       AND branch.branch_status = 'approved'
       AND church.status = 'approved';

    IF NOT FOUND OR NOT private.discipleship_user_can_manage_branch(
        v_actor_id, v_organization_id, p_church_id
    ) THEN
        RAISE EXCEPTION 'You are not authorized to manage cohorts in this branch.'
            USING ERRCODE = '42501';
    END IF;

    RETURN QUERY
    SELECT small_group.id, small_group.name
      FROM public.groups AS small_group
      JOIN public.churches AS church
        ON church.id = small_group.church_id
       AND church.status = 'approved'
     WHERE small_group.church_id = p_church_id
     ORDER BY small_group.name, small_group.id;
END;
$function$;

CREATE OR REPLACE FUNCTION public.create_my_discipleship_cohort(
    p_organization_id uuid,
    p_church_id uuid,
    p_publication_id uuid,
    p_group_id uuid,
    p_title text,
    p_description text,
    p_starts_at timestamptz DEFAULT NULL,
    p_ends_at timestamptz DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_cohort_id uuid;
    v_curriculum_id uuid;
BEGIN
    IF v_actor_id IS NULL OR p_organization_id IS NULL OR p_church_id IS NULL
       OR p_publication_id IS NULL OR p_title IS NULL
       OR pg_catalog.char_length(pg_catalog.btrim(p_title)) NOT BETWEEN 2 AND 160
       OR (p_description IS NOT NULL AND pg_catalog.char_length(p_description) > 2000)
       OR (p_starts_at IS NOT NULL AND p_ends_at IS NOT NULL AND p_ends_at <= p_starts_at) THEN
        RAISE EXCEPTION 'Enter a valid cohort title, description and schedule.'
            USING ERRCODE = '22023';
    END IF;

    IF NOT private.discipleship_user_can_manage_branch(
        v_actor_id, p_organization_id, p_church_id
    ) THEN
        RAISE EXCEPTION 'Only an authorized Academy manager for this branch may create cohorts.'
            USING ERRCODE = '42501';
    END IF;

    SELECT publication.curriculum_id
      INTO v_curriculum_id
      FROM private.discipleship_branch_publications AS publication
      JOIN private.discipleship_curricula AS curriculum
        ON curriculum.organization_id = publication.organization_id
       AND curriculum.id = publication.curriculum_id
      JOIN public.church_organization_branches AS branch
        ON branch.organization_id = publication.organization_id
       AND branch.church_id = publication.church_id
      JOIN public.churches AS church
        ON church.id = publication.church_id
     WHERE publication.id = p_publication_id
       AND publication.organization_id = p_organization_id
       AND publication.church_id = p_church_id
       AND publication.publication_status = 'published'
       AND curriculum.curriculum_status = 'active'
       AND branch.branch_status = 'approved'
       AND church.status = 'approved';

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Choose a currently published course for this approved branch.'
            USING ERRCODE = '55000';
    END IF;

    IF p_group_id IS NOT NULL AND NOT EXISTS (
        SELECT 1
          FROM public.groups AS small_group
          JOIN public.churches AS church
            ON church.id = small_group.church_id
         WHERE small_group.id = p_group_id
           AND small_group.church_id = p_church_id
           AND church.status = 'approved'
    ) THEN
        RAISE EXCEPTION 'The selected Small Group does not belong to this approved branch.'
            USING ERRCODE = '42501';
    END IF;

    INSERT INTO private.discipleship_cohorts (
        organization_id, church_id, publication_id, group_id,
        group_id_snapshot, group_link_required, title, description,
        starts_at, ends_at, created_by
    )
    VALUES (
        p_organization_id, p_church_id, p_publication_id, p_group_id,
        p_group_id, p_group_id IS NOT NULL, pg_catalog.btrim(p_title),
        NULLIF(pg_catalog.btrim(COALESCE(p_description, '')), ''),
        p_starts_at, p_ends_at, v_actor_id
    )
    RETURNING id INTO v_cohort_id;

    INSERT INTO private.discipleship_audit_events (
        organization_id, church_id, actor_user_id, curriculum_id,
        publication_id, action, details
    )
    VALUES (
        p_organization_id, p_church_id, v_actor_id, v_curriculum_id,
        p_publication_id, 'cohort_created',
        pg_catalog.jsonb_build_object(
            'cohort_id', v_cohort_id,
            'group_id', p_group_id,
            'group_link_required', p_group_id IS NOT NULL
        )
    );

    RETURN pg_catalog.jsonb_build_object(
        'status', 'created',
        'cohort_id', v_cohort_id,
        'cohort_status', 'open'
    );
END;
$function$;

CREATE OR REPLACE FUNCTION public.list_my_discipleship_cohort_facilitator_candidates(
    p_cohort_id uuid
)
RETURNS TABLE(user_id uuid, display_name text)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_cohort private.discipleship_cohorts%ROWTYPE;
BEGIN
    SELECT cohort.* INTO v_cohort
      FROM private.discipleship_cohorts AS cohort
     WHERE cohort.id = p_cohort_id;

    IF NOT FOUND OR v_actor_id IS NULL
       OR NOT private.discipleship_user_can_manage_branch(
            v_actor_id, v_cohort.organization_id, v_cohort.church_id
       ) THEN
        RAISE EXCEPTION 'You are not authorized to assign facilitators to this cohort.'
            USING ERRCODE = '42501';
    END IF;

    IF v_cohort.cohort_status <> 'open' THEN
        RETURN;
    END IF;

    RETURN QUERY
    SELECT DISTINCT profile.id,
           COALESCE(
               NULLIF(profile.display_name, ''),
               NULLIF(profile.full_name, ''),
               'Member'
           ) AS display_name
      FROM public.profiles AS profile
     WHERE profile.role IS DISTINCT FROM 'super_admin'
       AND private.discipleship_user_is_eligible_branch_member(
            profile.id, v_cohort.organization_id, v_cohort.church_id
       )
       AND (
            v_cohort.group_link_required IS FALSE
            OR (
                v_cohort.group_id IS NOT NULL
                AND EXISTS (
                    SELECT 1
                      FROM public.groups AS small_group
                     WHERE small_group.id = v_cohort.group_id
                       AND small_group.church_id = v_cohort.church_id
                       AND (
                            EXISTS (
                                SELECT 1
                                  FROM public.group_members AS group_member
                                 WHERE group_member.group_id = small_group.id
                                   AND group_member.user_id = profile.id
                                   AND group_member.status = 'approved'
                            )
                            OR profile.id IN (
                                small_group.created_by,
                                small_group.leader_user_id,
                                small_group.group_admin_user_id
                            )
                       )
                )
            )
       )
       AND NOT EXISTS (
            SELECT 1
              FROM private.discipleship_cohort_facilitator_assignments AS assignment
             WHERE assignment.cohort_id = v_cohort.id
               AND assignment.facilitator_user_id = profile.id
               AND assignment.assignment_status = 'active'
       )
     ORDER BY display_name, profile.id;
END;
$function$;

CREATE OR REPLACE FUNCTION public.assign_my_discipleship_cohort_facilitator(
    p_cohort_id uuid,
    p_facilitator_user_id uuid,
    p_reason text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_cohort private.discipleship_cohorts%ROWTYPE;
    v_assignment_id uuid;
    v_rows integer;
BEGIN
    IF v_actor_id IS NULL OR p_cohort_id IS NULL OR p_facilitator_user_id IS NULL
       OR p_reason IS NULL
       OR pg_catalog.char_length(pg_catalog.btrim(p_reason)) NOT BETWEEN 5 AND 500 THEN
        RAISE EXCEPTION 'Choose a facilitator and provide a reason of 5 to 500 characters.'
            USING ERRCODE = '22023';
    END IF;

    SELECT cohort.* INTO v_cohort
      FROM private.discipleship_cohorts AS cohort
     WHERE cohort.id = p_cohort_id
     FOR UPDATE;

    IF NOT FOUND OR NOT private.discipleship_user_can_manage_branch(
        v_actor_id, v_cohort.organization_id, v_cohort.church_id
    ) THEN
        RAISE EXCEPTION 'You are not authorized to assign facilitators in this branch.'
            USING ERRCODE = '42501';
    END IF;

    IF v_cohort.cohort_status <> 'open'
       OR NOT private.discipleship_user_is_eligible_branch_member(
            p_facilitator_user_id, v_cohort.organization_id, v_cohort.church_id
       )
       OR (
            v_cohort.group_link_required
            AND (
                v_cohort.group_id IS NULL
                OR NOT EXISTS (
                    SELECT 1
                      FROM public.groups AS small_group
                     WHERE small_group.id = v_cohort.group_id
                       AND small_group.church_id = v_cohort.church_id
                       AND (
                            EXISTS (
                                SELECT 1
                                  FROM public.group_members AS group_member
                                 WHERE group_member.group_id = small_group.id
                                   AND group_member.user_id = p_facilitator_user_id
                                   AND group_member.status = 'approved'
                            )
                            OR p_facilitator_user_id IN (
                                small_group.created_by,
                                small_group.leader_user_id,
                                small_group.group_admin_user_id
                            )
                       )
                )
            )
       ) THEN
        RAISE EXCEPTION 'The selected facilitator must be an eligible member of this branch and, for a linked cohort, an approved group member or designated group person.'
            USING ERRCODE = '42501';
    END IF;

    INSERT INTO private.discipleship_cohort_facilitator_assignments (
        organization_id, church_id, cohort_id, facilitator_user_id,
        assigned_by, reason
    )
    VALUES (
        v_cohort.organization_id, v_cohort.church_id, v_cohort.id,
        p_facilitator_user_id, v_actor_id, pg_catalog.btrim(p_reason)
    )
    ON CONFLICT (cohort_id, facilitator_user_id)
        WHERE assignment_status = 'active'
    DO NOTHING
    RETURNING id INTO v_assignment_id;

    GET DIAGNOSTICS v_rows = ROW_COUNT;

    IF v_assignment_id IS NULL THEN
        SELECT assignment.id INTO v_assignment_id
          FROM private.discipleship_cohort_facilitator_assignments AS assignment
         WHERE assignment.cohort_id = v_cohort.id
           AND assignment.facilitator_user_id = p_facilitator_user_id
           AND assignment.assignment_status = 'active';
    ELSE
        INSERT INTO private.discipleship_audit_events (
            organization_id, church_id, actor_user_id, target_user_id,
            curriculum_id, publication_id, action, details
        )
        SELECT v_cohort.organization_id,
               v_cohort.church_id,
               v_actor_id,
               p_facilitator_user_id,
               publication.curriculum_id,
               v_cohort.publication_id,
               'cohort_facilitator_assigned',
               pg_catalog.jsonb_build_object(
                   'cohort_id', v_cohort.id,
                   'assignment_id', v_assignment_id,
                   'reason', pg_catalog.btrim(p_reason)
               )
          FROM private.discipleship_branch_publications AS publication
         WHERE publication.id = v_cohort.publication_id
           AND publication.organization_id = v_cohort.organization_id
           AND publication.church_id = v_cohort.church_id;
    END IF;

    RETURN pg_catalog.jsonb_build_object(
        'status', CASE WHEN v_rows = 0 THEN 'already_assigned' ELSE 'assigned' END,
        'assignment_id', v_assignment_id
    );
END;
$function$;

CREATE OR REPLACE FUNCTION public.revoke_my_discipleship_cohort_facilitator(
    p_assignment_id uuid,
    p_reason text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_assignment private.discipleship_cohort_facilitator_assignments%ROWTYPE;
BEGIN
    IF v_actor_id IS NULL OR p_assignment_id IS NULL
       OR p_reason IS NULL
       OR pg_catalog.char_length(pg_catalog.btrim(p_reason)) NOT BETWEEN 5 AND 500 THEN
        RAISE EXCEPTION 'Provide a reason of 5 to 500 characters to revoke a facilitator.'
            USING ERRCODE = '22023';
    END IF;

    SELECT assignment.* INTO v_assignment
      FROM private.discipleship_cohort_facilitator_assignments AS assignment
     WHERE assignment.id = p_assignment_id
     FOR UPDATE;

    IF NOT FOUND OR NOT private.discipleship_user_can_manage_branch(
        v_actor_id, v_assignment.organization_id, v_assignment.church_id
    ) THEN
        RAISE EXCEPTION 'You are not authorized to revoke this facilitator.'
            USING ERRCODE = '42501';
    END IF;

    IF v_assignment.assignment_status = 'revoked' THEN
        RETURN pg_catalog.jsonb_build_object('status', 'already_revoked');
    END IF;

    UPDATE private.discipleship_cohort_facilitator_assignments
       SET assignment_status = 'revoked',
           revoked_by = v_actor_id,
           revoked_at = pg_catalog.statement_timestamp(),
           reason = pg_catalog.btrim(p_reason)
     WHERE id = p_assignment_id;

    INSERT INTO private.discipleship_audit_events (
        organization_id, church_id, actor_user_id, target_user_id,
        curriculum_id, publication_id, action, details
    )
    SELECT v_assignment.organization_id,
           v_assignment.church_id,
           v_actor_id,
           v_assignment.facilitator_user_id,
           publication.curriculum_id,
           cohort.publication_id,
           'cohort_facilitator_revoked',
           pg_catalog.jsonb_build_object(
               'cohort_id', v_assignment.cohort_id,
               'assignment_id', p_assignment_id,
               'reason', pg_catalog.btrim(p_reason)
           )
      FROM private.discipleship_branch_publications AS publication
      JOIN private.discipleship_cohorts AS cohort
        ON cohort.publication_id = publication.id
       AND cohort.organization_id = publication.organization_id
       AND cohort.church_id = publication.church_id
     WHERE cohort.id = v_assignment.cohort_id;

    RETURN pg_catalog.jsonb_build_object('status', 'revoked');
END;
$function$;

CREATE OR REPLACE FUNCTION public.close_my_discipleship_cohort(
    p_cohort_id uuid,
    p_reason text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_cohort private.discipleship_cohorts%ROWTYPE;
BEGIN
    IF v_actor_id IS NULL OR p_cohort_id IS NULL
       OR p_reason IS NULL
       OR pg_catalog.char_length(pg_catalog.btrim(p_reason)) NOT BETWEEN 5 AND 500 THEN
        RAISE EXCEPTION 'Provide a reason of 5 to 500 characters to close a cohort.'
            USING ERRCODE = '22023';
    END IF;

    SELECT cohort.* INTO v_cohort
      FROM private.discipleship_cohorts AS cohort
     WHERE cohort.id = p_cohort_id
     FOR UPDATE;

    IF NOT FOUND OR NOT private.discipleship_user_can_manage_branch(
        v_actor_id, v_cohort.organization_id, v_cohort.church_id
    ) THEN
        RAISE EXCEPTION 'You are not authorized to close this cohort.'
            USING ERRCODE = '42501';
    END IF;

    IF v_cohort.cohort_status = 'closed' THEN
        RETURN pg_catalog.jsonb_build_object('status', 'already_closed');
    END IF;

    UPDATE private.discipleship_cohorts
       SET cohort_status = 'closed',
           closed_at = pg_catalog.statement_timestamp(),
           updated_at = pg_catalog.statement_timestamp()
     WHERE id = p_cohort_id;

    INSERT INTO private.discipleship_audit_events (
        organization_id, church_id, actor_user_id, curriculum_id,
        publication_id, action, details
    )
    SELECT v_cohort.organization_id,
           v_cohort.church_id,
           v_actor_id,
           publication.curriculum_id,
           v_cohort.publication_id,
           'cohort_closed',
           pg_catalog.jsonb_build_object(
               'cohort_id', v_cohort.id,
               'reason', pg_catalog.btrim(p_reason)
           )
      FROM private.discipleship_branch_publications AS publication
     WHERE publication.id = v_cohort.publication_id
       AND publication.organization_id = v_cohort.organization_id
       AND publication.church_id = v_cohort.church_id;

    RETURN pg_catalog.jsonb_build_object('status', 'closed');
END;
$function$;

-- Branch-level administration returns only cohort logistics, explicit
-- facilitator names and aggregate learner counts; never participant IDs.
CREATE OR REPLACE FUNCTION public.list_my_discipleship_cohort_admin_workspace(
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
    v_cohorts jsonb;
BEGIN
    IF v_actor_id IS NULL OR p_organization_id IS NULL OR p_church_id IS NULL
       OR NOT private.discipleship_user_can_manage_branch(
            v_actor_id, p_organization_id, p_church_id
       ) THEN
        RAISE EXCEPTION 'You are not authorized to administer learning cohorts in this branch.'
            USING ERRCODE = '42501';
    END IF;

    SELECT COALESCE(
        pg_catalog.jsonb_agg(item.cohort_data ORDER BY item.created_at DESC, item.cohort_id),
        '[]'::jsonb
    )
      INTO v_cohorts
      FROM (
            SELECT cohort.id AS cohort_id,
                   cohort.created_at,
                   pg_catalog.jsonb_build_object(
                       'cohort_id', cohort.id,
                       'title', cohort.title,
                       'description', cohort.description,
                       'cohort_status', cohort.cohort_status,
                       'group_id', cohort.group_id,
                       'group_name', small_group.name,
                       'group_link_required', cohort.group_link_required,
                       'starts_at', cohort.starts_at,
                       'ends_at', cohort.ends_at,
                       'created_at', cohort.created_at,
                       'course_title', course_version.course_title,
                       'publication_id', cohort.publication_id,
                       'active_participants', (
                           SELECT pg_catalog.count(*)::integer
                             FROM private.discipleship_cohort_participants AS participant
                            WHERE participant.cohort_id = cohort.id
                              AND participant.participant_status = 'active'
                              AND private.discipleship_user_is_eligible_cohort_participant(
                                    participant.participant_user_id, cohort.id
                              )
                       ),
                       'completed_course_learners', (
                           SELECT pg_catalog.count(DISTINCT participant.participant_user_id)::integer
                             FROM private.discipleship_cohort_participants AS participant
                             JOIN private.discipleship_enrolments AS enrolment
                               ON enrolment.publication_id = cohort.publication_id
                              AND enrolment.learner_user_id = participant.participant_user_id
                              AND enrolment.enrolment_status = 'completed'
                            WHERE participant.cohort_id = cohort.id
                              AND participant.participant_status = 'active'
                              AND private.discipleship_user_is_eligible_cohort_participant(
                                    participant.participant_user_id, cohort.id
                              )
                       ),
                       'facilitators', COALESCE((
                           SELECT pg_catalog.jsonb_agg(
                               pg_catalog.jsonb_build_object(
                                   'assignment_id', assignment.id,
                                   'user_id', assignment.facilitator_user_id,
                                   'display_name', COALESCE(
                                       NULLIF(profile.display_name, ''),
                                       NULLIF(profile.full_name, ''),
                                       'Facilitator'
                                   ),
                                   'access_current', private.discipleship_user_is_eligible_cohort_facilitator(
                                       assignment.facilitator_user_id, cohort.id
                                   )
                               )
                               ORDER BY COALESCE(profile.display_name, profile.full_name),
                                        assignment.facilitator_user_id
                           )
                             FROM private.discipleship_cohort_facilitator_assignments AS assignment
                             JOIN public.profiles AS profile
                               ON profile.id = assignment.facilitator_user_id
                            WHERE assignment.cohort_id = cohort.id
                              AND assignment.assignment_status = 'active'
                       ), '[]'::jsonb)
                   ) AS cohort_data
              FROM private.discipleship_cohorts AS cohort
              JOIN private.discipleship_branch_publications AS publication
                ON publication.id = cohort.publication_id
               AND publication.organization_id = cohort.organization_id
               AND publication.church_id = cohort.church_id
              JOIN private.discipleship_course_versions AS course_version
                ON course_version.id = publication.course_version_id
               AND course_version.organization_id = publication.organization_id
               AND course_version.curriculum_id = publication.curriculum_id
              LEFT JOIN public.groups AS small_group
                ON small_group.id = cohort.group_id
               AND small_group.church_id = cohort.church_id
             WHERE cohort.organization_id = p_organization_id
               AND cohort.church_id = p_church_id
      ) AS item;

    RETURN pg_catalog.jsonb_build_object(
        'organization_id', p_organization_id,
        'branch_id', p_church_id,
        'cohorts', v_cohorts
    );
END;
$function$;

CREATE OR REPLACE FUNCTION public.list_my_discipleship_cohorts(p_church_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_organization_id uuid;
    v_cohorts jsonb;
BEGIN
    IF v_actor_id IS NULL OR p_church_id IS NULL THEN
        RAISE EXCEPTION 'Sign in and select an active branch.'
            USING ERRCODE = '42501';
    END IF;

    SELECT branch.organization_id
      INTO v_organization_id
      FROM public.church_organization_branches AS branch
      JOIN public.churches AS church
        ON church.id = branch.church_id
     WHERE branch.church_id = p_church_id
       AND branch.branch_status = 'approved'
       AND church.status = 'approved';

    IF NOT FOUND OR NOT private.discipleship_user_is_eligible_branch_member(
        v_actor_id, v_organization_id, p_church_id
    ) THEN
        RAISE EXCEPTION 'You are not an eligible member of this branch.'
            USING ERRCODE = '42501';
    END IF;

    SELECT COALESCE(
        pg_catalog.jsonb_agg(item.cohort_data ORDER BY item.starts_at NULLS LAST,
                             item.created_at DESC, item.cohort_id),
        '[]'::jsonb
    )
      INTO v_cohorts
      FROM (
            SELECT cohort.id AS cohort_id,
                   cohort.created_at,
                   cohort.starts_at,
                   pg_catalog.jsonb_build_object(
                       'cohort_id', cohort.id,
                       'title', cohort.title,
                       'description', cohort.description,
                       'course_title', course_version.course_title,
                       'group_name', small_group.name,
                       'starts_at', cohort.starts_at,
                       'ends_at', cohort.ends_at,
                       'active_participants', (
                           SELECT pg_catalog.count(*)::integer
                             FROM private.discipleship_cohort_participants AS participant
                            WHERE participant.cohort_id = cohort.id
                              AND participant.participant_status = 'active'
                              AND private.discipleship_user_is_eligible_cohort_participant(
                                    participant.participant_user_id, cohort.id
                              )
                       ),
                       'has_course_enrolment', EXISTS (
                           SELECT 1
                             FROM private.discipleship_enrolments AS enrolment
                            WHERE enrolment.publication_id = cohort.publication_id
                              AND enrolment.learner_user_id = v_actor_id
                              AND enrolment.enrolment_status IN ('active', 'completed')
                       ),
                       'my_participation_id', (
                           SELECT participant.id
                             FROM private.discipleship_cohort_participants AS participant
                            WHERE participant.cohort_id = cohort.id
                              AND participant.participant_user_id = v_actor_id
                              AND participant.participant_status = 'active'
                            LIMIT 1
                       )
                   ) AS cohort_data
              FROM private.discipleship_cohorts AS cohort
              JOIN private.discipleship_branch_publications AS publication
                ON publication.id = cohort.publication_id
               AND publication.organization_id = cohort.organization_id
               AND publication.church_id = cohort.church_id
               AND publication.publication_status = 'published'
              JOIN private.discipleship_curricula AS curriculum
                ON curriculum.organization_id = publication.organization_id
               AND curriculum.id = publication.curriculum_id
               AND curriculum.curriculum_status = 'active'
              JOIN private.discipleship_course_versions AS course_version
                ON course_version.id = publication.course_version_id
               AND course_version.organization_id = publication.organization_id
               AND course_version.curriculum_id = publication.curriculum_id
              LEFT JOIN public.groups AS small_group
                ON small_group.id = cohort.group_id
               AND small_group.church_id = cohort.church_id
             WHERE cohort.organization_id = v_organization_id
               AND cohort.church_id = p_church_id
               AND cohort.cohort_status = 'open'
               AND private.discipleship_user_is_eligible_cohort_participant(
                    v_actor_id, cohort.id
               )
      ) AS item;

    RETURN v_cohorts;
END;
$function$;

-- Self-only participation history lets a learner leave an active cohort even
-- after linked Small Group membership is removed. It never returns another
-- participant's identity or progress.
CREATE OR REPLACE FUNCTION public.get_my_discipleship_cohort_participations(p_church_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_participations jsonb;
BEGIN
    IF v_actor_id IS NULL OR p_church_id IS NULL THEN
        RAISE EXCEPTION 'Sign in and select the branch for your cohort history.'
            USING ERRCODE = '42501';
    END IF;

    SELECT COALESCE(
        pg_catalog.jsonb_agg(
            pg_catalog.jsonb_build_object(
                'participation_id', participant.id,
                'cohort_id', cohort.id,
                'cohort_title', cohort.title,
                'course_title', course_version.course_title,
                'cohort_status', cohort.cohort_status,
                'participant_status', participant.participant_status,
                'joined_at', participant.joined_at,
                'left_at', participant.left_at,
                'has_current_access', (
                    participant.participant_status = 'active'
                    AND private.discipleship_user_is_eligible_cohort_participant(
                        v_actor_id, cohort.id
                    )
                )
            )
            ORDER BY participant.joined_at DESC, participant.id
        ),
        '[]'::jsonb
    )
      INTO v_participations
      FROM private.discipleship_cohort_participants AS participant
      JOIN private.discipleship_cohorts AS cohort
        ON cohort.id = participant.cohort_id
       AND cohort.organization_id = participant.organization_id
       AND cohort.church_id = participant.church_id
      JOIN private.discipleship_branch_publications AS publication
        ON publication.id = cohort.publication_id
       AND publication.organization_id = cohort.organization_id
       AND publication.church_id = cohort.church_id
      JOIN private.discipleship_course_versions AS course_version
        ON course_version.id = publication.course_version_id
       AND course_version.organization_id = publication.organization_id
       AND course_version.curriculum_id = publication.curriculum_id
     WHERE participant.participant_user_id = v_actor_id
       AND participant.church_id = p_church_id;

    RETURN v_participations;
END;
$function$;

CREATE OR REPLACE FUNCTION public.join_my_discipleship_cohort(p_cohort_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_cohort private.discipleship_cohorts%ROWTYPE;
    v_participation_id uuid;
    v_rows integer;
BEGIN
    IF v_actor_id IS NULL OR p_cohort_id IS NULL THEN
        RAISE EXCEPTION 'Sign in and select a cohort.'
            USING ERRCODE = '42501';
    END IF;

    SELECT cohort.* INTO v_cohort
      FROM private.discipleship_cohorts AS cohort
     WHERE cohort.id = p_cohort_id
     FOR UPDATE;

    IF NOT FOUND
       OR v_cohort.cohort_status <> 'open'
       OR NOT private.discipleship_user_is_eligible_cohort_participant(
            v_actor_id, p_cohort_id
       ) THEN
        RAISE EXCEPTION 'This cohort is unavailable or your current branch/Small Group membership does not permit joining.'
            USING ERRCODE = '42501';
    END IF;

    IF NOT EXISTS (
        SELECT 1
          FROM private.discipleship_enrolments AS enrolment
         WHERE enrolment.publication_id = v_cohort.publication_id
           AND enrolment.learner_user_id = v_actor_id
           AND enrolment.enrolment_status IN ('active', 'completed')
    ) THEN
        RAISE EXCEPTION 'Enrol in the published Academy course before joining its learning cohort.'
            USING ERRCODE = '55000';
    END IF;

    INSERT INTO private.discipleship_cohort_participants (
        organization_id, church_id, cohort_id, participant_user_id
    )
    VALUES (
        v_cohort.organization_id, v_cohort.church_id, v_cohort.id, v_actor_id
    )
    ON CONFLICT (cohort_id, participant_user_id)
        WHERE participant_status = 'active'
    DO NOTHING
    RETURNING id INTO v_participation_id;

    GET DIAGNOSTICS v_rows = ROW_COUNT;

    IF v_participation_id IS NULL THEN
        SELECT participant.id INTO v_participation_id
          FROM private.discipleship_cohort_participants AS participant
         WHERE participant.cohort_id = v_cohort.id
           AND participant.participant_user_id = v_actor_id
           AND participant.participant_status = 'active';
    ELSE
        INSERT INTO private.discipleship_audit_events (
            organization_id, church_id, actor_user_id, target_user_id,
            curriculum_id, publication_id, enrolment_id, action, details
        )
        SELECT v_cohort.organization_id,
               v_cohort.church_id,
               v_actor_id,
               v_actor_id,
               publication.curriculum_id,
               v_cohort.publication_id,
               enrolment.id,
               'cohort_joined',
               pg_catalog.jsonb_build_object(
                   'cohort_id', v_cohort.id,
                   'participation_id', v_participation_id
               )
          FROM private.discipleship_branch_publications AS publication
          JOIN private.discipleship_enrolments AS enrolment
            ON enrolment.publication_id = publication.id
           AND enrolment.learner_user_id = v_actor_id
           AND enrolment.enrolment_status IN ('active', 'completed')
         WHERE publication.id = v_cohort.publication_id
           AND publication.organization_id = v_cohort.organization_id
           AND publication.church_id = v_cohort.church_id
         ORDER BY enrolment.enrolled_at DESC
         LIMIT 1;
    END IF;

    RETURN pg_catalog.jsonb_build_object(
        'status', CASE WHEN v_rows = 0 THEN 'already_joined' ELSE 'joined' END,
        'participation_id', v_participation_id
    );
END;
$function$;

-- Leaving is a self-only revocation and remains available even after current
-- branch/group eligibility has been lost. It does not delete P4.1 enrolment.
CREATE OR REPLACE FUNCTION public.leave_my_discipleship_cohort(p_participation_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_participant private.discipleship_cohort_participants%ROWTYPE;
BEGIN
    IF v_actor_id IS NULL OR p_participation_id IS NULL THEN
        RAISE EXCEPTION 'Sign in and select your cohort participation.'
            USING ERRCODE = '42501';
    END IF;

    SELECT participant.* INTO v_participant
      FROM private.discipleship_cohort_participants AS participant
     WHERE participant.id = p_participation_id
       AND participant.participant_user_id = v_actor_id
     FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'This cohort participation does not belong to your account.'
            USING ERRCODE = '42501';
    END IF;

    IF v_participant.participant_status = 'left' THEN
        RETURN pg_catalog.jsonb_build_object('status', 'already_left');
    END IF;

    UPDATE private.discipleship_cohort_participants
       SET participant_status = 'left',
           left_at = pg_catalog.statement_timestamp()
     WHERE id = p_participation_id
       AND participant_user_id = v_actor_id;

    INSERT INTO private.discipleship_audit_events (
        organization_id, church_id, actor_user_id, target_user_id,
        action, details
    )
    VALUES (
        v_participant.organization_id,
        v_participant.church_id,
        v_actor_id,
        v_actor_id,
        'cohort_left',
        pg_catalog.jsonb_build_object(
            'cohort_id', v_participant.cohort_id,
            'participation_id', p_participation_id
        )
    );

    RETURN pg_catalog.jsonb_build_object('status', 'left');
END;
$function$;

-- Facilitators receive only a cohort-level operational summary. Individual
-- participant identities, lesson histories and private reflections are absent.
CREATE OR REPLACE FUNCTION public.list_my_discipleship_facilitated_cohorts(p_church_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_organization_id uuid;
    v_cohorts jsonb;
BEGIN
    IF v_actor_id IS NULL OR p_church_id IS NULL THEN
        RAISE EXCEPTION 'Sign in and select an active branch.'
            USING ERRCODE = '42501';
    END IF;

    SELECT branch.organization_id
      INTO v_organization_id
      FROM public.church_organization_branches AS branch
      JOIN public.churches AS church ON church.id = branch.church_id
     WHERE branch.church_id = p_church_id
       AND branch.branch_status = 'approved'
       AND church.status = 'approved';

    IF NOT FOUND OR NOT private.discipleship_user_is_eligible_branch_member(
        v_actor_id, v_organization_id, p_church_id
    ) THEN
        RAISE EXCEPTION 'You are not an eligible member of this branch.'
            USING ERRCODE = '42501';
    END IF;

    SELECT COALESCE(
        pg_catalog.jsonb_agg(
            pg_catalog.jsonb_build_object(
                'cohort_id', cohort.id,
                'title', cohort.title,
                'course_title', course_version.course_title,
                'group_name', small_group.name,
                'starts_at', cohort.starts_at,
                'ends_at', cohort.ends_at,
                'active_participants', (
                    SELECT pg_catalog.count(*)::integer
                      FROM private.discipleship_cohort_participants AS participant
                     WHERE participant.cohort_id = cohort.id
                       AND participant.participant_status = 'active'
                       AND private.discipleship_user_is_eligible_cohort_participant(
                            participant.participant_user_id, cohort.id
                       )
                ),
                'completed_course_learners', (
                    SELECT pg_catalog.count(DISTINCT participant.participant_user_id)::integer
                      FROM private.discipleship_cohort_participants AS participant
                      JOIN private.discipleship_enrolments AS enrolment
                        ON enrolment.publication_id = cohort.publication_id
                       AND enrolment.learner_user_id = participant.participant_user_id
                       AND enrolment.enrolment_status = 'completed'
                     WHERE participant.cohort_id = cohort.id
                       AND participant.participant_status = 'active'
                       AND private.discipleship_user_is_eligible_cohort_participant(
                            participant.participant_user_id, cohort.id
                       )
                )
            )
            ORDER BY cohort.starts_at NULLS LAST, cohort.created_at DESC
        ),
        '[]'::jsonb
    )
      INTO v_cohorts
      FROM private.discipleship_cohorts AS cohort
      JOIN private.discipleship_cohort_facilitator_assignments AS assignment
        ON assignment.cohort_id = cohort.id
       AND assignment.facilitator_user_id = v_actor_id
       AND assignment.assignment_status = 'active'
      JOIN private.discipleship_branch_publications AS publication
        ON publication.id = cohort.publication_id
       AND publication.organization_id = cohort.organization_id
       AND publication.church_id = cohort.church_id
      JOIN private.discipleship_course_versions AS course_version
        ON course_version.id = publication.course_version_id
       AND course_version.organization_id = publication.organization_id
       AND course_version.curriculum_id = publication.curriculum_id
      LEFT JOIN public.groups AS small_group
        ON small_group.id = cohort.group_id
       AND small_group.church_id = cohort.church_id
     WHERE cohort.organization_id = v_organization_id
       AND cohort.church_id = p_church_id
       AND cohort.cohort_status = 'open'
       AND private.discipleship_user_is_eligible_cohort_facilitator(
            v_actor_id, cohort.id
       );

    RETURN v_cohorts;
END;
$function$;

-- Apply ownership and least-privilege RPC grants. Private helpers and tables
-- remain unavailable to browser roles.
ALTER FUNCTION private.discipleship_user_is_eligible_cohort_participant(uuid,uuid) OWNER TO postgres;
ALTER FUNCTION private.discipleship_user_is_eligible_cohort_facilitator(uuid,uuid) OWNER TO postgres;

REVOKE ALL ON FUNCTION public.list_my_discipleship_cohort_groups(uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.create_my_discipleship_cohort(uuid,uuid,uuid,uuid,text,text,timestamptz,timestamptz) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.list_my_discipleship_cohort_facilitator_candidates(uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.assign_my_discipleship_cohort_facilitator(uuid,uuid,text) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.revoke_my_discipleship_cohort_facilitator(uuid,text) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.close_my_discipleship_cohort(uuid,text) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.list_my_discipleship_cohort_admin_workspace(uuid,uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.list_my_discipleship_cohorts(uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.get_my_discipleship_cohort_participations(uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.join_my_discipleship_cohort(uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.leave_my_discipleship_cohort(uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.list_my_discipleship_facilitated_cohorts(uuid) FROM PUBLIC, anon;

GRANT EXECUTE ON FUNCTION public.list_my_discipleship_cohort_groups(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.create_my_discipleship_cohort(uuid,uuid,uuid,uuid,text,text,timestamptz,timestamptz) TO authenticated;
GRANT EXECUTE ON FUNCTION public.list_my_discipleship_cohort_facilitator_candidates(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.assign_my_discipleship_cohort_facilitator(uuid,uuid,text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.revoke_my_discipleship_cohort_facilitator(uuid,text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.close_my_discipleship_cohort(uuid,text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.list_my_discipleship_cohort_admin_workspace(uuid,uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.list_my_discipleship_cohorts(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.get_my_discipleship_cohort_participations(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.join_my_discipleship_cohort(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.leave_my_discipleship_cohort(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.list_my_discipleship_facilitated_cohorts(uuid) TO authenticated;

COMMIT;
