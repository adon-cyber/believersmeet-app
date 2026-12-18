-- Benevolence W2.1 class-based retention foundation.
-- Candidate only: no policy periods are seeded, no cron job is installed,
-- and the worker cannot run until a trusted service operator attests its setup.
-- Apply only in the disposable PostgreSQL 17 runtime until separately approved.

DO $retention_preflight$
BEGIN
    IF pg_catalog.to_regclass('private.benevolence_cases') IS NULL
       OR pg_catalog.to_regclass('private.benevolence_church_settings') IS NULL
       OR pg_catalog.to_regclass('private.benevolence_case_private_details') IS NULL
       OR pg_catalog.to_regclass('private.benevolence_consent_snapshots') IS NULL
       OR pg_catalog.to_regclass('private.benevolence_assignments') IS NULL
       OR pg_catalog.to_regclass('private.benevolence_assessments') IS NULL
       OR pg_catalog.to_regclass('private.benevolence_information_requests') IS NULL
       OR pg_catalog.to_regclass('private.benevolence_information_responses') IS NULL
       OR pg_catalog.to_regclass('private.benevolence_case_events') IS NULL THEN
        RAISE EXCEPTION 'Benevolence W2 private schema must be installed before W2.1 retention';
    END IF;

    IF pg_catalog.to_regclass('private.benevolence_retention_policies') IS NOT NULL
       OR pg_catalog.to_regclass('private.benevolence_case_retention_snapshots') IS NOT NULL
       OR pg_catalog.to_regclass('private.benevolence_retention_holds') IS NOT NULL
       OR pg_catalog.to_regclass('private.benevolence_retention_scheduler_state') IS NOT NULL
       OR pg_catalog.to_regclass('private.benevolence_retention_audit') IS NOT NULL THEN
        RAISE EXCEPTION 'Benevolence W2.1 retention objects already exist; reconcile before applying';
    END IF;
END;
$retention_preflight$;

ALTER TABLE private.benevolence_cases
    ADD COLUMN closed_at timestamptz;

ALTER TABLE private.benevolence_cases
    ADD CONSTRAINT benevolence_cases_closed_at_status_chk
    CHECK (
        closed_at IS NULL
        OR status IN ('closed', 'declined', 'withdrawn')
    );

CREATE TABLE private.benevolence_retention_policies (
    church_id uuid NOT NULL
        REFERENCES public.churches(id) ON DELETE RESTRICT,
    policy_version text NOT NULL,
    record_class_code text NOT NULL,
    retention_days integer NOT NULL,
    start_event_code text NOT NULL DEFAULT 'case_closed',
    approved_by_profile_id uuid
        REFERENCES public.profiles(id) ON DELETE SET NULL,
    approved_at timestamptz NOT NULL,
    created_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp(),

    CONSTRAINT benevolence_retention_policies_pk
        PRIMARY KEY (church_id, policy_version, record_class_code),
    CONSTRAINT benevolence_retention_policies_version_chk
        CHECK (pg_catalog.length(pg_catalog.btrim(policy_version)) BETWEEN 1 AND 64),
    CONSTRAINT benevolence_retention_policies_class_chk
        CHECK (record_class_code IN (
            'case_narrative',
            'assessment',
            'consent_evidence',
            'identity_link',
            'assignment_history',
            'case_lifecycle_audit',
            'case_index'
        )),
    CONSTRAINT benevolence_retention_policies_days_chk
        CHECK (retention_days > 0),
    CONSTRAINT benevolence_retention_policies_start_chk
        CHECK (start_event_code = 'case_closed')
);

CREATE TABLE private.benevolence_case_retention_snapshots (
    church_id uuid NOT NULL,
    case_id uuid NOT NULL,
    record_class_code text NOT NULL,
    policy_version_snapshot text NOT NULL,
    retention_days_snapshot integer NOT NULL,
    retention_started_at timestamptz,
    expires_at timestamptz,
    purged_at timestamptz,
    rows_purged integer NOT NULL DEFAULT 0,

    CONSTRAINT benevolence_case_retention_snapshots_pk
        PRIMARY KEY (church_id, case_id, record_class_code),
    CONSTRAINT benevolence_case_retention_snapshots_case_fk
        FOREIGN KEY (church_id, case_id)
        REFERENCES private.benevolence_cases(church_id, id)
        ON DELETE CASCADE,
    CONSTRAINT benevolence_case_retention_snapshots_class_chk
        CHECK (record_class_code IN (
            'case_narrative',
            'assessment',
            'consent_evidence',
            'identity_link',
            'assignment_history',
            'case_lifecycle_audit',
            'case_index'
        )),
    CONSTRAINT benevolence_case_retention_snapshots_days_chk
        CHECK (retention_days_snapshot > 0),
    CONSTRAINT benevolence_case_retention_snapshots_clock_chk
        CHECK (
            (retention_started_at IS NULL AND expires_at IS NULL)
            OR
            (retention_started_at IS NOT NULL AND expires_at > retention_started_at)
        ),
    CONSTRAINT benevolence_case_retention_snapshots_purge_chk
        CHECK (
            (purged_at IS NULL AND rows_purged = 0)
            OR
            (purged_at IS NOT NULL AND rows_purged >= 0)
        )
);

CREATE TABLE private.benevolence_retention_holds (
    id uuid PRIMARY KEY DEFAULT pg_catalog.gen_random_uuid(),
    church_id uuid NOT NULL REFERENCES public.churches(id) ON DELETE RESTRICT,
    case_id uuid NOT NULL,
    record_class_code text NOT NULL,
    hold_reason_code text NOT NULL,
    held_by_profile_id uuid REFERENCES public.profiles(id) ON DELETE SET NULL,
    held_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp(),
    released_by_profile_id uuid REFERENCES public.profiles(id) ON DELETE SET NULL,
    released_at timestamptz,
    release_reason_code text,

    CONSTRAINT benevolence_retention_holds_class_chk
        CHECK (record_class_code IN (
            'case_narrative',
            'assessment',
            'consent_evidence',
            'identity_link',
            'assignment_history',
            'case_lifecycle_audit',
            'case_index'
        )),
    CONSTRAINT benevolence_retention_holds_reason_chk
        CHECK (hold_reason_code ~ '^[a-z][a-z0-9_]{1,63}$'),
    CONSTRAINT benevolence_retention_holds_release_chk
        CHECK (
            (released_at IS NULL AND released_by_profile_id IS NULL AND release_reason_code IS NULL)
            OR
            (released_at IS NOT NULL AND release_reason_code IS NOT NULL
             AND release_reason_code ~ '^[a-z][a-z0-9_]{1,63}$')
        )
);

CREATE UNIQUE INDEX benevolence_retention_holds_active_uk
    ON private.benevolence_retention_holds(church_id, case_id, record_class_code)
    WHERE released_at IS NULL;

CREATE TABLE private.benevolence_retention_scheduler_state (
    singleton_id boolean PRIMARY KEY DEFAULT true CHECK (singleton_id IS TRUE),
    is_configured boolean NOT NULL DEFAULT false,
    last_successful_run_at timestamptz,
    last_processed_count integer NOT NULL DEFAULT 0,
    updated_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp(),
    CONSTRAINT benevolence_retention_scheduler_count_chk
        CHECK (last_processed_count >= 0)
);

INSERT INTO private.benevolence_retention_scheduler_state (singleton_id)
VALUES (true);

CREATE TABLE private.benevolence_retention_audit (
    id uuid PRIMARY KEY DEFAULT pg_catalog.gen_random_uuid(),
    run_id uuid NOT NULL,
    church_id uuid NOT NULL REFERENCES public.churches(id) ON DELETE RESTRICT,
    record_class_code text NOT NULL,
    policy_version text NOT NULL,
    action_code text NOT NULL,
    cases_processed integer NOT NULL DEFAULT 0,
    rows_affected integer NOT NULL DEFAULT 0,
    occurred_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp(),
    CONSTRAINT benevolence_retention_audit_run_class_uk
        UNIQUE (run_id, church_id, record_class_code),
    CONSTRAINT benevolence_retention_audit_class_chk
        CHECK (record_class_code IN (
            'case_narrative',
            'assessment',
            'consent_evidence',
            'identity_link',
            'assignment_history',
            'case_lifecycle_audit',
            'case_index'
        )),
    CONSTRAINT benevolence_retention_audit_action_chk
        CHECK (action_code IN ('deleted', 'anonymized', 'case_purged')),
    CONSTRAINT benevolence_retention_audit_cases_chk
        CHECK (cases_processed >= 0),
    CONSTRAINT benevolence_retention_audit_rows_chk
        CHECK (rows_affected >= 0)
);

CREATE INDEX benevolence_case_retention_due_idx
    ON private.benevolence_case_retention_snapshots(expires_at, record_class_code)
    WHERE purged_at IS NULL AND expires_at IS NOT NULL;

CREATE INDEX benevolence_retention_holds_case_idx
    ON private.benevolence_retention_holds(church_id, case_id, record_class_code)
    WHERE released_at IS NULL;

ALTER TABLE private.benevolence_retention_policies ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.benevolence_retention_policies FORCE ROW LEVEL SECURITY;
ALTER TABLE private.benevolence_case_retention_snapshots ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.benevolence_case_retention_snapshots FORCE ROW LEVEL SECURITY;
ALTER TABLE private.benevolence_retention_holds ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.benevolence_retention_holds FORCE ROW LEVEL SECURITY;
ALTER TABLE private.benevolence_retention_scheduler_state ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.benevolence_retention_scheduler_state FORCE ROW LEVEL SECURITY;
ALTER TABLE private.benevolence_retention_audit ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.benevolence_retention_audit FORCE ROW LEVEL SECURITY;

REVOKE ALL ON TABLE
    private.benevolence_retention_policies,
    private.benevolence_case_retention_snapshots,
    private.benevolence_retention_holds,
    private.benevolence_retention_scheduler_state,
    private.benevolence_retention_audit
FROM PUBLIC, anon, authenticated, service_role;

COMMENT ON TABLE private.benevolence_retention_policies IS
    'Church/controller-approved per-class periods. No default or seeded duration exists.';
COMMENT ON TABLE private.benevolence_case_retention_snapshots IS
    'Immutable policy/version snapshots captured at intake. Expiry starts only when the case is formally closed.';
COMMENT ON TABLE private.benevolence_retention_scheduler_state IS
    'Trusted service-only scheduler attestation and successful purge heartbeat. Defaults to not configured.';
COMMENT ON TABLE private.benevolence_retention_audit IS
    'Aggregated per-run and per-class purge counts only. No case identifiers, beneficiary identities, narrative, assessment content or financial data are stored.';

CREATE FUNCTION private.benevolence_retention_policy_is_ready(
    p_church_id uuid,
    p_policy_version text
)
RETURNS boolean
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_count integer;
    v_narrative integer;
    v_assessment integer;
    v_assignment integer;
    v_case_index integer;
    v_max_other integer;
BEGIN
    IF p_church_id IS NULL OR p_policy_version IS NULL THEN
        RETURN false;
    END IF;

    SELECT pg_catalog.count(*)::integer,
           pg_catalog.max(p.retention_days) FILTER (WHERE p.record_class_code = 'case_narrative'),
           pg_catalog.max(p.retention_days) FILTER (WHERE p.record_class_code = 'assessment'),
           pg_catalog.max(p.retention_days) FILTER (WHERE p.record_class_code = 'assignment_history'),
           pg_catalog.max(p.retention_days) FILTER (WHERE p.record_class_code = 'case_index'),
           pg_catalog.max(p.retention_days) FILTER (WHERE p.record_class_code <> 'case_index')
      INTO v_count, v_narrative, v_assessment, v_assignment, v_case_index, v_max_other
      FROM private.benevolence_retention_policies AS p
     WHERE p.church_id = p_church_id
       AND p.policy_version = p_policy_version
       AND p.approved_at IS NOT NULL
       AND p.start_event_code = 'case_closed';

    IF v_count <> 7
       OR v_narrative IS NULL
       OR v_assessment IS NULL
       OR v_assignment IS NULL
       OR v_case_index IS NULL
       OR v_max_other IS NULL THEN
        RETURN false;
    END IF;

    -- Preserve restrictive foreign-key ordering: assignments outlive
    -- information exchanges and assessments; case index outlives all classes.
    RETURN v_assignment >= GREATEST(v_narrative, v_assessment)
       AND v_case_index >= v_max_other;
END;
$function$;

CREATE FUNCTION private.benevolence_retention_scheduler_is_ready()
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
    SELECT EXISTS (
        SELECT 1
          FROM private.benevolence_retention_scheduler_state AS scheduler
         WHERE scheduler.singleton_id IS TRUE
           AND scheduler.is_configured IS TRUE
           AND scheduler.last_successful_run_at >=
               pg_catalog.statement_timestamp() - interval '24 hours'
    );
$function$;

CREATE FUNCTION private.benevolence_snapshot_case_retention(
    p_church_id uuid,
    p_case_id uuid,
    p_policy_version text
)
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_count integer;
BEGIN
    IF NOT private.benevolence_retention_policy_is_ready(p_church_id, p_policy_version) THEN
        RAISE EXCEPTION 'The approved Benevolence record-class retention schedule is incomplete or invalid'
            USING ERRCODE = '42501';
    END IF;

    INSERT INTO private.benevolence_case_retention_snapshots (
        church_id, case_id, record_class_code,
        policy_version_snapshot, retention_days_snapshot
    )
    SELECT p_church_id, p_case_id, p.record_class_code,
           p.policy_version, p.retention_days
      FROM private.benevolence_retention_policies AS p
     WHERE p.church_id = p_church_id
       AND p.policy_version = p_policy_version
       AND p.approved_at IS NOT NULL
       AND p.start_event_code = 'case_closed';

    GET DIAGNOSTICS v_count = ROW_COUNT;
    IF v_count <> 7 THEN
        RAISE EXCEPTION 'The complete Benevolence record-class policy could not be snapshotted'
            USING ERRCODE = '23514';
    END IF;
    RETURN v_count;
END;
$function$;

CREATE FUNCTION private.benevolence_case_close_clock()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = ''
AS $function$
BEGIN
    IF NEW.status IN ('closed', 'declined', 'withdrawn')
       AND OLD.status NOT IN ('closed', 'declined', 'withdrawn') THEN
        NEW.closed_at := COALESCE(NEW.closed_at, pg_catalog.clock_timestamp());
    ELSIF OLD.closed_at IS NOT NULL
       AND NEW.status NOT IN ('closed', 'declined', 'withdrawn') THEN
        RAISE EXCEPTION 'A closed Benevolence case cannot be reopened by this workflow'
            USING ERRCODE = '42501';
    END IF;
    RETURN NEW;
END;
$function$;

CREATE FUNCTION private.benevolence_start_case_retention()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_count integer;
BEGIN
    IF NEW.closed_at IS NULL OR OLD.closed_at IS NOT NULL THEN
        RETURN NEW;
    END IF;

    UPDATE private.benevolence_case_retention_snapshots AS snapshot
       SET retention_started_at = NEW.closed_at,
           expires_at = NEW.closed_at
               + pg_catalog.make_interval(days => snapshot.retention_days_snapshot)
     WHERE snapshot.church_id = NEW.church_id
       AND snapshot.case_id = NEW.id
       AND snapshot.retention_started_at IS NULL
       AND snapshot.expires_at IS NULL;

    GET DIAGNOSTICS v_count = ROW_COUNT;
    IF v_count <> 7 THEN
        RAISE EXCEPTION 'Case closure requires all seven retention class snapshots'
            USING ERRCODE = '23514';
    END IF;
    RETURN NEW;
END;
$function$;

CREATE TRIGGER benevolence_cases_close_clock
    BEFORE UPDATE OF status ON private.benevolence_cases
    FOR EACH ROW
    EXECUTE FUNCTION private.benevolence_case_close_clock();

CREATE TRIGGER benevolence_cases_start_retention
    AFTER UPDATE ON private.benevolence_cases
    FOR EACH ROW
    WHEN (OLD.closed_at IS DISTINCT FROM NEW.closed_at)
    EXECUTE FUNCTION private.benevolence_start_case_retention();

-- Permit immutable consent/event deletion only inside the SECURITY DEFINER
-- retention worker transaction, never from a client-settable GUC alone.
CREATE OR REPLACE FUNCTION private.benevolence_reject_immutable_change()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = ''
AS $function$
BEGIN
    IF TG_OP = 'DELETE'
       AND CURRENT_USER = 'postgres'
       AND pg_catalog.current_setting('app.benevolence_retention_purge', true) = 'on' THEN
        RETURN OLD;
    END IF;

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

    RAISE EXCEPTION 'Benevolence consent and event evidence is append-only except worker-controlled retention purge and identity anonymization'
        USING ERRCODE = '42501';
END;
$function$;

CREATE FUNCTION public.benevolence_set_retention_scheduler_configured(
    p_is_configured boolean
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
BEGIN
    IF auth.role() IS DISTINCT FROM 'service_role' THEN
        RAISE EXCEPTION 'Only the trusted service role may attest to Benevolence retention scheduler configuration'
            USING ERRCODE = '42501';
    END IF;
    IF p_is_configured IS NULL THEN
        RAISE EXCEPTION 'A configured or disabled scheduler state is required'
            USING ERRCODE = '22023';
    END IF;

    UPDATE private.benevolence_retention_scheduler_state
       SET is_configured = p_is_configured,
           last_successful_run_at = NULL,
           last_processed_count = 0,
           updated_at = pg_catalog.clock_timestamp()
     WHERE singleton_id IS TRUE;
END;
$function$;

CREATE FUNCTION public.benevolence_purge_expired_records(
    p_limit integer DEFAULT 100
)
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_run_id uuid := pg_catalog.gen_random_uuid();
    v_now timestamptz := pg_catalog.clock_timestamp();
    v_limit integer := LEAST(GREATEST(COALESCE(p_limit, 100), 1), 250);
    v_configured boolean;
    v_snapshot record;
    v_rows integer;
    v_rows_total integer;
    v_processed integer := 0;
BEGIN
    IF auth.role() IS DISTINCT FROM 'service_role' THEN
        RAISE EXCEPTION 'Only the trusted service role may purge Benevolence retention records'
            USING ERRCODE = '42501';
    END IF;

    SELECT scheduler.is_configured
      INTO v_configured
      FROM private.benevolence_retention_scheduler_state AS scheduler
     WHERE scheduler.singleton_id IS TRUE
     FOR UPDATE;

    IF v_configured IS DISTINCT FROM true THEN
        RAISE EXCEPTION 'Benevolence retention scheduler is not configured'
            USING ERRCODE = '42501';
    END IF;

    PERFORM pg_catalog.set_config('app.benevolence_retention_purge', 'on', true);

    FOR v_snapshot IN
        SELECT snapshot.church_id, snapshot.case_id,
               snapshot.record_class_code, snapshot.policy_version_snapshot
          FROM private.benevolence_case_retention_snapshots AS snapshot
          JOIN private.benevolence_cases AS case_row
            ON case_row.church_id = snapshot.church_id
           AND case_row.id = snapshot.case_id
         WHERE snapshot.purged_at IS NULL
           AND snapshot.expires_at IS NOT NULL
           AND snapshot.expires_at <= v_now
           AND case_row.closed_at IS NOT NULL
           AND case_row.status IN ('closed', 'declined', 'withdrawn')
           AND NOT EXISTS (
               SELECT 1 FROM private.benevolence_retention_holds AS hold_row
                WHERE hold_row.church_id = snapshot.church_id
                  AND hold_row.case_id = snapshot.case_id
                  AND hold_row.record_class_code = snapshot.record_class_code
                  AND hold_row.released_at IS NULL
           )
         -- Dependency priority precedes wall-clock expiry so a single
         -- batch cannot select a parent class ahead of its due children.
         ORDER BY CASE snapshot.record_class_code
                 WHEN 'case_narrative' THEN 1
                 WHEN 'assessment' THEN 2
                 WHEN 'consent_evidence' THEN 3
                 WHEN 'identity_link' THEN 4
                 WHEN 'assignment_history' THEN 5
                 WHEN 'case_lifecycle_audit' THEN 6
                 WHEN 'case_index' THEN 7
                 ELSE 99
             END,
             snapshot.expires_at,
             snapshot.case_id
         LIMIT v_limit
         FOR UPDATE OF snapshot SKIP LOCKED
    LOOP
        v_rows_total := 0;

        IF v_snapshot.record_class_code = 'case_narrative' THEN
            DELETE FROM private.benevolence_information_responses
             WHERE church_id = v_snapshot.church_id
               AND case_id = v_snapshot.case_id;
            GET DIAGNOSTICS v_rows = ROW_COUNT;
            v_rows_total := v_rows_total + v_rows;

            DELETE FROM private.benevolence_information_requests
             WHERE church_id = v_snapshot.church_id
               AND case_id = v_snapshot.case_id;
            GET DIAGNOSTICS v_rows = ROW_COUNT;
            v_rows_total := v_rows_total + v_rows;

            DELETE FROM private.benevolence_case_private_details
             WHERE church_id = v_snapshot.church_id
               AND case_id = v_snapshot.case_id;
            GET DIAGNOSTICS v_rows = ROW_COUNT;
            v_rows_total := v_rows_total + v_rows;

        ELSIF v_snapshot.record_class_code = 'assessment' THEN
            DELETE FROM private.benevolence_assessments
             WHERE church_id = v_snapshot.church_id
               AND case_id = v_snapshot.case_id;
            GET DIAGNOSTICS v_rows = ROW_COUNT;
            v_rows_total := v_rows_total + v_rows;

        ELSIF v_snapshot.record_class_code = 'consent_evidence' THEN
            DELETE FROM private.benevolence_consent_snapshots
             WHERE church_id = v_snapshot.church_id
               AND case_id = v_snapshot.case_id;
            GET DIAGNOSTICS v_rows = ROW_COUNT;
            v_rows_total := v_rows_total + v_rows;

        ELSIF v_snapshot.record_class_code = 'identity_link' THEN
            UPDATE private.benevolence_cases
               SET requester_profile_id = NULL
             WHERE church_id = v_snapshot.church_id
               AND id = v_snapshot.case_id
               AND requester_profile_id IS NOT NULL;
            GET DIAGNOSTICS v_rows = ROW_COUNT;
            v_rows_total := v_rows_total + v_rows;

            UPDATE private.benevolence_assignments
               SET assignee_profile_id = NULL,
                   assigned_by_profile_id = NULL,
                   revoked_by_profile_id = NULL
             WHERE church_id = v_snapshot.church_id
               AND case_id = v_snapshot.case_id
               AND (assignee_profile_id IS NOT NULL
                    OR assigned_by_profile_id IS NOT NULL
                    OR revoked_by_profile_id IS NOT NULL);
            GET DIAGNOSTICS v_rows = ROW_COUNT;
            v_rows_total := v_rows_total + v_rows;

            UPDATE private.benevolence_assessments
               SET assessor_profile_id = NULL
             WHERE church_id = v_snapshot.church_id
               AND case_id = v_snapshot.case_id
               AND assessor_profile_id IS NOT NULL;
            GET DIAGNOSTICS v_rows = ROW_COUNT;
            v_rows_total := v_rows_total + v_rows;

            UPDATE private.benevolence_information_requests
               SET requested_by_profile_id = NULL
             WHERE church_id = v_snapshot.church_id
               AND case_id = v_snapshot.case_id
               AND requested_by_profile_id IS NOT NULL;
            GET DIAGNOSTICS v_rows = ROW_COUNT;
            v_rows_total := v_rows_total + v_rows;

            UPDATE private.benevolence_information_responses
               SET responder_profile_id = NULL
             WHERE church_id = v_snapshot.church_id
               AND case_id = v_snapshot.case_id
               AND responder_profile_id IS NOT NULL;
            GET DIAGNOSTICS v_rows = ROW_COUNT;
            v_rows_total := v_rows_total + v_rows;

            UPDATE private.benevolence_consent_snapshots
               SET accepted_by_profile_id = NULL
             WHERE church_id = v_snapshot.church_id
               AND case_id = v_snapshot.case_id
               AND accepted_by_profile_id IS NOT NULL;
            GET DIAGNOSTICS v_rows = ROW_COUNT;
            v_rows_total := v_rows_total + v_rows;

            UPDATE private.benevolence_case_events
               SET actor_profile_id = NULL
             WHERE church_id = v_snapshot.church_id
               AND case_id = v_snapshot.case_id
               AND actor_profile_id IS NOT NULL;
            GET DIAGNOSTICS v_rows = ROW_COUNT;
            v_rows_total := v_rows_total + v_rows;

        ELSIF v_snapshot.record_class_code = 'assignment_history' THEN
            IF EXISTS (
                SELECT 1
                  FROM private.benevolence_case_retention_snapshots AS dependency
                 WHERE dependency.church_id = v_snapshot.church_id
                   AND dependency.case_id = v_snapshot.case_id
                   AND dependency.record_class_code IN ('case_narrative', 'assessment')
                   AND dependency.purged_at IS NULL
            ) THEN
                CONTINUE;
            END IF;

            DELETE FROM private.benevolence_assignments
             WHERE church_id = v_snapshot.church_id
               AND case_id = v_snapshot.case_id;
            GET DIAGNOSTICS v_rows = ROW_COUNT;
            v_rows_total := v_rows_total + v_rows;

        ELSIF v_snapshot.record_class_code = 'case_lifecycle_audit' THEN
            DELETE FROM private.benevolence_case_events
             WHERE church_id = v_snapshot.church_id
               AND case_id = v_snapshot.case_id;
            GET DIAGNOSTICS v_rows = ROW_COUNT;
            v_rows_total := v_rows_total + v_rows;

        ELSIF v_snapshot.record_class_code = 'case_index' THEN
            IF EXISTS (
                SELECT 1
                  FROM private.benevolence_case_retention_snapshots AS dependency
                 WHERE dependency.church_id = v_snapshot.church_id
                   AND dependency.case_id = v_snapshot.case_id
                   AND dependency.record_class_code <> 'case_index'
                   AND dependency.purged_at IS NULL
            ) OR EXISTS (
                SELECT 1
                  FROM private.benevolence_retention_holds AS hold_row
                 WHERE hold_row.church_id = v_snapshot.church_id
                   AND hold_row.case_id = v_snapshot.case_id
                   AND hold_row.released_at IS NULL
            ) THEN
                CONTINUE;
            END IF;

            DELETE FROM private.benevolence_retention_holds
             WHERE church_id = v_snapshot.church_id
               AND case_id = v_snapshot.case_id;

            DELETE FROM private.benevolence_cases
             WHERE church_id = v_snapshot.church_id
               AND id = v_snapshot.case_id;
            GET DIAGNOSTICS v_rows = ROW_COUNT;
            v_rows_total := v_rows_total + v_rows;
        END IF;

        IF v_snapshot.record_class_code <> 'case_index' THEN
            UPDATE private.benevolence_case_retention_snapshots
               SET purged_at = v_now,
                   rows_purged = v_rows_total
             WHERE church_id = v_snapshot.church_id
               AND case_id = v_snapshot.case_id
               AND record_class_code = v_snapshot.record_class_code
               AND purged_at IS NULL;
        END IF;

        INSERT INTO private.benevolence_retention_audit (
            run_id, church_id, record_class_code,
            policy_version, action_code, cases_processed, rows_affected, occurred_at
        ) VALUES (
            v_run_id, v_snapshot.church_id, v_snapshot.record_class_code,
            v_snapshot.policy_version_snapshot,
            CASE WHEN v_snapshot.record_class_code = 'identity_link'
                 THEN 'anonymized'
                 WHEN v_snapshot.record_class_code = 'case_index'
                 THEN 'case_purged'
                 ELSE 'deleted' END,
            1, v_rows_total, v_now
        )
        ON CONFLICT (run_id, church_id, record_class_code)
        DO UPDATE SET
            cases_processed = private.benevolence_retention_audit.cases_processed + 1,
            rows_affected = private.benevolence_retention_audit.rows_affected + EXCLUDED.rows_affected,
            occurred_at = GREATEST(
                private.benevolence_retention_audit.occurred_at,
                EXCLUDED.occurred_at
            );

        v_processed := v_processed + 1;
    END LOOP;

    PERFORM pg_catalog.set_config('app.benevolence_retention_purge', 'off', true);

    UPDATE private.benevolence_retention_scheduler_state
       SET last_successful_run_at = v_now,
           last_processed_count = v_processed,
           updated_at = v_now
     WHERE singleton_id IS TRUE
       AND is_configured IS TRUE;

    RETURN v_processed;
END;
$function$;

-- The two W2 access/submission RPCs use the trusted scheduler state and
-- require a complete approved class policy. The legacy per-church heartbeat
-- is retained as a deprecated column but is no longer authoritative.

CREATE OR REPLACE FUNCTION public.benevolence_get_my_access()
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
       AND private.benevolence_retention_policy_is_ready(
           v_church_id, v_settings.retention_policy_version
       )
       AND private.benevolence_retention_scheduler_is_ready();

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

CREATE OR REPLACE FUNCTION public.benevolence_submit_request(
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
       OR NOT private.benevolence_retention_policy_is_ready(
           v_church_id, v_settings.retention_policy_version
       )
       OR NOT private.benevolence_retention_scheduler_is_ready() THEN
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

    -- Snapshot every approved record-class duration atomically with intake.
    PERFORM private.benevolence_snapshot_case_retention(
        v_church_id, v_case_id, v_settings.retention_policy_version
    );

    RETURN QUERY SELECT v_case_id, p_category_code, v_submitted_at;
END;
$function$;

-- The browser receives only this caller's eligibility, feature gates and
-- explicit capabilities. It never reads appointment/settings tables directly.


ALTER FUNCTION private.benevolence_retention_policy_is_ready(uuid, text) OWNER TO postgres;
ALTER FUNCTION private.benevolence_retention_scheduler_is_ready() OWNER TO postgres;
ALTER FUNCTION private.benevolence_snapshot_case_retention(uuid, uuid, text) OWNER TO postgres;
ALTER FUNCTION private.benevolence_case_close_clock() OWNER TO postgres;
ALTER FUNCTION private.benevolence_start_case_retention() OWNER TO postgres;
ALTER FUNCTION public.benevolence_set_retention_scheduler_configured(boolean) OWNER TO postgres;
ALTER FUNCTION public.benevolence_purge_expired_records(integer) OWNER TO postgres;

REVOKE ALL ON FUNCTION private.benevolence_retention_policy_is_ready(uuid, text) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION private.benevolence_retention_scheduler_is_ready() FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION private.benevolence_snapshot_case_retention(uuid, uuid, text) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION private.benevolence_case_close_clock() FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION private.benevolence_start_case_retention() FROM PUBLIC, anon, authenticated, service_role;

REVOKE ALL ON FUNCTION public.benevolence_set_retention_scheduler_configured(boolean) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.benevolence_purge_expired_records(integer) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.benevolence_set_retention_scheduler_configured(boolean) TO service_role;
GRANT EXECUTE ON FUNCTION public.benevolence_purge_expired_records(integer) TO service_role;

COMMENT ON COLUMN private.benevolence_church_settings.retention_worker_heartbeat_at IS
    'Deprecated by W2.1. The authoritative heartbeat is private.benevolence_retention_scheduler_state and can only be advanced by the trusted service worker.';
COMMENT ON FUNCTION public.benevolence_purge_expired_records(integer) IS
    'Service-role-only, bounded, idempotent per-class retention worker. No data is purged from open cases; the transaction refreshes heartbeat only after successful completion.';

