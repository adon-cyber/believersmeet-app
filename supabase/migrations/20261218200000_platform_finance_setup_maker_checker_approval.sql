-- Independent maker/checker approval for platform finance setup.
-- A submitted configuration is frozen as an immutable snapshot. A different
-- authenticated Super Admin must approve or reject it. Approval never enables posting.

BEGIN;

DO $preflight$
BEGIN
    IF pg_catalog.to_regclass('private.platform_finance_settings') IS NULL
       OR pg_catalog.to_regclass('private.platform_finance_audit_log') IS NULL
       OR pg_catalog.to_regclass('private.platform_finance_currencies') IS NULL
       OR pg_catalog.to_regprocedure('public.platform_finance_update_setup(text,text,integer,integer,text)') IS NULL
       OR pg_catalog.to_regprocedure('public.platform_finance_get_setup_review()') IS NULL
       OR pg_catalog.to_regprocedure('auth.uid()') IS NULL
       OR pg_catalog.to_regprocedure('public.is_super_admin()') IS NULL THEN
        RAISE EXCEPTION 'Apply the platform finance foundation, settings and review RPC migrations before maker/checker approval.';
    END IF;

    IF pg_catalog.to_regclass('private.platform_finance_setup_approvals') IS NOT NULL
       OR pg_catalog.to_regprocedure('public.platform_finance_approve_setup(uuid,text)') IS NOT NULL
       OR pg_catalog.to_regprocedure('public.platform_finance_reject_setup(uuid,text)') IS NOT NULL THEN
        RAISE EXCEPTION 'Platform finance setup approval objects already exist; reconcile before applying this migration.';
    END IF;
END;
$preflight$;

-- ---------------------------------------------------------------------------
-- 1. Immutable submission snapshots and independent decision metadata.
-- ---------------------------------------------------------------------------
CREATE TABLE private.platform_finance_setup_approvals (
    setup_approval_id uuid PRIMARY KEY DEFAULT pg_catalog.gen_random_uuid(),
    revision_no bigint GENERATED ALWAYS AS IDENTITY UNIQUE,
    submitted_by uuid NOT NULL,
    submitted_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp(),
    legal_entity_name text NOT NULL,
    functional_currency_code text NOT NULL,
    timezone_name text NOT NULL,
    fiscal_year_start_month smallint NOT NULL,
    fx_rate_max_age_days smallint,
    change_reason text NOT NULL,
    status text NOT NULL DEFAULT 'pending',
    approved_by uuid,
    approved_at timestamptz,
    approval_reason text,
    rejected_by uuid,
    rejected_at timestamptz,
    rejection_reason text,

    CONSTRAINT platform_finance_setup_approvals_currency_fk
        FOREIGN KEY (functional_currency_code)
        REFERENCES private.platform_finance_currencies(currency_code)
        ON UPDATE RESTRICT ON DELETE RESTRICT,
    CONSTRAINT platform_finance_setup_approvals_entity_chk
        CHECK (length(pg_catalog.btrim(legal_entity_name)) BETWEEN 1 AND 200),
    CONSTRAINT platform_finance_setup_approvals_timezone_chk
        CHECK (length(pg_catalog.btrim(timezone_name)) BETWEEN 1 AND 100),
    CONSTRAINT platform_finance_setup_approvals_fiscal_month_chk
        CHECK (fiscal_year_start_month BETWEEN 1 AND 12),
    CONSTRAINT platform_finance_setup_approvals_fx_age_chk
        CHECK (fx_rate_max_age_days IS NULL OR fx_rate_max_age_days BETWEEN 0 AND 365),
    CONSTRAINT platform_finance_setup_approvals_reason_chk
        CHECK (length(pg_catalog.btrim(change_reason)) BETWEEN 1 AND 500),
    CONSTRAINT platform_finance_setup_approvals_decision_reason_chk
        CHECK (
            (approval_reason IS NULL OR length(pg_catalog.btrim(approval_reason)) BETWEEN 1 AND 500)
            AND
            (rejection_reason IS NULL OR length(pg_catalog.btrim(rejection_reason)) BETWEEN 1 AND 500)
        ),
    CONSTRAINT platform_finance_setup_approvals_status_chk
        CHECK (status IN ('pending','approved','rejected','superseded')),
    CONSTRAINT platform_finance_setup_approvals_lifecycle_chk
        CHECK (
            (
                status = 'pending'
                AND approved_by IS NULL AND approved_at IS NULL AND approval_reason IS NULL
                AND rejected_by IS NULL AND rejected_at IS NULL AND rejection_reason IS NULL
            )
            OR
            (
                status = 'approved'
                AND approved_by IS NOT NULL AND approved_at IS NOT NULL
                AND approved_by <> submitted_by
                AND approval_reason IS NOT NULL
                AND rejected_by IS NULL AND rejected_at IS NULL AND rejection_reason IS NULL
            )
            OR
            (
                status = 'rejected'
                AND rejected_by IS NOT NULL AND rejected_at IS NOT NULL
                AND rejected_by <> submitted_by
                AND rejection_reason IS NOT NULL
                AND approved_by IS NULL AND approved_at IS NULL AND approval_reason IS NULL
            )
            OR
            (
                status = 'superseded'
                AND approved_by IS NULL AND approved_at IS NULL AND approval_reason IS NULL
                AND rejected_by IS NULL AND rejected_at IS NULL AND rejection_reason IS NULL
            )
        )
);

CREATE UNIQUE INDEX platform_finance_setup_approvals_one_pending_idx
    ON private.platform_finance_setup_approvals ((status))
    WHERE status = 'pending';

CREATE INDEX platform_finance_setup_approvals_revision_idx
    ON private.platform_finance_setup_approvals (revision_no DESC);

-- ---------------------------------------------------------------------------
-- 2. Guard immutable submission data and one-way decision transitions.
-- ---------------------------------------------------------------------------
CREATE FUNCTION private.platform_finance_setup_approval_guard()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = ''
AS $function$
BEGIN
    IF TG_OP = 'DELETE' THEN
        RAISE EXCEPTION 'Platform finance setup approval history cannot be deleted.';
    ELSIF TG_OP = 'INSERT' THEN
        IF NEW.status <> 'pending'
           OR NEW.submitted_by IS NULL
           OR NEW.submitted_at IS NULL
           OR NULLIF(pg_catalog.btrim(NEW.change_reason), '') IS NULL
           OR NEW.approved_by IS NOT NULL OR NEW.approved_at IS NOT NULL OR NEW.approval_reason IS NOT NULL
           OR NEW.rejected_by IS NOT NULL OR NEW.rejected_at IS NOT NULL OR NEW.rejection_reason IS NOT NULL THEN
            RAISE EXCEPTION 'A setup approval must begin as a complete pending submission without decision metadata.';
        END IF;
        RETURN NEW;
    END IF;

    IF NEW.setup_approval_id IS DISTINCT FROM OLD.setup_approval_id
       OR NEW.revision_no IS DISTINCT FROM OLD.revision_no
       OR NEW.submitted_by IS DISTINCT FROM OLD.submitted_by
       OR NEW.submitted_at IS DISTINCT FROM OLD.submitted_at
       OR NEW.legal_entity_name IS DISTINCT FROM OLD.legal_entity_name
       OR NEW.functional_currency_code IS DISTINCT FROM OLD.functional_currency_code
       OR NEW.timezone_name IS DISTINCT FROM OLD.timezone_name
       OR NEW.fiscal_year_start_month IS DISTINCT FROM OLD.fiscal_year_start_month
       OR NEW.fx_rate_max_age_days IS DISTINCT FROM OLD.fx_rate_max_age_days
       OR NEW.change_reason IS DISTINCT FROM OLD.change_reason THEN
        RAISE EXCEPTION 'A submitted platform finance setup snapshot is immutable.';
    END IF;

    IF OLD.status <> 'pending'
       OR NEW.status NOT IN ('approved','rejected','superseded') THEN
        RAISE EXCEPTION 'Only a pending setup submission may receive one final decision.';
    END IF;

    IF NEW.status = 'approved' THEN
        IF NEW.approved_by IS NULL OR NEW.approved_at IS NULL
           OR NEW.approved_by = NEW.submitted_by
           OR NULLIF(pg_catalog.btrim(NEW.approval_reason), '') IS NULL
           OR NEW.rejected_by IS NOT NULL OR NEW.rejected_at IS NOT NULL OR NEW.rejection_reason IS NOT NULL THEN
            RAISE EXCEPTION 'Setup approval requires a distinct checker, timestamp and reason.';
        END IF;
    ELSIF NEW.status = 'rejected' THEN
        IF NEW.rejected_by IS NULL OR NEW.rejected_at IS NULL
           OR NEW.rejected_by = NEW.submitted_by
           OR NULLIF(pg_catalog.btrim(NEW.rejection_reason), '') IS NULL
           OR NEW.approved_by IS NOT NULL OR NEW.approved_at IS NOT NULL OR NEW.approval_reason IS NOT NULL THEN
            RAISE EXCEPTION 'Returning setup for changes requires a distinct checker, timestamp and reason.';
        END IF;
    ELSE
        IF NEW.approved_by IS NOT NULL OR NEW.approved_at IS NOT NULL OR NEW.approval_reason IS NOT NULL
           OR NEW.rejected_by IS NOT NULL OR NEW.rejected_at IS NOT NULL OR NEW.rejection_reason IS NOT NULL THEN
            RAISE EXCEPTION 'A superseded setup submission cannot contain approval or rejection metadata.';
        END IF;
    END IF;

    RETURN NEW;
END;
$function$;

CREATE TRIGGER platform_finance_setup_approval_guard_trg
BEFORE INSERT OR UPDATE OR DELETE ON private.platform_finance_setup_approvals
FOR EACH ROW EXECUTE FUNCTION private.platform_finance_setup_approval_guard();

-- Dedicated audit adapter adds the setup approval UUID as the entity key
-- without changing the already-deployed generic finance audit trigger.
CREATE FUNCTION private.platform_finance_setup_approval_audit_row()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = ''
AS $function$
DECLARE
    v_row jsonb;
    v_actor_text text;
    v_actor uuid;
BEGIN
    v_row := CASE WHEN TG_OP = 'DELETE' THEN pg_catalog.to_jsonb(OLD) ELSE pg_catalog.to_jsonb(NEW) END;

    v_actor_text := COALESCE(
        NULLIF(pg_catalog.current_setting('app.platform_finance_actor_user_id', true), ''),
        NULLIF(pg_catalog.current_setting('request.jwt.claim.sub', true), '')
    );
    IF v_actor_text ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' THEN
        v_actor := v_actor_text::uuid;
    END IF;

    INSERT INTO private.platform_finance_audit_log (
        actor_user_id, database_role, action, entity_type, entity_id,
        reason, before_data, after_data
    ) VALUES (
        v_actor, CURRENT_USER, TG_OP, 'platform_finance_setup_approvals',
        v_row ->> 'setup_approval_id',
        NULLIF(pg_catalog.current_setting('app.platform_finance_reason', true), ''),
        CASE WHEN TG_OP IN ('UPDATE','DELETE') THEN pg_catalog.to_jsonb(OLD) END,
        CASE WHEN TG_OP IN ('INSERT','UPDATE') THEN pg_catalog.to_jsonb(NEW) END
    );

    IF TG_OP = 'DELETE' THEN
        RETURN OLD;
    END IF;
    RETURN NEW;
END;
$function$;

CREATE TRIGGER platform_finance_setup_approvals_audit_trg
AFTER INSERT OR UPDATE OR DELETE ON private.platform_finance_setup_approvals
FOR EACH ROW EXECUTE FUNCTION private.platform_finance_setup_approval_audit_row();

-- ---------------------------------------------------------------------------
-- 3. Replace setup save with atomic submission creation.
--    The previous typed arguments and authorization contract remain unchanged.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.platform_finance_update_setup(
    p_legal_entity_name text,
    p_timezone_name text,
    p_fiscal_year_start_month integer,
    p_fx_rate_max_age_days integer,
    p_change_reason text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_actor uuid;
    v_legal_entity_name text;
    v_timezone_name text;
    v_change_reason text;
    v_settings private.platform_finance_settings%ROWTYPE;
    v_pending private.platform_finance_setup_approvals%ROWTYPE;
    v_new_request private.platform_finance_setup_approvals%ROWTYPE;
    v_posted_count bigint;
    v_has_pending boolean := false;
BEGIN
    v_actor := auth.uid();

    IF v_actor IS NULL THEN
        RAISE EXCEPTION 'A signed-in session is required.'
            USING ERRCODE = '28000';
    END IF;

    IF public.is_super_admin() IS DISTINCT FROM TRUE THEN
        RAISE EXCEPTION 'Platform Super Admin access is required.'
            USING ERRCODE = '42501';
    END IF;

    v_legal_entity_name := pg_catalog.btrim(p_legal_entity_name);
    IF v_legal_entity_name IS NULL
       OR pg_catalog.length(v_legal_entity_name) NOT BETWEEN 1 AND 200 THEN
        RAISE EXCEPTION 'Legal entity name must contain 1 to 200 characters.'
            USING ERRCODE = '22023';
    END IF;

    v_timezone_name := pg_catalog.btrim(p_timezone_name);
    IF v_timezone_name IS NULL
       OR pg_catalog.length(v_timezone_name) NOT BETWEEN 1 AND 100
       OR NOT EXISTS (
            SELECT 1 FROM pg_catalog.pg_timezone_names z WHERE z.name = v_timezone_name
       ) THEN
        RAISE EXCEPTION 'Select a valid IANA timezone name.'
            USING ERRCODE = '22023';
    END IF;

    IF p_fiscal_year_start_month IS NULL
       OR p_fiscal_year_start_month NOT BETWEEN 1 AND 12 THEN
        RAISE EXCEPTION 'Fiscal-year start month must be between 1 and 12.'
            USING ERRCODE = '22023';
    END IF;

    IF p_fx_rate_max_age_days IS NOT NULL
       AND p_fx_rate_max_age_days NOT BETWEEN 0 AND 365 THEN
        RAISE EXCEPTION 'FX rate maximum age must be between 0 and 365 days, or null until configured.'
            USING ERRCODE = '22023';
    END IF;

    v_change_reason := pg_catalog.btrim(p_change_reason);
    IF v_change_reason IS NULL
       OR pg_catalog.length(v_change_reason) NOT BETWEEN 1 AND 500 THEN
        RAISE EXCEPTION 'A change reason of 1 to 500 characters is required.'
            USING ERRCODE = '22023';
    END IF;

    -- Lock order is settings first, then approval request. Decision RPCs use
    -- the same order to avoid a submission/decision deadlock.
    SELECT s.*
      INTO v_settings
      FROM private.platform_finance_settings s
     WHERE s.singleton_id = 1
     FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Platform finance singleton settings have not been initialized.'
            USING ERRCODE = 'P0002';
    END IF;

    IF v_settings.setup_status = 'suspended' THEN
        RAISE EXCEPTION 'Suspended platform finance setup requires a separate recovery approval.'
            USING ERRCODE = 'P0001';
    END IF;

    SELECT count(*) INTO v_posted_count
      FROM private.platform_finance_journals j
     WHERE j.status = 'posted';

    IF v_posted_count > 0 THEN
        RAISE EXCEPTION 'Platform setup cannot be changed after posted journals exist; use a separately approved accounting change process.'
            USING ERRCODE = 'P0001';
    END IF;

    SELECT r.*
      INTO v_pending
      FROM private.platform_finance_setup_approvals r
     WHERE r.status = 'pending'
     ORDER BY r.revision_no DESC
     LIMIT 1
     FOR UPDATE;
    v_has_pending := FOUND;

    IF v_has_pending
       AND v_settings.legal_entity_name IS NOT DISTINCT FROM v_legal_entity_name
       AND v_settings.timezone_name IS NOT DISTINCT FROM v_timezone_name
       AND v_settings.fiscal_year_start_month IS NOT DISTINCT FROM p_fiscal_year_start_month::smallint
       AND v_settings.fx_rate_max_age_days IS NOT DISTINCT FROM p_fx_rate_max_age_days::smallint
       AND v_settings.setup_status = 'configuration_review'
       AND v_pending.legal_entity_name IS NOT DISTINCT FROM v_legal_entity_name
       AND v_pending.timezone_name IS NOT DISTINCT FROM v_timezone_name
       AND v_pending.fiscal_year_start_month IS NOT DISTINCT FROM p_fiscal_year_start_month::smallint
       AND v_pending.fx_rate_max_age_days IS NOT DISTINCT FROM p_fx_rate_max_age_days::smallint
       AND v_pending.functional_currency_code = v_settings.functional_currency_code THEN
        RETURN pg_catalog.jsonb_build_object(
            'legal_entity_name', v_settings.legal_entity_name,
            'timezone_name', v_settings.timezone_name,
            'fiscal_year_start_month', v_settings.fiscal_year_start_month,
            'fx_rate_max_age_days', v_settings.fx_rate_max_age_days,
            'setup_status', v_settings.setup_status,
            'posting_enabled', false,
            'setup_approval_id', v_pending.setup_approval_id,
            'approval_revision', v_pending.revision_no,
            'approval_status', v_pending.status,
            'change_applied', false
        );
    END IF;

    -- A different Super Admin must decide the current maker's pending
    -- submission rather than replacing the request they were asked to review.
    -- The original maker may revise their own pending submission; the request
    -- is then explicitly superseded and a new immutable revision is recorded.
    IF v_has_pending AND v_pending.submitted_by <> v_actor THEN
        RAISE EXCEPTION 'A pending setup submission from another Super Admin must be approved or returned before a new configuration can be submitted.'
            USING ERRCODE = 'P0001';
    END IF;

    -- An identical already-approved configuration is a no-op. A rejected
    -- request, however, may be resubmitted unchanged after addressing feedback.
    IF NOT v_has_pending
       AND v_settings.setup_status = 'ready'
       AND v_settings.legal_entity_name IS NOT DISTINCT FROM v_legal_entity_name
       AND v_settings.timezone_name IS NOT DISTINCT FROM v_timezone_name
       AND v_settings.fiscal_year_start_month IS NOT DISTINCT FROM p_fiscal_year_start_month::smallint
       AND v_settings.fx_rate_max_age_days IS NOT DISTINCT FROM p_fx_rate_max_age_days::smallint THEN
        RETURN pg_catalog.jsonb_build_object(
            'legal_entity_name', v_settings.legal_entity_name,
            'timezone_name', v_settings.timezone_name,
            'fiscal_year_start_month', v_settings.fiscal_year_start_month,
            'fx_rate_max_age_days', v_settings.fx_rate_max_age_days,
            'setup_status', v_settings.setup_status,
            'posting_enabled', false,
            'approval_status', 'approved',
            'change_applied', false
        );
    END IF;

    PERFORM pg_catalog.set_config('app.platform_finance_actor_user_id', v_actor::text, true);
    PERFORM pg_catalog.set_config('app.platform_finance_reason', v_change_reason, true);

    IF v_has_pending THEN
        UPDATE private.platform_finance_setup_approvals
           SET status = 'superseded'
         WHERE setup_approval_id = v_pending.setup_approval_id;
    END IF;

    UPDATE private.platform_finance_settings
       SET legal_entity_name = v_legal_entity_name,
           timezone_name = v_timezone_name,
           fiscal_year_start_month = p_fiscal_year_start_month::smallint,
           fx_rate_max_age_days = p_fx_rate_max_age_days::smallint,
           setup_status = 'configuration_review',
           posting_enabled = false
     WHERE singleton_id = 1
     RETURNING * INTO v_settings;

    INSERT INTO private.platform_finance_setup_approvals (
        submitted_by, legal_entity_name, functional_currency_code,
        timezone_name, fiscal_year_start_month, fx_rate_max_age_days,
        change_reason
    ) VALUES (
        v_actor, v_settings.legal_entity_name, v_settings.functional_currency_code,
        v_settings.timezone_name, v_settings.fiscal_year_start_month,
        v_settings.fx_rate_max_age_days, v_change_reason
    )
    RETURNING * INTO v_new_request;

    RETURN pg_catalog.jsonb_build_object(
        'legal_entity_name', v_settings.legal_entity_name,
        'timezone_name', v_settings.timezone_name,
        'fiscal_year_start_month', v_settings.fiscal_year_start_month,
        'fx_rate_max_age_days', v_settings.fx_rate_max_age_days,
        'setup_status', v_settings.setup_status,
        'posting_enabled', false,
        'setup_approval_id', v_new_request.setup_approval_id,
        'approval_revision', v_new_request.revision_no,
        'approval_status', v_new_request.status,
        'change_applied', true
    );
END;
$function$;

ALTER FUNCTION public.platform_finance_update_setup(text,text,integer,integer,text)
    OWNER TO postgres;
REVOKE ALL ON FUNCTION public.platform_finance_update_setup(text,text,integer,integer,text)
    FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.platform_finance_update_setup(text,text,integer,integer,text)
    TO authenticated;

-- ---------------------------------------------------------------------------
-- 4. Independent checker decisions. Neither RPC accepts a caller-supplied actor.
-- ---------------------------------------------------------------------------
CREATE FUNCTION public.platform_finance_approve_setup(
    p_setup_approval_id uuid,
    p_approval_reason text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_actor uuid;
    v_reason text;
    v_settings private.platform_finance_settings%ROWTYPE;
    v_request private.platform_finance_setup_approvals%ROWTYPE;
    v_posted_count bigint;
BEGIN
    v_actor := auth.uid();
    IF v_actor IS NULL THEN
        RAISE EXCEPTION 'A signed-in session is required.' USING ERRCODE = '28000';
    END IF;
    IF public.is_super_admin() IS DISTINCT FROM TRUE THEN
        RAISE EXCEPTION 'Platform Super Admin access is required.' USING ERRCODE = '42501';
    END IF;

    v_reason := pg_catalog.btrim(p_approval_reason);
    IF p_setup_approval_id IS NULL
       OR v_reason IS NULL
       OR pg_catalog.length(v_reason) NOT BETWEEN 1 AND 500 THEN
        RAISE EXCEPTION 'A setup submission and a 1–500 character approval reason are required.'
            USING ERRCODE = '22023';
    END IF;

    SELECT s.* INTO v_settings
      FROM private.platform_finance_settings s
     WHERE s.singleton_id = 1
     FOR UPDATE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Platform finance singleton settings have not been initialized.'
            USING ERRCODE = 'P0002';
    END IF;

    SELECT r.* INTO v_request
      FROM private.platform_finance_setup_approvals r
     WHERE r.setup_approval_id = p_setup_approval_id
     FOR UPDATE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'The requested setup submission was not found.'
            USING ERRCODE = 'P0002';
    END IF;
    IF v_request.status <> 'pending' THEN
        RAISE EXCEPTION 'Only a pending setup submission can be approved.'
            USING ERRCODE = 'P0001';
    END IF;
    IF v_request.submitted_by = v_actor THEN
        RAISE EXCEPTION 'The setup submitter cannot approve their own submission; an independent Super Admin is required.'
            USING ERRCODE = 'P0001';
    END IF;
    IF v_settings.setup_status <> 'configuration_review'
       OR v_settings.legal_entity_name IS DISTINCT FROM v_request.legal_entity_name
       OR v_settings.functional_currency_code IS DISTINCT FROM v_request.functional_currency_code
       OR v_settings.timezone_name IS DISTINCT FROM v_request.timezone_name
       OR v_settings.fiscal_year_start_month IS DISTINCT FROM v_request.fiscal_year_start_month
       OR v_settings.fx_rate_max_age_days IS DISTINCT FROM v_request.fx_rate_max_age_days
       OR v_settings.posting_enabled IS NOT FALSE THEN
        RAISE EXCEPTION 'The submitted setup no longer matches the current configuration; submit the current configuration for review.'
            USING ERRCODE = 'P0001';
    END IF;

    SELECT count(*) INTO v_posted_count
      FROM private.platform_finance_journals j
     WHERE j.status = 'posted';
    IF v_posted_count > 0 THEN
        RAISE EXCEPTION 'Setup approval is unavailable after platform journals have been posted.'
            USING ERRCODE = 'P0001';
    END IF;

    IF NULLIF(pg_catalog.btrim(v_settings.legal_entity_name), '') IS NULL
       OR v_settings.timezone_name IS NULL
       OR NOT EXISTS (
            SELECT 1 FROM pg_catalog.pg_timezone_names z WHERE z.name = v_settings.timezone_name
       )
       OR v_settings.fiscal_year_start_month NOT BETWEEN 1 AND 12
       OR NOT EXISTS (
            SELECT 1
              FROM private.platform_finance_currencies fc
              JOIN public.accounting_currency_catalog c
                ON c.currency_code = fc.currency_code
             WHERE fc.currency_code = v_settings.functional_currency_code
               AND fc.is_enabled IS TRUE
               AND c.is_current IS TRUE
               AND c.is_platform_supported IS TRUE
               AND c.iso_item_type = 'currency'
               AND c.minor_unit_exponent BETWEEN 0 AND 4
       ) THEN
        RAISE EXCEPTION 'The submitted legal entity, timezone, fiscal calendar or functional currency is not ready for configuration approval.'
            USING ERRCODE = 'P0001';
    END IF;

    PERFORM pg_catalog.set_config('app.platform_finance_actor_user_id', v_actor::text, true);
    PERFORM pg_catalog.set_config('app.platform_finance_reason', v_reason, true);

    UPDATE private.platform_finance_setup_approvals
       SET status = 'approved',
           approved_by = v_actor,
           approved_at = pg_catalog.clock_timestamp(),
           approval_reason = v_reason
     WHERE setup_approval_id = v_request.setup_approval_id
     RETURNING * INTO v_request;

    -- Approval means configuration has passed independent review only.
    -- Posting remains false until a separate future release gate is satisfied.
    UPDATE private.platform_finance_settings
       SET setup_status = 'ready',
           posting_enabled = false
     WHERE singleton_id = 1
     RETURNING * INTO v_settings;

    RETURN pg_catalog.jsonb_build_object(
        'setup_approval_id', v_request.setup_approval_id,
        'approval_revision', v_request.revision_no,
        'approval_status', v_request.status,
        'setup_status', v_settings.setup_status,
        'posting_enabled', v_settings.posting_enabled,
        'decision_applied', true
    );
END;
$function$;

CREATE FUNCTION public.platform_finance_reject_setup(
    p_setup_approval_id uuid,
    p_rejection_reason text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_actor uuid;
    v_reason text;
    v_settings private.platform_finance_settings%ROWTYPE;
    v_request private.platform_finance_setup_approvals%ROWTYPE;
BEGIN
    v_actor := auth.uid();
    IF v_actor IS NULL THEN
        RAISE EXCEPTION 'A signed-in session is required.' USING ERRCODE = '28000';
    END IF;
    IF public.is_super_admin() IS DISTINCT FROM TRUE THEN
        RAISE EXCEPTION 'Platform Super Admin access is required.' USING ERRCODE = '42501';
    END IF;

    v_reason := pg_catalog.btrim(p_rejection_reason);
    IF p_setup_approval_id IS NULL
       OR v_reason IS NULL
       OR pg_catalog.length(v_reason) NOT BETWEEN 1 AND 500 THEN
        RAISE EXCEPTION 'A setup submission and a 1–500 character return reason are required.'
            USING ERRCODE = '22023';
    END IF;

    SELECT s.* INTO v_settings
      FROM private.platform_finance_settings s
     WHERE s.singleton_id = 1
     FOR UPDATE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Platform finance singleton settings have not been initialized.'
            USING ERRCODE = 'P0002';
    END IF;

    SELECT r.* INTO v_request
      FROM private.platform_finance_setup_approvals r
     WHERE r.setup_approval_id = p_setup_approval_id
     FOR UPDATE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'The requested setup submission was not found.'
            USING ERRCODE = 'P0002';
    END IF;
    IF v_request.status <> 'pending' THEN
        RAISE EXCEPTION 'Only a pending setup submission can be returned for changes.'
            USING ERRCODE = 'P0001';
    END IF;
    IF v_request.submitted_by = v_actor THEN
        RAISE EXCEPTION 'The setup submitter cannot return their own submission; an independent Super Admin is required.'
            USING ERRCODE = 'P0001';
    END IF;
    IF v_settings.setup_status <> 'configuration_review'
       OR v_settings.legal_entity_name IS DISTINCT FROM v_request.legal_entity_name
       OR v_settings.functional_currency_code IS DISTINCT FROM v_request.functional_currency_code
       OR v_settings.timezone_name IS DISTINCT FROM v_request.timezone_name
       OR v_settings.fiscal_year_start_month IS DISTINCT FROM v_request.fiscal_year_start_month
       OR v_settings.fx_rate_max_age_days IS DISTINCT FROM v_request.fx_rate_max_age_days
       OR v_settings.posting_enabled IS NOT FALSE THEN
        RAISE EXCEPTION 'The submitted setup no longer matches the current configuration; refresh the review.'
            USING ERRCODE = 'P0001';
    END IF;

    PERFORM pg_catalog.set_config('app.platform_finance_actor_user_id', v_actor::text, true);
    PERFORM pg_catalog.set_config('app.platform_finance_reason', v_reason, true);

    UPDATE private.platform_finance_setup_approvals
       SET status = 'rejected',
           rejected_by = v_actor,
           rejected_at = pg_catalog.clock_timestamp(),
           rejection_reason = v_reason
     WHERE setup_approval_id = v_request.setup_approval_id
     RETURNING * INTO v_request;

    RETURN pg_catalog.jsonb_build_object(
        'setup_approval_id', v_request.setup_approval_id,
        'approval_revision', v_request.revision_no,
        'approval_status', v_request.status,
        'setup_status', v_settings.setup_status,
        'posting_enabled', false,
        'decision_applied', true
    );
END;
$function$;

ALTER FUNCTION public.platform_finance_approve_setup(uuid,text) OWNER TO postgres;
ALTER FUNCTION public.platform_finance_reject_setup(uuid,text) OWNER TO postgres;

REVOKE ALL ON FUNCTION public.platform_finance_approve_setup(uuid,text)
    FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.platform_finance_reject_setup(uuid,text)
    FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.platform_finance_approve_setup(uuid,text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.platform_finance_reject_setup(uuid,text) TO authenticated;

COMMENT ON FUNCTION public.platform_finance_approve_setup(uuid,text) IS
    'Independently approves one pending platform finance setup snapshot. Requires a different Super Admin than the submitter, records a reason and moves setup to ready while preserving posting_enabled=false.';
COMMENT ON FUNCTION public.platform_finance_reject_setup(uuid,text) IS
    'Returns one pending platform finance setup snapshot for changes. Requires a different Super Admin than the submitter and records an immutable decision reason.';

-- ---------------------------------------------------------------------------
-- 5. Extend the one-statement read-only review with latest maker/checker state.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.platform_finance_get_setup_review()
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_actor uuid;
    v_snapshot jsonb;
BEGIN
    v_actor := auth.uid();
    IF v_actor IS NULL THEN
        RAISE EXCEPTION 'A signed-in session is required.' USING ERRCODE = '28000';
    END IF;
    IF public.is_super_admin() IS DISTINCT FROM TRUE THEN
        RAISE EXCEPTION 'Platform Super Admin access is required.' USING ERRCODE = '42501';
    END IF;

    WITH settings_snapshot AS (
        SELECT
            s.singleton_id, s.legal_entity_name, s.functional_currency_code,
            s.timezone_name, s.fiscal_year_start_month, s.fx_rate_max_age_days,
            s.setup_status, s.posting_enabled, s.functional_currency_locked_at,
            s.created_at, s.updated_at,
            fc.is_enabled AS functional_currency_enabled,
            c.is_current AS currency_is_current,
            c.is_platform_supported AS currency_is_platform_supported,
            c.iso_item_type AS currency_iso_item_type,
            c.minor_unit_exponent AS currency_minor_unit_exponent,
            EXISTS (
                SELECT 1 FROM pg_catalog.pg_timezone_names z WHERE z.name = s.timezone_name
            ) AS timezone_is_valid
        FROM private.platform_finance_settings s
        JOIN private.platform_finance_currencies fc
          ON fc.currency_code = s.functional_currency_code
        LEFT JOIN public.accounting_currency_catalog c
          ON c.currency_code = s.functional_currency_code
        WHERE s.singleton_id = 1
    ),
    operational_counts AS (
        SELECT
            (SELECT pg_catalog.count(*) FROM private.platform_finance_currencies c WHERE c.is_enabled IS TRUE) AS enabled_currency_count,
            (SELECT pg_catalog.count(*) FROM private.platform_finance_currencies c) AS provisioned_currency_count,
            (SELECT pg_catalog.count(*) FROM private.platform_finance_accounts a) AS account_count,
            (SELECT pg_catalog.count(*) FROM private.platform_finance_accounts a WHERE a.is_active IS TRUE) AS active_account_count,
            (SELECT pg_catalog.count(*) FROM private.platform_finance_periods p) AS period_count,
            (SELECT pg_catalog.count(*) FROM private.platform_finance_periods p WHERE p.status = 'open') AS open_period_count,
            (SELECT pg_catalog.count(*) FROM private.platform_finance_exchange_rates r WHERE r.status = 'approved') AS approved_fx_rate_count,
            (SELECT pg_catalog.count(*) FROM private.platform_finance_journals j WHERE j.status = 'posted') AS posted_journal_count
    ),
    recent_changes AS (
        SELECT COALESCE(
            pg_catalog.jsonb_agg(
                pg_catalog.jsonb_build_object(
                    'occurred_at', h.occurred_at,
                    'actor_user_id', h.actor_user_id,
                    'action', h.action,
                    'entity_type', h.entity_type,
                    'reason', h.reason
                ) ORDER BY h.audit_id DESC
            ),
            '[]'::jsonb
        ) AS items
        FROM (
            SELECT a.audit_id, a.occurred_at, a.actor_user_id, a.action, a.entity_type, a.reason
              FROM private.platform_finance_audit_log a
             WHERE (a.entity_type = 'platform_finance_settings' AND a.entity_id = '1')
                OR a.entity_type = 'platform_finance_setup_approvals'
             ORDER BY a.audit_id DESC
             LIMIT 10
        ) h
    ),
    latest_setup_approval AS (
        SELECT r.*
          FROM private.platform_finance_setup_approvals r
         ORDER BY r.revision_no DESC
         LIMIT 1
    )
    SELECT pg_catalog.jsonb_build_object(
        'generated_at', pg_catalog.clock_timestamp(),
        'setup', pg_catalog.jsonb_build_object(
            'legal_entity_name', s.legal_entity_name,
            'functional_currency_code', s.functional_currency_code,
            'timezone_name', s.timezone_name,
            'fiscal_year_start_month', s.fiscal_year_start_month,
            'fx_rate_max_age_days', s.fx_rate_max_age_days,
            'setup_status', s.setup_status,
            'posting_enabled', s.posting_enabled,
            'functional_currency_locked_at', s.functional_currency_locked_at,
            'created_at', s.created_at,
            'updated_at', s.updated_at
        ),
        'functional_currency', pg_catalog.jsonb_build_object(
            'currency_code', s.functional_currency_code,
            'is_enabled', s.functional_currency_enabled,
            'is_current_iso_currency', COALESCE(s.currency_is_current, false)
                AND COALESCE(s.currency_is_platform_supported, false)
                AND s.currency_iso_item_type = 'currency',
            'minor_unit_exponent', s.currency_minor_unit_exponent
        ),
        'operational_counts', pg_catalog.jsonb_build_object(
            'enabled_currency_count', c.enabled_currency_count,
            'provisioned_currency_count', c.provisioned_currency_count,
            'account_count', c.account_count,
            'active_account_count', c.active_account_count,
            'period_count', c.period_count,
            'open_period_count', c.open_period_count,
            'approved_fx_rate_count', c.approved_fx_rate_count,
            'posted_journal_count', c.posted_journal_count
        ),
        'review_checks', pg_catalog.jsonb_build_array(
            pg_catalog.jsonb_build_object(
                'key', 'legal_entity',
                'status', CASE WHEN NULLIF(pg_catalog.btrim(s.legal_entity_name), '') IS NOT NULL THEN 'complete' ELSE 'action_required' END,
                'detail', CASE WHEN NULLIF(pg_catalog.btrim(s.legal_entity_name), '') IS NOT NULL THEN 'A legal entity name is configured.' ELSE 'Configure the legal entity name before setup approval.' END
            ),
            pg_catalog.jsonb_build_object(
                'key', 'timezone',
                'status', CASE WHEN s.timezone_is_valid THEN 'complete' ELSE 'action_required' END,
                'detail', CASE WHEN s.timezone_is_valid THEN 'The configured timezone is recognized by PostgreSQL.' ELSE 'Configure a valid IANA timezone.' END
            ),
            pg_catalog.jsonb_build_object(
                'key', 'fiscal_calendar',
                'status', CASE WHEN s.fiscal_year_start_month BETWEEN 1 AND 12 THEN 'complete' ELSE 'action_required' END,
                'detail', CASE WHEN s.fiscal_year_start_month BETWEEN 1 AND 12 THEN 'A fiscal-year start month is configured.' ELSE 'Configure the fiscal-year start month.' END
            ),
            pg_catalog.jsonb_build_object(
                'key', 'functional_currency',
                'status', CASE
                    WHEN s.functional_currency_enabled IS TRUE
                     AND COALESCE(s.currency_is_current, false) IS TRUE
                     AND COALESCE(s.currency_is_platform_supported, false) IS TRUE
                     AND s.currency_iso_item_type = 'currency'
                    THEN 'complete' ELSE 'action_required' END,
                'detail', CASE
                    WHEN s.functional_currency_enabled IS TRUE
                     AND COALESCE(s.currency_is_current, false) IS TRUE
                     AND COALESCE(s.currency_is_platform_supported, false) IS TRUE
                     AND s.currency_iso_item_type = 'currency'
                    THEN 'The functional currency is enabled and supported by the canonical ISO catalogue.'
                    ELSE 'The functional currency must be enabled and supported by the canonical ISO catalogue.' END
            ),
            pg_catalog.jsonb_build_object(
                'key', 'fx_freshness_policy',
                'status', CASE WHEN s.fx_rate_max_age_days IS NOT NULL THEN 'configured' ELSE 'not_configured' END,
                'detail', CASE WHEN s.fx_rate_max_age_days IS NOT NULL THEN 'An FX-rate maximum age is configured.' ELSE 'Foreign-currency journal lines remain blocked until an FX freshness policy is configured.' END
            ),
            pg_catalog.jsonb_build_object(
                'key', 'chart_of_accounts',
                'status', CASE WHEN c.active_account_count > 0 THEN 'present' ELSE 'not_configured' END,
                'detail', pg_catalog.format('%s active platform accounts are configured.', c.active_account_count)
            ),
            pg_catalog.jsonb_build_object(
                'key', 'accounting_period',
                'status', CASE WHEN c.open_period_count > 0 THEN 'open_period_available' ELSE 'not_configured' END,
                'detail', pg_catalog.format('%s open platform accounting periods are available.', c.open_period_count)
            )
        ),
        'recent_setup_changes', h.items,
        'setup_approval', CASE
            WHEN a.setup_approval_id IS NULL THEN pg_catalog.jsonb_build_object(
                'status', 'not_submitted',
                'approval_action_available', false,
                'rejection_action_available', false
            )
            ELSE pg_catalog.jsonb_build_object(
                'setup_approval_id', a.setup_approval_id,
                'revision_no', a.revision_no,
                'status', a.status,
                'submitted_at', a.submitted_at,
                'submitted_by_is_viewer', a.submitted_by = v_actor,
                'change_reason', a.change_reason,
                'approved_at', a.approved_at,
                'approved_by_is_viewer', a.approved_by = v_actor,
                'approval_reason', a.approval_reason,
                'rejected_at', a.rejected_at,
                'rejected_by_is_viewer', a.rejected_by = v_actor,
                'rejection_reason', a.rejection_reason,
                'approval_action_available', a.status = 'pending' AND a.submitted_by <> v_actor,
                'rejection_action_available', a.status = 'pending' AND a.submitted_by <> v_actor
            )
        END,
        'approval_controls', pg_catalog.jsonb_build_object(
            'approval_action_available', COALESCE(a.status = 'pending' AND a.submitted_by <> v_actor, false),
            'rejection_action_available', COALESCE(a.status = 'pending' AND a.submitted_by <> v_actor, false),
            'posting_activation_available', false,
            'detail', CASE
                WHEN a.status = 'pending' AND a.submitted_by = v_actor
                    THEN 'This submission was made by your account. A different Super Admin must approve or return it. Posting remains disabled.'
                WHEN a.status = 'pending'
                    THEN 'An independent Super Admin may approve or return this submission. Approval does not enable posting.'
                WHEN a.status = 'approved'
                    THEN 'Configuration was independently approved. Chart-of-accounts and period setup remain separate, and posting is still disabled.'
                WHEN a.status = 'rejected'
                    THEN 'The latest submission was returned for changes. Update the configuration and submit a new revision.'
                ELSE 'No setup submission is awaiting a decision. Posting remains disabled.'
            END
        )
    )
    INTO v_snapshot
    FROM settings_snapshot s
    CROSS JOIN operational_counts c
    CROSS JOIN recent_changes h
    LEFT JOIN latest_setup_approval a ON true;

    IF v_snapshot IS NULL THEN
        RAISE EXCEPTION 'Platform finance singleton settings have not been initialized.' USING ERRCODE = 'P0002';
    END IF;

    RETURN v_snapshot;
END;
$function$;

ALTER FUNCTION public.platform_finance_get_setup_review() OWNER TO postgres;
REVOKE ALL ON FUNCTION public.platform_finance_get_setup_review()
    FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.platform_finance_get_setup_review() TO authenticated;

-- ---------------------------------------------------------------------------
-- 6. Private-schema/RLS/grant posture remains unchanged for client roles.
-- ---------------------------------------------------------------------------
ALTER TABLE private.platform_finance_setup_approvals ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.platform_finance_setup_approvals FORCE ROW LEVEL SECURITY;

CREATE POLICY platform_finance_setup_approvals_deny_clients
    ON private.platform_finance_setup_approvals FOR ALL TO anon, authenticated
    USING (false) WITH CHECK (false);

REVOKE ALL ON TABLE private.platform_finance_setup_approvals
    FROM PUBLIC, anon, authenticated;
GRANT SELECT, INSERT, UPDATE ON TABLE private.platform_finance_setup_approvals
    TO service_role;
GRANT USAGE, SELECT ON SEQUENCE private.platform_finance_setup_approvals_revision_no_seq
    TO service_role;

REVOKE ALL ON FUNCTION private.platform_finance_setup_approval_guard()
    FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION private.platform_finance_setup_approval_audit_row()
    FROM PUBLIC, anon, authenticated, service_role;

COMMIT;
