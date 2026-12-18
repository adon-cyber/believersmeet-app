-- TEST-ONLY Benevolence W1 schema candidate.
-- This is NOT a Supabase migration and must never be applied to shared Staging.
-- It is executed only by the disposable PostgreSQL 17 runtime fixture.
--
-- No intake RPC, role catalogue, public API grant, approval, payout, Accounting
-- bridge, Storage bucket or scheduler is defined in this candidate.

DO $preflight$
BEGIN
    IF current_user <> 'postgres' THEN
        RAISE EXCEPTION 'Candidate must be evaluated as postgres in a disposable database';
    END IF;

    IF pg_catalog.to_regclass('public.churches') IS NULL
       OR pg_catalog.to_regclass('public.profiles') IS NULL THEN
        RAISE EXCEPTION 'Required BelieversMeet ownership tables are missing from the fixture';
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM information_schema.columns
         WHERE table_schema = 'public' AND table_name = 'churches'
           AND column_name = 'status'
    ) OR NOT EXISTS (
        SELECT 1 FROM information_schema.columns
         WHERE table_schema = 'public' AND table_name = 'profiles'
           AND column_name = 'church_id'
    ) OR NOT EXISTS (
        SELECT 1 FROM information_schema.columns
         WHERE table_schema = 'public' AND table_name = 'profiles'
           AND column_name = 'status'
    ) OR NOT EXISTS (
        SELECT 1 FROM information_schema.columns
         WHERE table_schema = 'public' AND table_name = 'profiles'
           AND column_name = 'is_blocked'
    ) THEN
        RAISE EXCEPTION 'Required church/profile scope columns are missing';
    END IF;

    IF pg_catalog.to_regclass('private.benevolence_cases') IS NOT NULL
       OR pg_catalog.to_regclass('private.benevolence_case_private_details') IS NOT NULL
       OR pg_catalog.to_regclass('private.benevolence_consent_snapshots') IS NOT NULL
       OR pg_catalog.to_regclass('private.benevolence_assignments') IS NOT NULL
       OR pg_catalog.to_regclass('private.benevolence_case_events') IS NOT NULL
       OR pg_catalog.to_regprocedure('private.benevolence_assert_case_scope()') IS NOT NULL
       OR pg_catalog.to_regprocedure('private.benevolence_assert_assignment_scope()') IS NOT NULL
       OR pg_catalog.to_regprocedure('private.benevolence_reject_immutable_change()') IS NOT NULL THEN
        RAISE EXCEPTION 'A Benevolence candidate object already exists; use a clean disposable database';
    END IF;
END;
$preflight$;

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
        CHECK (
            pg_catalog.length(pg_catalog.btrim(request_summary)) BETWEEN 1 AND 5000
        )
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
            (assignment_status = 'revoked'
                AND revoked_at IS NOT NULL
                AND revocation_reason_code IS NOT NULL
                AND revocation_reason_code ~ '^[a-z][a-z0-9_]{1,63}            OR
            (assignment_status <> 'revoked'
                AND revoked_at IS NULL
                AND revocation_reason_code IS NULL
                AND revoked_by_profile_id IS NULL)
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
    -- Allow profile-reference anonymization when a profile is deleted, while
    -- preventing changes to the consent or lifecycle evidence itself.
    IF TG_OP = 'UPDATE' AND TG_TABLE_NAME = 'benevolence_consent_snapshots'
       AND OLD.accepted_by_profile_id IS NOT NULL
       AND NEW.accepted_by_profile_id IS NULL
       AND (pg_catalog.to_jsonb(NEW) - 'accepted_by_profile_id') =
           (pg_catalog.to_jsonb(OLD) - 'accepted_by_profile_id') THEN
        RETURN NEW;
    END IF;

    IF TG_OP = 'UPDATE' AND TG_TABLE_NAME = 'benevolence_case_events'
       AND OLD.actor_profile_id IS NOT NULL
       AND NEW.actor_profile_id IS NULL
       AND (pg_catalog.to_jsonb(NEW) - 'actor_profile_id') =
           (pg_catalog.to_jsonb(OLD) - 'actor_profile_id') THEN
        RETURN NEW;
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
    'Append-only metadata-only lifecycle audit. Never store narratives, attachment content or financial credentials here.';

)
            OR
            (assignment_status <> 'revoked'
                AND revoked_at IS NULL
                AND revocation_reason_code IS NULL
                AND revoked_by_profile_id IS NULL)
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
    -- Allow profile-reference anonymization when a profile is deleted, while
    -- preventing changes to the consent or lifecycle evidence itself.
    IF TG_OP = 'UPDATE' AND TG_TABLE_NAME = 'benevolence_consent_snapshots'
       AND OLD.accepted_by_profile_id IS NOT NULL
       AND NEW.accepted_by_profile_id IS NULL
       AND (pg_catalog.to_jsonb(NEW) - 'accepted_by_profile_id') =
           (pg_catalog.to_jsonb(OLD) - 'accepted_by_profile_id') THEN
        RETURN NEW;
    END IF;

    IF TG_OP = 'UPDATE' AND TG_TABLE_NAME = 'benevolence_case_events'
       AND OLD.actor_profile_id IS NOT NULL
       AND NEW.actor_profile_id IS NULL
       AND (pg_catalog.to_jsonb(NEW) - 'actor_profile_id') =
           (pg_catalog.to_jsonb(OLD) - 'actor_profile_id') THEN
        RETURN NEW;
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
    BEFORE INSERT OR UPDATE OF church_id, assignee_profile_id, assigned_by_profile_id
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

-- No browser role, service role or PUBLIC principal can access the schema,
-- tables or internal trigger functions. This is intentionally a closed schema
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
    'Append-only metadata-only lifecycle audit. Never store narratives, attachment content or financial credentials here.';

)
            OR
            (assignment_status <> 'revoked'
                AND revoked_at IS NULL
                AND revocation_reason_code IS NULL
                AND revoked_by_profile_id IS NULL)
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
    -- Allow profile-reference anonymization when a profile is deleted, while
    -- preventing changes to the consent or lifecycle evidence itself.
    IF TG_OP = 'UPDATE' AND TG_TABLE_NAME = 'benevolence_consent_snapshots'
       AND OLD.accepted_by_profile_id IS NOT NULL
       AND NEW.accepted_by_profile_id IS NULL
       AND (pg_catalog.to_jsonb(NEW) - 'accepted_by_profile_id') =
           (pg_catalog.to_jsonb(OLD) - 'accepted_by_profile_id') THEN
        RETURN NEW;
    END IF;

    IF TG_OP = 'UPDATE' AND TG_TABLE_NAME = 'benevolence_case_events'
       AND OLD.actor_profile_id IS NOT NULL
       AND NEW.actor_profile_id IS NULL
       AND (pg_catalog.to_jsonb(NEW) - 'actor_profile_id') =
           (pg_catalog.to_jsonb(OLD) - 'actor_profile_id') THEN
        RETURN NEW;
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
    'Append-only metadata-only lifecycle audit. Never store narratives, attachment content or financial credentials here.';

)
            OR
            (assignment_status <> 'revoked'
                AND revoked_at IS NULL
                AND revocation_reason_code IS NULL
                AND revoked_by_profile_id IS NULL)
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
    -- Allow profile-reference anonymization when a profile is deleted, while
    -- preventing changes to the consent or lifecycle evidence itself.
    IF TG_OP = 'UPDATE' AND TG_TABLE_NAME = 'benevolence_consent_snapshots'
       AND OLD.accepted_by_profile_id IS NOT NULL
       AND NEW.accepted_by_profile_id IS NULL
       AND (pg_catalog.to_jsonb(NEW) - 'accepted_by_profile_id') =
           (pg_catalog.to_jsonb(OLD) - 'accepted_by_profile_id') THEN
        RETURN NEW;
    END IF;

    IF TG_OP = 'UPDATE' AND TG_TABLE_NAME = 'benevolence_case_events'
       AND OLD.actor_profile_id IS NOT NULL
       AND NEW.actor_profile_id IS NULL
       AND (pg_catalog.to_jsonb(NEW) - 'actor_profile_id') =
           (pg_catalog.to_jsonb(OLD) - 'actor_profile_id') THEN
        RETURN NEW;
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
    BEFORE INSERT OR UPDATE OF church_id, assignee_profile_id, assigned_by_profile_id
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

-- No browser role, service role or PUBLIC principal can access the schema,
-- tables or internal trigger functions. This is intentionally a closed schema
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
    'Append-only metadata-only lifecycle audit. Never store narratives, attachment content or financial credentials here.';

