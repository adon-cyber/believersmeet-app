-- P4.3-S: two-admin adult eligibility safeguarding layer.
-- Candidate only. Do not apply to Staging or Production before release approval.
BEGIN;
SET LOCAL lock_timeout = '5s';
SET LOCAL statement_timeout = '120s';

DO $p43s_preflight$
BEGIN
    IF to_regprocedure('private.discipleship_user_is_eligible_branch_member(uuid,uuid,uuid)') IS NULL
       OR to_regprocedure('private.discipleship_user_can_manage_branch(uuid,uuid,uuid)') IS NULL
       OR to_regclass('public.branch_role_assignments') IS NULL
       OR to_regclass('private.discipleship_mentor_assignments') IS NULL
       OR to_regclass('private.discipleship_assessment_attempts') IS NULL
       OR to_regclass('private.discipleship_certificates') IS NULL THEN
        RAISE EXCEPTION 'P4.3-S requires the complete M2/P3/P4.0–P4.3-C release chain.';
    END IF;
END;
$p43s_preflight$;


-- P4.3-S: privacy-preserving adult eligibility and safeguarding approvals.
-- Stores only a branch-scoped status and two reviewer attestations. It never
-- stores date of birth, identity-document numbers/images, or identity proofs.
CREATE TABLE private.discipleship_adult_eligibility (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    organization_id uuid NOT NULL,
    church_id uuid NOT NULL,
    user_id uuid NOT NULL REFERENCES public.profiles(id) ON DELETE RESTRICT,
    verification_status text NOT NULL DEFAULT 'pending'
        CHECK (verification_status IN ('pending', 'verified', 'revoked')),
    first_attested_by uuid NOT NULL REFERENCES public.profiles(id) ON DELETE RESTRICT,
    first_attested_at timestamptz NOT NULL DEFAULT pg_catalog.statement_timestamp(),
    second_attested_by uuid REFERENCES public.profiles(id) ON DELETE RESTRICT,
    second_attested_at timestamptz,
    verified_at timestamptz,
    revoked_by uuid REFERENCES public.profiles(id) ON DELETE RESTRICT,
    revoked_at timestamptz,
    revocation_code text CHECK (
        revocation_code IS NULL OR revocation_code IN
        ('incorrect_attestation', 'member_ineligible', 'administrative_correction')
    ),
    created_at timestamptz NOT NULL DEFAULT pg_catalog.statement_timestamp(),
    updated_at timestamptz NOT NULL DEFAULT pg_catalog.statement_timestamp(),
    CONSTRAINT discipleship_adult_eligibility_branch_fkey
        FOREIGN KEY (organization_id, church_id)
        REFERENCES public.church_organization_branches (organization_id, church_id)
        ON DELETE RESTRICT,
    CONSTRAINT discipleship_adult_eligibility_distinct_attestors_chk
        CHECK (second_attested_by IS NULL OR
               (second_attested_by <> first_attested_by AND second_attested_by <> user_id)),
    CONSTRAINT discipleship_adult_eligibility_first_attestor_chk
        CHECK (first_attested_by <> user_id),
    CONSTRAINT discipleship_adult_eligibility_lifecycle_chk CHECK (
        (verification_status = 'pending'
            AND second_attested_by IS NULL AND second_attested_at IS NULL
            AND verified_at IS NULL AND revoked_by IS NULL AND revoked_at IS NULL
            AND revocation_code IS NULL)
        OR
        (verification_status = 'verified'
            AND second_attested_by IS NOT NULL AND second_attested_at IS NOT NULL
            AND verified_at IS NOT NULL AND revoked_by IS NULL AND revoked_at IS NULL
            AND revocation_code IS NULL)
        OR
        (verification_status = 'revoked'
            AND revoked_by IS NOT NULL AND revoked_at IS NOT NULL
            AND revocation_code IS NOT NULL)
    ),
    CONSTRAINT discipleship_adult_eligibility_subject_key
        UNIQUE (organization_id, church_id, user_id)
);

CREATE INDEX discipleship_adult_eligibility_branch_status_idx
    ON private.discipleship_adult_eligibility
        (organization_id, church_id, verification_status, updated_at DESC);

CREATE TABLE private.discipleship_adult_eligibility_events (
    id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    eligibility_id uuid NOT NULL
        REFERENCES private.discipleship_adult_eligibility(id) ON DELETE RESTRICT,
    organization_id uuid NOT NULL,
    church_id uuid NOT NULL,
    user_id uuid NOT NULL REFERENCES public.profiles(id) ON DELETE RESTRICT,
    actor_user_id uuid REFERENCES public.profiles(id) ON DELETE RESTRICT,
    event_type text NOT NULL
        CHECK (event_type IN (
            'first_attestation_recorded',
            'verification_completed',
            'verification_revoked',
            'reverification_started'
        )),
    details jsonb NOT NULL DEFAULT '{}'::jsonb
        CHECK (pg_catalog.jsonb_typeof(details) = 'object'),
    created_at timestamptz NOT NULL DEFAULT pg_catalog.statement_timestamp(),
    CONSTRAINT discipleship_adult_eligibility_events_branch_fkey
        FOREIGN KEY (organization_id, church_id)
        REFERENCES public.church_organization_branches (organization_id, church_id)
        ON DELETE RESTRICT
);

CREATE INDEX discipleship_adult_eligibility_events_subject_idx
    ON private.discipleship_adult_eligibility_events
        (organization_id, church_id, user_id, created_at DESC);

ALTER TABLE private.discipleship_adult_eligibility ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.discipleship_adult_eligibility_events ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE
    private.discipleship_adult_eligibility,
    private.discipleship_adult_eligibility_events
FROM PUBLIC, anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION private.discipleship_user_is_branch_admin(
    p_user_id uuid, p_organization_id uuid, p_church_id uuid
)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
    SELECT p_user_id IS NOT NULL
       AND p_organization_id IS NOT NULL
       AND p_church_id IS NOT NULL
       AND private.discipleship_user_is_eligible_branch_member(
            p_user_id, p_organization_id, p_church_id
       )
       AND EXISTS (
            SELECT 1
              FROM public.branch_role_assignments AS role_assignment
             WHERE role_assignment.organization_id = p_organization_id
               AND role_assignment.church_id = p_church_id
               AND role_assignment.user_id = p_user_id
               AND role_assignment.role_code = 'branch_admin'
               AND role_assignment.assignment_status = 'active'
               AND role_assignment.revoked_at IS NULL
       );
$function$;

CREATE OR REPLACE FUNCTION private.discipleship_user_is_verified_adult(
    p_user_id uuid, p_organization_id uuid, p_church_id uuid
)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
    SELECT p_user_id IS NOT NULL
       AND p_organization_id IS NOT NULL
       AND p_church_id IS NOT NULL
       AND EXISTS (
            SELECT 1
              FROM private.discipleship_adult_eligibility AS eligibility
             WHERE eligibility.user_id = p_user_id
               AND eligibility.organization_id = p_organization_id
               AND eligibility.church_id = p_church_id
               AND eligibility.verification_status = 'verified'
               AND eligibility.first_attested_by <> p_user_id
               AND eligibility.second_attested_by IS NOT NULL
               AND eligibility.second_attested_by <> eligibility.first_attested_by
               AND eligibility.second_attested_by <> p_user_id
       );
$function$;

ALTER FUNCTION private.discipleship_user_is_branch_admin(uuid,uuid,uuid) OWNER TO postgres;
ALTER FUNCTION private.discipleship_user_is_verified_adult(uuid,uuid,uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION private.discipleship_user_is_branch_admin(uuid,uuid,uuid)
    FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION private.discipleship_user_is_verified_adult(uuid,uuid,uuid)
    FROM PUBLIC, anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION private.prevent_discipleship_adult_eligibility_event_mutation()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
BEGIN
    RAISE EXCEPTION 'Adult eligibility evidence is append-only.'
        USING ERRCODE = '55000';
END;
$function$;

ALTER FUNCTION private.prevent_discipleship_adult_eligibility_event_mutation() OWNER TO postgres;
REVOKE ALL ON FUNCTION private.prevent_discipleship_adult_eligibility_event_mutation()
    FROM PUBLIC, anon, authenticated, service_role;

CREATE TRIGGER discipleship_adult_eligibility_events_immutable
BEFORE UPDATE OR DELETE ON private.discipleship_adult_eligibility_events
FOR EACH ROW
EXECUTE FUNCTION private.prevent_discipleship_adult_eligibility_event_mutation();

CREATE OR REPLACE FUNCTION public.record_my_discipleship_adult_attestation(
    p_church_id uuid, p_user_id uuid
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_organization_id uuid;
    v_eligibility private.discipleship_adult_eligibility%ROWTYPE;
BEGIN
    IF v_actor_id IS NULL OR p_church_id IS NULL OR p_user_id IS NULL
       OR p_user_id = v_actor_id THEN
        RAISE EXCEPTION 'Sign in and select another branch member to attest.'
            USING ERRCODE = '42501';
    END IF;

    SELECT branch.organization_id
      INTO v_organization_id
      FROM public.church_organization_branches AS branch
      JOIN public.churches AS church ON church.id = branch.church_id
     WHERE branch.church_id = p_church_id
       AND branch.branch_status = 'approved'
       AND church.status = 'approved';

    IF NOT FOUND
       OR NOT private.discipleship_user_is_branch_admin(
            v_actor_id, v_organization_id, p_church_id
       )
       OR NOT private.discipleship_user_is_eligible_branch_member(
            p_user_id, v_organization_id, p_church_id
       ) THEN
        RAISE EXCEPTION 'Only an active Branch Admin may attest for an eligible member of this exact branch.'
            USING ERRCODE = '42501';
    END IF;

    PERFORM pg_catalog.pg_advisory_xact_lock(
        pg_catalog.hashtextextended(p_church_id::text || ':' || p_user_id::text, 0)
    );

    SELECT eligibility.* INTO v_eligibility
      FROM private.discipleship_adult_eligibility AS eligibility
     WHERE eligibility.organization_id = v_organization_id
       AND eligibility.church_id = p_church_id
       AND eligibility.user_id = p_user_id
     FOR UPDATE;

    IF NOT FOUND THEN
        INSERT INTO private.discipleship_adult_eligibility (
            organization_id, church_id, user_id, verification_status,
            first_attested_by
        )
        VALUES (
            v_organization_id, p_church_id, p_user_id, 'pending', v_actor_id
        )
        RETURNING * INTO v_eligibility;

        INSERT INTO private.discipleship_adult_eligibility_events (
            eligibility_id, organization_id, church_id, user_id,
            actor_user_id, event_type
        )
        VALUES (
            v_eligibility.id, v_organization_id, p_church_id, p_user_id,
            v_actor_id, 'first_attestation_recorded'
        );

        RETURN pg_catalog.jsonb_build_object('status', 'pending_second_attestation');
    END IF;

    IF v_eligibility.verification_status = 'verified' THEN
        RETURN pg_catalog.jsonb_build_object('status', 'already_verified');
    END IF;

    IF v_eligibility.verification_status = 'revoked' THEN
        UPDATE private.discipleship_adult_eligibility
           SET verification_status = 'pending',
               first_attested_by = v_actor_id,
               first_attested_at = pg_catalog.statement_timestamp(),
               second_attested_by = NULL,
               second_attested_at = NULL,
               verified_at = NULL,
               revoked_by = NULL,
               revoked_at = NULL,
               revocation_code = NULL,
               updated_at = pg_catalog.statement_timestamp()
         WHERE id = v_eligibility.id
         RETURNING * INTO v_eligibility;

        INSERT INTO private.discipleship_adult_eligibility_events (
            eligibility_id, organization_id, church_id, user_id,
            actor_user_id, event_type
        )
        VALUES (
            v_eligibility.id, v_organization_id, p_church_id, p_user_id,
            v_actor_id, 'reverification_started'
        );

        RETURN pg_catalog.jsonb_build_object('status', 'pending_second_attestation');
    END IF;

    IF v_eligibility.first_attested_by = v_actor_id THEN
        RAISE EXCEPTION 'A second, different Branch Admin must complete the adult eligibility attestation.'
            USING ERRCODE = '42501';
    END IF;

    IF NOT private.discipleship_user_is_branch_admin(
        v_eligibility.first_attested_by, v_organization_id, p_church_id
    ) THEN
        RAISE EXCEPTION 'The first reviewer is no longer an active Branch Admin; revoke the pending record and restart with a current reviewer.'
            USING ERRCODE = '42501';
    END IF;

    UPDATE private.discipleship_adult_eligibility
       SET verification_status = 'verified',
           second_attested_by = v_actor_id,
           second_attested_at = pg_catalog.statement_timestamp(),
           verified_at = pg_catalog.statement_timestamp(),
           updated_at = pg_catalog.statement_timestamp()
     WHERE id = v_eligibility.id
     RETURNING * INTO v_eligibility;

    INSERT INTO private.discipleship_adult_eligibility_events (
        eligibility_id, organization_id, church_id, user_id,
        actor_user_id, event_type, details
    )
    VALUES (
        v_eligibility.id, v_organization_id, p_church_id, p_user_id,
        v_actor_id, 'verification_completed',
        pg_catalog.jsonb_build_object(
            'first_attestor_user_id', v_eligibility.first_attested_by,
            'second_attestor_user_id', v_actor_id
        )
    );

    RETURN pg_catalog.jsonb_build_object('status', 'verified', 'verified_at', v_eligibility.verified_at);
END;
$function$;

CREATE OR REPLACE FUNCTION public.revoke_my_discipleship_adult_verification(
    p_church_id uuid, p_user_id uuid, p_revocation_code text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_organization_id uuid;
    v_eligibility private.discipleship_adult_eligibility%ROWTYPE;
    v_assignment record;
BEGIN
    IF v_actor_id IS NULL OR p_church_id IS NULL OR p_user_id IS NULL
       OR p_user_id = v_actor_id
       OR p_revocation_code IS NULL
       OR p_revocation_code NOT IN (
           'incorrect_attestation', 'member_ineligible', 'administrative_correction'
       ) THEN
        RAISE EXCEPTION 'Choose a member and an allowed safeguarding revocation reason.'
            USING ERRCODE = '22023';
    END IF;

    SELECT branch.organization_id
      INTO v_organization_id
      FROM public.church_organization_branches AS branch
      JOIN public.churches AS church ON church.id = branch.church_id
     WHERE branch.church_id = p_church_id
       AND branch.branch_status = 'approved'
       AND church.status = 'approved';

    IF NOT FOUND OR NOT private.discipleship_user_is_branch_admin(
        v_actor_id, v_organization_id, p_church_id
    ) THEN
        RAISE EXCEPTION 'Only an active Branch Admin may revoke adult eligibility in this exact branch.'
            USING ERRCODE = '42501';
    END IF;

    SELECT eligibility.* INTO v_eligibility
      FROM private.discipleship_adult_eligibility AS eligibility
     WHERE eligibility.organization_id = v_organization_id
       AND eligibility.church_id = p_church_id
       AND eligibility.user_id = p_user_id
     FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'No adult eligibility record exists for this member.'
            USING ERRCODE = 'P0002';
    END IF;

    IF v_eligibility.verification_status = 'revoked' THEN
        RETURN pg_catalog.jsonb_build_object('status', 'already_revoked');
    END IF;

    UPDATE private.discipleship_adult_eligibility
       SET verification_status = 'revoked',
           revoked_by = v_actor_id,
           revoked_at = pg_catalog.statement_timestamp(),
           revocation_code = p_revocation_code,
           updated_at = pg_catalog.statement_timestamp()
     WHERE id = v_eligibility.id;

    INSERT INTO private.discipleship_adult_eligibility_events (
        eligibility_id, organization_id, church_id, user_id,
        actor_user_id, event_type, details
    )
    VALUES (
        v_eligibility.id, v_organization_id, p_church_id, p_user_id,
        v_actor_id, 'verification_revoked',
        pg_catalog.jsonb_build_object('revocation_code', p_revocation_code)
    );

    -- Close every open mentorship involving this member in this exact branch.
    -- Reuse the existing audited lifecycle RPC so active assignments receive a
    -- consent-revoked event and all open assignments receive an ended snapshot.
    FOR v_assignment IN
        SELECT assignment.id
          FROM private.discipleship_mentor_assignments AS assignment
         WHERE assignment.organization_id = v_organization_id
           AND assignment.church_id = p_church_id
           AND assignment.assignment_status IN ('proposed', 'mentor_accepted', 'active')
           AND (
                assignment.learner_user_id = p_user_id
                OR assignment.mentor_user_id = p_user_id
           )
         ORDER BY assignment.id
         FOR UPDATE
    LOOP
        PERFORM public.end_my_discipleship_mentor_assignment(
            v_assignment.id,
            'Adult eligibility verification revoked.'
        );
    END LOOP;

    RETURN pg_catalog.jsonb_build_object('status', 'revoked');
END;
$function$;

CREATE OR REPLACE FUNCTION public.list_my_discipleship_adult_verification_workspace(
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
    v_members jsonb;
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

    IF NOT FOUND OR NOT private.discipleship_user_is_branch_admin(
        v_actor_id, v_organization_id, p_church_id
    ) THEN
        RAISE EXCEPTION 'Only an active Branch Admin may view the safeguarding workspace for this branch.'
            USING ERRCODE = '42501';
    END IF;

    SELECT COALESCE(
        pg_catalog.jsonb_agg(
            pg_catalog.jsonb_build_object(
                'user_id', profile.id,
                'display_name', COALESCE(NULLIF(profile.display_name, ''),
                                         NULLIF(profile.full_name, ''), 'Member'),
                'verification_status', COALESCE(eligibility.verification_status, 'not_verified'),
                'first_attestor_user_id', eligibility.first_attested_by,
                'first_attestor_active', COALESCE(
                    private.discipleship_user_is_branch_admin(
                        eligibility.first_attested_by, v_organization_id, p_church_id
                    ), false
                ),
                'second_attestor_user_id', eligibility.second_attested_by,
                'second_attestor_active', COALESCE(
                    private.discipleship_user_is_branch_admin(
                        eligibility.second_attested_by, v_organization_id, p_church_id
                    ), false
                ),
                'first_attested_at', eligibility.first_attested_at,
                'first_attestor_name', COALESCE(NULLIF(first_attestor.display_name, ''),
                                                NULLIF(first_attestor.full_name, '')),
                'second_attested_at', eligibility.second_attested_at,
                'second_attestor_name', COALESCE(NULLIF(second_attestor.display_name, ''),
                                                 NULLIF(second_attestor.full_name, '')),
                'verified_at', eligibility.verified_at,
                'revoked_at', eligibility.revoked_at,
                'revocation_code', eligibility.revocation_code
            )
            ORDER BY COALESCE(NULLIF(profile.display_name, ''),
                              NULLIF(profile.full_name, ''), 'Member'), profile.id
        ),
        '[]'::jsonb
    )
      INTO v_members
      FROM public.profiles AS profile
      JOIN public.organization_memberships AS organization_membership
        ON organization_membership.user_id = profile.id
       AND organization_membership.organization_id = v_organization_id
      JOIN public.branch_memberships AS branch_membership
        ON branch_membership.organization_id = v_organization_id
       AND branch_membership.church_id = p_church_id
       AND branch_membership.user_id = profile.id
      LEFT JOIN private.discipleship_adult_eligibility AS eligibility
        ON eligibility.organization_id = v_organization_id
       AND eligibility.church_id = p_church_id
       AND eligibility.user_id = profile.id
      LEFT JOIN public.profiles AS first_attestor
        ON first_attestor.id = eligibility.first_attested_by
      LEFT JOIN public.profiles AS second_attestor
        ON second_attestor.id = eligibility.second_attested_by
     WHERE profile.status = 'active'
       AND COALESCE(profile.is_blocked, false) IS FALSE
       AND organization_membership.membership_status = 'active'
       AND organization_membership.profile_status_snapshot = 'active'
       AND organization_membership.profile_is_blocked_snapshot IS FALSE
       AND branch_membership.membership_status = 'active'
       AND branch_membership.is_approved IS TRUE
       AND branch_membership.profile_status_snapshot = 'active'
       AND branch_membership.profile_is_blocked_snapshot IS FALSE;

    RETURN pg_catalog.jsonb_build_object(
        'organization_id', v_organization_id,
        'branch_id', p_church_id,
        'members', v_members
    );
END;
$function$;


ALTER FUNCTION public.record_my_discipleship_adult_attestation(uuid,uuid) OWNER TO postgres;
ALTER FUNCTION public.revoke_my_discipleship_adult_verification(uuid,uuid,text) OWNER TO postgres;
ALTER FUNCTION public.list_my_discipleship_adult_verification_workspace(uuid) OWNER TO postgres;

REVOKE ALL ON FUNCTION public.record_my_discipleship_adult_attestation(uuid,uuid)
    FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.revoke_my_discipleship_adult_verification(uuid,uuid,text)
    FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.list_my_discipleship_adult_verification_workspace(uuid)
    FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.record_my_discipleship_adult_attestation(uuid,uuid)
    TO authenticated;
GRANT EXECUTE ON FUNCTION public.revoke_my_discipleship_adult_verification(uuid,uuid,text)
    TO authenticated;
GRANT EXECUTE ON FUNCTION public.list_my_discipleship_adult_verification_workspace(uuid)
    TO authenticated;

-- Defense in depth: private write paths also reject unverified adults.
CREATE OR REPLACE FUNCTION private.guard_discipleship_adult_mentorship_insert()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
BEGIN
    IF NOT private.discipleship_user_is_verified_adult(
           NEW.learner_user_id, NEW.organization_id, NEW.church_id
       )
       OR NOT private.discipleship_user_is_verified_adult(
           NEW.mentor_user_id, NEW.organization_id, NEW.church_id
       ) THEN
        RAISE EXCEPTION 'Mentorship requires two-Branch-Admin verified adult eligibility for both participants.'
            USING ERRCODE = '42501';
    END IF;
    RETURN NEW;
END;
$function$;

CREATE OR REPLACE FUNCTION private.guard_discipleship_adult_assessment_insert()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
BEGIN
    IF NOT private.discipleship_user_is_verified_adult(
        NEW.learner_user_id, NEW.organization_id, NEW.church_id
    ) THEN
        RAISE EXCEPTION 'Course assessments require verified adult eligibility.'
            USING ERRCODE = '42501';
    END IF;
    RETURN NEW;
END;
$function$;

CREATE OR REPLACE FUNCTION private.guard_discipleship_adult_certificate_insert()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
BEGIN
    IF NOT private.discipleship_user_is_verified_adult(
        NEW.learner_user_id, NEW.organization_id, NEW.church_id
    ) THEN
        RAISE EXCEPTION 'Course certificates require verified adult eligibility.'
            USING ERRCODE = '42501';
    END IF;
    RETURN NEW;
END;
$function$;

ALTER FUNCTION private.guard_discipleship_adult_mentorship_insert() OWNER TO postgres;
ALTER FUNCTION private.guard_discipleship_adult_assessment_insert() OWNER TO postgres;
ALTER FUNCTION private.guard_discipleship_adult_certificate_insert() OWNER TO postgres;
REVOKE ALL ON FUNCTION private.guard_discipleship_adult_mentorship_insert()
    FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION private.guard_discipleship_adult_assessment_insert()
    FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION private.guard_discipleship_adult_certificate_insert()
    FROM PUBLIC, anon, authenticated, service_role;

CREATE TRIGGER discipleship_adult_mentorship_insert_guard
BEFORE INSERT ON private.discipleship_mentor_assignments
FOR EACH ROW EXECUTE FUNCTION private.guard_discipleship_adult_mentorship_insert();

CREATE TRIGGER discipleship_adult_assessment_insert_guard
BEFORE INSERT ON private.discipleship_assessment_attempts
FOR EACH ROW EXECUTE FUNCTION private.guard_discipleship_adult_assessment_insert();

CREATE TRIGGER discipleship_adult_certificate_insert_guard
BEFORE INSERT ON private.discipleship_certificates
FOR EACH ROW EXECUTE FUNCTION private.guard_discipleship_adult_certificate_insert();


CREATE OR REPLACE FUNCTION private.discipleship_user_can_view_mentored_learner(
    p_mentor_user_id uuid,
    p_assignment_id uuid
)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
    SELECT p_mentor_user_id IS NOT NULL
       AND p_assignment_id IS NOT NULL
       AND EXISTS (
            SELECT 1
              FROM private.discipleship_mentor_assignments AS assignment
              JOIN private.discipleship_mentor_consent_events AS consent
                ON consent.organization_id = assignment.organization_id
               AND consent.church_id = assignment.church_id
               AND consent.assignment_id = assignment.id
               AND consent.event_type = 'granted'
             WHERE assignment.id = p_assignment_id
               AND assignment.mentor_user_id = p_mentor_user_id
               AND assignment.assignment_status = 'active'
               AND NOT EXISTS (
                    SELECT 1
                      FROM private.discipleship_mentor_consent_events AS revoked
                     WHERE revoked.assignment_id = assignment.id
                       AND revoked.event_type = 'revoked'
               )
               AND consent.scopes @> ARRAY['course_summary']::text[]
               AND private.discipleship_user_is_verified_adult(
                    assignment.mentor_user_id, assignment.organization_id, assignment.church_id
               )
               AND private.discipleship_user_is_verified_adult(
                    assignment.learner_user_id, assignment.organization_id, assignment.church_id
               )
               AND private.discipleship_user_is_eligible_branch_member(
                    assignment.mentor_user_id,
                    assignment.organization_id,
                    assignment.church_id
               )
               AND private.discipleship_user_is_eligible_branch_member(
                    assignment.learner_user_id,
                    assignment.organization_id,
                    assignment.church_id
               )
       );
$function$;

CREATE OR REPLACE FUNCTION public.list_my_discipleship_mentor_candidates(p_church_id uuid)
RETURNS TABLE(user_id uuid, display_name text)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_organization_id uuid;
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

    IF NOT FOUND OR NOT private.discipleship_user_can_manage_branch(
        v_actor_id, v_organization_id, p_church_id
    ) THEN
        RAISE EXCEPTION 'Only an authorized Academy manager may propose mentorship in this branch.'
            USING ERRCODE = '42501';
    END IF;

    RETURN QUERY
    SELECT profile.id,
           COALESCE(
               NULLIF(profile.display_name, ''),
               NULLIF(profile.full_name, ''),
               'Member'
           ) AS display_name
      FROM public.profiles AS profile
     WHERE profile.role IS DISTINCT FROM 'super_admin'
       AND private.discipleship_user_is_eligible_branch_member(
            profile.id, v_organization_id, p_church_id
       )
       AND private.discipleship_user_is_verified_adult(
            profile.id, v_organization_id, p_church_id
       )
     ORDER BY display_name, profile.id;
END;
$function$;

CREATE OR REPLACE FUNCTION public.list_my_discipleship_mentor_learner_candidates(p_publication_id uuid)
RETURNS TABLE(user_id uuid, display_name text)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_publication private.discipleship_branch_publications%ROWTYPE;
BEGIN
    SELECT publication.* INTO v_publication
      FROM private.discipleship_branch_publications AS publication
     WHERE publication.id = p_publication_id;

    IF NOT FOUND OR v_actor_id IS NULL
       OR NOT private.discipleship_user_can_manage_branch(
            v_actor_id, v_publication.organization_id, v_publication.church_id
       ) THEN
        RAISE EXCEPTION 'You are not authorized to select mentorship learners for this course.'
            USING ERRCODE = '42501';
    END IF;

    RETURN QUERY
    SELECT DISTINCT learner.id,
           COALESCE(NULLIF(learner.display_name, ''),
                    NULLIF(learner.full_name, ''), 'Member') AS display_name
      FROM private.discipleship_enrolments AS enrolment
      JOIN public.profiles AS learner ON learner.id = enrolment.learner_user_id
     WHERE enrolment.organization_id = v_publication.organization_id
       AND enrolment.church_id = v_publication.church_id
       AND enrolment.publication_id = p_publication_id
       AND enrolment.enrolment_status IN ('active', 'completed')
       AND private.discipleship_user_is_eligible_branch_member(
            learner.id, v_publication.organization_id, v_publication.church_id
       )
       AND private.discipleship_user_is_verified_adult(
            learner.id, v_publication.organization_id, v_publication.church_id
       )
     ORDER BY display_name, learner.id;
END;
$function$;

CREATE OR REPLACE FUNCTION public.propose_my_discipleship_mentorship(
    p_church_id uuid,
    p_publication_id uuid,
    p_learner_user_id uuid,
    p_mentor_user_id uuid,
    p_reason text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_organization_id uuid;
    v_assignment_id uuid;
BEGIN
    IF v_actor_id IS NULL OR p_church_id IS NULL OR p_publication_id IS NULL
       OR p_learner_user_id IS NULL OR p_mentor_user_id IS NULL
       OR p_reason IS NULL
       OR pg_catalog.char_length(pg_catalog.btrim(p_reason)) NOT BETWEEN 10 AND 500
       OR p_learner_user_id = p_mentor_user_id THEN
        RAISE EXCEPTION 'Choose two different people and provide a reason of 10 to 500 characters.'
            USING ERRCODE = '22023';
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
        RAISE EXCEPTION 'Only an authorized Academy manager may propose mentorship in this branch.'
            USING ERRCODE = '42501';
    END IF;

    IF NOT private.discipleship_user_is_eligible_branch_member(
            p_learner_user_id, v_organization_id, p_church_id
       )
       OR NOT private.discipleship_user_is_eligible_branch_member(
            p_mentor_user_id, v_organization_id, p_church_id
       ) THEN
        RAISE EXCEPTION 'The learner and proposed mentor must both be current eligible members of this exact branch.'
            USING ERRCODE = '42501';
    END IF;

    IF NOT private.discipleship_user_is_verified_adult(
            p_learner_user_id, v_organization_id, p_church_id
       )
       OR NOT private.discipleship_user_is_verified_adult(
            p_mentor_user_id, v_organization_id, p_church_id
       ) THEN
        RAISE EXCEPTION 'Mentorship is available only to members with completed two-admin adult verification.'
            USING ERRCODE = '42501';
    END IF;

    IF NOT EXISTS (
        SELECT 1
          FROM private.discipleship_enrolments AS enrolment
          JOIN private.discipleship_branch_publications AS publication
            ON publication.id = enrolment.publication_id
           AND publication.organization_id = enrolment.organization_id
           AND publication.church_id = enrolment.church_id
         WHERE enrolment.organization_id = v_organization_id
           AND enrolment.church_id = p_church_id
           AND enrolment.publication_id = p_publication_id
           AND enrolment.learner_user_id = p_learner_user_id
           AND enrolment.enrolment_status IN ('active', 'completed')
    ) THEN
        RAISE EXCEPTION 'The selected learner must have an active or completed enrolment in this exact published course version.'
            USING ERRCODE = '55000';
    END IF;

    INSERT INTO private.discipleship_mentor_assignments (
        organization_id, church_id, publication_id, learner_user_id, mentor_user_id,
        proposed_by, proposal_reason
    )
    VALUES (
        v_organization_id, p_church_id, p_publication_id, p_learner_user_id,
        p_mentor_user_id, v_actor_id, pg_catalog.btrim(p_reason)
    )
    RETURNING id INTO v_assignment_id;

    INSERT INTO private.discipleship_audit_events (
        organization_id, church_id, actor_user_id, target_user_id,
        action, details
    )
    VALUES (
        v_organization_id, p_church_id, v_actor_id, p_mentor_user_id,
        'mentor_assigned',
        pg_catalog.jsonb_build_object(
            'assignment_id', v_assignment_id,
            'learner_user_id', p_learner_user_id,
            'publication_id', p_publication_id,
            'proposal_reason', pg_catalog.btrim(p_reason),
            'consent_required', true
        )
    );

    RETURN pg_catalog.jsonb_build_object(
        'status', 'proposed',
        'assignment_id', v_assignment_id
    );
END;
$function$;

CREATE OR REPLACE FUNCTION public.accept_my_discipleship_mentorship(p_assignment_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_assignment private.discipleship_mentor_assignments%ROWTYPE;
BEGIN
    IF v_actor_id IS NULL OR p_assignment_id IS NULL THEN
        RAISE EXCEPTION 'Sign in to accept a mentorship proposal.'
            USING ERRCODE = '42501';
    END IF;

    SELECT assignment.* INTO v_assignment
      FROM private.discipleship_mentor_assignments AS assignment
     WHERE assignment.id = p_assignment_id
     FOR UPDATE;

    IF NOT FOUND OR v_assignment.mentor_user_id <> v_actor_id
       OR v_assignment.assignment_status <> 'proposed'
       OR NOT private.discipleship_user_is_eligible_branch_member(
            v_assignment.mentor_user_id,
            v_assignment.organization_id,
            v_assignment.church_id
       )
       OR NOT private.discipleship_user_is_eligible_branch_member(
            v_assignment.learner_user_id,
            v_assignment.organization_id,
            v_assignment.church_id
       )
       OR NOT private.discipleship_user_is_verified_adult(
            v_assignment.mentor_user_id, v_assignment.organization_id, v_assignment.church_id
       )
       OR NOT private.discipleship_user_is_verified_adult(
            v_assignment.learner_user_id, v_assignment.organization_id, v_assignment.church_id
       ) THEN
        RAISE EXCEPTION 'This mentorship proposal is unavailable or no longer eligible.'
            USING ERRCODE = '42501';
    END IF;

    UPDATE private.discipleship_mentor_assignments
       SET assignment_status = 'mentor_accepted',
           accepted_at = pg_catalog.statement_timestamp(),
           updated_at = pg_catalog.statement_timestamp()
     WHERE id = p_assignment_id;

    RETURN pg_catalog.jsonb_build_object('status', 'mentor_accepted');
END;
$function$;

CREATE OR REPLACE FUNCTION public.grant_my_discipleship_mentorship_consent(
    p_assignment_id uuid,
    p_scopes text[]
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_assignment private.discipleship_mentor_assignments%ROWTYPE;
    v_scope_count integer;
BEGIN
    IF v_actor_id IS NULL OR p_assignment_id IS NULL OR p_scopes IS NULL
       OR pg_catalog.cardinality(p_scopes) NOT BETWEEN 1 AND 2
       OR NOT (p_scopes <@ ARRAY['course_summary', 'lesson_progress_summary']::text[])
       OR NOT ('course_summary' = ANY(p_scopes))
       OR EXISTS (
            SELECT 1
              FROM pg_catalog.unnest(p_scopes) AS scope(value)
             GROUP BY scope.value
            HAVING pg_catalog.count(*) > 1
       ) THEN
        RAISE EXCEPTION 'Choose course summary and, optionally, lesson progress summary.'
            USING ERRCODE = '22023';
    END IF;

    SELECT assignment.* INTO v_assignment
      FROM private.discipleship_mentor_assignments AS assignment
     WHERE assignment.id = p_assignment_id
     FOR UPDATE;

    IF NOT FOUND OR v_assignment.learner_user_id <> v_actor_id
       OR v_assignment.assignment_status <> 'mentor_accepted'
       OR NOT private.discipleship_user_is_eligible_branch_member(
            v_assignment.learner_user_id,
            v_assignment.organization_id,
            v_assignment.church_id
       )
       OR NOT private.discipleship_user_is_eligible_branch_member(
            v_assignment.mentor_user_id,
            v_assignment.organization_id,
            v_assignment.church_id
       )
       OR NOT private.discipleship_user_is_verified_adult(
            v_assignment.learner_user_id, v_assignment.organization_id, v_assignment.church_id
       )
       OR NOT private.discipleship_user_is_verified_adult(
            v_assignment.mentor_user_id, v_assignment.organization_id, v_assignment.church_id
       ) THEN
        RAISE EXCEPTION 'This mentorship proposal is unavailable or no longer eligible for consent.'
            USING ERRCODE = '42501';
    END IF;

    INSERT INTO private.discipleship_mentor_consent_events (
        organization_id, church_id, assignment_id, actor_user_id,
        consent_version, event_type, scopes
    )
    VALUES (
        v_assignment.organization_id, v_assignment.church_id,
        v_assignment.id, v_actor_id, 1, 'granted', p_scopes
    );

    UPDATE private.discipleship_mentor_assignments
       SET assignment_status = 'active',
           consent_version = 1,
           consented_at = pg_catalog.statement_timestamp(),
           updated_at = pg_catalog.statement_timestamp()
     WHERE id = p_assignment_id;

    INSERT INTO private.discipleship_audit_events (
        organization_id, church_id, actor_user_id, target_user_id,
        action, details
    )
    VALUES (
        v_assignment.organization_id, v_assignment.church_id,
        v_actor_id, v_assignment.mentor_user_id,
        'mentor_consent_granted',
        pg_catalog.jsonb_build_object(
            'assignment_id', v_assignment.id,
            'consent_version', 1,
            'scopes', p_scopes
        )
    );

    RETURN pg_catalog.jsonb_build_object(
        'status', 'active',
        'consent_version', 1
    );
END;
$function$;

CREATE OR REPLACE FUNCTION public.list_my_discipleship_mentorships(p_church_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_items jsonb;
BEGIN
    IF v_actor_id IS NULL OR p_church_id IS NULL THEN
        RAISE EXCEPTION 'Sign in and select a branch to view your mentorship history.'
            USING ERRCODE = '42501';
    END IF;

    SELECT COALESCE(
        pg_catalog.jsonb_agg(
            pg_catalog.jsonb_build_object(
                'assignment_id', assignment.id,
                'my_role', CASE WHEN assignment.learner_user_id = v_actor_id
                                THEN 'learner' ELSE 'mentor' END,
                'other_person_name', COALESCE(
                    NULLIF(other_profile.display_name, ''),
                    NULLIF(other_profile.full_name, ''),
                    'Member'
                ),
                'assignment_status', assignment.assignment_status,
                'publication_id', assignment.publication_id,
                'course_title', (
                    SELECT course_version.course_title
                      FROM private.discipleship_branch_publications AS publication
                      JOIN private.discipleship_course_versions AS course_version
                        ON course_version.id = publication.course_version_id
                       AND course_version.organization_id = publication.organization_id
                       AND course_version.curriculum_id = publication.curriculum_id
                     WHERE publication.id = assignment.publication_id
                       AND publication.organization_id = assignment.organization_id
                       AND publication.church_id = assignment.church_id
                ),
                'proposed_at', assignment.proposed_at,
                'accepted_at', assignment.accepted_at,
                'consented_at', assignment.consented_at,
                'closed_at', assignment.closed_at,
                'close_reason', CASE
                    WHEN assignment.learner_user_id = v_actor_id
                      OR assignment.mentor_user_id = v_actor_id
                    THEN assignment.close_reason
                    ELSE NULL
                END,
                'has_current_access', (
                    assignment.assignment_status = 'active'
                    AND private.discipleship_user_is_eligible_branch_member(
                        assignment.learner_user_id,
                        assignment.organization_id,
                        assignment.church_id
                    )
                    AND private.discipleship_user_is_eligible_branch_member(
                        assignment.mentor_user_id,
                        assignment.organization_id,
                        assignment.church_id
                    )
                    AND private.discipleship_user_is_verified_adult(
                        assignment.learner_user_id,
                        assignment.organization_id,
                        assignment.church_id
                    )
                    AND private.discipleship_user_is_verified_adult(
                        assignment.mentor_user_id,
                        assignment.organization_id,
                        assignment.church_id
                    )
                    AND private.discipleship_mentor_assignment_has_current_consent(assignment.id)
                ),
                'consent_scopes', CASE
                    WHEN assignment.learner_user_id = v_actor_id
                      OR (
                          assignment.mentor_user_id = v_actor_id
                          AND assignment.assignment_status = 'active'
                      )
                    THEN COALESCE((
                        SELECT consent.scopes
                          FROM private.discipleship_mentor_consent_events AS consent
                         WHERE consent.assignment_id = assignment.id
                           AND consent.event_type = 'granted'
                         ORDER BY consent.created_at DESC, consent.id DESC
                         LIMIT 1
                    ), ARRAY[]::text[])
                    ELSE ARRAY[]::text[]
                END
            )
            ORDER BY assignment.proposed_at DESC, assignment.id
        ),
        '[]'::jsonb
    )
      INTO v_items
      FROM private.discipleship_mentor_assignments AS assignment
      JOIN public.profiles AS other_profile
        ON other_profile.id = CASE
            WHEN assignment.learner_user_id = v_actor_id
            THEN assignment.mentor_user_id
            ELSE assignment.learner_user_id
        END
     WHERE assignment.church_id = p_church_id
       AND (assignment.learner_user_id = v_actor_id
            OR assignment.mentor_user_id = v_actor_id);

    RETURN v_items;
END;
$function$;

CREATE OR REPLACE FUNCTION public.list_my_discipleship_mentor_admin_workspace(p_church_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_organization_id uuid;
    v_assignments jsonb;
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

    IF NOT FOUND OR NOT private.discipleship_user_can_manage_branch(
        v_actor_id, v_organization_id, p_church_id
    ) THEN
        RAISE EXCEPTION 'You are not authorized to manage mentorship assignments in this branch.'
            USING ERRCODE = '42501';
    END IF;

    SELECT COALESCE(
        pg_catalog.jsonb_agg(
            pg_catalog.jsonb_build_object(
                'assignment_id', assignment.id,
                'learner_user_id', assignment.learner_user_id,
                'learner_name', COALESCE(
                    NULLIF(learner.display_name, ''),
                    NULLIF(learner.full_name, ''),
                    'Member'
                ),
                'mentor_user_id', assignment.mentor_user_id,
                'mentor_name', COALESCE(
                    NULLIF(mentor.display_name, ''),
                    NULLIF(mentor.full_name, ''),
                    'Member'
                ),
                'assignment_status', assignment.assignment_status,
                'publication_id', assignment.publication_id,
                'course_title', course_version.course_title,
                'proposed_at', assignment.proposed_at,
                'accepted_at', assignment.accepted_at,
                'consented_at', assignment.consented_at,
                'has_current_eligibility', (
                    private.discipleship_user_is_eligible_branch_member(
                        assignment.learner_user_id, v_organization_id, p_church_id
                    )
                    AND private.discipleship_user_is_eligible_branch_member(
                        assignment.mentor_user_id, v_organization_id, p_church_id
                    )
                    AND private.discipleship_user_is_verified_adult(
                        assignment.learner_user_id, v_organization_id, p_church_id
                    )
                    AND private.discipleship_user_is_verified_adult(
                        assignment.mentor_user_id, v_organization_id, p_church_id
                    )
                )
            )
            ORDER BY assignment.proposed_at DESC, assignment.id
        ),
        '[]'::jsonb
    )
      INTO v_assignments
      FROM private.discipleship_mentor_assignments AS assignment
      JOIN public.profiles AS learner ON learner.id = assignment.learner_user_id
      JOIN public.profiles AS mentor ON mentor.id = assignment.mentor_user_id
      JOIN private.discipleship_branch_publications AS publication
        ON publication.id = assignment.publication_id
       AND publication.organization_id = assignment.organization_id
       AND publication.church_id = assignment.church_id
      JOIN private.discipleship_course_versions AS course_version
        ON course_version.id = publication.course_version_id
       AND course_version.organization_id = publication.organization_id
       AND course_version.curriculum_id = publication.curriculum_id
     WHERE assignment.organization_id = v_organization_id
       AND assignment.church_id = p_church_id;

    RETURN pg_catalog.jsonb_build_object(
        'organization_id', v_organization_id,
        'branch_id', p_church_id,
        'assignments', v_assignments
    );
END;
$function$;

CREATE OR REPLACE FUNCTION public.list_my_discipleship_assessments(p_church_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_organization_id uuid;
    v_assessments jsonb;
BEGIN
    IF v_actor_id IS NULL OR p_church_id IS NULL THEN
        RAISE EXCEPTION 'Sign in and select an active branch to view your assessments.'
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
    )
       OR NOT private.discipleship_user_is_verified_adult(
            v_actor_id, v_organization_id, p_church_id
       ) THEN
        RAISE EXCEPTION 'You are not an eligible member of this branch.'
            USING ERRCODE = '42501';
    END IF;

    SELECT COALESCE(
        pg_catalog.jsonb_agg(
            pg_catalog.jsonb_build_object(
                'assessment_id', definition.id,
                'enrolment_id', enrolment.id,
                'publication_id', publication.id,
                'course_title', version.course_title,
                'version_number', version.version_number,
                'assessment_title', definition.title,
                'instructions', definition.instructions,
                'question_count', pg_catalog.jsonb_array_length(definition.questions),
                'pass_percentage', definition.pass_percentage,
                'max_attempts', definition.max_attempts,
                'attempts_used', COALESCE(attempts.attempts_used, 0),
                'remaining_attempts', GREATEST(
                    definition.max_attempts - COALESCE(attempts.attempts_used, 0), 0
                ),
                'in_progress_attempt_id', attempts.in_progress_attempt_id,
                'latest_score_percentage', attempts.latest_score_percentage,
                'latest_passed', attempts.latest_passed
            )
            ORDER BY version.course_title, definition.title
        ),
        '[]'::jsonb
    )
      INTO v_assessments
      FROM private.discipleship_enrolments AS enrolment
      JOIN private.discipleship_branch_publications AS publication
        ON publication.organization_id = enrolment.organization_id
       AND publication.church_id = enrolment.church_id
       AND publication.id = enrolment.publication_id
      JOIN private.discipleship_course_versions AS version
        ON version.organization_id = publication.organization_id
       AND version.curriculum_id = publication.curriculum_id
       AND version.id = publication.course_version_id
      JOIN private.discipleship_assessment_definitions AS definition
        ON definition.organization_id = version.organization_id
       AND definition.curriculum_id = version.curriculum_id
       AND definition.course_version_id = version.id
      LEFT JOIN LATERAL (
          SELECT (
                     SELECT pg_catalog.count(*)::integer
                       FROM private.discipleship_assessment_attempts AS counted
                      WHERE counted.assessment_definition_id = definition.id
                        AND counted.enrolment_id = enrolment.id
                 ) AS attempts_used,
                 (
                     SELECT in_progress.id
                       FROM private.discipleship_assessment_attempts AS in_progress
                      WHERE in_progress.assessment_definition_id = definition.id
                        AND in_progress.enrolment_id = enrolment.id
                        AND in_progress.attempt_status = 'in_progress'
                      ORDER BY in_progress.attempt_number DESC
                      LIMIT 1
                 ) AS in_progress_attempt_id,
                 (
                     SELECT submitted.score_percentage
                       FROM private.discipleship_assessment_attempts AS submitted
                      WHERE submitted.assessment_definition_id = definition.id
                        AND submitted.enrolment_id = enrolment.id
                        AND submitted.attempt_status = 'submitted'
                      ORDER BY submitted.attempt_number DESC
                      LIMIT 1
                 ) AS latest_score_percentage,
                 (
                     SELECT submitted.passed
                       FROM private.discipleship_assessment_attempts AS submitted
                      WHERE submitted.assessment_definition_id = definition.id
                        AND submitted.enrolment_id = enrolment.id
                        AND submitted.attempt_status = 'submitted'
                      ORDER BY submitted.attempt_number DESC
                      LIMIT 1
                 ) AS latest_passed
      ) AS attempts ON true
     WHERE enrolment.organization_id = v_organization_id
       AND enrolment.church_id = p_church_id
       AND enrolment.learner_user_id = v_actor_id
       AND enrolment.enrolment_status IN ('active', 'completed');

    RETURN v_assessments;
END;
$function$;

CREATE OR REPLACE FUNCTION public.get_my_discipleship_assessment(p_enrolment_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_assessment record;
    v_questions jsonb;
BEGIN
    IF v_actor_id IS NULL OR p_enrolment_id IS NULL THEN
        RAISE EXCEPTION 'Sign in to open your course assessment.'
            USING ERRCODE = '42501';
    END IF;

    SELECT enrolment.id AS enrolment_id,
           enrolment.organization_id,
           enrolment.church_id,
           enrolment.enrolment_status,
           publication.id AS publication_id,
           version.id AS course_version_id,
           version.course_title,
           version.version_number,
           definition.id AS assessment_id,
           definition.title AS assessment_title,
           definition.instructions,
           definition.pass_percentage,
           definition.max_attempts,
           definition.questions
      INTO v_assessment
      FROM private.discipleship_enrolments AS enrolment
      JOIN private.discipleship_branch_publications AS publication
        ON publication.organization_id = enrolment.organization_id
       AND publication.church_id = enrolment.church_id
       AND publication.id = enrolment.publication_id
      JOIN private.discipleship_course_versions AS version
        ON version.organization_id = publication.organization_id
       AND version.curriculum_id = publication.curriculum_id
       AND version.id = publication.course_version_id
      JOIN private.discipleship_assessment_definitions AS definition
        ON definition.organization_id = version.organization_id
       AND definition.curriculum_id = version.curriculum_id
       AND definition.course_version_id = version.id
     WHERE enrolment.id = p_enrolment_id
       AND enrolment.learner_user_id = v_actor_id
       AND enrolment.enrolment_status IN ('active', 'completed');

    IF NOT FOUND OR NOT private.discipleship_user_is_eligible_branch_member(
        v_actor_id, v_assessment.organization_id, v_assessment.church_id
    )
       OR NOT private.discipleship_user_is_verified_adult(
            v_actor_id, v_assessment.organization_id, v_assessment.church_id
       ) THEN
        RAISE EXCEPTION 'This assessment is unavailable.'
            USING ERRCODE = '42501';
    END IF;

    SELECT COALESCE(
        pg_catalog.jsonb_agg(
            question.value - 'correct_option_key'
            ORDER BY question.ordinality
        ),
        '[]'::jsonb
    )
      INTO v_questions
      FROM pg_catalog.jsonb_array_elements(v_assessment.questions)
           WITH ORDINALITY AS question(value, ordinality);

    RETURN pg_catalog.jsonb_build_object(
        'assessment_id', v_assessment.assessment_id,
        'enrolment_id', v_assessment.enrolment_id,
        'course_version_id', v_assessment.course_version_id,
        'course_title', v_assessment.course_title,
        'version_number', v_assessment.version_number,
        'assessment_title', v_assessment.assessment_title,
        'instructions', v_assessment.instructions,
        'pass_percentage', v_assessment.pass_percentage,
        'max_attempts', v_assessment.max_attempts,
        'questions', v_questions
    );
END;
$function$;

CREATE OR REPLACE FUNCTION public.start_my_discipleship_assessment(p_enrolment_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_enrolment record;
    v_definition private.discipleship_assessment_definitions%ROWTYPE;
    v_attempt_id uuid;
    v_attempt_number integer;
    v_attempt_status text;
    v_attempts_used integer;
BEGIN
    IF v_actor_id IS NULL OR p_enrolment_id IS NULL THEN
        RAISE EXCEPTION 'Sign in to start your assessment.'
            USING ERRCODE = '42501';
    END IF;

    SELECT enrolment.id,
           enrolment.organization_id,
           enrolment.church_id,
           enrolment.publication_id,
           enrolment.learner_user_id,
           enrolment.enrolment_status,
           publication.curriculum_id,
           publication.course_version_id
      INTO v_enrolment
      FROM private.discipleship_enrolments AS enrolment
      JOIN private.discipleship_branch_publications AS publication
        ON publication.organization_id = enrolment.organization_id
       AND publication.church_id = enrolment.church_id
       AND publication.id = enrolment.publication_id
     WHERE enrolment.id = p_enrolment_id
       AND enrolment.learner_user_id = v_actor_id
       AND enrolment.enrolment_status IN ('active', 'completed')
     FOR UPDATE OF enrolment;

    IF NOT FOUND OR NOT private.discipleship_user_is_eligible_branch_member(
        v_actor_id, v_enrolment.organization_id, v_enrolment.church_id
    )
       OR NOT private.discipleship_user_is_verified_adult(
            v_actor_id, v_enrolment.organization_id, v_enrolment.church_id
       ) THEN
        RAISE EXCEPTION 'This course enrolment is unavailable for assessment.'
            USING ERRCODE = '42501';
    END IF;

    SELECT definition.*
      INTO v_definition
      FROM private.discipleship_assessment_definitions AS definition
     WHERE definition.organization_id = v_enrolment.organization_id
       AND definition.curriculum_id = v_enrolment.curriculum_id
       AND definition.course_version_id = v_enrolment.course_version_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'No assessment is available for this exact course version.'
            USING ERRCODE = '55000';
    END IF;

    SELECT attempt.id, attempt.attempt_number, attempt.attempt_status
      INTO v_attempt_id, v_attempt_number, v_attempt_status
      FROM private.discipleship_assessment_attempts AS attempt
     WHERE attempt.assessment_definition_id = v_definition.id
       AND attempt.enrolment_id = v_enrolment.id
       AND attempt.attempt_status = 'in_progress'
     ORDER BY attempt.attempt_number DESC
     LIMIT 1;

    IF FOUND THEN
        RETURN pg_catalog.jsonb_build_object(
            'status', 'already_in_progress',
            'attempt_id', v_attempt_id,
            'attempt_number', v_attempt_number,
            'question_count', pg_catalog.jsonb_array_length(v_definition.questions)
        );
    END IF;

    SELECT pg_catalog.count(*)::integer
      INTO v_attempts_used
      FROM private.discipleship_assessment_attempts AS attempt
     WHERE attempt.assessment_definition_id = v_definition.id
       AND attempt.enrolment_id = v_enrolment.id;

    IF v_attempts_used >= v_definition.max_attempts THEN
        RAISE EXCEPTION 'You have used the maximum number of attempts for this assessment.'
            USING ERRCODE = '55000';
    END IF;

    v_attempt_number := v_attempts_used + 1;

    INSERT INTO private.discipleship_assessment_attempts (
        organization_id, curriculum_id, course_version_id, church_id,
        publication_id, enrolment_id, assessment_definition_id,
        learner_user_id, attempt_number, question_count
    )
    VALUES (
        v_enrolment.organization_id, v_enrolment.curriculum_id,
        v_enrolment.course_version_id, v_enrolment.church_id,
        v_enrolment.publication_id, v_enrolment.id, v_definition.id,
        v_actor_id, v_attempt_number,
        pg_catalog.jsonb_array_length(v_definition.questions)
    )
    RETURNING id INTO v_attempt_id;

    INSERT INTO private.discipleship_audit_events (
        organization_id, church_id, actor_user_id, target_user_id,
        curriculum_id, publication_id, enrolment_id, action, details
    )
    VALUES (
        v_enrolment.organization_id, v_enrolment.church_id,
        v_actor_id, v_actor_id, v_enrolment.curriculum_id,
        v_enrolment.publication_id, v_enrolment.id,
        'assessment_attempt_started',
        pg_catalog.jsonb_build_object(
            'assessment_id', v_definition.id,
            'attempt_id', v_attempt_id,
            'attempt_number', v_attempt_number
        )
    );

    RETURN pg_catalog.jsonb_build_object(
        'status', 'started',
        'attempt_id', v_attempt_id,
        'attempt_number', v_attempt_number,
        'question_count', pg_catalog.jsonb_array_length(v_definition.questions)
    );
END;
$function$;

CREATE OR REPLACE FUNCTION public.submit_my_discipleship_assessment(
    p_attempt_id uuid,
    p_answers jsonb
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_attempt private.discipleship_assessment_attempts%ROWTYPE;
    v_enrolment_status text;
    v_questions jsonb;
    v_question_count integer;
    v_answer_count integer;
    v_distinct_answer_count integer;
    v_correct_count integer;
    v_score integer;
    v_pass_percentage integer;
    v_passed boolean;
BEGIN
    IF v_actor_id IS NULL OR p_attempt_id IS NULL
       OR pg_catalog.jsonb_typeof(p_answers) IS DISTINCT FROM 'array' THEN
        RAISE EXCEPTION 'Submit a complete set of assessment answers.'
            USING ERRCODE = '22023';
    END IF;

    SELECT attempt.*
      INTO v_attempt
      FROM private.discipleship_assessment_attempts AS attempt
     WHERE attempt.id = p_attempt_id
       AND attempt.learner_user_id = v_actor_id
     FOR UPDATE;

    IF NOT FOUND OR NOT private.discipleship_user_is_eligible_branch_member(
        v_actor_id, v_attempt.organization_id, v_attempt.church_id
    )
       OR NOT private.discipleship_user_is_verified_adult(
            v_actor_id, v_attempt.organization_id, v_attempt.church_id
       ) THEN
        RAISE EXCEPTION 'This assessment attempt is unavailable.'
            USING ERRCODE = '42501';
    END IF;

    -- A network retry after a successful submission returns the immutable
    -- result; it never inserts answers again or changes the score.
    IF v_attempt.attempt_status = 'submitted' THEN
        RETURN pg_catalog.jsonb_build_object(
            'status', 'already_submitted',
            'attempt_id', v_attempt.id,
            'attempt_number', v_attempt.attempt_number,
            'score_percentage', v_attempt.score_percentage,
            'passed', v_attempt.passed,
            'question_count', v_attempt.question_count,
            'submitted_at', v_attempt.submitted_at
        );
    END IF;

    SELECT enrolment.enrolment_status
      INTO v_enrolment_status
      FROM private.discipleship_enrolments AS enrolment
     WHERE enrolment.id = v_attempt.enrolment_id
       AND enrolment.learner_user_id = v_actor_id;

    IF NOT FOUND OR v_enrolment_status NOT IN ('active', 'completed') THEN
        RAISE EXCEPTION 'A withdrawn course enrolment cannot submit a new assessment attempt.'
            USING ERRCODE = '55000';
    END IF;

    SELECT definition.questions, definition.pass_percentage
      INTO v_questions, v_pass_percentage
      FROM private.discipleship_assessment_definitions AS definition
     WHERE definition.id = v_attempt.assessment_definition_id
       AND definition.organization_id = v_attempt.organization_id
       AND definition.curriculum_id = v_attempt.curriculum_id
       AND definition.course_version_id = v_attempt.course_version_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'The immutable assessment definition is unavailable.'
            USING ERRCODE = '55000';
    END IF;

    v_question_count := pg_catalog.jsonb_array_length(v_questions);
    v_answer_count := pg_catalog.jsonb_array_length(p_answers);

    IF v_answer_count <> v_question_count
       OR v_answer_count <> v_attempt.question_count THEN
        RAISE EXCEPTION 'Submit exactly one answer for every assessment question.'
            USING ERRCODE = '22023';
    END IF;

    IF EXISTS (
        SELECT 1
          FROM pg_catalog.jsonb_array_elements(p_answers) AS answer(value)
         WHERE pg_catalog.jsonb_typeof(answer.value) IS DISTINCT FROM 'object'
            OR answer.value - ARRAY['question_key', 'option_key']::text[] <> '{}'::jsonb
            OR answer.value->>'question_key' IS NULL
            OR answer.value->>'option_key' IS NULL
            OR (answer.value->>'question_key') !~ '^[a-zA-Z0-9][a-zA-Z0-9._:-]{0,63}$'
            OR (answer.value->>'option_key') !~ '^[a-zA-Z0-9][a-zA-Z0-9._:-]{0,63}$'
    ) THEN
        RAISE EXCEPTION 'Each answer must contain only a valid question key and option key.'
            USING ERRCODE = '22023';
    END IF;

    SELECT pg_catalog.count(*)::integer,
           pg_catalog.count(DISTINCT answer.value->>'question_key')::integer
      INTO v_answer_count, v_distinct_answer_count
      FROM pg_catalog.jsonb_array_elements(p_answers) AS answer(value);

    IF v_answer_count <> v_question_count
       OR v_distinct_answer_count <> v_question_count THEN
        RAISE EXCEPTION 'Each assessment question must be answered exactly once.'
            USING ERRCODE = '22023';
    END IF;

    IF EXISTS (
        SELECT 1
          FROM pg_catalog.jsonb_array_elements(p_answers) AS answer(value)
         WHERE NOT EXISTS (
             SELECT 1
               FROM pg_catalog.jsonb_array_elements(v_questions) AS question(value)
              WHERE question.value->>'question_key' = answer.value->>'question_key'
                AND EXISTS (
                    SELECT 1
                      FROM pg_catalog.jsonb_array_elements(question.value->'options') AS option(value)
                     WHERE option.value->>'option_key' = answer.value->>'option_key'
                )
         )
    ) THEN
        RAISE EXCEPTION 'An answer references an unknown question or option.'
            USING ERRCODE = '22023';
    END IF;

    SELECT pg_catalog.count(*) FILTER (
               WHERE answer.value->>'option_key' = question.value->>'correct_option_key'
           )::integer
      INTO v_correct_count
      FROM pg_catalog.jsonb_array_elements(v_questions) AS question(value)
      JOIN pg_catalog.jsonb_array_elements(p_answers) AS answer(value)
        ON answer.value->>'question_key' = question.value->>'question_key';

    v_score := pg_catalog.floor((v_correct_count::numeric * 100) / v_question_count)::integer;
    v_passed := v_score >= v_pass_percentage;

    INSERT INTO private.discipleship_assessment_attempt_answers (
        attempt_id, question_key, selected_option_key
    )
    SELECT p_attempt_id,
           answer.value->>'question_key',
           answer.value->>'option_key'
      FROM pg_catalog.jsonb_array_elements(p_answers) AS answer(value);

    UPDATE private.discipleship_assessment_attempts
       SET attempt_status = 'submitted',
           score_percentage = v_score,
           passed = v_passed,
           submitted_at = pg_catalog.statement_timestamp()
     WHERE id = p_attempt_id
       AND attempt_status = 'in_progress';

    INSERT INTO private.discipleship_audit_events (
        organization_id, church_id, actor_user_id, target_user_id,
        curriculum_id, publication_id, enrolment_id, action, details
    )
    VALUES (
        v_attempt.organization_id, v_attempt.church_id,
        v_actor_id, v_actor_id, v_attempt.curriculum_id,
        v_attempt.publication_id, v_attempt.enrolment_id,
        'assessment_attempt_submitted',
        pg_catalog.jsonb_build_object(
            'assessment_id', v_attempt.assessment_definition_id,
            'attempt_id', v_attempt.id,
            'attempt_number', v_attempt.attempt_number,
            'score_percentage', v_score,
            'passed', v_passed
        )
    );

    RETURN pg_catalog.jsonb_build_object(
        'status', 'submitted',
        'attempt_id', p_attempt_id,
        'attempt_number', v_attempt.attempt_number,
        'score_percentage', v_score,
        'passed', v_passed,
        'question_count', v_question_count
    );
END;
$function$;

CREATE OR REPLACE FUNCTION public.list_my_discipleship_assessment_attempts(
    p_enrolment_id uuid
)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_enrolment record;
    v_attempts jsonb;
BEGIN
    IF v_actor_id IS NULL OR p_enrolment_id IS NULL THEN
        RAISE EXCEPTION 'Sign in to view your assessment history.'
            USING ERRCODE = '42501';
    END IF;

    SELECT enrolment.organization_id, enrolment.church_id, enrolment.id
      INTO v_enrolment
      FROM private.discipleship_enrolments AS enrolment
     WHERE enrolment.id = p_enrolment_id
       AND enrolment.learner_user_id = v_actor_id;

    IF NOT FOUND OR NOT private.discipleship_user_is_eligible_branch_member(
        v_actor_id, v_enrolment.organization_id, v_enrolment.church_id
    )
       OR NOT private.discipleship_user_is_verified_adult(
            v_actor_id, v_enrolment.organization_id, v_enrolment.church_id
       ) THEN
        RAISE EXCEPTION 'This assessment history is unavailable.'
            USING ERRCODE = '42501';
    END IF;

    SELECT COALESCE(
        pg_catalog.jsonb_agg(
            pg_catalog.jsonb_build_object(
                'attempt_id', attempt.id,
                'assessment_id', attempt.assessment_definition_id,
                'attempt_number', attempt.attempt_number,
                'attempt_status', attempt.attempt_status,
                'question_count', attempt.question_count,
                'score_percentage', attempt.score_percentage,
                'passed', attempt.passed,
                'started_at', attempt.started_at,
                'submitted_at', attempt.submitted_at
            )
            ORDER BY attempt.attempt_number DESC
        ),
        '[]'::jsonb
    )
      INTO v_attempts
      FROM private.discipleship_assessment_attempts AS attempt
     WHERE attempt.enrolment_id = p_enrolment_id
       AND attempt.learner_user_id = v_actor_id;

    RETURN v_attempts;
END;
$function$;

CREATE OR REPLACE FUNCTION public.get_my_discipleship_assessment_attempt(p_attempt_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_attempt record;
    v_answers jsonb;
BEGIN
    IF v_actor_id IS NULL OR p_attempt_id IS NULL THEN
        RAISE EXCEPTION 'Sign in to view your assessment attempt.'
            USING ERRCODE = '42501';
    END IF;

    SELECT attempt.*,
           definition.title AS assessment_title,
           definition.questions
      INTO v_attempt
      FROM private.discipleship_assessment_attempts AS attempt
      JOIN private.discipleship_assessment_definitions AS definition
        ON definition.id = attempt.assessment_definition_id
       AND definition.organization_id = attempt.organization_id
       AND definition.curriculum_id = attempt.curriculum_id
       AND definition.course_version_id = attempt.course_version_id
     WHERE attempt.id = p_attempt_id
       AND attempt.learner_user_id = v_actor_id;

    IF NOT FOUND OR NOT private.discipleship_user_is_eligible_branch_member(
        v_actor_id, v_attempt.organization_id, v_attempt.church_id
    )
       OR NOT private.discipleship_user_is_verified_adult(
            v_actor_id, v_attempt.organization_id, v_attempt.church_id
       ) THEN
        RAISE EXCEPTION 'This assessment attempt is unavailable.'
            USING ERRCODE = '42501';
    END IF;

    SELECT COALESCE(
        pg_catalog.jsonb_agg(
            pg_catalog.jsonb_build_object(
                'question_key', question.value->>'question_key',
                'prompt', question.value->>'prompt',
                'selected_option_key', answer.selected_option_key,
                'selected_option_label', selected_option.value->>'label'
            )
            ORDER BY question.ordinality
        ),
        '[]'::jsonb
    )
      INTO v_answers
      FROM pg_catalog.jsonb_array_elements(v_attempt.questions)
           WITH ORDINALITY AS question(value, ordinality)
      LEFT JOIN private.discipleship_assessment_attempt_answers AS answer
        ON answer.attempt_id = v_attempt.id
       AND answer.question_key = question.value->>'question_key'
      LEFT JOIN LATERAL pg_catalog.jsonb_array_elements(question.value->'options')
           AS selected_option(value)
        ON selected_option.value->>'option_key' = answer.selected_option_key;

    RETURN pg_catalog.jsonb_build_object(
        'attempt_id', v_attempt.id,
        'assessment_id', v_attempt.assessment_definition_id,
        'assessment_title', v_attempt.assessment_title,
        'attempt_number', v_attempt.attempt_number,
        'attempt_status', v_attempt.attempt_status,
        'question_count', v_attempt.question_count,
        'score_percentage', v_attempt.score_percentage,
        'passed', v_attempt.passed,
        'started_at', v_attempt.started_at,
        'submitted_at', v_attempt.submitted_at,
        'answers', v_answers
    );
END;
$function$;

CREATE OR REPLACE FUNCTION public.list_my_discipleship_cohort_assessment_summaries(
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
    v_summaries jsonb;
BEGIN
    IF v_actor_id IS NULL OR p_church_id IS NULL THEN
        RAISE EXCEPTION 'Sign in and select an active branch to view cohort assessment summaries.'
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

    WITH accessible_cohorts AS (
        SELECT cohort.id AS cohort_id,
               cohort.organization_id,
               cohort.church_id,
               cohort.publication_id,
               cohort.title AS cohort_title,
               version.course_title,
               definition.id AS assessment_id
          FROM private.discipleship_cohorts AS cohort
          JOIN private.discipleship_branch_publications AS publication
            ON publication.id = cohort.publication_id
           AND publication.organization_id = cohort.organization_id
           AND publication.church_id = cohort.church_id
          JOIN private.discipleship_course_versions AS version
            ON version.id = publication.course_version_id
           AND version.organization_id = publication.organization_id
           AND version.curriculum_id = publication.curriculum_id
          JOIN private.discipleship_assessment_definitions AS definition
            ON definition.organization_id = version.organization_id
           AND definition.curriculum_id = version.curriculum_id
           AND definition.course_version_id = version.id
         WHERE cohort.organization_id = v_organization_id
           AND cohort.church_id = p_church_id
           AND cohort.cohort_status = 'open'
           AND (
                private.discipleship_user_can_manage_branch(
                    v_actor_id, v_organization_id, p_church_id
                )
                OR private.discipleship_user_is_eligible_cohort_facilitator(
                    v_actor_id, cohort.id
                )
           )
    ),
    eligible_learners AS (
        SELECT DISTINCT cohort.cohort_id,
               participant.participant_user_id
          FROM accessible_cohorts AS cohort
          JOIN private.discipleship_cohort_participants AS participant
            ON participant.organization_id = cohort.organization_id
           AND participant.church_id = cohort.church_id
           AND participant.cohort_id = cohort.cohort_id
           AND participant.participant_status = 'active'
          JOIN private.discipleship_enrolments AS enrolment
            ON enrolment.organization_id = cohort.organization_id
           AND enrolment.church_id = cohort.church_id
           AND enrolment.publication_id = cohort.publication_id
           AND enrolment.learner_user_id = participant.participant_user_id
           AND enrolment.enrolment_status IN ('active', 'completed')
         WHERE private.discipleship_user_is_eligible_cohort_participant(
            participant.participant_user_id, cohort.cohort_id
         )
           AND private.discipleship_user_is_verified_adult(
                participant.participant_user_id, cohort.organization_id, cohort.church_id
           )
    ),
    latest_attempts AS (
        SELECT eligible.cohort_id,
               eligible.participant_user_id,
               attempt.score_percentage,
               attempt.passed,
               pg_catalog.row_number() OVER (
                   PARTITION BY eligible.cohort_id, eligible.participant_user_id
                   ORDER BY attempt.attempt_number DESC, attempt.submitted_at DESC
               ) AS attempt_rank
          FROM eligible_learners AS eligible
          JOIN accessible_cohorts AS cohort
            ON cohort.cohort_id = eligible.cohort_id
          JOIN private.discipleship_enrolments AS enrolment
            ON enrolment.organization_id = cohort.organization_id
           AND enrolment.church_id = cohort.church_id
           AND enrolment.publication_id = cohort.publication_id
           AND enrolment.learner_user_id = eligible.participant_user_id
           AND enrolment.enrolment_status IN ('active', 'completed')
          JOIN private.discipleship_assessment_definitions AS definition
            ON definition.id = cohort.assessment_id
           AND definition.organization_id = cohort.organization_id
          JOIN private.discipleship_assessment_attempts AS attempt
            ON attempt.assessment_definition_id = definition.id
           AND attempt.enrolment_id = enrolment.id
           AND attempt.learner_user_id = eligible.participant_user_id
           AND attempt.attempt_status = 'submitted'
    ),
    cohort_metrics AS (
        SELECT cohort.cohort_id,
               cohort.cohort_title,
               cohort.course_title,
               pg_catalog.count(DISTINCT eligible.participant_user_id)::integer AS eligible_count,
               pg_catalog.count(DISTINCT latest.participant_user_id)
                   FILTER (WHERE latest.attempt_rank = 1)::integer AS assessed_count,
               pg_catalog.count(DISTINCT latest.participant_user_id)
                   FILTER (WHERE latest.attempt_rank = 1 AND latest.passed IS TRUE)::integer AS passed_count,
               pg_catalog.round(
                   pg_catalog.avg(latest.score_percentage::numeric)
                       FILTER (WHERE latest.attempt_rank = 1),
                   1
               ) AS average_score
          FROM accessible_cohorts AS cohort
          LEFT JOIN eligible_learners AS eligible
            ON eligible.cohort_id = cohort.cohort_id
          LEFT JOIN latest_attempts AS latest
            ON latest.cohort_id = cohort.cohort_id
           AND latest.participant_user_id = eligible.participant_user_id
         GROUP BY cohort.cohort_id, cohort.cohort_title, cohort.course_title
    )
    SELECT COALESCE(
        pg_catalog.jsonb_agg(
            CASE
                WHEN metric.eligible_count < 10 THEN
                    pg_catalog.jsonb_build_object(
                        'cohort_id', metric.cohort_id,
                        'cohort_title', metric.cohort_title,
                        'course_title', metric.course_title,
                        'suppressed', true,
                        'minimum_eligible_learners', 10
                    )
                ELSE
                    pg_catalog.jsonb_build_object(
                        'cohort_id', metric.cohort_id,
                        'cohort_title', metric.cohort_title,
                        'course_title', metric.course_title,
                        'suppressed', false,
                        'minimum_eligible_learners', 10,
                        'eligible_learners', metric.eligible_count,
                        'assessed_learners', metric.assessed_count,
                        'passed_learners', metric.passed_count,
                        'pass_rate_percentage', CASE
                            WHEN metric.assessed_count = 0 THEN NULL
                            ELSE pg_catalog.round(
                                metric.passed_count::numeric * 100 / metric.assessed_count,
                                1
                            )
                        END,
                        'average_score_percentage', metric.average_score
                    )
            END
            ORDER BY metric.cohort_title, metric.cohort_id
        ),
        '[]'::jsonb
    )
      INTO v_summaries
      FROM cohort_metrics AS metric;

    RETURN v_summaries;
END;
$function$;

CREATE OR REPLACE FUNCTION public.list_my_discipleship_certificate_eligibility(p_church_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_organization_id uuid;
    v_eligibility jsonb;
BEGIN
    IF v_actor_id IS NULL OR p_church_id IS NULL THEN
        RAISE EXCEPTION 'Sign in and select a branch to review certificate eligibility.'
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
    )
       OR NOT private.discipleship_user_is_verified_adult(
            v_actor_id, v_organization_id, p_church_id
       ) THEN
        RAISE EXCEPTION 'You are not an eligible member of this branch.'
            USING ERRCODE = '42501';
    END IF;

    SELECT COALESCE(
        pg_catalog.jsonb_agg(
            pg_catalog.jsonb_build_object(
                'enrolment_id', enrolment.id,
                'publication_id', publication.id,
                'course_title', version.course_title,
                'version_number', version.version_number,
                'enrolment_status', enrolment.enrolment_status,
                'completed_lessons', (
                    SELECT pg_catalog.count(*)::integer
                      FROM private.discipleship_lesson_progress AS progress
                     WHERE progress.enrolment_id = enrolment.id
                       AND progress.progress_status = 'completed'
                ),
                'total_lessons', private.discipleship_course_lesson_count(version.content),
                'assessment_required', definition.id IS NOT NULL,
                'latest_assessment_passed', latest_assessment.passed,
                'certificate_status', current_certificate.certificate_status,
                'certificate_id', current_certificate.id,
                'eligible', (
                    enrolment.enrolment_status = 'completed'
                    AND private.discipleship_course_lesson_count(version.content) > 0
                    AND (
                        SELECT pg_catalog.count(*)::integer
                          FROM private.discipleship_lesson_progress AS progress
                         WHERE progress.enrolment_id = enrolment.id
                           AND progress.progress_status = 'completed'
                    ) = private.discipleship_course_lesson_count(version.content)
                    AND (
                        definition.id IS NULL
                        OR latest_assessment.passed IS TRUE
                    )
                    AND current_certificate.id IS NULL
                )
            )
            ORDER BY enrolment.completed_at DESC NULLS LAST, version.course_title
        ),
        '[]'::jsonb
    )
      INTO v_eligibility
      FROM private.discipleship_enrolments AS enrolment
      JOIN private.discipleship_branch_publications AS publication
        ON publication.id = enrolment.publication_id
       AND publication.organization_id = enrolment.organization_id
       AND publication.church_id = enrolment.church_id
      JOIN private.discipleship_course_versions AS version
        ON version.id = publication.course_version_id
       AND version.organization_id = publication.organization_id
       AND version.curriculum_id = publication.curriculum_id
      LEFT JOIN private.discipleship_assessment_definitions AS definition
        ON definition.organization_id = version.organization_id
       AND definition.curriculum_id = version.curriculum_id
       AND definition.course_version_id = version.id
      LEFT JOIN LATERAL (
          SELECT attempt.id, attempt.passed
            FROM private.discipleship_assessment_attempts AS attempt
           WHERE attempt.assessment_definition_id = definition.id
             AND attempt.enrolment_id = enrolment.id
             AND attempt.attempt_status = 'submitted'
           ORDER BY attempt.attempt_number DESC, attempt.submitted_at DESC
           LIMIT 1
      ) AS latest_assessment ON true
      LEFT JOIN LATERAL (
          SELECT certificate.id, certificate.certificate_status
            FROM private.discipleship_certificates AS certificate
           WHERE certificate.enrolment_id = enrolment.id
           ORDER BY certificate.issued_at DESC, certificate.id DESC
           LIMIT 1
      ) AS current_certificate ON true
     WHERE enrolment.organization_id = v_organization_id
       AND enrolment.church_id = p_church_id
       AND enrolment.learner_user_id = v_actor_id
       AND enrolment.enrolment_status = 'completed';

    RETURN v_eligibility;
END;
$function$;

CREATE OR REPLACE FUNCTION public.issue_my_discipleship_certificate(p_enrolment_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_enrolment record;
    v_total_lessons integer;
    v_completed_lessons integer;
    v_assessment_id uuid;
    v_assessment_attempt_id uuid;
    v_assessment_passed boolean;
    v_existing private.discipleship_certificates%ROWTYPE;
    v_certificate_id uuid;
    v_token uuid;
    v_issued_at timestamptz;
    v_learner_name text;
BEGIN
    IF v_actor_id IS NULL OR p_enrolment_id IS NULL THEN
        RAISE EXCEPTION 'Sign in to issue your course certificate.'
            USING ERRCODE = '42501';
    END IF;

    SELECT enrolment.id,
           enrolment.organization_id,
           enrolment.church_id,
           enrolment.publication_id,
           enrolment.learner_user_id,
           enrolment.enrolment_status,
           publication.curriculum_id,
           publication.course_version_id,
           version.course_title,
           version.version_number,
           version.content,
           church.name AS church_name
      INTO v_enrolment
      FROM private.discipleship_enrolments AS enrolment
      JOIN private.discipleship_branch_publications AS publication
        ON publication.id = enrolment.publication_id
       AND publication.organization_id = enrolment.organization_id
       AND publication.church_id = enrolment.church_id
      JOIN private.discipleship_course_versions AS version
        ON version.id = publication.course_version_id
       AND version.organization_id = publication.organization_id
       AND version.curriculum_id = publication.curriculum_id
      JOIN public.churches AS church
        ON church.id = enrolment.church_id
     WHERE enrolment.id = p_enrolment_id
       AND enrolment.learner_user_id = v_actor_id
     FOR UPDATE OF enrolment;

    IF NOT FOUND OR v_enrolment.enrolment_status <> 'completed'
       OR NOT private.discipleship_user_is_eligible_branch_member(
            v_actor_id, v_enrolment.organization_id, v_enrolment.church_id
       )
       OR NOT private.discipleship_user_is_verified_adult(
            v_actor_id, v_enrolment.organization_id, v_enrolment.church_id
       ) THEN
        RAISE EXCEPTION 'A certificate is available only for your completed course in an eligible approved branch.'
            USING ERRCODE = '42501';
    END IF;

    v_total_lessons := private.discipleship_course_lesson_count(v_enrolment.content);

    SELECT pg_catalog.count(*)::integer
      INTO v_completed_lessons
      FROM private.discipleship_lesson_progress AS progress
     WHERE progress.enrolment_id = v_enrolment.id
       AND progress.progress_status = 'completed';

    IF v_total_lessons < 1 OR v_completed_lessons <> v_total_lessons THEN
        RAISE EXCEPTION 'Every required lesson must be completed before a course certificate can be issued.'
            USING ERRCODE = '55000';
    END IF;

    SELECT definition.id
      INTO v_assessment_id
      FROM private.discipleship_assessment_definitions AS definition
     WHERE definition.organization_id = v_enrolment.organization_id
       AND definition.curriculum_id = v_enrolment.curriculum_id
       AND definition.course_version_id = v_enrolment.course_version_id;

    IF FOUND THEN
        SELECT attempt.id, attempt.passed
          INTO v_assessment_attempt_id, v_assessment_passed
          FROM private.discipleship_assessment_attempts AS attempt
         WHERE attempt.assessment_definition_id = v_assessment_id
           AND attempt.enrolment_id = v_enrolment.id
           AND attempt.learner_user_id = v_actor_id
           AND attempt.attempt_status = 'submitted'
         ORDER BY attempt.attempt_number DESC, attempt.submitted_at DESC
         LIMIT 1;

        IF NOT FOUND OR v_assessment_passed IS NOT TRUE THEN
            RAISE EXCEPTION 'The latest submitted course knowledge assessment must be passed before certificate issuance.'
                USING ERRCODE = '55000';
        END IF;
    ELSE
        v_assessment_attempt_id := NULL;
    END IF;

    SELECT certificate.*
      INTO v_existing
      FROM private.discipleship_certificates AS certificate
     WHERE certificate.enrolment_id = v_enrolment.id
     ORDER BY certificate.issued_at DESC, certificate.id DESC
     LIMIT 1
     FOR UPDATE;

    IF FOUND THEN
        IF v_existing.certificate_status = 'issued' THEN
            RETURN pg_catalog.jsonb_build_object(
                'status', 'already_issued',
                'certificate_id', v_existing.id,
                'verification_token', v_existing.verification_token::text,
                'issued_at', v_existing.issued_at
            );
        END IF;

        RAISE EXCEPTION 'This course already has a closed certificate record. Submit a replacement request for review.'
            USING ERRCODE = '55000';
    END IF;

    SELECT COALESCE(
               NULLIF(profile.display_name, ''),
               NULLIF(profile.full_name, ''),
               'Member'
           )
      INTO v_learner_name
      FROM public.profiles AS profile
     WHERE profile.id = v_actor_id;

    INSERT INTO private.discipleship_certificates (
        organization_id, church_id, publication_id, enrolment_id,
        curriculum_id, course_version_id, assessment_definition_id,
        assessment_attempt_id, learner_user_id, learner_display_name,
        course_title, course_version_number, issuing_church_name,
        certificate_status, issued_by
    )
    VALUES (
        v_enrolment.organization_id, v_enrolment.church_id,
        v_enrolment.publication_id, v_enrolment.id,
        v_enrolment.curriculum_id, v_enrolment.course_version_id,
        v_assessment_id, v_assessment_attempt_id, v_actor_id,
        v_learner_name, v_enrolment.course_title,
        v_enrolment.version_number, v_enrolment.church_name,
        'issued', v_actor_id
    )
    RETURNING id, verification_token, issued_at
         INTO v_certificate_id, v_token, v_issued_at;

    INSERT INTO private.discipleship_certificate_events (
        certificate_id, organization_id, church_id, actor_user_id,
        event_type, details
    )
    VALUES (
        v_certificate_id, v_enrolment.organization_id, v_enrolment.church_id,
        v_actor_id, 'issued',
        pg_catalog.jsonb_build_object(
            'enrolment_id', v_enrolment.id,
            'course_version_id', v_enrolment.course_version_id,
            'assessment_attempt_id', v_assessment_attempt_id
        )
    );

    INSERT INTO private.discipleship_audit_events (
        organization_id, church_id, actor_user_id, target_user_id,
        curriculum_id, publication_id, enrolment_id, action, details
    )
    VALUES (
        v_enrolment.organization_id, v_enrolment.church_id,
        v_actor_id, v_actor_id, v_enrolment.curriculum_id,
        v_enrolment.publication_id, v_enrolment.id,
        'certificate_issued',
        pg_catalog.jsonb_build_object(
            'certificate_id', v_certificate_id,
            'course_version_id', v_enrolment.course_version_id,
            'assessment_attempt_id', v_assessment_attempt_id
        )
    );

    RETURN pg_catalog.jsonb_build_object(
        'status', 'issued',
        'certificate_id', v_certificate_id,
        'verification_token', v_token::text,
        'issued_at', v_issued_at,
        'learner_display_name', v_learner_name,
        'course_title', v_enrolment.course_title,
        'course_version_number', v_enrolment.version_number,
        'issuing_church_name', v_enrolment.church_name
    );
END;
$function$;


-- Serialize guarded P4.3 writes against concurrent adult-eligibility revocation.
-- Revocation locks this same eligibility row FOR UPDATE. A write must acquire
-- FOR SHARE while its transaction is open, so either the write commits before
-- revocation, or it observes the revoked state and fails closed.
CREATE OR REPLACE FUNCTION private.assert_discipleship_user_verified_adult(
    p_user_id uuid,
    p_organization_id uuid,
    p_church_id uuid
)
RETURNS void
LANGUAGE plpgsql
VOLATILE
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_eligibility_id uuid;
BEGIN
    IF p_user_id IS NULL
       OR NOT private.discipleship_user_is_eligible_branch_member(
            p_user_id, p_organization_id, p_church_id
       ) THEN
        RAISE EXCEPTION 'P4.3 requires a current eligible member of the exact branch.'
            USING ERRCODE = '42501';
    END IF;

    BEGIN
        SELECT eligibility.id
          INTO v_eligibility_id
          FROM private.discipleship_adult_eligibility AS eligibility
         WHERE eligibility.organization_id = p_organization_id
           AND eligibility.church_id = p_church_id
           AND eligibility.user_id = p_user_id
           AND eligibility.verification_status = 'verified'
           AND eligibility.first_attested_by <> p_user_id
           AND eligibility.second_attested_by IS NOT NULL
           AND eligibility.second_attested_by <> eligibility.first_attested_by
           AND eligibility.second_attested_by <> p_user_id
         FOR SHARE NOWAIT;
    EXCEPTION WHEN lock_not_available THEN
        -- Do not wait while holding a mentorship row lock: the revocation
        -- workflow owns the eligibility row and will close that assignment.
        -- A concurrent write fails closed and can be retried after the review.
        RAISE EXCEPTION 'Adult eligibility is being changed for this member; retry the P4.3 action after safeguarding review completes.'
            USING ERRCODE = '40001';
    END;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'P4.3 requires two distinct active Branch Admin attestations for this member in the exact branch.'
            USING ERRCODE = '42501';
    END IF;
END;
$function$;

ALTER FUNCTION private.assert_discipleship_user_verified_adult(uuid,uuid,uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION private.assert_discipleship_user_verified_adult(uuid,uuid,uuid)
    FROM PUBLIC, anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION private.guard_discipleship_adult_mentorship_insert()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
BEGIN
    -- Terminal lifecycle changes must remain possible after eligibility is
    -- revoked; every open/proposed/accepted relationship remains gated.
    IF NEW.assignment_status IN ('proposed', 'mentor_accepted', 'active') THEN
        PERFORM private.assert_discipleship_user_verified_adult(
            NEW.learner_user_id, NEW.organization_id, NEW.church_id
        );
        PERFORM private.assert_discipleship_user_verified_adult(
            NEW.mentor_user_id, NEW.organization_id, NEW.church_id
        );
    END IF;
    RETURN NEW;
END;
$function$;

CREATE OR REPLACE FUNCTION private.guard_discipleship_adult_assessment_insert()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
BEGIN
    IF NEW.attempt_status IN ('in_progress', 'submitted') THEN
        PERFORM private.assert_discipleship_user_verified_adult(
            NEW.learner_user_id, NEW.organization_id, NEW.church_id
        );
    END IF;
    RETURN NEW;
END;
$function$;

CREATE OR REPLACE FUNCTION private.guard_discipleship_adult_certificate_insert()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
BEGIN
    -- Revoke/replace operations on an existing certificate remain possible.
    -- A row may enter or remain in the issued state only while eligibility is
    -- current; new replacement certificates also pass this trigger.
    IF NEW.certificate_status = 'issued' THEN
        PERFORM private.assert_discipleship_user_verified_adult(
            NEW.learner_user_id, NEW.organization_id, NEW.church_id
        );
    END IF;
    RETURN NEW;
END;
$function$;

ALTER FUNCTION private.guard_discipleship_adult_mentorship_insert() OWNER TO postgres;
ALTER FUNCTION private.guard_discipleship_adult_assessment_insert() OWNER TO postgres;
ALTER FUNCTION private.guard_discipleship_adult_certificate_insert() OWNER TO postgres;
REVOKE ALL ON FUNCTION private.guard_discipleship_adult_mentorship_insert()
    FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION private.guard_discipleship_adult_assessment_insert()
    FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION private.guard_discipleship_adult_certificate_insert()
    FROM PUBLIC, anon, authenticated, service_role;


-- Cover lifecycle updates as well as inserts. Terminal transitions remain
-- available when eligibility is revoked, but a row cannot enter an active
-- mentorship, in-progress/submitted assessment or issued-certificate state
-- without a current verified-adult record.
DROP TRIGGER IF EXISTS discipleship_adult_mentorship_insert_guard
    ON private.discipleship_mentor_assignments;
DROP TRIGGER IF EXISTS discipleship_adult_assessment_insert_guard
    ON private.discipleship_assessment_attempts;
DROP TRIGGER IF EXISTS discipleship_adult_certificate_insert_guard
    ON private.discipleship_certificates;

CREATE TRIGGER discipleship_adult_mentorship_insert_guard
BEFORE INSERT OR UPDATE ON private.discipleship_mentor_assignments
FOR EACH ROW EXECUTE FUNCTION private.guard_discipleship_adult_mentorship_insert();

CREATE TRIGGER discipleship_adult_assessment_insert_guard
BEFORE INSERT OR UPDATE ON private.discipleship_assessment_attempts
FOR EACH ROW EXECUTE FUNCTION private.guard_discipleship_adult_assessment_insert();

CREATE TRIGGER discipleship_adult_certificate_insert_guard
BEFORE INSERT OR UPDATE ON private.discipleship_certificates
FOR EACH ROW EXECUTE FUNCTION private.guard_discipleship_adult_certificate_insert();

COMMIT;
