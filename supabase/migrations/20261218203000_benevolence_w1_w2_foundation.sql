-- Benevolence W1 + W2 forward-only foundation migration.
-- Prepared for review against the 18 December 2026 Staging source inventory.
-- This migration creates private records and authenticated, server-checked RPCs.
-- New intake remains disabled in every church configuration by default.
--
-- This file is intentionally not applied by this change. Apply only after
-- separate Staging authorization, backup/restore review and exact-Preview
-- browser acceptance. Do not apply to Production as part of this work.

CREATE SCHEMA IF NOT EXISTS private;

DO $migration_preflight$
DECLARE
    v_missing text[];
BEGIN
    IF pg_catalog.to_regclass('public.churches') IS NULL
       OR pg_catalog.to_regclass('public.profiles') IS NULL THEN
        RAISE EXCEPTION 'Benevolence requires the existing public churches and profiles tables';
    END IF;

    SELECT pg_catalog.array_agg(
               e.table_schema || '.' || e.table_name || '.' || e.column_name
               || ' (' || e.expected_udt || ')'
           )
      INTO v_missing
      FROM (
          VALUES
            ('public','churches','id','uuid'),
            ('public','churches','status','text'),
            ('public','profiles','id','uuid'),
            ('public','profiles','church_id','uuid'),
            ('public','profiles','status','text'),
            ('public','profiles','is_blocked','bool'),
            ('public','profiles','role','text'),
            ('public','profiles','display_name','text'),
            ('public','profiles','full_name','text')
      ) AS e(table_schema, table_name, column_name, expected_udt)
     WHERE NOT EXISTS (
         SELECT 1
           FROM information_schema.columns AS c
          WHERE c.table_schema = e.table_schema
            AND c.table_name = e.table_name
            AND c.column_name = e.column_name
            AND c.udt_name = e.expected_udt
     );

    IF v_missing IS NOT NULL THEN
        RAISE EXCEPTION 'Benevolence prerequisite columns are missing or have unexpected types: %',
            pg_catalog.array_to_string(v_missing, ', ');
    END IF;

    IF pg_catalog.to_regprocedure('auth.uid()') IS NULL THEN
        RAISE EXCEPTION 'Benevolence requires the Supabase auth.uid() function';
    END IF;

    IF pg_catalog.to_regrole('anon') IS NULL
       OR pg_catalog.to_regrole('authenticated') IS NULL
       OR pg_catalog.to_regrole('service_role') IS NULL THEN
        RAISE EXCEPTION 'Benevolence requires the Supabase anon, authenticated and service_role roles';
    END IF;

    IF pg_catalog.to_regclass('private.benevolence_cases') IS NOT NULL
       OR pg_catalog.to_regclass('private.benevolence_case_private_details') IS NOT NULL
       OR pg_catalog.to_regclass('private.benevolence_consent_snapshots') IS NOT NULL
       OR pg_catalog.to_regclass('private.benevolence_assignments') IS NOT NULL
       OR pg_catalog.to_regclass('private.benevolence_case_events') IS NOT NULL
       OR pg_catalog.to_regclass('private.benevolence_church_settings') IS NOT NULL
       OR pg_catalog.to_regclass('private.benevolence_staff_appointments') IS NOT NULL
       OR pg_catalog.to_regclass('private.benevolence_staff_appointment_events') IS NOT NULL
       OR pg_catalog.to_regclass('private.benevolence_assessments') IS NOT NULL
       OR pg_catalog.to_regclass('private.benevolence_information_requests') IS NOT NULL
       OR pg_catalog.to_regclass('private.benevolence_information_responses') IS NOT NULL THEN
        RAISE EXCEPTION 'Benevolence objects already exist; reconcile the existing schema before applying this migration';
    END IF;

    IF pg_catalog.to_regprocedure('private.benevolence_assert_case_scope()') IS NOT NULL
       OR pg_catalog.to_regprocedure('private.benevolence_assert_assignment_scope()') IS NOT NULL
       OR pg_catalog.to_regprocedure('private.benevolence_reject_immutable_change()') IS NOT NULL
       OR pg_catalog.to_regprocedure('private.benevolence_require_active_actor(uuid)') IS NOT NULL
       OR pg_catalog.to_regprocedure('private.benevolence_actor_has_appointment(uuid,text)') IS NOT NULL
       OR pg_catalog.to_regprocedure('private.benevolence_require_case_assignment(uuid,text)') IS NOT NULL THEN
        RAISE EXCEPTION 'Benevolence helper functions already exist; reconcile before applying this migration';
    END IF;

    IF pg_catalog.to_regprocedure('public.benevolence_get_my_access()') IS NOT NULL
       OR pg_catalog.to_regprocedure('public.benevolence_submit_request(text,text,text,boolean)') IS NOT NULL
       OR pg_catalog.to_regprocedure('public.benevolence_admin_grant_appointment(uuid,text,text)') IS NOT NULL THEN
        RAISE EXCEPTION 'Benevolence RPCs already exist; reconcile before applying this migration';
    END IF;
END;
$migration_preflight$;

CREATE SCHEMA IF NOT EXISTS private;

-- Queue-safe case index. No financial amount, fund, payee, payment reference,
-- private narrative or attachment URL is stored in this projection.
CREATE TABLE private.benevolence_cases (
    id uuid PRIMARY KEY DEFAULT pg_catalog.gen_random_uuid(),
    church_id uuid NOT NULL
        REFERENCES public.churches(id) ON DELETE RESTRICT,
    requester_profile_id uuid
        REFERENCES public.profiles(id) ON DELETE SET NULL,
    category_code text NOT NULL,
    status text NOT NULL DEFAULT 'submitted',
    submitted_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp(),
    created_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp(),
    updated_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp(),

    CONSTRAINT benevolence_cases_church_id_id_uk UNIQUE (church_id, id),
    CONSTRAINT benevolence_cases_category_code_chk
        CHECK (category_code ~ '^[a-z][a-z0-9_]{1,63}$'),
    CONSTRAINT benevolence_cases_status_chk
        CHECK (status IN (
            'submitted', 'triage', 'assessment', 'awaiting_decision',
            'approved', 'declined', 'more_information', 'fulfilment',
            'closed', 'withdrawn'
        ))
);

-- Sensitive explanation is physically separated from the case/queue projection.
-- The 5,000-character ceiling is a test-candidate safety limit, not approved
-- intake wording or a final product policy.
CREATE TABLE private.benevolence_case_private_details (
    church_id uuid NOT NULL,
    case_id uuid NOT NULL,
    request_summary text NOT NULL,
    created_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp(),
    updated_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp(),

    CONSTRAINT benevolence_case_private_details_pk PRIMARY KEY (church_id, case_id),
    CONSTRAINT benevolence_case_private_details_case_fk
        FOREIGN KEY (church_id, case_id)
        REFERENCES private.benevolence_cases(church_id, id)
        ON DELETE RESTRICT,
    CONSTRAINT benevolence_case_private_details_summary_chk
        CHECK (pg_catalog.length(pg_catalog.btrim(request_summary)) BETWEEN 1 AND 5000)
);

-- Immutable notice/consent evidence. Actual notice text, version, purpose and
-- retention semantics must be approved before any real case is collected.
CREATE TABLE private.benevolence_consent_snapshots (
    id uuid PRIMARY KEY DEFAULT pg_catalog.gen_random_uuid(),
    church_id uuid NOT NULL,
    case_id uuid NOT NULL,
    notice_code text NOT NULL,
    notice_version text NOT NULL,
    notice_text_snapshot text NOT NULL,
    purpose_code text NOT NULL,
    accepted_by_profile_id uuid
        REFERENCES public.profiles(id) ON DELETE SET NULL,
    accepted_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp(),

    CONSTRAINT benevolence_consent_snapshots_case_fk
        FOREIGN KEY (church_id, case_id)
        REFERENCES private.benevolence_cases(church_id, id)
        ON DELETE RESTRICT,
    CONSTRAINT benevolence_consent_snapshots_notice_code_chk
        CHECK (notice_code ~ '^[a-z][a-z0-9_]{1,63}$'),
    CONSTRAINT benevolence_consent_snapshots_version_chk
        CHECK (pg_catalog.length(pg_catalog.btrim(notice_version)) BETWEEN 1 AND 64),
    CONSTRAINT benevolence_consent_snapshots_text_chk
        CHECK (pg_catalog.length(pg_catalog.btrim(notice_text_snapshot)) > 0),
    CONSTRAINT benevolence_consent_snapshots_purpose_chk
        CHECK (purpose_code ~ '^[a-z][a-z0-9_]{1,63}$'),
    CONSTRAINT benevolence_consent_snapshots_case_version_uk
        UNIQUE (church_id, case_id, notice_code, notice_version)
);

-- Assignment history. An assignment is not an authorization grant by itself:
-- every future read/write RPC must re-check current church, membership,
-- active/block status, role capability and assignment on every request.
CREATE TABLE private.benevolence_assignments (
    id uuid PRIMARY KEY DEFAULT pg_catalog.gen_random_uuid(),
    church_id uuid NOT NULL,
    case_id uuid NOT NULL,
    assignee_profile_id uuid
        REFERENCES public.profiles(id) ON DELETE SET NULL,
    assigned_by_profile_id uuid
        REFERENCES public.profiles(id) ON DELETE SET NULL,
    assignment_status text NOT NULL DEFAULT 'active',
    assigned_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp(),
    revoked_at timestamptz,
    revoked_by_profile_id uuid
        REFERENCES public.profiles(id) ON DELETE SET NULL,
    revocation_reason_code text,

    CONSTRAINT benevolence_assignments_case_fk
        FOREIGN KEY (church_id, case_id)
        REFERENCES private.benevolence_cases(church_id, id)
        ON DELETE RESTRICT,
    CONSTRAINT benevolence_assignments_status_chk
        CHECK (assignment_status IN ('active', 'revoked', 'completed')),
    CONSTRAINT benevolence_assignments_revocation_chk
        CHECK (
            (
                assignment_status = 'revoked'
                AND revoked_at IS NOT NULL
                AND revocation_reason_code IS NOT NULL
                AND revocation_reason_code ~ '^[a-z][a-z0-9_]{1,63}$'
            )
            OR
            (
                assignment_status <> 'revoked'
                AND revoked_at IS NULL
                AND revocation_reason_code IS NULL
                AND revoked_by_profile_id IS NULL
            )
        )
);

CREATE UNIQUE INDEX benevolence_assignments_active_assignee_uk
    ON private.benevolence_assignments (church_id, case_id, assignee_profile_id)
    WHERE assignment_status = 'active'
      AND assignee_profile_id IS NOT NULL;

-- Metadata-only lifecycle evidence. Never store case narrative, documents,
-- financial account data, or sensitive personal data in event records.
CREATE TABLE private.benevolence_case_events (
    id uuid PRIMARY KEY DEFAULT pg_catalog.gen_random_uuid(),
    church_id uuid NOT NULL,
    case_id uuid NOT NULL,
    actor_profile_id uuid
        REFERENCES public.profiles(id) ON DELETE SET NULL,
    event_code text NOT NULL,
    reason_code text,
    correlation_id uuid NOT NULL DEFAULT pg_catalog.gen_random_uuid(),
    occurred_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp(),

    CONSTRAINT benevolence_case_events_case_fk
        FOREIGN KEY (church_id, case_id)
        REFERENCES private.benevolence_cases(church_id, id)
        ON DELETE RESTRICT,
    CONSTRAINT benevolence_case_events_code_chk
        CHECK (event_code IN (
            'case_created', 'case_submitted', 'assignment_created',
            'assignment_revoked', 'case_withdrawn', 'case_closed',
            'case_anonymized'
        )),
    CONSTRAINT benevolence_case_events_reason_chk
        CHECK (
            reason_code IS NULL
            OR reason_code ~ '^[a-z][a-z0-9_]{1,63}$'
        )
);

CREATE INDEX benevolence_cases_church_status_idx
    ON private.benevolence_cases (church_id, status, submitted_at DESC);
CREATE INDEX benevolence_cases_requester_idx
    ON private.benevolence_cases (requester_profile_id, submitted_at DESC)
    WHERE requester_profile_id IS NOT NULL;
CREATE INDEX benevolence_assignments_assignee_idx
    ON private.benevolence_assignments (assignee_profile_id, assignment_status, assigned_at DESC)
    WHERE assignee_profile_id IS NOT NULL;
CREATE INDEX benevolence_case_events_church_time_idx
    ON private.benevolence_case_events (church_id, occurred_at DESC);

-- Server-owned trigger check: a newly linked requester must be active,
-- unblocked and a member of the same approved church. A NULL requester is
-- allowed only for later anonymization of an existing record.
CREATE FUNCTION private.benevolence_assert_case_scope()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_profile_church_id uuid;
    v_profile_status text;
    v_profile_blocked boolean;
    v_church_status text;
BEGIN
    IF TG_OP = 'UPDATE'
       AND OLD.church_id IS DISTINCT FROM NEW.church_id THEN
        RAISE EXCEPTION 'A Benevolence case cannot be transferred between churches'
            USING ERRCODE = '42501';
    END IF;

    IF NEW.requester_profile_id IS NULL THEN
        IF TG_OP = 'INSERT' THEN
            RAISE EXCEPTION 'A requester profile is required when a Benevolence case is created'
                USING ERRCODE = '42501';
        END IF;
        RETURN NEW;
    END IF;

    SELECT p.church_id, p.status, COALESCE(p.is_blocked, false)
      INTO v_profile_church_id, v_profile_status, v_profile_blocked
      FROM public.profiles AS p
     WHERE p.id = NEW.requester_profile_id;

    IF NOT FOUND
       OR v_profile_church_id IS DISTINCT FROM NEW.church_id
       OR v_profile_status IS DISTINCT FROM 'active'
       OR v_profile_blocked IS TRUE THEN
        RAISE EXCEPTION 'Requester must be active, unblocked and belong to the case church'
            USING ERRCODE = '42501';
    END IF;

    SELECT c.status INTO v_church_status
      FROM public.churches AS c
     WHERE c.id = NEW.church_id;

    IF v_church_status IS DISTINCT FROM 'approved' THEN
        RAISE EXCEPTION 'Benevolence cases require an approved church'
            USING ERRCODE = '42501';
    END IF;

    RETURN NEW;
END;
$function$;

-- Server-owned trigger check: the assignee and assigning actor must both be
-- active, unblocked members of the case's approved church. This does not grant
-- either person a Benevolence capability; that remains a future RPC check.
CREATE FUNCTION private.benevolence_assert_assignment_scope()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_church_status text;
BEGIN
    IF TG_OP = 'UPDATE'
       AND (NEW.church_id IS DISTINCT FROM OLD.church_id
            OR NEW.case_id IS DISTINCT FROM OLD.case_id) THEN
        RAISE EXCEPTION 'An assignment target is immutable; create a new assignment record'
            USING ERRCODE = '42501';
    END IF;

    SELECT c.status INTO v_church_status
      FROM public.churches AS c
     WHERE c.id = NEW.church_id;

    IF v_church_status IS DISTINCT FROM 'approved' THEN
        RAISE EXCEPTION 'Assignments require an approved church'
            USING ERRCODE = '42501';
    END IF;

    IF TG_OP = 'INSERT'
       OR NEW.assignee_profile_id IS DISTINCT FROM OLD.assignee_profile_id THEN
        IF (TG_OP = 'INSERT' AND NEW.assignee_profile_id IS NULL)
           OR (NEW.assignee_profile_id IS NOT NULL AND NOT EXISTS (
                SELECT 1 FROM public.profiles AS p
                 WHERE p.id = NEW.assignee_profile_id
                   AND p.church_id = NEW.church_id
                   AND p.status = 'active'
                   AND COALESCE(p.is_blocked, false) IS FALSE
           )) THEN
            RAISE EXCEPTION 'Assignee must be active, unblocked and belong to the case church'
                USING ERRCODE = '42501';
        END IF;
    END IF;

    IF TG_OP = 'INSERT'
       OR NEW.assigned_by_profile_id IS DISTINCT FROM OLD.assigned_by_profile_id THEN
        IF (TG_OP = 'INSERT' AND NEW.assigned_by_profile_id IS NULL)
           OR (NEW.assigned_by_profile_id IS NOT NULL AND NOT EXISTS (
                SELECT 1 FROM public.profiles AS p
                 WHERE p.id = NEW.assigned_by_profile_id
                   AND p.church_id = NEW.church_id
                   AND p.status = 'active'
                   AND COALESCE(p.is_blocked, false) IS FALSE
           )) THEN
            RAISE EXCEPTION 'Assigning actor must be active, unblocked and belong to the case church'
                USING ERRCODE = '42501';
        END IF;
    END IF;

    RETURN NEW;
END;
$function$;

CREATE FUNCTION private.benevolence_reject_immutable_change()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = ''
AS $function$
BEGIN
    -- Branch on the trigger table before touching table-specific fields.
    -- OLD/NEW are records whose fields differ by table; combining the table
    -- discriminator and a field reference in one boolean expression can let
    -- SQL expression evaluation inspect a field absent from that record.
    IF TG_OP = 'UPDATE' THEN
        IF TG_TABLE_NAME = 'benevolence_consent_snapshots' THEN
            IF OLD.accepted_by_profile_id IS NOT NULL
               AND NEW.accepted_by_profile_id IS NULL
               AND (pg_catalog.to_jsonb(NEW) - 'accepted_by_profile_id') =
                   (pg_catalog.to_jsonb(OLD) - 'accepted_by_profile_id') THEN
                RETURN NEW;
            END IF;
        ELSIF TG_TABLE_NAME = 'benevolence_case_events' THEN
            IF OLD.actor_profile_id IS NOT NULL
               AND NEW.actor_profile_id IS NULL
               AND (pg_catalog.to_jsonb(NEW) - 'actor_profile_id') =
                   (pg_catalog.to_jsonb(OLD) - 'actor_profile_id') THEN
                RETURN NEW;
            END IF;
        END IF;
    END IF;

    RAISE EXCEPTION 'Benevolence consent and event evidence is append-only except identity anonymization'
        USING ERRCODE = '42501';
END;
$function$;

CREATE TRIGGER benevolence_cases_scope_guard
    BEFORE INSERT OR UPDATE OF church_id, requester_profile_id
    ON private.benevolence_cases
    FOR EACH ROW
    EXECUTE FUNCTION private.benevolence_assert_case_scope();

CREATE TRIGGER benevolence_assignments_scope_guard
    BEFORE INSERT OR UPDATE OF church_id, case_id, assignee_profile_id, assigned_by_profile_id
    ON private.benevolence_assignments
    FOR EACH ROW
    EXECUTE FUNCTION private.benevolence_assert_assignment_scope();

CREATE TRIGGER benevolence_consent_snapshots_immutable
    BEFORE UPDATE OR DELETE ON private.benevolence_consent_snapshots
    FOR EACH ROW
    EXECUTE FUNCTION private.benevolence_reject_immutable_change();

CREATE TRIGGER benevolence_case_events_immutable
    BEFORE UPDATE OR DELETE ON private.benevolence_case_events
    FOR EACH ROW
    EXECUTE FUNCTION private.benevolence_reject_immutable_change();

ALTER TABLE private.benevolence_cases ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.benevolence_cases FORCE ROW LEVEL SECURITY;
ALTER TABLE private.benevolence_case_private_details ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.benevolence_case_private_details FORCE ROW LEVEL SECURITY;
ALTER TABLE private.benevolence_consent_snapshots ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.benevolence_consent_snapshots FORCE ROW LEVEL SECURITY;
ALTER TABLE private.benevolence_assignments ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.benevolence_assignments FORCE ROW LEVEL SECURITY;
ALTER TABLE private.benevolence_case_events ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.benevolence_case_events FORCE ROW LEVEL SECURITY;

-- No browser role, service role or PUBLIC principal receives direct table
-- privileges or trigger-function execution. This is intentionally a closed schema
-- candidate; no policies or client-facing RPCs are installed in W1.
REVOKE ALL ON TABLE
    private.benevolence_cases,
    private.benevolence_case_private_details,
    private.benevolence_consent_snapshots,
    private.benevolence_assignments,
    private.benevolence_case_events
FROM PUBLIC, anon, authenticated, service_role;

ALTER FUNCTION private.benevolence_assert_case_scope() OWNER TO postgres;
ALTER FUNCTION private.benevolence_assert_assignment_scope() OWNER TO postgres;
ALTER FUNCTION private.benevolence_reject_immutable_change() OWNER TO postgres;

REVOKE ALL ON FUNCTION private.benevolence_assert_case_scope()
    FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION private.benevolence_assert_assignment_scope()
    FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION private.benevolence_reject_immutable_change()
    FROM PUBLIC, anon, authenticated, service_role;

COMMENT ON TABLE private.benevolence_cases IS
    'Benevolence case index only. Sensitive explanation, consent evidence and lifecycle events are stored in separate private tables.';
COMMENT ON TABLE private.benevolence_case_private_details IS
    'Highly restricted private case details. Not a queue, finance, report, notification or AI projection.';
COMMENT ON TABLE private.benevolence_consent_snapshots IS
    'Immutable consent evidence. No real intake may occur until notice wording, purpose and retention policy are approved.';
COMMENT ON TABLE private.benevolence_assignments IS
    'Assignment history only. An assignment does not itself grant a role or capability; future RPCs must re-check authorization.';
COMMENT ON TABLE private.benevolence_case_events IS
    'Append-only metadata-only lifecycle audit. Never store narratives, attachment content or financial credentials.';


-- Do not force members to enter a narrative. Keep the W1 candidate's size
-- ceiling as a defensive bound only; the actual UI copy asks for brief,
-- purpose-limited information and warns against sensitive records.
ALTER TABLE private.benevolence_case_private_details
    ALTER COLUMN request_summary DROP NOT NULL;
ALTER TABLE private.benevolence_case_private_details
    DROP CONSTRAINT benevolence_case_private_details_summary_chk;
ALTER TABLE private.benevolence_case_private_details
    ADD CONSTRAINT benevolence_case_private_details_summary_chk
    CHECK (
        request_summary IS NULL
        OR pg_catalog.length(pg_catalog.btrim(request_summary)) BETWEEN 1 AND 1200
    );

-- Configuration must be explicitly populated by a later, separately reviewed
-- server-side process. No W2 browser RPC can insert or modify these controls.
-- Missing settings, missing local legal/controller approvals, a missing
-- retention schedule, stale retention heartbeat or disabled intake all fail closed.
CREATE TABLE private.benevolence_church_settings (
    church_id uuid PRIMARY KEY
        REFERENCES public.churches(id) ON DELETE RESTRICT,
    intake_enabled boolean NOT NULL DEFAULT false,
    feature_policy_approved_at timestamptz,
    local_legal_reviewed_at timestamptz,
    church_controller_approved_at timestamptz,
    notice_code text,
    notice_version text,
    notice_text_snapshot text,
    purpose_code text,
    retention_policy_version text,
    retention_policy_approved_at timestamptz,
    retention_worker_heartbeat_at timestamptz,
    updated_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp(),
    CONSTRAINT benevolence_church_settings_notice_code_chk
        CHECK (notice_code IS NULL OR notice_code ~ '^[a-z][a-z0-9_]{1,63}$'),
    CONSTRAINT benevolence_church_settings_notice_version_chk
        CHECK (notice_version IS NULL OR pg_catalog.length(pg_catalog.btrim(notice_version)) BETWEEN 1 AND 64),
    CONSTRAINT benevolence_church_settings_notice_text_chk
        CHECK (notice_text_snapshot IS NULL OR pg_catalog.length(pg_catalog.btrim(notice_text_snapshot)) BETWEEN 1 AND 12000),
    CONSTRAINT benevolence_church_settings_purpose_chk
        CHECK (purpose_code IS NULL OR purpose_code ~ '^[a-z][a-z0-9_]{1,63}$'),
    CONSTRAINT benevolence_church_settings_retention_version_chk
        CHECK (retention_policy_version IS NULL OR pg_catalog.length(pg_catalog.btrim(retention_policy_version)) BETWEEN 1 AND 64)
);

-- A separate capability appointment model. These appointments never alter
-- profiles.role and do not reuse Accounting/Finance assignments.
CREATE TABLE private.benevolence_staff_appointments (
    id uuid PRIMARY KEY DEFAULT pg_catalog.gen_random_uuid(),
    church_id uuid NOT NULL REFERENCES public.churches(id) ON DELETE RESTRICT,
    profile_id uuid REFERENCES public.profiles(id) ON DELETE SET NULL,
    capability_code text NOT NULL,
    appointment_status text NOT NULL DEFAULT 'active',
    granted_by_profile_id uuid REFERENCES public.profiles(id) ON DELETE SET NULL,
    grant_reason_code text NOT NULL,
    granted_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp(),
    revoked_by_profile_id uuid REFERENCES public.profiles(id) ON DELETE SET NULL,
    revoked_at timestamptz,
    revocation_reason_code text,
    CONSTRAINT benevolence_staff_appointments_capability_chk
        CHECK (capability_code IN ('coordinator', 'assessor')),
    CONSTRAINT benevolence_staff_appointments_status_chk
        CHECK (appointment_status IN ('active', 'revoked')),
    CONSTRAINT benevolence_staff_appointments_grant_reason_chk
        CHECK (grant_reason_code ~ '^[a-z][a-z0-9_]{1,63}$'),
    CONSTRAINT benevolence_staff_appointments_revocation_chk
        CHECK (
            (appointment_status = 'active'
                AND revoked_by_profile_id IS NULL
                AND revoked_at IS NULL
                AND revocation_reason_code IS NULL)
            OR
            (appointment_status = 'revoked'
                AND revoked_by_profile_id IS NOT NULL
                AND revoked_at IS NOT NULL
                AND revocation_reason_code ~ '^[a-z][a-z0-9_]{1,63}$')
        )
);

CREATE UNIQUE INDEX benevolence_staff_appointments_active_uk
    ON private.benevolence_staff_appointments(church_id, profile_id, capability_code)
    WHERE appointment_status = 'active' AND profile_id IS NOT NULL;

CREATE TABLE private.benevolence_staff_appointment_events (
    id uuid PRIMARY KEY DEFAULT pg_catalog.gen_random_uuid(),
    church_id uuid NOT NULL REFERENCES public.churches(id) ON DELETE RESTRICT,
    appointment_id uuid NOT NULL
        REFERENCES private.benevolence_staff_appointments(id) ON DELETE RESTRICT,
    target_profile_id uuid REFERENCES public.profiles(id) ON DELETE SET NULL,
    actor_profile_id uuid REFERENCES public.profiles(id) ON DELETE SET NULL,
    capability_code text NOT NULL,
    event_code text NOT NULL,
    reason_code text NOT NULL,
    occurred_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp(),
    CONSTRAINT benevolence_staff_appointment_events_capability_chk
        CHECK (capability_code IN ('coordinator', 'assessor')),
    CONSTRAINT benevolence_staff_appointment_events_event_chk
        CHECK (event_code IN ('appointment_granted', 'appointment_revoked')),
    CONSTRAINT benevolence_staff_appointment_events_reason_chk
        CHECK (reason_code ~ '^[a-z][a-z0-9_]{1,63}$')
);

-- Every assessment is a non-binding structured recommendation for later review.
-- No money, funding, approval, decision or payout fields exist in W2.
ALTER TABLE private.benevolence_assignments
    ADD CONSTRAINT benevolence_assignments_church_id_id_case_id_uk
    UNIQUE (church_id, id, case_id);

CREATE TABLE private.benevolence_assessments (
    id uuid PRIMARY KEY DEFAULT pg_catalog.gen_random_uuid(),
    church_id uuid NOT NULL,
    case_id uuid NOT NULL,
    assignment_id uuid NOT NULL,
    assessor_profile_id uuid REFERENCES public.profiles(id) ON DELETE SET NULL,
    identity_check_code text NOT NULL,
    need_check_code text NOT NULL,
    urgency_code text NOT NULL,
    assessment_outcome_code text NOT NULL,
    existing_support_code text NOT NULL,
    submitted_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp(),
    CONSTRAINT benevolence_assessments_assignment_fk
        FOREIGN KEY (church_id, assignment_id, case_id)
        REFERENCES private.benevolence_assignments(church_id, id, case_id)
        ON DELETE RESTRICT,
    CONSTRAINT benevolence_assessments_identity_chk
        CHECK (identity_check_code IN ('confirmed', 'needs_review')),
    CONSTRAINT benevolence_assessments_need_chk
        CHECK (need_check_code IN ('confirmed', 'not_confirmed', 'unclear')),
    CONSTRAINT benevolence_assessments_urgency_chk
        CHECK (urgency_code IN ('routine', 'time_sensitive', 'urgent')),
    CONSTRAINT benevolence_assessments_outcome_chk
        CHECK (assessment_outcome_code IN ('supports_review', 'does_not_support_review')),
    CONSTRAINT benevolence_assessments_support_chk
        CHECK (existing_support_code IN ('not_checked', 'none_identified', 'other_support_available', 'follow_up_needed')),
    CONSTRAINT benevolence_assessments_assignment_uk UNIQUE (church_id, assignment_id)
);

-- A neutral, code-based request avoids staff free-text messages in W2.
CREATE TABLE private.benevolence_information_requests (
    id uuid PRIMARY KEY DEFAULT pg_catalog.gen_random_uuid(),
    church_id uuid NOT NULL,
    case_id uuid NOT NULL,
    assignment_id uuid NOT NULL,
    requested_by_profile_id uuid REFERENCES public.profiles(id) ON DELETE SET NULL,
    request_code text NOT NULL,
    request_status text NOT NULL DEFAULT 'open',
    created_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp(),
    responded_at timestamptz,
    CONSTRAINT benevolence_information_requests_assignment_fk
        FOREIGN KEY (church_id, assignment_id, case_id)
        REFERENCES private.benevolence_assignments(church_id, id, case_id)
        ON DELETE RESTRICT,
    CONSTRAINT benevolence_information_requests_code_chk
        CHECK (request_code IN (
            'clarify_assistance_need',
            'confirm_request_category',
            'confirm_timing',
            'confirm_contact_preference',
            'clarify_existing_support'
        )),
    CONSTRAINT benevolence_information_requests_status_chk
        CHECK (
            (request_status = 'open' AND responded_at IS NULL)
            OR (request_status = 'responded' AND responded_at IS NOT NULL)
        )
);

CREATE UNIQUE INDEX benevolence_information_requests_one_open_uk
    ON private.benevolence_information_requests(church_id, case_id)
    WHERE request_status = 'open';

CREATE TABLE private.benevolence_information_responses (
    id uuid PRIMARY KEY DEFAULT pg_catalog.gen_random_uuid(),
    church_id uuid NOT NULL,
    case_id uuid NOT NULL,
    information_request_id uuid NOT NULL
        REFERENCES private.benevolence_information_requests(id) ON DELETE RESTRICT,
    responder_profile_id uuid REFERENCES public.profiles(id) ON DELETE SET NULL,
    response_summary text NOT NULL,
    created_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp(),
    CONSTRAINT benevolence_information_responses_summary_chk
        CHECK (pg_catalog.length(pg_catalog.btrim(response_summary)) BETWEEN 1 AND 1200),
    CONSTRAINT benevolence_information_responses_request_uk UNIQUE (information_request_id)
);

CREATE INDEX benevolence_staff_appointments_profile_idx
    ON private.benevolence_staff_appointments(profile_id, church_id, capability_code)
    WHERE appointment_status = 'active' AND profile_id IS NOT NULL;
CREATE INDEX benevolence_assessments_case_idx
    ON private.benevolence_assessments(church_id, case_id, submitted_at DESC);
CREATE INDEX benevolence_information_requests_case_idx
    ON private.benevolence_information_requests(church_id, case_id, created_at DESC);

-- Composite unique keys and foreign keys prevent cross-church/case links even
-- if a future trusted server-side writer is introduced.
ALTER TABLE private.benevolence_staff_appointments
    ADD CONSTRAINT benevolence_staff_appointments_church_id_id_uk
    UNIQUE (church_id, id);
ALTER TABLE private.benevolence_staff_appointment_events
    ADD CONSTRAINT benevolence_staff_appointment_events_appointment_fk
    FOREIGN KEY (church_id, appointment_id)
    REFERENCES private.benevolence_staff_appointments(church_id, id)
    ON DELETE RESTRICT;
ALTER TABLE private.benevolence_information_requests
    ADD CONSTRAINT benevolence_information_requests_church_case_id_uk
    UNIQUE (church_id, case_id, id);
ALTER TABLE private.benevolence_information_responses
    ADD CONSTRAINT benevolence_information_responses_request_fk
    FOREIGN KEY (church_id, case_id, information_request_id)
    REFERENCES private.benevolence_information_requests(church_id, case_id, id)
    ON DELETE RESTRICT;

-- Expand only the metadata event vocabulary; narratives and response text are
-- never copied into this append-only event stream.
ALTER TABLE private.benevolence_case_events
    DROP CONSTRAINT benevolence_case_events_code_chk;
ALTER TABLE private.benevolence_case_events
    ADD CONSTRAINT benevolence_case_events_code_chk
    CHECK (event_code IN (
        'case_created', 'case_submitted', 'assignment_created',
        'assignment_revoked', 'case_withdrawn', 'case_closed',
        'case_anonymized', 'assessment_submitted',
        'information_requested', 'information_responded'
    ));

-- Internal authorization predicates. They always derive identity from auth.uid()
-- and current profiles/church state, never from caller-supplied church or role IDs.
CREATE FUNCTION private.benevolence_require_active_actor(p_church_id uuid)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
BEGIN
    IF v_actor_id IS NULL OR p_church_id IS NULL THEN
        RAISE EXCEPTION 'Authentication and church scope are required' USING ERRCODE = '42501';
    END IF;

    PERFORM 1
      FROM public.profiles AS p
      JOIN public.churches AS c ON c.id = p.church_id
     WHERE p.id = v_actor_id
       AND p.church_id = p_church_id
       AND p.status = 'active'
       AND COALESCE(p.is_blocked, false) IS FALSE
       AND c.status = 'approved'
     FOR SHARE OF p, c;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'An active, unblocked member of the approved church is required'
            USING ERRCODE = '42501';
    END IF;
    RETURN v_actor_id;
END;
$function$;

CREATE FUNCTION private.benevolence_actor_has_appointment(
    p_church_id uuid,
    p_capability_code text
)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
    SELECT EXISTS (
        SELECT 1
          FROM public.profiles AS p
          JOIN public.churches AS c ON c.id = p.church_id
          JOIN private.benevolence_staff_appointments AS a
            ON a.church_id = p.church_id
           AND a.profile_id = p.id
           AND a.capability_code = p_capability_code
           AND a.appointment_status = 'active'
         WHERE p.id = auth.uid()
           AND p.church_id = p_church_id
           AND p.status = 'active'
           AND COALESCE(p.is_blocked, false) IS FALSE
           AND c.status = 'approved'
    );
$function$;

CREATE FUNCTION private.benevolence_require_case_assignment(
    p_case_id uuid,
    p_capability_code text
)
RETURNS TABLE(church_id uuid, actor_profile_id uuid, assignment_id uuid)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_church_id uuid;
    v_assignment_id uuid;
BEGIN
    IF v_actor_id IS NULL OR p_case_id IS NULL THEN
        RAISE EXCEPTION 'Authentication and case are required' USING ERRCODE = '42501';
    END IF;

    SELECT c.church_id
      INTO v_church_id
      FROM private.benevolence_cases AS c
     WHERE c.id = p_case_id
       AND c.requester_profile_id IS DISTINCT FROM v_actor_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'A requester cannot access their own case as an assessor' USING ERRCODE = '42501';
    END IF;

    PERFORM private.benevolence_require_active_actor(v_church_id);

    IF NOT private.benevolence_actor_has_appointment(v_church_id, p_capability_code) THEN
        RAISE EXCEPTION 'The required active Benevolence appointment is not present'
            USING ERRCODE = '42501';
    END IF;

    SELECT a.id
      INTO v_assignment_id
      FROM private.benevolence_assignments AS a
     WHERE a.church_id = v_church_id
       AND a.case_id = p_case_id
       AND a.assignee_profile_id = v_actor_id
       AND a.assignment_status = 'active'
     ORDER BY a.assigned_at DESC
     LIMIT 1;

    IF v_assignment_id IS NULL THEN
        RAISE EXCEPTION 'An active case assignment is required' USING ERRCODE = '42501';
    END IF;

    RETURN QUERY SELECT v_church_id, v_actor_id, v_assignment_id;
END;
$function$;

-- Only an active Church Admin in the approved church may appoint/revoke workers.
-- The current Staging permission system has no Benevolence capability catalogue;
-- this narrow appointment model does not modify profiles.role or Finance roles.
CREATE FUNCTION public.benevolence_admin_grant_appointment(
    p_profile_id uuid,
    p_capability_code text,
    p_reason_code text
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_church_id uuid;
    v_appointment_id uuid;
BEGIN
    IF v_actor_id IS NULL OR p_profile_id IS NULL THEN
        RAISE EXCEPTION 'Authentication and target member are required' USING ERRCODE = '42501';
    END IF;
    IF p_capability_code NOT IN ('coordinator', 'assessor')
       OR p_reason_code IS NULL
       OR p_reason_code !~ '^[a-z][a-z0-9_]{1,63}$' THEN
        RAISE EXCEPTION 'A valid capability and reason code are required' USING ERRCODE = '22023';
    END IF;

    SELECT p.church_id INTO v_church_id
      FROM public.profiles AS p
      JOIN public.churches AS c ON c.id = p.church_id
     WHERE p.id = v_actor_id
       AND p.role = 'church_admin'
       AND p.status = 'active'
       AND COALESCE(p.is_blocked, false) IS FALSE
       AND c.status = 'approved'
     FOR SHARE OF p, c;

    IF v_church_id IS NULL THEN
        RAISE EXCEPTION 'An active Church Admin of an approved church is required'
            USING ERRCODE = '42501';
    END IF;

    PERFORM private.benevolence_require_active_actor(v_church_id);

    PERFORM 1 FROM public.profiles AS target
     WHERE target.id = p_profile_id
       AND target.church_id = v_church_id
       AND target.status = 'active'
       AND COALESCE(target.is_blocked, false) IS FALSE
     FOR SHARE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'The appointee must be active and belong to this approved church'
            USING ERRCODE = '42501';
    END IF;

    INSERT INTO private.benevolence_staff_appointments (
        church_id, profile_id, capability_code, granted_by_profile_id, grant_reason_code
    ) VALUES (
        v_church_id, p_profile_id, p_capability_code, v_actor_id, p_reason_code
    )
    RETURNING id INTO v_appointment_id;

    INSERT INTO private.benevolence_staff_appointment_events (
        church_id, appointment_id, target_profile_id, actor_profile_id,
        capability_code, event_code, reason_code
    ) VALUES (
        v_church_id, v_appointment_id, p_profile_id, v_actor_id,
        p_capability_code, 'appointment_granted', p_reason_code
    );

    RETURN v_appointment_id;
EXCEPTION
    WHEN unique_violation THEN
        RAISE EXCEPTION 'An active appointment for this capability already exists'
            USING ERRCODE = '23505';
END;
$function$;

CREATE FUNCTION public.benevolence_admin_revoke_appointment(
    p_appointment_id uuid,
    p_reason_code text
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_church_id uuid;
    v_profile_id uuid;
    v_capability text;
    v_assignment record;
BEGIN
    IF v_actor_id IS NULL OR p_appointment_id IS NULL
       OR p_reason_code IS NULL
       OR p_reason_code !~ '^[a-z][a-z0-9_]{1,63}$' THEN
        RAISE EXCEPTION 'Authentication, appointment and reason code are required'
            USING ERRCODE = '22023';
    END IF;

    SELECT p.church_id INTO v_church_id
      FROM public.profiles AS p
      JOIN public.churches AS c ON c.id = p.church_id
     WHERE p.id = v_actor_id
       AND p.role = 'church_admin'
       AND p.status = 'active'
       AND COALESCE(p.is_blocked, false) IS FALSE
       AND c.status = 'approved'
     FOR SHARE OF p, c;

    IF v_church_id IS NULL THEN
        RAISE EXCEPTION 'An active Church Admin of an approved church is required'
            USING ERRCODE = '42501';
    END IF;

    SELECT a.profile_id, a.capability_code
      INTO v_profile_id, v_capability
      FROM private.benevolence_staff_appointments AS a
     WHERE a.id = p_appointment_id
       AND a.church_id = v_church_id
       AND a.appointment_status = 'active'
     FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Active appointment was not found in this church'
            USING ERRCODE = '42501';
    END IF;

    UPDATE private.benevolence_staff_appointments
       SET appointment_status = 'revoked',
           revoked_by_profile_id = v_actor_id,
           revoked_at = pg_catalog.clock_timestamp(),
           revocation_reason_code = p_reason_code
     WHERE id = p_appointment_id
       AND church_id = v_church_id
       AND appointment_status = 'active';

    INSERT INTO private.benevolence_staff_appointment_events (
        church_id, appointment_id, target_profile_id, actor_profile_id,
        capability_code, event_code, reason_code
    ) VALUES (
        v_church_id, p_appointment_id, v_profile_id, v_actor_id,
        v_capability, 'appointment_revoked', p_reason_code
    );

    IF v_capability = 'assessor' AND v_profile_id IS NOT NULL THEN
        FOR v_assignment IN
            SELECT a.id, a.case_id
              FROM private.benevolence_assignments AS a
             WHERE a.church_id = v_church_id
               AND a.assignee_profile_id = v_profile_id
               AND a.assignment_status = 'active'
             FOR UPDATE
        LOOP
            UPDATE private.benevolence_assignments
               SET assignment_status = 'revoked',
                   revoked_at = pg_catalog.clock_timestamp(),
                   revoked_by_profile_id = v_actor_id,
                   revocation_reason_code = 'appointment_revoked'
             WHERE id = v_assignment.id
               AND assignment_status = 'active';

            INSERT INTO private.benevolence_case_events (
                church_id, case_id, actor_profile_id, event_code, reason_code
            ) VALUES (
                v_church_id, v_assignment.case_id, v_actor_id,
                'assignment_revoked', 'appointment_revoked'
            );
        END LOOP;
    END IF;
END;
$function$;

CREATE FUNCTION public.benevolence_coordinator_list_assessors()
RETURNS TABLE(profile_id uuid, display_name text)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_church_id uuid;
BEGIN
    IF v_actor_id IS NULL THEN
        RAISE EXCEPTION 'Authentication is required' USING ERRCODE = '42501';
    END IF;
    SELECT p.church_id INTO v_church_id
      FROM public.profiles AS p
      JOIN public.churches AS c ON c.id = p.church_id
     WHERE p.id = v_actor_id
       AND p.status = 'active'
       AND COALESCE(p.is_blocked, false) IS FALSE
       AND c.status = 'approved'
     FOR SHARE OF p, c;

    IF v_church_id IS NULL
       OR NOT private.benevolence_actor_has_appointment(v_church_id, 'coordinator') THEN
        RAISE EXCEPTION 'An active Coordinator appointment is required'
            USING ERRCODE = '42501';
    END IF;

    RETURN QUERY
    SELECT p.id, COALESCE(NULLIF(pg_catalog.btrim(p.display_name), ''), NULLIF(pg_catalog.btrim(p.full_name), ''), 'Church member')
      FROM public.profiles AS p
      JOIN private.benevolence_staff_appointments AS a
        ON a.profile_id = p.id
       AND a.church_id = v_church_id
       AND a.capability_code = 'assessor'
       AND a.appointment_status = 'active'
     WHERE p.church_id = v_church_id
       AND p.status = 'active'
       AND COALESCE(p.is_blocked, false) IS FALSE
     ORDER BY 2, p.id;
END;
$function$;

-- Intake is disabled in every new configuration row. Even when an operator
-- later enables the flag, all review and retention gates must be current.
CREATE FUNCTION public.benevolence_submit_request(
    p_category_code text,
    p_request_summary text,
    p_notice_version text,
    p_consent_accepted boolean
)
RETURNS TABLE(case_id uuid, category_code text, submitted_at timestamptz)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_church_id uuid;
    v_settings private.benevolence_church_settings%ROWTYPE;
    v_case_id uuid;
    v_submitted_at timestamptz := pg_catalog.clock_timestamp();
BEGIN
    IF v_actor_id IS NULL THEN
        RAISE EXCEPTION 'Authentication is required' USING ERRCODE = '42501';
    END IF;

    SELECT p.church_id INTO v_church_id
      FROM public.profiles AS p
      JOIN public.churches AS c ON c.id = p.church_id
     WHERE p.id = v_actor_id
       AND p.status = 'active'
       AND COALESCE(p.is_blocked, false) IS FALSE
       AND c.status = 'approved'
     FOR SHARE OF p, c;

    IF v_church_id IS NULL THEN
        RAISE EXCEPTION 'An active, unblocked member of an approved church is required'
            USING ERRCODE = '42501';
    END IF;

    IF p_category_code NOT IN (
        'food_household', 'emergency_practical', 'education_costs',
        'medical_costs', 'transport', 'bereavement_funeral'
    ) THEN
        RAISE EXCEPTION 'Choose one of the approved assistance categories'
            USING ERRCODE = '22023';
    END IF;

    IF p_request_summary IS NOT NULL
       AND pg_catalog.length(pg_catalog.btrim(p_request_summary)) > 1200 THEN
        RAISE EXCEPTION 'Please keep the explanation brief'
            USING ERRCODE = '22023';
    END IF;

    SELECT * INTO v_settings
      FROM private.benevolence_church_settings AS s
     WHERE s.church_id = v_church_id
     FOR SHARE;

    IF NOT FOUND
       OR v_settings.intake_enabled IS NOT TRUE
       OR v_settings.feature_policy_approved_at IS NULL
       OR v_settings.local_legal_reviewed_at IS NULL
       OR v_settings.church_controller_approved_at IS NULL
       OR v_settings.notice_code IS NULL
       OR v_settings.notice_version IS NULL
       OR v_settings.notice_text_snapshot IS NULL
       OR v_settings.purpose_code IS NULL
       OR v_settings.retention_policy_version IS NULL
       OR v_settings.retention_policy_approved_at IS NULL
       OR v_settings.retention_worker_heartbeat_at IS NULL
       OR v_settings.retention_worker_heartbeat_at < (v_submitted_at - interval '24 hours') THEN
        RAISE EXCEPTION 'Benevolence intake is not enabled for this church'
            USING ERRCODE = '42501';
    END IF;

    IF p_notice_version IS NULL OR p_notice_version <> v_settings.notice_version THEN
        RAISE EXCEPTION 'The current Benevolence notice must be reviewed before submitting'
            USING ERRCODE = '22023';
    END IF;

    IF p_consent_accepted IS NOT TRUE THEN
        RAISE EXCEPTION 'Affirmative acceptance of the current Benevolence notice is required'
            USING ERRCODE = '22023';
    END IF;

    INSERT INTO private.benevolence_cases (
        church_id, requester_profile_id, category_code, status, submitted_at, updated_at
    ) VALUES (
        v_church_id, v_actor_id, p_category_code, 'submitted', v_submitted_at, v_submitted_at
    )
    RETURNING id INTO v_case_id;

    IF p_request_summary IS NOT NULL AND pg_catalog.length(pg_catalog.btrim(p_request_summary)) > 0 THEN
        INSERT INTO private.benevolence_case_private_details (
            church_id, case_id, request_summary
        ) VALUES (v_church_id, v_case_id, pg_catalog.btrim(p_request_summary));
    END IF;

    INSERT INTO private.benevolence_consent_snapshots (
        church_id, case_id, notice_code, notice_version, notice_text_snapshot,
        purpose_code, accepted_by_profile_id, accepted_at
    ) VALUES (
        v_church_id, v_case_id, v_settings.notice_code, v_settings.notice_version,
        v_settings.notice_text_snapshot, v_settings.purpose_code, v_actor_id, v_submitted_at
    );

    INSERT INTO private.benevolence_case_events (
        church_id, case_id, actor_profile_id, event_code
    ) VALUES (v_church_id, v_case_id, v_actor_id, 'case_submitted');

    RETURN QUERY SELECT v_case_id, p_category_code, v_submitted_at;
END;
$function$;

-- The browser receives only this caller's eligibility, feature gates and
-- explicit capabilities. It never reads appointment/settings tables directly.
CREATE FUNCTION public.benevolence_get_my_access()
RETURNS TABLE(
    member_eligible boolean,
    intake_enabled boolean,
    can_manage_appointments boolean,
    can_coordinate boolean,
    can_assess boolean,
    notice_version text,
    notice_text_snapshot text
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_church_id uuid;
    v_is_church_admin boolean := false;
    v_settings private.benevolence_church_settings%ROWTYPE;
    v_intake_ready boolean := false;
BEGIN
    IF v_actor_id IS NULL THEN
        RAISE EXCEPTION 'Authentication is required' USING ERRCODE = '42501';
    END IF;

    SELECT p.church_id, (p.role = 'church_admin')
      INTO v_church_id, v_is_church_admin
      FROM public.profiles AS p
      JOIN public.churches AS c ON c.id = p.church_id
     WHERE p.id = v_actor_id
       AND p.status = 'active'
       AND COALESCE(p.is_blocked, false) IS FALSE
       AND c.status = 'approved';

    IF v_church_id IS NULL THEN
        RETURN QUERY SELECT false, false, false, false, false, NULL::text, NULL::text;
        RETURN;
    END IF;

    SELECT * INTO v_settings
      FROM private.benevolence_church_settings AS s
     WHERE s.church_id = v_church_id;

    v_intake_ready := FOUND
       AND v_settings.intake_enabled IS TRUE
       AND v_settings.feature_policy_approved_at IS NOT NULL
       AND v_settings.local_legal_reviewed_at IS NOT NULL
       AND v_settings.church_controller_approved_at IS NOT NULL
       AND v_settings.notice_code IS NOT NULL
       AND v_settings.notice_version IS NOT NULL
       AND v_settings.notice_text_snapshot IS NOT NULL
       AND v_settings.purpose_code IS NOT NULL
       AND v_settings.retention_policy_version IS NOT NULL
       AND v_settings.retention_policy_approved_at IS NOT NULL
       AND v_settings.retention_worker_heartbeat_at IS NOT NULL
       AND v_settings.retention_worker_heartbeat_at >=
           (pg_catalog.clock_timestamp() - interval '24 hours');

    RETURN QUERY SELECT
        true,
        v_intake_ready,
        COALESCE(v_is_church_admin, false),
        private.benevolence_actor_has_appointment(v_church_id, 'coordinator'),
        private.benevolence_actor_has_appointment(v_church_id, 'assessor'),
        CASE WHEN v_intake_ready THEN v_settings.notice_version ELSE NULL END,
        CASE WHEN v_intake_ready THEN v_settings.notice_text_snapshot ELSE NULL END;
END;
$function$;

-- Member receipt is a deliberately narrow projection. It never returns the
-- request narrative, assignment, staff identity, assessment or internal notes.
CREATE FUNCTION public.benevolence_get_my_requests()
RETURNS TABLE(
    case_id uuid,
    category_code text,
    case_status text,
    submitted_at timestamptz,
    updated_at timestamptz,
    open_information_request_id uuid,
    open_information_request_code text
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_church_id uuid;
BEGIN
    IF v_actor_id IS NULL THEN
        RAISE EXCEPTION 'Authentication is required' USING ERRCODE = '42501';
    END IF;

    SELECT p.church_id INTO v_church_id
      FROM public.profiles AS p
      JOIN public.churches AS c ON c.id = p.church_id
     WHERE p.id = v_actor_id
       AND p.status = 'active'
       AND COALESCE(p.is_blocked, false) IS FALSE
       AND c.status = 'approved';

    IF v_church_id IS NULL THEN
        RAISE EXCEPTION 'An active, unblocked member of an approved church is required'
            USING ERRCODE = '42501';
    END IF;

    RETURN QUERY
    SELECT c.id, c.category_code, c.status, c.submitted_at, c.updated_at,
           ir.id, ir.request_code
      FROM private.benevolence_cases AS c
      LEFT JOIN LATERAL (
          SELECT r.id, r.request_code
            FROM private.benevolence_information_requests AS r
           WHERE r.church_id = c.church_id
             AND r.case_id = c.id
             AND r.request_status = 'open'
           ORDER BY r.created_at DESC
           LIMIT 1
      ) AS ir ON true
     WHERE c.church_id = v_church_id
       AND c.requester_profile_id = v_actor_id
     ORDER BY c.submitted_at DESC;
END;
$function$;

-- Church Admin manages only Benevolence appointment metadata, never case details.
CREATE FUNCTION public.benevolence_admin_list_eligible_members()
RETURNS TABLE(profile_id uuid, display_name text)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_church_id uuid;
BEGIN
    IF v_actor_id IS NULL THEN
        RAISE EXCEPTION 'Authentication is required' USING ERRCODE = '42501';
    END IF;

    SELECT p.church_id INTO v_church_id
      FROM public.profiles AS p
      JOIN public.churches AS c ON c.id = p.church_id
     WHERE p.id = v_actor_id
       AND p.role = 'church_admin'
       AND p.status = 'active'
       AND COALESCE(p.is_blocked, false) IS FALSE
       AND c.status = 'approved';

    IF v_church_id IS NULL THEN
        RAISE EXCEPTION 'An active Church Admin of an approved church is required'
            USING ERRCODE = '42501';
    END IF;

    RETURN QUERY
    SELECT p.id,
           COALESCE(NULLIF(pg_catalog.btrim(p.display_name), ''),
                    NULLIF(pg_catalog.btrim(p.full_name), ''),
                    'Church member')
      FROM public.profiles AS p
     WHERE p.church_id = v_church_id
       AND p.status = 'active'
       AND COALESCE(p.is_blocked, false) IS FALSE
     ORDER BY 2, p.id;
END;
$function$;

CREATE FUNCTION public.benevolence_admin_list_appointments()
RETURNS TABLE(
    appointment_id uuid,
    profile_id uuid,
    display_name text,
    capability_code text,
    appointment_status text,
    granted_at timestamptz,
    revoked_at timestamptz
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_church_id uuid;
BEGIN
    IF v_actor_id IS NULL THEN
        RAISE EXCEPTION 'Authentication is required' USING ERRCODE = '42501';
    END IF;

    SELECT p.church_id INTO v_church_id
      FROM public.profiles AS p
      JOIN public.churches AS c ON c.id = p.church_id
     WHERE p.id = v_actor_id
       AND p.role = 'church_admin'
       AND p.status = 'active'
       AND COALESCE(p.is_blocked, false) IS FALSE
       AND c.status = 'approved';

    IF v_church_id IS NULL THEN
        RAISE EXCEPTION 'An active Church Admin of an approved church is required'
            USING ERRCODE = '42501';
    END IF;

    RETURN QUERY
    SELECT a.id,
           a.profile_id,
           COALESCE(NULLIF(pg_catalog.btrim(p.display_name), ''),
                    NULLIF(pg_catalog.btrim(p.full_name), ''),
                    'Former member'),
           a.capability_code,
           a.appointment_status,
           a.granted_at,
           a.revoked_at
      FROM private.benevolence_staff_appointments AS a
      LEFT JOIN public.profiles AS p ON p.id = a.profile_id
     WHERE a.church_id = v_church_id
     ORDER BY a.granted_at DESC, a.id;
END;
$function$;

CREATE FUNCTION public.benevolence_coordinator_list_queue(p_limit integer DEFAULT 50)
RETURNS TABLE(
    case_id uuid,
    category_code text,
    case_status text,
    submitted_at timestamptz,
    has_active_assessor boolean
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_church_id uuid;
    v_limit integer := LEAST(GREATEST(COALESCE(p_limit, 50), 1), 100);
BEGIN
    IF v_actor_id IS NULL THEN
        RAISE EXCEPTION 'Authentication is required' USING ERRCODE = '42501';
    END IF;

    SELECT p.church_id INTO v_church_id
      FROM public.profiles AS p
      JOIN public.churches AS c ON c.id = p.church_id
     WHERE p.id = v_actor_id
       AND p.status = 'active'
       AND COALESCE(p.is_blocked, false) IS FALSE
       AND c.status = 'approved';

    IF v_church_id IS NULL
       OR NOT private.benevolence_actor_has_appointment(v_church_id, 'coordinator') THEN
        RAISE EXCEPTION 'An active Coordinator appointment is required'
            USING ERRCODE = '42501';
    END IF;

    RETURN QUERY
    SELECT c.id, c.category_code, c.status, c.submitted_at,
           EXISTS (
               SELECT 1 FROM private.benevolence_assignments AS a
                WHERE a.church_id = c.church_id
                  AND a.case_id = c.id
                  AND a.assignment_status = 'active'
           )
      FROM private.benevolence_cases AS c
     WHERE c.church_id = v_church_id
       AND c.status IN ('submitted', 'triage', 'assessment', 'more_information')
     ORDER BY c.submitted_at ASC
     LIMIT v_limit;
END;
$function$;

CREATE FUNCTION public.benevolence_coordinator_assign_assessor(
    p_case_id uuid,
    p_assessor_profile_id uuid,
    p_reason_code text
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_church_id uuid;
    v_requester_profile_id uuid;
    v_assignment_id uuid;
    v_old_assignment record;
BEGIN
    IF v_actor_id IS NULL OR p_case_id IS NULL OR p_assessor_profile_id IS NULL
       OR p_reason_code IS NULL OR p_reason_code !~ '^[a-z][a-z0-9_]{1,63}$' THEN
        RAISE EXCEPTION 'Authentication, case, assessor and reason code are required'
            USING ERRCODE = '22023';
    END IF;

    SELECT p.church_id INTO v_church_id
      FROM public.profiles AS p
      JOIN public.churches AS c ON c.id = p.church_id
     WHERE p.id = v_actor_id
       AND p.status = 'active'
       AND COALESCE(p.is_blocked, false) IS FALSE
       AND c.status = 'approved'
     FOR SHARE OF p, c;

    IF v_church_id IS NULL
       OR NOT private.benevolence_actor_has_appointment(v_church_id, 'coordinator') THEN
        RAISE EXCEPTION 'An active Coordinator appointment is required'
            USING ERRCODE = '42501';
    END IF;

    SELECT c.requester_profile_id
      INTO v_requester_profile_id
      FROM private.benevolence_cases AS c
     WHERE c.id = p_case_id
       AND c.church_id = v_church_id
       AND c.status IN ('submitted', 'triage', 'assessment', 'more_information')
     FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Open case was not found in this church'
            USING ERRCODE = '42501';
    END IF;

    IF p_assessor_profile_id = v_actor_id
       OR p_assessor_profile_id = v_requester_profile_id THEN
        RAISE EXCEPTION 'A Coordinator cannot assess or assign the requester to their own case'
            USING ERRCODE = '42501';
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM public.profiles AS target
         WHERE target.id = p_assessor_profile_id
           AND target.church_id = v_church_id
           AND target.status = 'active'
           AND COALESCE(target.is_blocked, false) IS FALSE
    ) OR NOT EXISTS (
        SELECT 1 FROM private.benevolence_staff_appointments AS a
         WHERE a.church_id = v_church_id
           AND a.profile_id = p_assessor_profile_id
           AND a.capability_code = 'assessor'
           AND a.appointment_status = 'active'
    ) THEN
        RAISE EXCEPTION 'The assessor must have an active appointment in this church'
            USING ERRCODE = '42501';
    END IF;

    FOR v_old_assignment IN
        SELECT a.id, a.assignee_profile_id
          FROM private.benevolence_assignments AS a
         WHERE a.church_id = v_church_id
           AND a.case_id = p_case_id
           AND a.assignment_status = 'active'
         FOR UPDATE
    LOOP
        UPDATE private.benevolence_assignments
           SET assignment_status = 'revoked',
               revoked_at = pg_catalog.clock_timestamp(),
               revoked_by_profile_id = v_actor_id,
               revocation_reason_code = 'reassigned'
         WHERE id = v_old_assignment.id;

        INSERT INTO private.benevolence_case_events (
            church_id, case_id, actor_profile_id, event_code, reason_code
        ) VALUES (v_church_id, p_case_id, v_actor_id, 'assignment_revoked', p_reason_code);
    END LOOP;

    INSERT INTO private.benevolence_assignments (
        church_id, case_id, assignee_profile_id, assigned_by_profile_id
    ) VALUES (
        v_church_id, p_case_id, p_assessor_profile_id, v_actor_id
    )
    RETURNING id INTO v_assignment_id;

    UPDATE private.benevolence_cases
       SET status = 'assessment',
           updated_at = pg_catalog.clock_timestamp()
     WHERE id = p_case_id
       AND church_id = v_church_id;

    INSERT INTO private.benevolence_case_events (
        church_id, case_id, actor_profile_id, event_code, reason_code
    ) VALUES (v_church_id, p_case_id, v_actor_id, 'assignment_created', p_reason_code);

    RETURN v_assignment_id;
END;
$function$;

CREATE FUNCTION public.benevolence_assessor_list_my_assignments()
RETURNS TABLE(
    case_id uuid,
    category_code text,
    case_status text,
    submitted_at timestamptz,
    has_open_information_request boolean,
    assessment_submitted boolean
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_church_id uuid;
BEGIN
    IF v_actor_id IS NULL THEN
        RAISE EXCEPTION 'Authentication is required' USING ERRCODE = '42501';
    END IF;

    SELECT p.church_id INTO v_church_id
      FROM public.profiles AS p
      JOIN public.churches AS c ON c.id = p.church_id
     WHERE p.id = v_actor_id
       AND p.status = 'active'
       AND COALESCE(p.is_blocked, false) IS FALSE
       AND c.status = 'approved';

    IF v_church_id IS NULL
       OR NOT private.benevolence_actor_has_appointment(v_church_id, 'assessor') THEN
        RAISE EXCEPTION 'An active Assessor appointment is required'
            USING ERRCODE = '42501';
    END IF;

    RETURN QUERY
    SELECT c.id, c.category_code, c.status, c.submitted_at,
           EXISTS (
               SELECT 1 FROM private.benevolence_information_requests AS request_row
                WHERE request_row.church_id = c.church_id
                  AND request_row.case_id = c.id
                  AND request_row.request_status = 'open'
           ),
           EXISTS (
               SELECT 1 FROM private.benevolence_assessments AS assessment_row
                WHERE assessment_row.church_id = c.church_id
                  AND assessment_row.case_id = c.id
                  AND assessment_row.assignment_id = a.id
           )
      FROM private.benevolence_cases AS c
      JOIN private.benevolence_assignments AS a
        ON a.church_id = c.church_id
       AND a.case_id = c.id
       AND a.assignee_profile_id = v_actor_id
       AND a.assignment_status = 'active'
     WHERE c.church_id = v_church_id
       AND c.requester_profile_id IS DISTINCT FROM v_actor_id
       AND c.status IN ('assessment', 'more_information', 'awaiting_decision')
     ORDER BY c.submitted_at ASC;
END;
$function$;

CREATE FUNCTION public.benevolence_assessor_get_assigned_case(p_case_id uuid)
RETURNS TABLE(
    case_id uuid,
    category_code text,
    case_status text,
    submitted_at timestamptz,
    request_summary text,
    assignment_id uuid
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_scope record;
BEGIN
    SELECT * INTO v_scope
      FROM private.benevolence_require_case_assignment(p_case_id, 'assessor');

    RETURN QUERY
    SELECT c.id, c.category_code, c.status, c.submitted_at,
           d.request_summary, v_scope.assignment_id
      FROM private.benevolence_cases AS c
      LEFT JOIN private.benevolence_case_private_details AS d
        ON d.church_id = c.church_id AND d.case_id = c.id
     WHERE c.id = p_case_id
       AND c.church_id = v_scope.church_id;
END;
$function$;

CREATE FUNCTION public.benevolence_assessor_submit_assessment(
    p_case_id uuid,
    p_identity_check_code text,
    p_need_check_code text,
    p_urgency_code text,
    p_assessment_outcome_code text,
    p_existing_support_code text
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_scope record;
    v_case_status text;
    v_assessment_id uuid;
BEGIN
    SELECT * INTO v_scope
      FROM private.benevolence_require_case_assignment(p_case_id, 'assessor');

    IF p_identity_check_code NOT IN ('confirmed', 'needs_review')
       OR p_need_check_code NOT IN ('confirmed', 'not_confirmed', 'unclear')
       OR p_urgency_code NOT IN ('routine', 'time_sensitive', 'urgent')
       OR p_assessment_outcome_code NOT IN ('supports_review', 'does_not_support_review')
       OR p_existing_support_code NOT IN ('not_checked', 'none_identified', 'other_support_available', 'follow_up_needed') THEN
        RAISE EXCEPTION 'Choose valid structured assessment values'
            USING ERRCODE = '22023';
    END IF;

    SELECT c.status INTO v_case_status
      FROM private.benevolence_cases AS c
     WHERE c.id = p_case_id AND c.church_id = v_scope.church_id
     FOR UPDATE;

    IF v_case_status <> 'assessment' THEN
        RAISE EXCEPTION 'The case is not currently in assessment'
            USING ERRCODE = '42501';
    END IF;

    INSERT INTO private.benevolence_assessments (
        church_id, case_id, assignment_id, assessor_profile_id,
        identity_check_code, need_check_code, urgency_code,
        assessment_outcome_code, existing_support_code
    ) VALUES (
        v_scope.church_id, p_case_id, v_scope.assignment_id, v_scope.actor_profile_id,
        p_identity_check_code, p_need_check_code, p_urgency_code,
        p_assessment_outcome_code, p_existing_support_code
    )
    RETURNING id INTO v_assessment_id;

    UPDATE private.benevolence_cases
       SET status = 'awaiting_decision',
           updated_at = pg_catalog.clock_timestamp()
     WHERE id = p_case_id AND church_id = v_scope.church_id;

    INSERT INTO private.benevolence_case_events (
        church_id, case_id, actor_profile_id, event_code
    ) VALUES (v_scope.church_id, p_case_id, v_scope.actor_profile_id, 'assessment_submitted');

    RETURN v_assessment_id;
EXCEPTION
    WHEN unique_violation THEN
        RAISE EXCEPTION 'An assessment has already been submitted for this assignment'
            USING ERRCODE = '23505';
END;
$function$;

CREATE FUNCTION public.benevolence_assessor_request_information(
    p_case_id uuid,
    p_request_code text
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_scope record;
    v_request_id uuid;
BEGIN
    SELECT * INTO v_scope
      FROM private.benevolence_require_case_assignment(p_case_id, 'assessor');

    IF p_request_code NOT IN (
        'clarify_assistance_need', 'confirm_request_category',
        'confirm_timing', 'confirm_contact_preference', 'clarify_existing_support'
    ) THEN
        RAISE EXCEPTION 'Choose an approved neutral information request'
            USING ERRCODE = '22023';
    END IF;

    PERFORM 1 FROM private.benevolence_cases AS c
     WHERE c.id = p_case_id AND c.church_id = v_scope.church_id
       AND c.status IN ('assessment', 'more_information')
     FOR UPDATE;

    IF NOT FOUND
       OR EXISTS (
           SELECT 1
             FROM private.benevolence_assessments AS existing_assessment
            WHERE existing_assessment.church_id = v_scope.church_id
              AND existing_assessment.case_id = p_case_id
              AND existing_assessment.assignment_id = v_scope.assignment_id
       ) THEN
        RAISE EXCEPTION 'The case is not open for an information request'
            USING ERRCODE = '42501';
    END IF;

    INSERT INTO private.benevolence_information_requests (
        church_id, case_id, assignment_id, requested_by_profile_id, request_code
    ) VALUES (
        v_scope.church_id, p_case_id, v_scope.assignment_id,
        v_scope.actor_profile_id, p_request_code
    )
    RETURNING id INTO v_request_id;

    UPDATE private.benevolence_cases
       SET status = 'more_information',
           updated_at = pg_catalog.clock_timestamp()
     WHERE id = p_case_id AND church_id = v_scope.church_id;

    INSERT INTO private.benevolence_case_events (
        church_id, case_id, actor_profile_id, event_code, reason_code
    ) VALUES (
        v_scope.church_id, p_case_id, v_scope.actor_profile_id,
        'information_requested', p_request_code
    );

    RETURN v_request_id;
EXCEPTION
    WHEN unique_violation THEN
        RAISE EXCEPTION 'A request for information is already open for this case'
            USING ERRCODE = '23505';
END;
$function$;

CREATE FUNCTION public.benevolence_member_respond_information(
    p_information_request_id uuid,
    p_response_summary text
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_church_id uuid;
    v_case_id uuid;
    v_response_id uuid;
BEGIN
    IF v_actor_id IS NULL
       OR p_information_request_id IS NULL
       OR p_response_summary IS NULL
       OR pg_catalog.length(pg_catalog.btrim(p_response_summary)) NOT BETWEEN 1 AND 1200 THEN
        RAISE EXCEPTION 'A brief response to the open request is required'
            USING ERRCODE = '22023';
    END IF;

    SELECT r.church_id, r.case_id INTO v_church_id, v_case_id
      FROM private.benevolence_information_requests AS r
      JOIN private.benevolence_cases AS c
        ON c.church_id = r.church_id AND c.id = r.case_id
     WHERE r.id = p_information_request_id
       AND r.request_status = 'open'
       AND c.requester_profile_id = v_actor_id
     FOR UPDATE OF r, c;

    IF v_church_id IS NULL THEN
        RAISE EXCEPTION 'An open information request for your own case is required'
            USING ERRCODE = '42501';
    END IF;

    PERFORM private.benevolence_require_active_actor(v_church_id);

    INSERT INTO private.benevolence_information_responses (
        church_id, case_id, information_request_id, responder_profile_id, response_summary
    ) VALUES (
        v_church_id, v_case_id, p_information_request_id, v_actor_id,
        pg_catalog.btrim(p_response_summary)
    )
    RETURNING id INTO v_response_id;

    UPDATE private.benevolence_information_requests
       SET request_status = 'responded',
           responded_at = pg_catalog.clock_timestamp()
     WHERE id = p_information_request_id
       AND request_status = 'open';

    UPDATE private.benevolence_cases
       SET status = 'assessment',
           updated_at = pg_catalog.clock_timestamp()
     WHERE id = v_case_id AND church_id = v_church_id;

    INSERT INTO private.benevolence_case_events (
        church_id, case_id, actor_profile_id, event_code
    ) VALUES (v_church_id, v_case_id, v_actor_id, 'information_responded');

    RETURN v_response_id;
END;
$function$;

CREATE FUNCTION public.benevolence_assessor_list_information_responses(p_case_id uuid)
RETURNS TABLE(request_code text, response_summary text, responded_at timestamptz)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_scope record;
BEGIN
    SELECT * INTO v_scope
      FROM private.benevolence_require_case_assignment(p_case_id, 'assessor');

    RETURN QUERY
    SELECT r.request_code, response.response_summary, r.responded_at
      FROM private.benevolence_information_requests AS r
      JOIN private.benevolence_information_responses AS response
        ON response.information_request_id = r.id
       AND response.church_id = r.church_id
       AND response.case_id = r.case_id
     WHERE r.church_id = v_scope.church_id
       AND r.case_id = p_case_id
     ORDER BY r.created_at ASC;
END;
$function$;

-- All W2 data stays in private schema. FORCE RLS is defense in depth; no
-- browser or service role receives direct table access or permissive policies.
ALTER TABLE private.benevolence_church_settings ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.benevolence_church_settings FORCE ROW LEVEL SECURITY;
ALTER TABLE private.benevolence_staff_appointments ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.benevolence_staff_appointments FORCE ROW LEVEL SECURITY;
ALTER TABLE private.benevolence_staff_appointment_events ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.benevolence_staff_appointment_events FORCE ROW LEVEL SECURITY;
ALTER TABLE private.benevolence_assessments ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.benevolence_assessments FORCE ROW LEVEL SECURITY;
ALTER TABLE private.benevolence_information_requests ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.benevolence_information_requests FORCE ROW LEVEL SECURITY;
ALTER TABLE private.benevolence_information_responses ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.benevolence_information_responses FORCE ROW LEVEL SECURITY;

REVOKE ALL ON TABLE
    private.benevolence_church_settings,
    private.benevolence_staff_appointments,
    private.benevolence_staff_appointment_events,
    private.benevolence_assessments,
    private.benevolence_information_requests,
    private.benevolence_information_responses
FROM PUBLIC, anon, authenticated, service_role;

-- Internal private-schema helpers and triggerless tables remain inaccessible.
ALTER FUNCTION private.benevolence_require_active_actor(uuid) OWNER TO postgres;
ALTER FUNCTION private.benevolence_actor_has_appointment(uuid, text) OWNER TO postgres;
ALTER FUNCTION private.benevolence_require_case_assignment(uuid, text) OWNER TO postgres;
REVOKE ALL ON FUNCTION private.benevolence_require_active_actor(uuid)
    FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION private.benevolence_actor_has_appointment(uuid, text)
    FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION private.benevolence_require_case_assignment(uuid, text)
    FROM PUBLIC, anon, authenticated, service_role;

-- Security-definer RPCs run only as postgres after checking auth.uid() and
-- current church/profile/appointment state. Revoke default PUBLIC execution.
ALTER FUNCTION public.benevolence_get_my_access() OWNER TO postgres;
ALTER FUNCTION public.benevolence_admin_list_eligible_members() OWNER TO postgres;
ALTER FUNCTION public.benevolence_admin_list_appointments() OWNER TO postgres;
ALTER FUNCTION public.benevolence_admin_grant_appointment(uuid, text, text) OWNER TO postgres;
ALTER FUNCTION public.benevolence_admin_revoke_appointment(uuid, text) OWNER TO postgres;
ALTER FUNCTION public.benevolence_assessor_list_my_assignments() OWNER TO postgres;
ALTER FUNCTION public.benevolence_coordinator_list_assessors() OWNER TO postgres;
ALTER FUNCTION public.benevolence_submit_request(text, text, text, boolean) OWNER TO postgres;
ALTER FUNCTION public.benevolence_get_my_requests() OWNER TO postgres;
ALTER FUNCTION public.benevolence_coordinator_list_queue(integer) OWNER TO postgres;
ALTER FUNCTION public.benevolence_coordinator_assign_assessor(uuid, uuid, text) OWNER TO postgres;
ALTER FUNCTION public.benevolence_assessor_get_assigned_case(uuid) OWNER TO postgres;
ALTER FUNCTION public.benevolence_assessor_submit_assessment(uuid, text, text, text, text, text) OWNER TO postgres;
ALTER FUNCTION public.benevolence_assessor_request_information(uuid, text) OWNER TO postgres;
ALTER FUNCTION public.benevolence_member_respond_information(uuid, text) OWNER TO postgres;
ALTER FUNCTION public.benevolence_assessor_list_information_responses(uuid) OWNER TO postgres;

REVOKE ALL ON FUNCTION public.benevolence_get_my_access() FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.benevolence_admin_list_eligible_members() FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.benevolence_admin_list_appointments() FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.benevolence_admin_grant_appointment(uuid, text, text) FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.benevolence_admin_revoke_appointment(uuid, text) FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.benevolence_coordinator_list_assessors() FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.benevolence_submit_request(text, text, text, boolean) FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.benevolence_get_my_requests() FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.benevolence_coordinator_list_queue(integer) FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.benevolence_coordinator_assign_assessor(uuid, uuid, text) FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.benevolence_assessor_list_my_assignments() FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.benevolence_assessor_get_assigned_case(uuid) FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.benevolence_assessor_submit_assessment(uuid, text, text, text, text, text) FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.benevolence_assessor_request_information(uuid, text) FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.benevolence_member_respond_information(uuid, text) FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.benevolence_assessor_list_information_responses(uuid) FROM PUBLIC, anon, service_role;

GRANT EXECUTE ON FUNCTION public.benevolence_get_my_access() TO authenticated;
GRANT EXECUTE ON FUNCTION public.benevolence_admin_list_eligible_members() TO authenticated;
GRANT EXECUTE ON FUNCTION public.benevolence_admin_list_appointments() TO authenticated;
GRANT EXECUTE ON FUNCTION public.benevolence_admin_grant_appointment(uuid, text, text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.benevolence_admin_revoke_appointment(uuid, text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.benevolence_coordinator_list_assessors() TO authenticated;
GRANT EXECUTE ON FUNCTION public.benevolence_submit_request(text, text, text, boolean) TO authenticated;
GRANT EXECUTE ON FUNCTION public.benevolence_get_my_requests() TO authenticated;
GRANT EXECUTE ON FUNCTION public.benevolence_coordinator_list_queue(integer) TO authenticated;
GRANT EXECUTE ON FUNCTION public.benevolence_coordinator_assign_assessor(uuid, uuid, text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.benevolence_assessor_list_my_assignments() TO authenticated;
GRANT EXECUTE ON FUNCTION public.benevolence_assessor_get_assigned_case(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.benevolence_assessor_submit_assessment(uuid, text, text, text, text, text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.benevolence_assessor_request_information(uuid, text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.benevolence_member_respond_information(uuid, text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.benevolence_assessor_list_information_responses(uuid) TO authenticated;

COMMENT ON TABLE private.benevolence_church_settings IS
    'No W2 client RPC can change these activation controls. Missing local legal/controller review, notice, retention policy or fresh retention heartbeat keeps intake disabled.';
COMMENT ON TABLE private.benevolence_staff_appointments IS
    'Church-scoped Benevolence coordinator/assessor appointments. Separate from profiles.role and Accounting permissions.';
COMMENT ON TABLE private.benevolence_assessments IS
    'Structured, non-binding assessment recommendation only; no welfare decision, funding amount, approval, payout or journal state.';
COMMENT ON TABLE private.benevolence_information_requests IS
    'Whitelisted neutral information requests. No custom staff message or sensitive prompt is stored.';
COMMENT ON TABLE private.benevolence_information_responses IS
    'Member-supplied bounded response visible only through the current assigned assessor RPC.';
