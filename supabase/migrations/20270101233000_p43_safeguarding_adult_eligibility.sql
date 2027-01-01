-- P4.3 safeguarding: fail-closed adult eligibility for mentorship,
-- knowledge assessments and certificate issuance.
--
-- BelieversMeet does not collect or retain a learner's date of birth,
-- identity-document number, identity-document image or other identity payload.
-- Two distinct active Branch Admins attest to adult eligibility for one exact
-- organization/branch. This is a first-release adult-only boundary, not a
-- substitute for a separately designed youth/guardian-consent workflow.
--
-- Candidate migration only. Apply through the complete reviewed migration chain.

BEGIN;
SET LOCAL lock_timeout = '5s';
SET LOCAL statement_timeout = '90s';

DO $p43_safeguarding_preflight$
BEGIN
    IF to_regclass('private.discipleship_mentor_assignments') IS NULL
       OR to_regclass('private.discipleship_assessment_attempts') IS NULL
       OR to_regclass('private.discipleship_certificates') IS NULL
       OR to_regclass('public.branch_role_assignments') IS NULL
       OR to_regprocedure('private.discipleship_user_is_eligible_branch_member(uuid,uuid,uuid)') IS NULL THEN
        RAISE EXCEPTION 'P4.3 safeguarding requires the complete M2/P3/P4.0–P4.3-C chain.';
    END IF;
END;
$p43_safeguarding_preflight$;

CREATE TABLE private.discipleship_adult_verification_requests (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    organization_id uuid NOT NULL,
    church_id uuid NOT NULL,
    subject_user_id uuid NOT NULL REFERENCES public.profiles(id) ON DELETE RESTRICT,
    request_status text NOT NULL DEFAULT 'pending_first_review'
        CHECK (request_status IN (
            'pending_first_review', 'pending_second_review',
            'verified', 'rejected', 'revoked'
        )),
    requested_at timestamptz NOT NULL DEFAULT pg_catalog.statement_timestamp(),
    first_reviewer_id uuid REFERENCES public.profiles(id) ON DELETE RESTRICT,
    first_reviewed_at timestamptz,
    second_reviewer_id uuid REFERENCES public.profiles(id) ON DELETE RESTRICT,
    second_reviewed_at timestamptz,
    verified_at timestamptz,
    closed_at timestamptz,
    closed_by uuid REFERENCES public.profiles(id) ON DELETE RESTRICT,
    created_at timestamptz NOT NULL DEFAULT pg_catalog.statement_timestamp(),
    updated_at timestamptz NOT NULL DEFAULT pg_catalog.statement_timestamp(),
    CONSTRAINT discipleship_adult_verification_id_org_branch_key
        UNIQUE (organization_id, church_id, id),
    CONSTRAINT discipleship_adult_verification_branch_fkey
        FOREIGN KEY (organization_id, church_id)
        REFERENCES public.church_organization_branches (organization_id, church_id)
        ON DELETE RESTRICT,
    CONSTRAINT discipleship_adult_verification_reviewers_distinct_chk
        CHECK (
            first_reviewer_id IS NULL
            OR first_reviewer_id <> subject_user_id
        ),
    CONSTRAINT discipleship_adult_verification_second_reviewer_chk
        CHECK (
            second_reviewer_id IS NULL
            OR (
                second_reviewer_id <> subject_user_id
                AND second_reviewer_id IS DISTINCT FROM first_reviewer_id
            )
        ),
    CONSTRAINT discipleship_adult_verification_lifecycle_chk
        CHECK (
            (
                request_status = 'pending_first_review'
                AND first_reviewer_id IS NULL
                AND first_reviewed_at IS NULL
                AND second_reviewer_id IS NULL
                AND second_reviewed_at IS NULL
                AND verified_at IS NULL
                AND closed_at IS NULL
            )
            OR (
                request_status = 'pending_second_review'
                AND first_reviewer_id IS NOT NULL
                AND first_reviewed_at IS NOT NULL
                AND second_reviewer_id IS NULL
                AND second_reviewed_at IS NULL
                AND verified_at IS NULL
                AND closed_at IS NULL
            )
            OR (
                request_status = 'verified'
                AND first_reviewer_id IS NOT NULL
                AND first_reviewed_at IS NOT NULL
                AND second_reviewer_id IS NOT NULL
                AND second_reviewed_at IS NOT NULL
                AND verified_at IS NOT NULL
                AND closed_at IS NULL
            )
            OR (
                request_status IN ('rejected', 'revoked')
                AND closed_at IS NOT NULL
                AND closed_by IS NOT NULL
            )
        )
);

CREATE UNIQUE INDEX discipleship_adult_verification_one_current_request_idx
    ON private.discipleship_adult_verification_requests
        (organization_id, church_id, subject_user_id)
    WHERE request_status IN (
        'pending_first_review', 'pending_second_review', 'verified'
    );

CREATE INDEX discipleship_adult_verification_branch_queue_idx
    ON private.discipleship_adult_verification_requests
        (organization_id, church_id, request_status, requested_at);

CREATE TABLE private.discipleship_adult_verification_events (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    request_id uuid NOT NULL REFERENCES private.discipleship_adult_verification_requests(id) ON DELETE RESTRICT,
    organization_id uuid NOT NULL,
    church_id uuid NOT NULL,
    subject_user_id uuid NOT NULL REFERENCES public.profiles(id) ON DELETE RESTRICT,
    actor_user_id uuid NOT NULL REFERENCES public.profiles(id) ON DELETE RESTRICT,
    event_type text NOT NULL CHECK (event_type IN (
        'requested', 'first_attestation', 'verified', 'rejected', 'revoked'
    )),
    created_at timestamptz NOT NULL DEFAULT pg_catalog.statement_timestamp(),
    CONSTRAINT discipleship_adult_verification_event_request_fkey
        FOREIGN KEY (organization_id, church_id, request_id)
        REFERENCES private.discipleship_adult_verification_requests
            (organization_id, church_id, id)
        ON DELETE RESTRICT
);

CREATE INDEX discipleship_adult_verification_events_request_idx
    ON private.discipleship_adult_verification_events
        (request_id, created_at, id);

ALTER TABLE private.discipleship_adult_verification_requests ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.discipleship_adult_verification_events ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON TABLE
    private.discipleship_adult_verification_requests,
    private.discipleship_adult_verification_events
FROM PUBLIC, anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION private.prevent_discipleship_adult_verification_event_mutation()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
BEGIN
    RAISE EXCEPTION 'Adult verification evidence is append-only.'
        USING ERRCODE = '55000';
END;
$function$;

ALTER FUNCTION private.prevent_discipleship_adult_verification_event_mutation() OWNER TO postgres;
REVOKE ALL ON FUNCTION private.prevent_discipleship_adult_verification_event_mutation()
    FROM PUBLIC, anon, authenticated, service_role;

CREATE TRIGGER discipleship_adult_verification_events_immutable
BEFORE UPDATE OR DELETE ON private.discipleship_adult_verification_events
FOR EACH ROW
EXECUTE FUNCTION private.prevent_discipleship_adult_verification_event_mutation();

CREATE OR REPLACE FUNCTION private.discipleship_user_is_branch_admin(
    p_user_id uuid,
    p_organization_id uuid,
    p_church_id uuid
)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
    SELECT p_user_id IS NOT NULL
       AND private.discipleship_user_is_eligible_branch_member(
            p_user_id, p_organization_id, p_church_id
       )
       AND EXISTS (
            SELECT 1
              FROM public.branch_role_assignments AS branch_role
             WHERE branch_role.organization_id = p_organization_id
               AND branch_role.church_id = p_church_id
               AND branch_role.user_id = p_user_id
               AND branch_role.role_code = 'branch_admin'
               AND branch_role.assignment_status = 'active'
               AND branch_role.revoked_at IS NULL
       );
$function$;

CREATE OR REPLACE FUNCTION private.discipleship_user_is_verified_adult_member(
    p_user_id uuid,
    p_organization_id uuid,
    p_church_id uuid
)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
    SELECT p_user_id IS NOT NULL
       AND private.discipleship_user_is_eligible_branch_member(
            p_user_id, p_organization_id, p_church_id
       )
       AND EXISTS (
            SELECT 1
              FROM private.discipleship_adult_verification_requests AS verification
             WHERE verification.organization_id = p_organization_id
               AND verification.church_id = p_church_id
               AND verification.subject_user_id = p_user_id
               AND verification.request_status = 'verified'
       );
$function$;

CREATE OR REPLACE FUNCTION private.assert_discipleship_verified_adult_member(
    p_user_id uuid,
    p_organization_id uuid,
    p_church_id uuid
)
RETURNS void
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
BEGIN
    IF NOT private.discipleship_user_is_verified_adult_member(
        p_user_id, p_organization_id, p_church_id
    ) THEN
        RAISE EXCEPTION 'This P4.3 feature is available only to members whose adult eligibility has been verified by two distinct Branch Admins in this branch.'
            USING ERRCODE = '42501';
    END IF;
END;
$function$;

ALTER FUNCTION private.discipleship_user_is_branch_admin(uuid,uuid,uuid) OWNER TO postgres;
ALTER FUNCTION private.discipleship_user_is_verified_adult_member(uuid,uuid,uuid) OWNER TO postgres;
ALTER FUNCTION private.assert_discipleship_verified_adult_member(uuid,uuid,uuid) OWNER TO postgres;

REVOKE ALL ON FUNCTION private.discipleship_user_is_branch_admin(uuid,uuid,uuid)
    FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION private.discipleship_user_is_verified_adult_member(uuid,uuid,uuid)
    FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION private.assert_discipleship_verified_adult_member(uuid,uuid,uuid)
    FROM PUBLIC, anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION public.request_my_discipleship_adult_verification(p_church_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_organization_id uuid;
    v_request private.discipleship_adult_verification_requests%ROWTYPE;
BEGIN
    IF v_actor_id IS NULL OR p_church_id IS NULL THEN
        RAISE EXCEPTION 'Sign in and select the branch where you are a member.'
            USING ERRCODE = '42501';
    END IF;

    SELECT branch.organization_id INTO v_organization_id
      FROM public.church_organization_branches AS branch
      JOIN public.churches AS church ON church.id = branch.church_id
     WHERE branch.church_id = p_church_id
       AND branch.branch_status = 'approved'
       AND church.status = 'approved';

    IF NOT FOUND OR NOT private.discipleship_user_is_eligible_branch_member(
        v_actor_id, v_organization_id, p_church_id
    ) THEN
        RAISE EXCEPTION 'Only a current approved member of this exact branch can request adult verification.'
            USING ERRCODE = '42501';
    END IF;

    SELECT verification.* INTO v_request
      FROM private.discipleship_adult_verification_requests AS verification
     WHERE verification.organization_id = v_organization_id
       AND verification.church_id = p_church_id
       AND verification.subject_user_id = v_actor_id
       AND verification.request_status IN (
           'pending_first_review', 'pending_second_review', 'verified'
       )
     ORDER BY verification.requested_at DESC
     LIMIT 1;

    IF FOUND THEN
        RETURN pg_catalog.jsonb_build_object(
            'status', v_request.request_status,
            'request_id', v_request.id
        );
    END IF;

    INSERT INTO private.discipleship_adult_verification_requests (
        organization_id, church_id, subject_user_id
    )
    VALUES (v_organization_id, p_church_id, v_actor_id)
    RETURNING * INTO v_request;

    INSERT INTO private.discipleship_adult_verification_events (
        request_id, organization_id, church_id, subject_user_id,
        actor_user_id, event_type
    )
    VALUES (
        v_request.id, v_organization_id, p_church_id, v_actor_id,
        v_actor_id, 'requested'
    );

    RETURN pg_catalog.jsonb_build_object(
        'status', v_request.request_status,
        'request_id', v_request.id
    );
END;
$function$;

CREATE OR REPLACE FUNCTION public.get_my_discipleship_adult_verification_status(p_church_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_organization_id uuid;
    v_request private.discipleship_adult_verification_requests%ROWTYPE;
BEGIN
    IF v_actor_id IS NULL OR p_church_id IS NULL THEN
        RAISE EXCEPTION 'Sign in and select an active branch.'
            USING ERRCODE = '42501';
    END IF;

    SELECT branch.organization_id INTO v_organization_id
      FROM public.church_organization_branches AS branch
      JOIN public.churches AS church ON church.id = branch.church_id
     WHERE branch.church_id = p_church_id
       AND branch.branch_status = 'approved'
       AND church.status = 'approved';

    IF NOT FOUND OR NOT private.discipleship_user_is_eligible_branch_member(
        v_actor_id, v_organization_id, p_church_id
    ) THEN
        RAISE EXCEPTION 'You are not an active member of this branch.'
            USING ERRCODE = '42501';
    END IF;

    SELECT verification.* INTO v_request
      FROM private.discipleship_adult_verification_requests AS verification
     WHERE verification.organization_id = v_organization_id
       AND verification.church_id = p_church_id
       AND verification.subject_user_id = v_actor_id
     ORDER BY verification.requested_at DESC, verification.id DESC
     LIMIT 1;

    IF NOT FOUND THEN
        RETURN pg_catalog.jsonb_build_object('status', 'not_requested');
    END IF;

    RETURN pg_catalog.jsonb_build_object(
        'status', v_request.request_status,
        'requested_at', v_request.requested_at,
        'verified_at', v_request.verified_at
    );
END;
$function$;

CREATE OR REPLACE FUNCTION public.list_my_discipleship_adult_verification_requests(p_church_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_organization_id uuid;
    v_requests jsonb;
BEGIN
    IF v_actor_id IS NULL OR p_church_id IS NULL THEN
        RAISE EXCEPTION 'Sign in and select an active branch.'
            USING ERRCODE = '42501';
    END IF;

    SELECT branch.organization_id INTO v_organization_id
      FROM public.church_organization_branches AS branch
      JOIN public.churches AS church ON church.id = branch.church_id
     WHERE branch.church_id = p_church_id
       AND branch.branch_status = 'approved'
       AND church.status = 'approved';

    IF NOT FOUND OR NOT private.discipleship_user_is_branch_admin(
        v_actor_id, v_organization_id, p_church_id
    ) THEN
        RAISE EXCEPTION 'Only an active Branch Admin can review adult verification requests in this branch.'
            USING ERRCODE = '42501';
    END IF;

    SELECT COALESCE(
        pg_catalog.jsonb_agg(
            pg_catalog.jsonb_build_object(
                'request_id', verification.id,
                'display_name', COALESCE(
                    NULLIF(profile.display_name, ''),
                    NULLIF(profile.full_name, ''),
                    'Member'
                ),
                'status', verification.request_status,
                'requested_at', verification.requested_at,
                'first_reviewed_at', verification.first_reviewed_at
            )
            ORDER BY verification.requested_at, verification.id
        ),
        '[]'::jsonb
    )
      INTO v_requests
      FROM private.discipleship_adult_verification_requests AS verification
      JOIN public.profiles AS profile ON profile.id = verification.subject_user_id
     WHERE verification.organization_id = v_organization_id
       AND verification.church_id = p_church_id
       AND verification.request_status IN (
           'pending_first_review', 'pending_second_review', 'verified'
       )
       AND private.discipleship_user_is_eligible_branch_member(
           verification.subject_user_id, v_organization_id, p_church_id
       );

    RETURN v_requests;
END;
$function$;

CREATE OR REPLACE FUNCTION public.review_my_discipleship_adult_verification(
    p_request_id uuid,
    p_confirmed_adult boolean
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_request private.discipleship_adult_verification_requests%ROWTYPE;
    v_next_status text;
    v_event_type text;
BEGIN
    IF v_actor_id IS NULL OR p_request_id IS NULL OR p_confirmed_adult IS NULL THEN
        RAISE EXCEPTION 'Choose an explicit adult-eligibility decision.'
            USING ERRCODE = '22023';
    END IF;

    SELECT verification.* INTO v_request
      FROM private.discipleship_adult_verification_requests AS verification
     WHERE verification.id = p_request_id
     FOR UPDATE;

    IF NOT FOUND OR NOT private.discipleship_user_is_branch_admin(
        v_actor_id, v_request.organization_id, v_request.church_id
    ) OR v_actor_id = v_request.subject_user_id THEN
        RAISE EXCEPTION 'Only a different active Branch Admin in the exact branch can review this request.'
            USING ERRCODE = '42501';
    END IF;

    IF v_request.request_status = 'pending_first_review' THEN
        IF p_confirmed_adult THEN
            v_next_status := 'pending_second_review';
            v_event_type := 'first_attestation';
            UPDATE private.discipleship_adult_verification_requests
               SET request_status = v_next_status,
                   first_reviewer_id = v_actor_id,
                   first_reviewed_at = pg_catalog.statement_timestamp(),
                   updated_at = pg_catalog.statement_timestamp()
             WHERE id = p_request_id;
        ELSE
            v_next_status := 'rejected';
            v_event_type := 'rejected';
            UPDATE private.discipleship_adult_verification_requests
               SET request_status = v_next_status,
                   first_reviewer_id = v_actor_id,
                   first_reviewed_at = pg_catalog.statement_timestamp(),
                   closed_at = pg_catalog.statement_timestamp(),
                   closed_by = v_actor_id,
                   updated_at = pg_catalog.statement_timestamp()
             WHERE id = p_request_id;
        END IF;
    ELSIF v_request.request_status = 'pending_second_review' THEN
        IF v_request.first_reviewer_id = v_actor_id THEN
            RAISE EXCEPTION 'A second, different Branch Admin must make the final decision.'
                USING ERRCODE = '42501';
        END IF;

        IF p_confirmed_adult THEN
            v_next_status := 'verified';
            v_event_type := 'verified';
            UPDATE private.discipleship_adult_verification_requests
               SET request_status = v_next_status,
                   second_reviewer_id = v_actor_id,
                   second_reviewed_at = pg_catalog.statement_timestamp(),
                   verified_at = pg_catalog.statement_timestamp(),
                   updated_at = pg_catalog.statement_timestamp()
             WHERE id = p_request_id;
        ELSE
            v_next_status := 'rejected';
            v_event_type := 'rejected';
            UPDATE private.discipleship_adult_verification_requests
               SET request_status = v_next_status,
                   second_reviewer_id = v_actor_id,
                   second_reviewed_at = pg_catalog.statement_timestamp(),
                   closed_at = pg_catalog.statement_timestamp(),
                   closed_by = v_actor_id,
                   updated_at = pg_catalog.statement_timestamp()
             WHERE id = p_request_id;
        END IF;
    ELSE
        RAISE EXCEPTION 'This adult verification request is no longer awaiting review.'
            USING ERRCODE = '55000';
    END IF;

    INSERT INTO private.discipleship_adult_verification_events (
        request_id, organization_id, church_id, subject_user_id,
        actor_user_id, event_type
    )
    VALUES (
        p_request_id, v_request.organization_id, v_request.church_id,
        v_request.subject_user_id, v_actor_id, v_event_type
    );

    RETURN pg_catalog.jsonb_build_object(
        'status', v_next_status,
        'request_id', p_request_id
    );
END;
$function$;

CREATE OR REPLACE FUNCTION public.revoke_my_discipleship_adult_verification(
    p_request_id uuid
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_request private.discipleship_adult_verification_requests%ROWTYPE;
BEGIN
    IF v_actor_id IS NULL OR p_request_id IS NULL THEN
        RAISE EXCEPTION 'Sign in to revoke an adult verification.'
            USING ERRCODE = '42501';
    END IF;

    SELECT verification.* INTO v_request
      FROM private.discipleship_adult_verification_requests AS verification
     WHERE verification.id = p_request_id
     FOR UPDATE;

    IF NOT FOUND OR v_request.request_status <> 'verified'
       OR NOT private.discipleship_user_is_branch_admin(
            v_actor_id, v_request.organization_id, v_request.church_id
       ) THEN
        RAISE EXCEPTION 'Only an active Branch Admin in the exact branch can revoke a verified adult eligibility record.'
            USING ERRCODE = '42501';
    END IF;

    UPDATE private.discipleship_adult_verification_requests
       SET request_status = 'revoked',
           closed_at = pg_catalog.statement_timestamp(),
           closed_by = v_actor_id,
           updated_at = pg_catalog.statement_timestamp()
     WHERE id = p_request_id;

    -- Revoking adult eligibility immediately closes every open mentorship
    -- involving the member. A later re-verification must never silently
    -- restore old mentor access; a new proposal and fresh learner consent
    -- are required.
    INSERT INTO private.discipleship_mentor_consent_events (
        organization_id, church_id, assignment_id, actor_user_id,
        consent_version, event_type, scopes, reason
    )
    SELECT assignment.organization_id,
           assignment.church_id,
           assignment.id,
           v_actor_id,
           1,
           'revoked',
           ARRAY[]::text[],
           'Adult eligibility verification was revoked; a new mentorship proposal and fresh consent are required.'
      FROM private.discipleship_mentor_assignments AS assignment
     WHERE assignment.organization_id = v_request.organization_id
       AND assignment.church_id = v_request.church_id
       AND (assignment.learner_user_id = v_request.subject_user_id
            OR assignment.mentor_user_id = v_request.subject_user_id)
       AND assignment.assignment_status = 'active'
       AND NOT EXISTS (
            SELECT 1
              FROM private.discipleship_mentor_consent_events AS prior_revocation
             WHERE prior_revocation.assignment_id = assignment.id
               AND prior_revocation.event_type = 'revoked'
       );

    UPDATE private.discipleship_mentor_assignments AS assignment
       SET assignment_status = 'revoked',
           closed_at = pg_catalog.statement_timestamp(),
           closed_by = v_actor_id,
           close_reason = 'Adult eligibility verification was revoked; a new proposal and fresh consent are required.',
           updated_at = pg_catalog.statement_timestamp()
     WHERE assignment.organization_id = v_request.organization_id
       AND assignment.church_id = v_request.church_id
       AND (assignment.learner_user_id = v_request.subject_user_id
            OR assignment.mentor_user_id = v_request.subject_user_id)
       AND assignment.assignment_status IN ('proposed', 'mentor_accepted', 'active');

    INSERT INTO private.discipleship_audit_events (
        organization_id, church_id, actor_user_id, target_user_id,
        action, details
    )
    SELECT v_request.organization_id,
           v_request.church_id,
           v_actor_id,
           v_request.subject_user_id,
           'mentor_assignment_ended',
           pg_catalog.jsonb_build_object(
               'assignment_id', assignment.id,
               'reason', 'Adult eligibility verification was revoked; a new proposal and fresh consent are required.'
           )
      FROM private.discipleship_mentor_assignments AS assignment
     WHERE assignment.organization_id = v_request.organization_id
       AND assignment.church_id = v_request.church_id
       AND assignment.closed_by = v_actor_id
       AND assignment.closed_at IS NOT NULL
       AND assignment.close_reason = 'Adult eligibility verification was revoked; a new proposal and fresh consent are required.';

    INSERT INTO private.discipleship_adult_verification_events (
        request_id, organization_id, church_id, subject_user_id,
        actor_user_id, event_type
    )
    VALUES (
        p_request_id, v_request.organization_id, v_request.church_id,
        v_request.subject_user_id, v_actor_id, 'revoked'
    );

    RETURN pg_catalog.jsonb_build_object(
        'status', 'revoked',
        'request_id', p_request_id
    );
END;
$function$;

-- Mentorship data is accessible only while both participants retain current
-- branch membership AND branch-specific verified-adult status.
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
               AND private.discipleship_user_is_verified_adult_member(
                    assignment.mentor_user_id,
                    assignment.organization_id,
                    assignment.church_id
               )
               AND private.discipleship_user_is_verified_adult_member(
                    assignment.learner_user_id,
                    assignment.organization_id,
                    assignment.church_id
               )
       );
$function$;

CREATE OR REPLACE FUNCTION private.enforce_discipleship_mentor_adult_eligibility()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
BEGIN
    IF NEW.assignment_status IN ('proposed', 'mentor_accepted', 'active') THEN
        PERFORM private.assert_discipleship_verified_adult_member(
            NEW.learner_user_id, NEW.organization_id, NEW.church_id
        );
        PERFORM private.assert_discipleship_verified_adult_member(
            NEW.mentor_user_id, NEW.organization_id, NEW.church_id
        );
    END IF;
    RETURN NEW;
END;
$function$;

CREATE OR REPLACE FUNCTION private.enforce_discipleship_assessment_adult_eligibility()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
BEGIN
    PERFORM private.assert_discipleship_verified_adult_member(
        NEW.learner_user_id, NEW.organization_id, NEW.church_id
    );
    RETURN NEW;
END;
$function$;

CREATE OR REPLACE FUNCTION private.enforce_discipleship_certificate_adult_eligibility()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
BEGIN
    IF NEW.certificate_status = 'issued' THEN
        PERFORM private.assert_discipleship_verified_adult_member(
            NEW.learner_user_id, NEW.organization_id, NEW.church_id
        );
    END IF;
    RETURN NEW;
END;
$function$;

ALTER FUNCTION private.enforce_discipleship_mentor_adult_eligibility() OWNER TO postgres;
ALTER FUNCTION private.enforce_discipleship_assessment_adult_eligibility() OWNER TO postgres;
ALTER FUNCTION private.enforce_discipleship_certificate_adult_eligibility() OWNER TO postgres;

REVOKE ALL ON FUNCTION private.enforce_discipleship_mentor_adult_eligibility()
    FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION private.enforce_discipleship_assessment_adult_eligibility()
    FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION private.enforce_discipleship_certificate_adult_eligibility()
    FROM PUBLIC, anon, authenticated, service_role;

CREATE TRIGGER discipleship_mentor_assignments_adult_eligibility
BEFORE INSERT OR UPDATE ON private.discipleship_mentor_assignments
FOR EACH ROW
EXECUTE FUNCTION private.enforce_discipleship_mentor_adult_eligibility();

CREATE TRIGGER discipleship_assessment_attempts_adult_eligibility
BEFORE INSERT OR UPDATE ON private.discipleship_assessment_attempts
FOR EACH ROW
EXECUTE FUNCTION private.enforce_discipleship_assessment_adult_eligibility();

CREATE TRIGGER discipleship_certificates_adult_eligibility
BEFORE INSERT OR UPDATE ON private.discipleship_certificates
FOR EACH ROW
EXECUTE FUNCTION private.enforce_discipleship_certificate_adult_eligibility();

-- Public RPC permissions remain narrow; no direct table access is granted.
ALTER FUNCTION public.request_my_discipleship_adult_verification(uuid) OWNER TO postgres;
ALTER FUNCTION public.get_my_discipleship_adult_verification_status(uuid) OWNER TO postgres;
ALTER FUNCTION public.list_my_discipleship_adult_verification_requests(uuid) OWNER TO postgres;
ALTER FUNCTION public.review_my_discipleship_adult_verification(uuid,boolean) OWNER TO postgres;
ALTER FUNCTION public.revoke_my_discipleship_adult_verification(uuid) OWNER TO postgres;

REVOKE ALL ON FUNCTION public.request_my_discipleship_adult_verification(uuid)
    FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.get_my_discipleship_adult_verification_status(uuid)
    FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.list_my_discipleship_adult_verification_requests(uuid)
    FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.review_my_discipleship_adult_verification(uuid,boolean)
    FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.revoke_my_discipleship_adult_verification(uuid)
    FROM PUBLIC, anon, service_role;

GRANT EXECUTE ON FUNCTION public.request_my_discipleship_adult_verification(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.get_my_discipleship_adult_verification_status(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.list_my_discipleship_adult_verification_requests(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.review_my_discipleship_adult_verification(uuid,boolean) TO authenticated;
GRANT EXECUTE ON FUNCTION public.revoke_my_discipleship_adult_verification(uuid) TO authenticated;

COMMIT;
