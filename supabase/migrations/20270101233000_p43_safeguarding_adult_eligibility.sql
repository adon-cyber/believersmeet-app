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
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_verification_id uuid;
BEGIN
    IF NOT private.discipleship_user_is_eligible_branch_member(
        p_user_id, p_organization_id, p_church_id
    ) THEN
        RAISE EXCEPTION 'This P4.3 feature is available only to current eligible members of the selected branch.'
            USING ERRCODE = '42501';
    END IF;

    -- Serialize feature writes against a concurrent adult-verification
    -- revocation. The verification row lock is held until the caller commits.
    SELECT verification.id
      INTO v_verification_id
      FROM private.discipleship_adult_verification_requests AS verification
     WHERE verification.subject_user_id = p_user_id
       AND verification.organization_id = p_organization_id
       AND verification.church_id = p_church_id
       AND verification.request_status = 'verified'
     ORDER BY verification.verified_at DESC, verification.id DESC
     LIMIT 1
     FOR SHARE;

    IF NOT FOUND THEN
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

    -- Serialize concurrent requests for this member/branch so the
    -- partial unique index remains a deterministic idempotency backstop.
    PERFORM pg_catalog.pg_advisory_xact_lock(
        pg_catalog.hashtext(
            v_organization_id::text || ':' || p_church_id::text || ':' || v_actor_id::text
        )::bigint
    );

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

    WITH closed_assignments AS (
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
           AND assignment.assignment_status IN ('proposed', 'mentor_accepted', 'active')
         RETURNING assignment.id, assignment.organization_id, assignment.church_id
    )
    INSERT INTO private.discipleship_audit_events (
        organization_id, church_id, actor_user_id, target_user_id,
        action, details
    )
    SELECT closed.organization_id,
           closed.church_id,
           v_actor_id,
           v_request.subject_user_id,
           'mentor_assignment_ended',
           pg_catalog.jsonb_build_object(
               'assignment_id', closed.id,
               'reason', 'Adult eligibility verification was revoked; a new proposal and fresh consent are required.'
           )
      FROM closed_assignments AS closed;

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


-- Re-guard P4.3 read RPCs as well as write triggers. A member without
-- current branch-specific adult verification must not browse mentorship
-- candidate lists or read assessment content/history or certificate eligibility.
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
       OR NOT private.discipleship_user_is_verified_adult_member(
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
       OR NOT private.discipleship_user_is_verified_adult_member(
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
       OR NOT private.discipleship_user_is_verified_adult_member(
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
       OR NOT private.discipleship_user_is_verified_adult_member(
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
       OR NOT private.discipleship_user_is_verified_adult_member(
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
       OR NOT private.discipleship_user_is_verified_adult_member(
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
       AND private.discipleship_user_is_verified_adult_member(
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
       AND private.discipleship_user_is_verified_adult_member(
            learner.id, v_publication.organization_id, v_publication.church_id
       )
     ORDER BY display_name, learner.id;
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
       OR NOT private.discipleship_user_is_verified_adult_member(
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

COMMIT;

            OR (answer.value->>'option_key') !~ '^[a-zA-Z0-9][a-zA-Z0-9._:-]{0,63}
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
       OR NOT private.discipleship_user_is_verified_adult_member(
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
       OR NOT private.discipleship_user_is_verified_adult_member(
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
       AND private.discipleship_user_is_verified_adult_member(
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
       AND private.discipleship_user_is_verified_adult_member(
            learner.id, v_publication.organization_id, v_publication.church_id
       )
     ORDER BY display_name, learner.id;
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
       OR NOT private.discipleship_user_is_verified_adult_member(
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

COMMIT;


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
       OR NOT private.discipleship_user_is_verified_adult_member(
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
       OR NOT private.discipleship_user_is_verified_adult_member(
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
       AND private.discipleship_user_is_verified_adult_member(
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
       AND private.discipleship_user_is_verified_adult_member(
            learner.id, v_publication.organization_id, v_publication.church_id
       )
     ORDER BY display_name, learner.id;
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
       OR NOT private.discipleship_user_is_verified_adult_member(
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

COMMIT;
