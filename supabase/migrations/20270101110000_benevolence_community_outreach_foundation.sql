-- BelieversMeet Benevolence & Community Outreach foundation.
-- Candidate only; not applied to Staging or Production.
-- Beneficiary details are private, case-scoped and never exposed to Accounting users.
-- Financial awards create anonymous Finance handoffs only. Existing Accounting
-- journal workflows remain responsible for creating, approving and posting entries.
-- No payment provider calls or automatic disbursements are performed here.

BEGIN;
SET LOCAL lock_timeout = '5s';
SET LOCAL statement_timeout = '120s';

DO $preflight$
BEGIN
    IF pg_catalog.to_regclass('public.churches') IS NULL
       OR pg_catalog.to_regclass('public.profiles') IS NULL
       OR pg_catalog.to_regclass('public.branch_memberships') IS NULL
       OR pg_catalog.to_regclass('public.accounting_settings') IS NULL
       OR pg_catalog.to_regclass('public.accounting_funds') IS NULL
       OR pg_catalog.to_regclass('public.accounting_departments') IS NULL
       OR pg_catalog.to_regclass('public.accounting_journals') IS NULL
       OR pg_catalog.to_regclass('public.accounting_journal_lines') IS NULL THEN
        RAISE EXCEPTION 'Benevolence requires the M2 branch and Accounting foundations.';
    END IF;

    IF pg_catalog.to_regprocedure('private.m2_finance_branch_member_is_active(uuid,uuid)') IS NULL
       OR pg_catalog.to_regprocedure('private.m2_finance_user_has_branch_role(uuid,uuid,text)') IS NULL
       OR pg_catalog.to_regprocedure('private.church_has_subscription_entitlement(uuid,timestamp with time zone)') IS NULL
       OR pg_catalog.to_regprocedure('public.has_church_financial_permission(uuid,text)') IS NULL
       OR pg_catalog.to_regprocedure('public.accounting_currency_minor_unit(text)') IS NULL THEN
        RAISE EXCEPTION 'Benevolence requires the M2 branch and granular Finance permission helpers.';
    END IF;

    IF pg_catalog.to_regclass('private.benevolence_cases') IS NOT NULL
       OR pg_catalog.to_regclass('private.benevolence_programmes') IS NOT NULL
       OR pg_catalog.to_regclass('private.benevolence_awards') IS NOT NULL THEN
        RAISE EXCEPTION 'Benevolence objects already exist; reconcile the existing source before proceeding.';
    END IF;
END;
$preflight$;

CREATE TABLE private.benevolence_programmes (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    church_id uuid NOT NULL REFERENCES public.churches(id) ON DELETE RESTRICT,
    title text NOT NULL,
    description text NOT NULL DEFAULT '',
    status text NOT NULL DEFAULT 'active'
        CHECK (status IN ('active', 'paused', 'archived')),
    created_by uuid NOT NULL REFERENCES public.profiles(id) ON DELETE RESTRICT,
    created_at timestamptz NOT NULL DEFAULT pg_catalog.statement_timestamp(),
    updated_at timestamptz NOT NULL DEFAULT pg_catalog.statement_timestamp(),
    CONSTRAINT benevolence_programmes_title_length
        CHECK (pg_catalog.length(pg_catalog.btrim(title)) BETWEEN 3 AND 120),
    CONSTRAINT benevolence_programmes_description_length
        CHECK (pg_catalog.length(description) <= 2000),
    CONSTRAINT benevolence_programmes_id_church_key UNIQUE (id, church_id)
);

CREATE TABLE private.benevolence_cases (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    church_id uuid NOT NULL REFERENCES public.churches(id) ON DELETE RESTRICT,
    programme_id uuid,
    case_reference text NOT NULL DEFAULT (
        'BM-' || pg_catalog.upper(pg_catalog.substr(
            pg_catalog.replace(gen_random_uuid()::text, '-', ''), 1, 12
        ))
    ),
    applicant_profile_id uuid REFERENCES public.profiles(id) ON DELETE SET NULL,
    beneficiary_profile_id uuid REFERENCES public.profiles(id) ON DELETE SET NULL,
    beneficiary_name text,
    beneficiary_contact text,
    request_category text NOT NULL
        CHECK (request_category IN (
            'food', 'essential_supplies', 'transport', 'education',
            'housing', 'emergency_financial', 'other'
        )),
    urgency text NOT NULL DEFAULT 'standard'
        CHECK (urgency IN ('low', 'standard', 'urgent')),
    household_size integer NOT NULL DEFAULT 1
        CHECK (household_size BETWEEN 1 AND 50),
    case_summary text NOT NULL,
    status text NOT NULL DEFAULT 'submitted'
        CHECK (status IN ('submitted', 'assigned', 'assessed', 'approved', 'declined', 'fulfilled', 'closed')),
    source text NOT NULL DEFAULT 'member'
        CHECK (source IN ('member', 'staff_referral')),
    created_by uuid NOT NULL REFERENCES public.profiles(id) ON DELETE RESTRICT,
    created_at timestamptz NOT NULL DEFAULT pg_catalog.statement_timestamp(),
    updated_at timestamptz NOT NULL DEFAULT pg_catalog.statement_timestamp(),
    decided_by uuid REFERENCES public.profiles(id) ON DELETE SET NULL,
    decided_at timestamptz,
    decision_reason text,
    closed_at timestamptz,
    CONSTRAINT benevolence_cases_programme_fkey
        FOREIGN KEY (programme_id, church_id)
        REFERENCES private.benevolence_programmes(id, church_id) ON DELETE RESTRICT,
    CONSTRAINT benevolence_cases_reference_uk UNIQUE (church_id, case_reference),
    CONSTRAINT benevolence_cases_summary_length
        CHECK (pg_catalog.length(pg_catalog.btrim(case_summary)) BETWEEN 20 AND 2000),
    CONSTRAINT benevolence_cases_beneficiary_name_length
        CHECK (beneficiary_name IS NULL OR pg_catalog.length(pg_catalog.btrim(beneficiary_name)) BETWEEN 2 AND 120),
    CONSTRAINT benevolence_cases_beneficiary_contact_length
        CHECK (beneficiary_contact IS NULL OR pg_catalog.length(beneficiary_contact) <= 200),
    CONSTRAINT benevolence_cases_decision_state
        CHECK (
            (status IN ('approved', 'declined', 'fulfilled', 'closed') AND decided_at IS NOT NULL)
            OR (status IN ('submitted', 'assigned', 'assessed') AND decided_at IS NULL)
        ),
    CONSTRAINT benevolence_cases_subject_identity
        CHECK (
            (source = 'member' AND applicant_profile_id IS NOT NULL AND beneficiary_profile_id = applicant_profile_id)
            OR
            (source = 'staff_referral' AND
                (beneficiary_profile_id IS NOT NULL OR
                 (beneficiary_name IS NOT NULL AND beneficiary_contact IS NOT NULL)))
        ),
    CONSTRAINT benevolence_cases_id_church_key UNIQUE (id, church_id)
);

CREATE TABLE private.benevolence_case_assignments (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    church_id uuid NOT NULL,
    case_id uuid NOT NULL,
    worker_profile_id uuid NOT NULL REFERENCES public.profiles(id) ON DELETE RESTRICT,
    assigned_by uuid NOT NULL REFERENCES public.profiles(id) ON DELETE RESTRICT,
    assigned_at timestamptz NOT NULL DEFAULT pg_catalog.statement_timestamp(),
    revoked_at timestamptz,
    revoked_by uuid REFERENCES public.profiles(id) ON DELETE SET NULL,
    CONSTRAINT benevolence_case_assignments_case_fkey
        FOREIGN KEY (case_id, church_id)
        REFERENCES private.benevolence_cases(id, church_id) ON DELETE RESTRICT,
    CONSTRAINT benevolence_case_assignments_state
        CHECK ((revoked_at IS NULL AND revoked_by IS NULL) OR (revoked_at IS NOT NULL)),
    CONSTRAINT benevolence_case_assignments_id_church_key UNIQUE (id, church_id)
);
CREATE UNIQUE INDEX benevolence_case_assignments_active_worker_uk
    ON private.benevolence_case_assignments(case_id, worker_profile_id)
    WHERE revoked_at IS NULL;
CREATE INDEX benevolence_case_assignments_worker_active_idx
    ON private.benevolence_case_assignments(worker_profile_id, church_id)
    WHERE revoked_at IS NULL;

CREATE TABLE private.benevolence_assessments (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    church_id uuid NOT NULL,
    case_id uuid NOT NULL,
    assessor_profile_id uuid NOT NULL REFERENCES public.profiles(id) ON DELETE RESTRICT,
    recommendation text NOT NULL
        CHECK (recommendation IN ('eligible', 'needs_more_information', 'not_eligible')),
    eligibility_basis text NOT NULL
        CHECK (eligibility_basis IN (
            'income_pressure', 'temporary_crisis', 'displacement',
            'family_support', 'community_outreach', 'other'
        )),
    assessment_notes text NOT NULL DEFAULT '',
    created_at timestamptz NOT NULL DEFAULT pg_catalog.statement_timestamp(),
    CONSTRAINT benevolence_assessments_case_fkey
        FOREIGN KEY (case_id, church_id)
        REFERENCES private.benevolence_cases(id, church_id) ON DELETE RESTRICT,
    CONSTRAINT benevolence_assessments_notes_length
        CHECK (pg_catalog.length(assessment_notes) <= 2000),
    CONSTRAINT benevolence_assessments_id_church_key UNIQUE (id, church_id)
);
CREATE INDEX benevolence_assessments_case_created_idx
    ON private.benevolence_assessments(case_id, created_at DESC);

CREATE TABLE private.benevolence_awards (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    church_id uuid NOT NULL,
    case_id uuid NOT NULL,
    support_type text NOT NULL
        CHECK (support_type IN ('financial', 'food', 'essential_supplies', 'transport', 'education_materials', 'other')),
    item_description text NOT NULL,
    amount numeric(20,4),
    currency text,
    quantity numeric(18,4),
    unit text,
    fund_id uuid,
    department_id uuid,
    status text NOT NULL DEFAULT 'draft'
        CHECK (status IN ('draft', 'approved', 'declined', 'fulfilled')),
    created_by uuid NOT NULL REFERENCES public.profiles(id) ON DELETE RESTRICT,
    created_at timestamptz NOT NULL DEFAULT pg_catalog.statement_timestamp(),
    approved_by uuid REFERENCES public.profiles(id) ON DELETE SET NULL,
    approved_at timestamptz,
    CONSTRAINT benevolence_awards_case_fkey
        FOREIGN KEY (case_id, church_id)
        REFERENCES private.benevolence_cases(id, church_id) ON DELETE RESTRICT,
    CONSTRAINT benevolence_awards_case_link_uk UNIQUE (id, case_id, church_id),
    CONSTRAINT benevolence_awards_id_church_key UNIQUE (id, church_id),
    CONSTRAINT benevolence_awards_fund_fkey
        FOREIGN KEY (church_id, fund_id)
        REFERENCES public.accounting_funds(church_id, id) ON DELETE RESTRICT,
    CONSTRAINT benevolence_awards_department_fkey
        FOREIGN KEY (church_id, department_id)
        REFERENCES public.accounting_departments(church_id, id) ON DELETE RESTRICT,
    CONSTRAINT benevolence_awards_description_length
        CHECK (pg_catalog.length(pg_catalog.btrim(item_description)) BETWEEN 3 AND 500),
    CONSTRAINT benevolence_awards_financial_fields
        CHECK (
            (support_type = 'financial'
             AND amount IS NOT NULL AND amount > 0
             AND amount::text NOT IN ('NaN', 'Infinity', '-Infinity')
             AND currency ~ '^[A-Z]{3}$'
             AND fund_id IS NOT NULL
             AND quantity IS NULL AND unit IS NULL)
            OR
            (support_type <> 'financial'
             AND amount IS NULL AND currency IS NULL AND fund_id IS NULL
             AND quantity IS NOT NULL AND quantity > 0
             AND quantity::text NOT IN ('NaN', 'Infinity', '-Infinity')
             AND unit IS NOT NULL
             AND pg_catalog.length(pg_catalog.btrim(unit)) BETWEEN 1 AND 40)
        ),
    CONSTRAINT benevolence_awards_approval_state
        CHECK ((status IN ('approved', 'fulfilled') AND approved_by IS NOT NULL AND approved_at IS NOT NULL)
            OR (status IN ('draft', 'declined') AND approved_at IS NULL))
);
CREATE INDEX benevolence_awards_case_status_idx
    ON private.benevolence_awards(case_id, status);

CREATE TABLE private.benevolence_finance_handoffs (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    church_id uuid NOT NULL,
    award_id uuid NOT NULL,
    case_reference text NOT NULL,
    amount numeric(20,4) NOT NULL CHECK (amount > 0),
    currency text NOT NULL CHECK (currency ~ '^[A-Z]{3}$'),
    fund_id uuid NOT NULL,
    department_id uuid,
    status text NOT NULL DEFAULT 'awaiting_journal'
        CHECK (status IN ('awaiting_journal', 'ledger_recorded', 'voided')),
    accounting_journal_id uuid,
    created_at timestamptz NOT NULL DEFAULT pg_catalog.statement_timestamp(),
    linked_at timestamptz,
    linked_by uuid REFERENCES public.profiles(id) ON DELETE SET NULL,
    CONSTRAINT benevolence_handoffs_award_fkey
        FOREIGN KEY (award_id, church_id)
        REFERENCES private.benevolence_awards(id, church_id) ON DELETE RESTRICT,
    CONSTRAINT benevolence_handoffs_fund_fkey
        FOREIGN KEY (church_id, fund_id)
        REFERENCES public.accounting_funds(church_id, id) ON DELETE RESTRICT,
    CONSTRAINT benevolence_handoffs_department_fkey
        FOREIGN KEY (church_id, department_id)
        REFERENCES public.accounting_departments(church_id, id) ON DELETE RESTRICT,
    CONSTRAINT benevolence_handoffs_journal_fkey
        FOREIGN KEY (church_id, accounting_journal_id)
        REFERENCES public.accounting_journals(church_id, id) ON DELETE RESTRICT,
    CONSTRAINT benevolence_handoffs_link_state
        CHECK (
            (status = 'awaiting_journal' AND accounting_journal_id IS NULL AND linked_at IS NULL)
            OR (status = 'ledger_recorded' AND accounting_journal_id IS NOT NULL AND linked_at IS NOT NULL)
            OR (status = 'voided' AND accounting_journal_id IS NULL)
        ),
    CONSTRAINT benevolence_handoffs_award_uk UNIQUE (church_id, award_id),
    CONSTRAINT benevolence_handoffs_journal_uk UNIQUE (church_id, accounting_journal_id)
);
CREATE INDEX benevolence_handoffs_finance_queue_idx
    ON private.benevolence_finance_handoffs(church_id, status, created_at);

CREATE TABLE private.benevolence_distributions (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    church_id uuid NOT NULL,
    case_id uuid NOT NULL,
    award_id uuid NOT NULL,
    delivered_quantity numeric(18,4),
    delivered_amount numeric(20,4),
    currency text,
    delivery_method text NOT NULL
        CHECK (delivery_method IN ('cash', 'bank_transfer', 'mobile_money', 'goods', 'voucher', 'service')),
    recipient_confirmation text NOT NULL
        CHECK (recipient_confirmation IN ('confirmed', 'witnessed', 'declined')),
    witness_profile_id uuid REFERENCES public.profiles(id) ON DELETE RESTRICT,
    delivery_notes text NOT NULL DEFAULT '',
    delivered_by uuid NOT NULL REFERENCES public.profiles(id) ON DELETE RESTRICT,
    delivered_at timestamptz NOT NULL DEFAULT pg_catalog.statement_timestamp(),
    CONSTRAINT benevolence_distributions_award_fkey
        FOREIGN KEY (award_id, case_id, church_id)
        REFERENCES private.benevolence_awards(id, case_id, church_id) ON DELETE RESTRICT,
    CONSTRAINT benevolence_distributions_notes_length
        CHECK (pg_catalog.length(delivery_notes) <= 1000),
    CONSTRAINT benevolence_distributions_witness
        CHECK (recipient_confirmation <> 'witnessed' OR witness_profile_id IS NOT NULL),
    CONSTRAINT benevolence_distributions_positive
        CHECK (
            (delivered_quantity IS NOT NULL AND delivered_quantity > 0
             AND delivered_quantity::text NOT IN ('NaN', 'Infinity', '-Infinity')
             AND delivered_amount IS NULL AND currency IS NULL)
            OR
            (delivered_amount IS NOT NULL AND delivered_amount > 0
             AND delivered_amount::text NOT IN ('NaN', 'Infinity', '-Infinity')
             AND delivered_quantity IS NULL AND currency ~ '^[A-Z]{3}$')
        )
);
CREATE INDEX benevolence_distributions_award_idx
    ON private.benevolence_distributions(award_id, delivered_at);

CREATE TABLE private.benevolence_audit_log (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    church_id uuid NOT NULL REFERENCES public.churches(id) ON DELETE RESTRICT,
    case_id uuid REFERENCES private.benevolence_cases(id) ON DELETE RESTRICT,
    actor_profile_id uuid REFERENCES public.profiles(id) ON DELETE SET NULL,
    action text NOT NULL,
    metadata jsonb NOT NULL DEFAULT '{}'::jsonb,
    created_at timestamptz NOT NULL DEFAULT pg_catalog.statement_timestamp(),
    CONSTRAINT benevolence_audit_action_nonempty
        CHECK (pg_catalog.length(pg_catalog.btrim(action)) BETWEEN 2 AND 80),
    CONSTRAINT benevolence_audit_metadata_object
        CHECK (pg_catalog.jsonb_typeof(metadata) = 'object')
);
CREATE INDEX benevolence_audit_case_created_idx
    ON private.benevolence_audit_log(church_id, case_id, created_at DESC);

DO $security$
DECLARE v_table text;
BEGIN
    FOREACH v_table IN ARRAY ARRAY[
        'benevolence_programmes',
        'benevolence_cases',
        'benevolence_case_assignments',
        'benevolence_assessments',
        'benevolence_awards',
        'benevolence_finance_handoffs',
        'benevolence_distributions',
        'benevolence_audit_log'
    ] LOOP
        EXECUTE pg_catalog.format('ALTER TABLE private.%I ENABLE ROW LEVEL SECURITY', v_table);
        EXECUTE pg_catalog.format('ALTER TABLE private.%I FORCE ROW LEVEL SECURITY', v_table);
        EXECUTE pg_catalog.format('REVOKE ALL ON TABLE private.%I FROM PUBLIC, anon, authenticated, service_role', v_table);
    END LOOP;
END;
$security$;

CREATE OR REPLACE FUNCTION private.benevolence_can_manage_branch(p_user_id uuid, p_church_id uuid)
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

CREATE OR REPLACE FUNCTION private.benevolence_can_participate(p_user_id uuid, p_church_id uuid)
RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
    SELECT p_user_id IS NOT NULL
       AND p_church_id IS NOT NULL
       AND private.m2_finance_branch_member_is_active(p_user_id, p_church_id)
       AND private.church_has_subscription_entitlement(p_church_id, pg_catalog.statement_timestamp());
$function$;

CREATE OR REPLACE FUNCTION private.benevolence_can_work_case(p_user_id uuid, p_church_id uuid, p_case_id uuid)
RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
    SELECT private.benevolence_can_manage_branch(p_user_id, p_church_id)
       OR EXISTS (
            SELECT 1
              FROM private.benevolence_case_assignments AS assignment
             WHERE assignment.church_id = p_church_id
               AND assignment.case_id = p_case_id
               AND assignment.worker_profile_id = p_user_id
               AND assignment.revoked_at IS NULL
               AND private.benevolence_can_participate(p_user_id, p_church_id)
       );
$function$;

CREATE OR REPLACE FUNCTION private.benevolence_can_view_case(p_user_id uuid, p_church_id uuid, p_case_id uuid)
RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
    SELECT private.benevolence_can_work_case(p_user_id, p_church_id, p_case_id)
       OR EXISTS (
            SELECT 1 FROM private.benevolence_cases AS case_record
             WHERE case_record.id = p_case_id
               AND case_record.church_id = p_church_id
               AND (
                    case_record.applicant_profile_id = p_user_id
                    OR case_record.beneficiary_profile_id = p_user_id
               )
               AND private.benevolence_can_participate(p_user_id, p_church_id)
       );
$function$;

CREATE OR REPLACE FUNCTION private.benevolence_write_audit(
    p_church_id uuid, p_case_id uuid, p_actor_id uuid, p_action text, p_metadata jsonb DEFAULT '{}'::jsonb
)
RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
    INSERT INTO private.benevolence_audit_log(church_id, case_id, actor_profile_id, action, metadata)
    VALUES (
        p_church_id, p_case_id, p_actor_id, p_action,
        CASE WHEN pg_catalog.jsonb_typeof(COALESCE(p_metadata, '{}'::jsonb)) = 'object'
             THEN COALESCE(p_metadata, '{}'::jsonb) ELSE '{}'::jsonb END
    );
END;
$function$;

CREATE OR REPLACE FUNCTION private.benevolence_prevent_audit_mutation()
RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
    RAISE EXCEPTION 'Benevolence audit records are append-only.';
END;
$function$;
CREATE TRIGGER benevolence_audit_no_update_delete
BEFORE UPDATE OR DELETE ON private.benevolence_audit_log
FOR EACH ROW EXECUTE FUNCTION private.benevolence_prevent_audit_mutation();

CREATE OR REPLACE FUNCTION public.benevolence_list_programmes(p_church_id uuid)
RETURNS TABLE(programme_id uuid, title text, description text)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
    IF auth.uid() IS NULL OR NOT private.benevolence_can_participate(auth.uid(), p_church_id) THEN
        RAISE EXCEPTION 'An active, entitled branch membership is required.' USING ERRCODE = '42501';
    END IF;
    RETURN QUERY
    SELECT p.id, p.title, p.description
      FROM private.benevolence_programmes AS p
     WHERE p.church_id = p_church_id AND p.status = 'active'
     ORDER BY p.created_at DESC, p.id;
END;
$function$;

CREATE OR REPLACE FUNCTION public.benevolence_create_programme(
    p_church_id uuid, p_title text, p_description text DEFAULT ''
)
RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE v_id uuid; v_title text := pg_catalog.btrim(COALESCE(p_title, ''));
BEGIN
    IF auth.uid() IS NULL OR NOT private.benevolence_can_manage_branch(auth.uid(), p_church_id) THEN
        RAISE EXCEPTION 'Only an authorized Branch Admin or Pastor may create an outreach programme.' USING ERRCODE = '42501';
    END IF;
    IF pg_catalog.length(v_title) NOT BETWEEN 3 AND 120 OR pg_catalog.length(COALESCE(p_description,'')) > 2000 THEN
        RAISE EXCEPTION 'Provide a programme title of 3–120 characters and a description of at most 2000 characters.' USING ERRCODE = '22023';
    END IF;
    INSERT INTO private.benevolence_programmes(church_id,title,description,created_by)
    VALUES (p_church_id,v_title,COALESCE(p_description,''),auth.uid())
    RETURNING id INTO v_id;
    PERFORM private.benevolence_write_audit(p_church_id,NULL,auth.uid(),'programme_created',
        pg_catalog.jsonb_build_object('programme_id',v_id));
    RETURN v_id;
END;
$function$;

CREATE OR REPLACE FUNCTION public.benevolence_submit_request(
    p_church_id uuid, p_programme_id uuid, p_request_category text, p_urgency text,
    p_household_size integer, p_case_summary text
)
RETURNS TABLE(case_id uuid, case_reference text)
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE v_id uuid; v_reference text; v_summary text := pg_catalog.btrim(COALESCE(p_case_summary,''));
BEGIN
    IF auth.uid() IS NULL OR NOT private.benevolence_can_participate(auth.uid(), p_church_id) THEN
        RAISE EXCEPTION 'An active, entitled branch membership is required to submit a request.' USING ERRCODE = '42501';
    END IF;
    IF p_request_category NOT IN ('food','essential_supplies','transport','education','housing','emergency_financial','other')
       OR p_urgency NOT IN ('low','standard','urgent')
       OR p_household_size NOT BETWEEN 1 AND 50
       OR pg_catalog.length(v_summary) NOT BETWEEN 20 AND 2000 THEN
        RAISE EXCEPTION 'Complete the request category, urgency, household size and a 20–2000 character summary.' USING ERRCODE = '22023';
    END IF;
    IF NOT EXISTS (
        SELECT 1 FROM private.benevolence_programmes AS p
         WHERE p.id = p_programme_id AND p.church_id = p_church_id AND p.status = 'active'
    ) THEN
        RAISE EXCEPTION 'Choose an active programme belonging to the selected branch.' USING ERRCODE = '22023';
    END IF;
    INSERT INTO private.benevolence_cases(
        church_id,programme_id,applicant_profile_id,beneficiary_profile_id,
        request_category,urgency,household_size,case_summary,status,source,created_by
    ) VALUES (
        p_church_id,p_programme_id,auth.uid(),auth.uid(),
        p_request_category,p_urgency,p_household_size,v_summary,'submitted','member',auth.uid()
    ) RETURNING id,private.benevolence_cases.case_reference INTO v_id,v_reference;
    PERFORM private.benevolence_write_audit(p_church_id,v_id,auth.uid(),'request_submitted',
        pg_catalog.jsonb_build_object('category',p_request_category,'urgency',p_urgency));
    RETURN QUERY SELECT v_id,v_reference;
END;
$function$;

CREATE OR REPLACE FUNCTION public.benevolence_create_referral(
    p_church_id uuid, p_programme_id uuid, p_beneficiary_profile_id uuid,
    p_beneficiary_name text, p_beneficiary_contact text,
    p_request_category text, p_urgency text, p_household_size integer, p_case_summary text
)
RETURNS TABLE(case_id uuid, case_reference text)
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE v_id uuid; v_reference text; v_summary text := pg_catalog.btrim(COALESCE(p_case_summary,''));
BEGIN
    IF auth.uid() IS NULL OR NOT private.benevolence_can_manage_branch(auth.uid(), p_church_id) THEN
        RAISE EXCEPTION 'Only an authorized Branch Admin or Pastor may submit an external community referral.' USING ERRCODE = '42501';
    END IF;
    IF p_request_category NOT IN ('food','essential_supplies','transport','education','housing','emergency_financial','other')
       OR p_urgency NOT IN ('low','standard','urgent')
       OR p_household_size NOT BETWEEN 1 AND 50
       OR pg_catalog.length(v_summary) NOT BETWEEN 20 AND 2000 THEN
        RAISE EXCEPTION 'Provide valid referral category, urgency, household size and case summary.' USING ERRCODE = '22023';
    END IF;
    IF p_beneficiary_profile_id IS NULL THEN
        IF pg_catalog.length(pg_catalog.btrim(COALESCE(p_beneficiary_name,''))) NOT BETWEEN 2 AND 120
           OR pg_catalog.length(pg_catalog.btrim(COALESCE(p_beneficiary_contact,''))) NOT BETWEEN 3 AND 200 THEN
            RAISE EXCEPTION 'External referrals require a beneficiary name and contact method.' USING ERRCODE = '22023';
        END IF;
    ELSIF NOT private.benevolence_can_participate(p_beneficiary_profile_id,p_church_id) THEN
        RAISE EXCEPTION 'A linked beneficiary must be an active member of this exact branch.' USING ERRCODE = '42501';
    END IF;
    IF NOT EXISTS (
        SELECT 1 FROM private.benevolence_programmes AS p
         WHERE p.id=p_programme_id AND p.church_id=p_church_id AND p.status='active'
    ) THEN
        RAISE EXCEPTION 'Choose an active programme belonging to this branch.' USING ERRCODE = '22023';
    END IF;
    INSERT INTO private.benevolence_cases(
        church_id,programme_id,beneficiary_profile_id,beneficiary_name,beneficiary_contact,
        request_category,urgency,household_size,case_summary,status,source,created_by
    ) VALUES (
        p_church_id,p_programme_id,p_beneficiary_profile_id,
        CASE WHEN p_beneficiary_profile_id IS NULL THEN pg_catalog.btrim(p_beneficiary_name) ELSE NULL END,
        CASE WHEN p_beneficiary_profile_id IS NULL THEN pg_catalog.btrim(p_beneficiary_contact) ELSE NULL END,
        p_request_category,p_urgency,p_household_size,v_summary,'assigned','staff_referral',auth.uid()
    ) RETURNING id,private.benevolence_cases.case_reference INTO v_id,v_reference;
    INSERT INTO private.benevolence_case_assignments(church_id,case_id,worker_profile_id,assigned_by)
    VALUES (p_church_id,v_id,auth.uid(),auth.uid());
    PERFORM private.benevolence_write_audit(p_church_id,v_id,auth.uid(),'community_referral_created',
        pg_catalog.jsonb_build_object('category',p_request_category,'urgency',p_urgency));
    RETURN QUERY SELECT v_id,v_reference;
END;
$function$;

CREATE OR REPLACE FUNCTION public.benevolence_list_my_cases(p_church_id uuid)
RETURNS TABLE(
    case_id uuid, case_reference text, request_category text, urgency text,
    status text, created_at timestamptz, decision_reason text
)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
    IF auth.uid() IS NULL OR NOT private.benevolence_can_participate(auth.uid(),p_church_id) THEN
        RAISE EXCEPTION 'An active branch membership is required.' USING ERRCODE = '42501';
    END IF;
    RETURN QUERY
    SELECT c.id,c.case_reference,c.request_category,c.urgency,c.status,c.created_at,
           CASE WHEN c.status IN ('declined','approved','fulfilled','closed') THEN c.decision_reason ELSE NULL END
      FROM private.benevolence_cases AS c
     WHERE c.church_id=p_church_id
       AND (c.applicant_profile_id=auth.uid() OR c.beneficiary_profile_id=auth.uid())
     ORDER BY c.created_at DESC,c.id;
END;
$function$;

CREATE OR REPLACE FUNCTION public.benevolence_list_staff_cases(p_church_id uuid)
RETURNS TABLE(
    case_id uuid, case_reference text, request_category text, urgency text,
    household_size integer, case_summary text, status text, source text,
    beneficiary_name text, beneficiary_contact text,
    created_at timestamptz, assigned_to_me boolean
)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
    IF auth.uid() IS NULL OR NOT private.benevolence_can_participate(auth.uid(),p_church_id) THEN
        RAISE EXCEPTION 'An active branch membership is required.' USING ERRCODE = '42501';
    END IF;
    IF NOT private.benevolence_can_manage_branch(auth.uid(),p_church_id)
       AND NOT EXISTS (
            SELECT 1 FROM private.benevolence_case_assignments AS a
             WHERE a.church_id=p_church_id AND a.worker_profile_id=auth.uid()
               AND a.revoked_at IS NULL
       ) THEN
        RAISE EXCEPTION 'Only an assigned caseworker or branch manager may view the case queue.' USING ERRCODE = '42501';
    END IF;
    RETURN QUERY
    SELECT c.id,c.case_reference,c.request_category,c.urgency,c.household_size,c.case_summary,
           c.status,c.source,
           COALESCE(c.beneficiary_name,p.full_name),
           c.beneficiary_contact,c.created_at,
           EXISTS (
             SELECT 1 FROM private.benevolence_case_assignments AS mine
              WHERE mine.case_id=c.id AND mine.worker_profile_id=auth.uid() AND mine.revoked_at IS NULL
           )
      FROM private.benevolence_cases AS c
      LEFT JOIN public.profiles AS p ON p.id=c.beneficiary_profile_id
     WHERE c.church_id=p_church_id
       AND (private.benevolence_can_manage_branch(auth.uid(),p_church_id)
            OR private.benevolence_can_work_case(auth.uid(),p_church_id,c.id))
     ORDER BY CASE c.urgency WHEN 'urgent' THEN 0 WHEN 'standard' THEN 1 ELSE 2 END,
              c.created_at ASC,c.id;
END;
$function$;

CREATE OR REPLACE FUNCTION public.benevolence_list_caseworkers(p_church_id uuid)
RETURNS TABLE(profile_id uuid, display_name text)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
    IF auth.uid() IS NULL OR NOT private.benevolence_can_manage_branch(auth.uid(),p_church_id) THEN
        RAISE EXCEPTION 'Only a Branch Admin or Pastor may assign caseworkers.' USING ERRCODE = '42501';
    END IF;
    RETURN QUERY
    SELECT p.id,COALESCE(NULLIF(p.display_name,''),NULLIF(p.full_name,''),'Unnamed member')
      FROM public.profiles AS p
      JOIN public.branch_memberships AS bm ON bm.user_id=p.id AND bm.church_id=p_church_id
     WHERE p.status='active' AND p.is_blocked IS FALSE
       AND bm.membership_status='active'
       AND bm.profile_status_snapshot='active'
       AND bm.profile_is_blocked_snapshot IS FALSE
     ORDER BY COALESCE(NULLIF(p.display_name,''),NULLIF(p.full_name,''),'Unnamed member'),p.id;
END;
$function$;

CREATE OR REPLACE FUNCTION public.benevolence_assign_caseworker(p_case_id uuid,p_worker_profile_id uuid)
RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE v_church_id uuid; v_assignment_id uuid;
BEGIN
    SELECT c.church_id INTO v_church_id
      FROM private.benevolence_cases AS c
     WHERE c.id=p_case_id FOR UPDATE;
    IF NOT FOUND OR auth.uid() IS NULL OR NOT private.benevolence_can_manage_branch(auth.uid(),v_church_id) THEN
        RAISE EXCEPTION 'Only an authorized Branch Admin or Pastor may assign this case.' USING ERRCODE = '42501';
    END IF;
    IF NOT private.benevolence_can_participate(p_worker_profile_id,v_church_id) THEN
        RAISE EXCEPTION 'The caseworker must be an active member of this exact branch.' USING ERRCODE = '42501';
    END IF;
    INSERT INTO private.benevolence_case_assignments(church_id,case_id,worker_profile_id,assigned_by)
    VALUES (v_church_id,p_case_id,p_worker_profile_id,auth.uid())
    ON CONFLICT (case_id,worker_profile_id) WHERE revoked_at IS NULL DO NOTHING
    RETURNING id INTO v_assignment_id;
    UPDATE private.benevolence_cases
       SET status=CASE WHEN status='submitted' THEN 'assigned' ELSE status END,
           updated_at=pg_catalog.statement_timestamp()
     WHERE id=p_case_id;
    PERFORM private.benevolence_write_audit(v_church_id,p_case_id,auth.uid(),'caseworker_assigned',
        pg_catalog.jsonb_build_object('worker_profile_id',p_worker_profile_id));
    RETURN v_assignment_id;
END;
$function$;

CREATE OR REPLACE FUNCTION public.benevolence_assess_case(
    p_case_id uuid,p_recommendation text,p_eligibility_basis text,p_assessment_notes text DEFAULT ''
)
RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE v_church_id uuid; v_id uuid;
BEGIN
    SELECT c.church_id INTO v_church_id FROM private.benevolence_cases AS c WHERE c.id=p_case_id FOR UPDATE;
    IF NOT FOUND OR auth.uid() IS NULL OR NOT private.benevolence_can_work_case(auth.uid(),v_church_id,p_case_id) THEN
        RAISE EXCEPTION 'Only an assigned caseworker or Branch Admin/Pastor may assess this case.' USING ERRCODE = '42501';
    END IF;
    IF p_recommendation IS NULL OR p_recommendation NOT IN ('eligible','needs_more_information','not_eligible')
       OR p_eligibility_basis IS NULL
       OR p_eligibility_basis NOT IN ('income_pressure','temporary_crisis','displacement','family_support','community_outreach','other')
       OR pg_catalog.length(COALESCE(p_assessment_notes,'')) > 2000 THEN
        RAISE EXCEPTION 'Provide a valid assessment recommendation, eligibility basis and concise notes.' USING ERRCODE = '22023';
    END IF;
    IF NOT EXISTS (SELECT 1 FROM private.benevolence_cases WHERE id=p_case_id AND status IN ('submitted','assigned','assessed')) THEN
        RAISE EXCEPTION 'This case is no longer open for assessment.' USING ERRCODE = '55000';
    END IF;
    INSERT INTO private.benevolence_assessments(
        church_id,case_id,assessor_profile_id,recommendation,eligibility_basis,assessment_notes
    ) VALUES (v_church_id,p_case_id,auth.uid(),p_recommendation,p_eligibility_basis,COALESCE(p_assessment_notes,''))
    RETURNING id INTO v_id;
    UPDATE private.benevolence_cases
       SET status=CASE WHEN p_recommendation='needs_more_information' THEN 'assigned' ELSE 'assessed' END,
           updated_at=pg_catalog.statement_timestamp()
     WHERE id=p_case_id;
    PERFORM private.benevolence_write_audit(v_church_id,p_case_id,auth.uid(),'case_assessed',
        pg_catalog.jsonb_build_object('recommendation',p_recommendation,'eligibility_basis',p_eligibility_basis));
    RETURN v_id;
END;
$function$;

CREATE OR REPLACE FUNCTION public.benevolence_create_award(
    p_case_id uuid,p_support_type text,p_item_description text,
    p_amount numeric DEFAULT NULL,p_currency text DEFAULT NULL,
    p_quantity numeric DEFAULT NULL,p_unit text DEFAULT NULL,
    p_fund_id uuid DEFAULT NULL,p_department_id uuid DEFAULT NULL
)
RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
    v_church_id uuid;
    v_currency text;
    v_award_id uuid;
    v_latest_recommendation text;
BEGIN
    SELECT c.church_id INTO v_church_id FROM private.benevolence_cases AS c WHERE c.id=p_case_id FOR UPDATE;
    IF NOT FOUND OR auth.uid() IS NULL OR NOT private.benevolence_can_work_case(auth.uid(),v_church_id,p_case_id) THEN
        RAISE EXCEPTION 'Only an assigned caseworker or Branch Admin/Pastor may prepare support awards.' USING ERRCODE = '42501';
    END IF;
    SELECT a.recommendation INTO v_latest_recommendation
      FROM private.benevolence_assessments AS a
     WHERE a.case_id=p_case_id AND a.church_id=v_church_id
     ORDER BY a.created_at DESC,a.id DESC LIMIT 1;
    IF v_latest_recommendation IS DISTINCT FROM 'eligible' THEN
        RAISE EXCEPTION 'A current eligible assessment is required before an award can be prepared.' USING ERRCODE = '42501';
    END IF;
    IF pg_catalog.length(pg_catalog.btrim(COALESCE(p_item_description,''))) NOT BETWEEN 3 AND 500 THEN
        RAISE EXCEPTION 'Describe the proposed support in 3–500 characters.' USING ERRCODE = '22023';
    END IF;

    IF p_support_type='financial' THEN
        SELECT s.functional_currency INTO v_currency
          FROM public.accounting_settings AS s WHERE s.church_id=v_church_id;
        IF NOT public.has_church_financial_permission(v_church_id,'accounting.funds.read') THEN
            RAISE EXCEPTION 'A Finance role with accounting fund read permission is required to prepare financial assistance.' USING ERRCODE = '42501';
        END IF;
        IF p_department_id IS NOT NULL
           AND NOT public.has_church_financial_permission(v_church_id,'accounting.departments.read') THEN
            RAISE EXCEPTION 'A Finance role with accounting department read permission is required to select a department.' USING ERRCODE = '42501';
        END IF;
        IF v_currency IS NULL OR p_currency IS DISTINCT FROM v_currency
           OR p_amount IS NULL OR p_amount<=0
           OR p_amount::text IN ('NaN','Infinity','-Infinity')
           OR p_amount<>pg_catalog.round(p_amount,public.accounting_currency_minor_unit(v_currency))
           OR p_fund_id IS NULL OR p_quantity IS NOT NULL OR p_unit IS NOT NULL THEN
            RAISE EXCEPTION 'Financial assistance must use the branch functional currency and an active branch fund.' USING ERRCODE = '22023';
        END IF;
        IF NOT EXISTS (
            SELECT 1 FROM public.accounting_funds AS f
             WHERE f.church_id=v_church_id AND f.id=p_fund_id AND f.is_active IS TRUE
        ) THEN
            RAISE EXCEPTION 'Choose an active fund belonging to this branch.' USING ERRCODE = '22023';
        END IF;
        IF p_department_id IS NOT NULL AND NOT EXISTS (
            SELECT 1 FROM public.accounting_departments AS d
             WHERE d.church_id=v_church_id AND d.id=p_department_id AND d.is_active IS TRUE
        ) THEN
            RAISE EXCEPTION 'Choose an active department belonging to this branch.' USING ERRCODE = '22023';
        END IF;
        INSERT INTO private.benevolence_awards(
            church_id,case_id,support_type,item_description,amount,currency,fund_id,department_id,created_by
        ) VALUES (
            v_church_id,p_case_id,p_support_type,pg_catalog.btrim(p_item_description),p_amount,v_currency,p_fund_id,p_department_id,auth.uid()
        ) RETURNING id INTO v_award_id;
    ELSIF p_support_type IN ('food','essential_supplies','transport','education_materials','other') THEN
        IF p_amount IS NOT NULL OR p_currency IS NOT NULL OR p_fund_id IS NOT NULL
           OR p_quantity IS NULL OR p_quantity<=0
           OR p_quantity::text IN ('NaN','Infinity','-Infinity')
           OR pg_catalog.length(pg_catalog.btrim(COALESCE(p_unit,''))) NOT BETWEEN 1 AND 40
           OR p_department_id IS NOT NULL THEN
            RAISE EXCEPTION 'Non-financial support requires a positive quantity and unit, without monetary fields.' USING ERRCODE = '22023';
        END IF;
        INSERT INTO private.benevolence_awards(
            church_id,case_id,support_type,item_description,quantity,unit,created_by
        ) VALUES (
            v_church_id,p_case_id,p_support_type,pg_catalog.btrim(p_item_description),p_quantity,pg_catalog.btrim(p_unit),auth.uid()
        ) RETURNING id INTO v_award_id;
    ELSE
        RAISE EXCEPTION 'Choose a supported assistance type.' USING ERRCODE = '22023';
    END IF;
    PERFORM private.benevolence_write_audit(v_church_id,p_case_id,auth.uid(),'support_award_prepared',
        pg_catalog.jsonb_build_object('award_id',v_award_id,'support_type',p_support_type));
    RETURN v_award_id;
END;
$function$;

CREATE OR REPLACE FUNCTION public.benevolence_decide_case(p_case_id uuid,p_decision text,p_reason text)
RETURNS text
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
    v_church_id uuid;
    v_creator uuid;
    v_applicant uuid;
    v_assessor uuid;
    v_latest_recommendation text;
    v_awards integer;
BEGIN
    SELECT c.church_id,c.created_by,c.applicant_profile_id
      INTO v_church_id,v_creator,v_applicant
      FROM private.benevolence_cases AS c WHERE c.id=p_case_id FOR UPDATE;
    IF NOT FOUND OR auth.uid() IS NULL OR NOT private.benevolence_can_manage_branch(auth.uid(),v_church_id) THEN
        RAISE EXCEPTION 'Only a Branch Admin or Pastor may approve or decline a case.' USING ERRCODE = '42501';
    END IF;
    IF p_decision IS NULL OR p_decision NOT IN ('approve','decline')
       OR pg_catalog.length(pg_catalog.btrim(COALESCE(p_reason,''))) NOT BETWEEN 10 AND 500 THEN
        RAISE EXCEPTION 'Provide an approval or decline decision and a 10–500 character reason.' USING ERRCODE = '22023';
    END IF;
    SELECT a.assessor_profile_id,a.recommendation
      INTO v_assessor,v_latest_recommendation
      FROM private.benevolence_assessments AS a
     WHERE a.case_id=p_case_id AND a.church_id=v_church_id
     ORDER BY a.created_at DESC,a.id DESC LIMIT 1;
    IF v_assessor IS NULL OR v_assessor=auth.uid()
       OR v_creator=auth.uid()
       OR v_applicant=auth.uid()
       OR EXISTS (
            SELECT 1 FROM private.benevolence_awards AS proposed
             WHERE proposed.case_id=p_case_id
               AND proposed.created_by=auth.uid()
               AND proposed.status='draft'
       ) THEN
        RAISE EXCEPTION 'The decision maker must be independent from the applicant, referrer and latest assessor.' USING ERRCODE = '42501';
    END IF;
    IF NOT EXISTS (SELECT 1 FROM private.benevolence_cases WHERE id=p_case_id AND status='assessed') THEN
        RAISE EXCEPTION 'Only an assessed case can be decided.' USING ERRCODE = '55000';
    END IF;
    IF p_decision='approve' THEN
        IF v_latest_recommendation IS DISTINCT FROM 'eligible' THEN
            RAISE EXCEPTION 'Only a case with a current eligible assessment may be approved.' USING ERRCODE = '42501';
        END IF;
        SELECT pg_catalog.count(*)::integer INTO v_awards
          FROM private.benevolence_awards AS a
         WHERE a.case_id=p_case_id AND a.church_id=v_church_id AND a.status='draft';
        IF v_awards=0 THEN
            RAISE EXCEPTION 'Prepare at least one support award before approving this case.' USING ERRCODE = '22023';
        END IF;
        IF NOT EXISTS (
            SELECT 1 FROM private.benevolence_assessments AS a
             WHERE a.case_id=p_case_id AND a.church_id=v_church_id
             ORDER BY a.created_at DESC,a.id DESC LIMIT 1
        ) THEN
            RAISE EXCEPTION 'A current assessment is required.' USING ERRCODE = '42501';
        END IF;
        UPDATE private.benevolence_awards
           SET status='approved',approved_by=auth.uid(),approved_at=pg_catalog.statement_timestamp()
         WHERE case_id=p_case_id AND church_id=v_church_id AND status='draft';
        INSERT INTO private.benevolence_finance_handoffs(
            church_id,award_id,case_reference,amount,currency,fund_id,department_id
        )
        SELECT a.church_id,a.id,c.case_reference,a.amount,a.currency,a.fund_id,a.department_id
          FROM private.benevolence_awards AS a
          JOIN private.benevolence_cases AS c ON c.id=a.case_id AND c.church_id=a.church_id
         WHERE a.case_id=p_case_id AND a.church_id=v_church_id
           AND a.status='approved' AND a.support_type='financial'
        ON CONFLICT (church_id,award_id) DO NOTHING;
        UPDATE private.benevolence_cases
           SET status='approved',decided_by=auth.uid(),decided_at=pg_catalog.statement_timestamp(),
               decision_reason=pg_catalog.btrim(p_reason),updated_at=pg_catalog.statement_timestamp()
         WHERE id=p_case_id;
    ELSE
        UPDATE private.benevolence_awards SET status='declined'
         WHERE case_id=p_case_id AND church_id=v_church_id AND status='draft';
        UPDATE private.benevolence_cases
           SET status='declined',decided_by=auth.uid(),decided_at=pg_catalog.statement_timestamp(),
               decision_reason=pg_catalog.btrim(p_reason),updated_at=pg_catalog.statement_timestamp()
         WHERE id=p_case_id;
    END IF;
    PERFORM private.benevolence_write_audit(v_church_id,p_case_id,auth.uid(),'case_'||p_decision,
        pg_catalog.jsonb_build_object('reason',pg_catalog.btrim(p_reason)));
    RETURN CASE WHEN p_decision='approve' THEN 'approved' ELSE 'declined' END;
END;
$function$;

CREATE OR REPLACE FUNCTION public.benevolence_list_case_awards(p_case_id uuid)
RETURNS TABLE(
    award_id uuid,support_type text,item_description text,amount numeric,currency text,
    quantity numeric,unit text,status text,finance_status text
)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE v_church_id uuid;
BEGIN
    SELECT c.church_id INTO v_church_id FROM private.benevolence_cases AS c WHERE c.id=p_case_id;
    IF NOT FOUND OR auth.uid() IS NULL OR NOT private.benevolence_can_view_case(auth.uid(),v_church_id,p_case_id) THEN
        RAISE EXCEPTION 'You are not authorized to view this assistance case.' USING ERRCODE = '42501';
    END IF;
    RETURN QUERY
    SELECT a.id,a.support_type,a.item_description,a.amount,a.currency,a.quantity,a.unit,a.status,
           h.status
      FROM private.benevolence_awards AS a
      LEFT JOIN private.benevolence_finance_handoffs AS h ON h.award_id=a.id AND h.church_id=a.church_id
     WHERE a.case_id=p_case_id AND a.church_id=v_church_id
     ORDER BY a.created_at,a.id;
END;
$function$;

CREATE OR REPLACE FUNCTION public.benevolence_record_distribution(
    p_award_id uuid,p_delivered_quantity numeric,p_delivered_amount numeric,
    p_currency text,p_delivery_method text,p_recipient_confirmation text,
    p_witness_profile_id uuid DEFAULT NULL,p_delivery_notes text DEFAULT ''
)
RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
    v_church_id uuid; v_case_id uuid; v_type text; v_quantity numeric; v_amount numeric;
    v_currency text; v_status text; v_award_id uuid;
    v_quantity_done numeric; v_amount_done numeric;
BEGIN
    SELECT a.church_id,a.case_id,a.support_type,a.quantity,a.amount,a.currency,a.status
      INTO v_church_id,v_case_id,v_type,v_quantity,v_amount,v_currency,v_status
      FROM private.benevolence_awards AS a WHERE a.id=p_award_id FOR UPDATE;
    IF NOT FOUND OR auth.uid() IS NULL OR NOT private.benevolence_can_work_case(auth.uid(),v_church_id,v_case_id) THEN
        RAISE EXCEPTION 'Only an assigned caseworker or Branch Admin/Pastor may record delivery.' USING ERRCODE = '42501';
    END IF;
    IF v_status <> 'approved' OR p_recipient_confirmation NOT IN ('confirmed','witnessed')
       OR pg_catalog.length(COALESCE(p_delivery_notes,'')) > 1000
       OR p_delivery_method NOT IN ('cash','bank_transfer','mobile_money','goods','voucher','service') THEN
        RAISE EXCEPTION 'This approved award or delivery record is invalid.' USING ERRCODE = '22023';
    END IF;
    IF p_recipient_confirmation='witnessed'
       AND (p_witness_profile_id IS NULL OR NOT private.benevolence_can_participate(p_witness_profile_id,v_church_id)) THEN
        RAISE EXCEPTION 'A witness must be an active member of the same branch.' USING ERRCODE = '42501';
    END IF;
    IF v_type='financial' THEN
        IF p_delivery_method NOT IN ('cash','bank_transfer','mobile_money')
           OR p_delivered_amount IS NULL OR p_delivered_amount<=0
           OR p_delivered_amount::text IN ('NaN','Infinity','-Infinity')
           OR p_delivered_amount<>pg_catalog.round(p_delivered_amount,public.accounting_currency_minor_unit(v_currency))
           OR p_delivered_quantity IS NOT NULL OR p_currency IS DISTINCT FROM v_currency
           OR NOT EXISTS (
               SELECT 1 FROM private.benevolence_finance_handoffs AS h
                WHERE h.award_id=p_award_id AND h.church_id=v_church_id AND h.status='ledger_recorded'
           ) THEN
            RAISE EXCEPTION 'Financial delivery requires a linked posted Accounting journal and a positive amount in the award currency.' USING ERRCODE = '42501';
        END IF;
    ELSE
        IF p_delivery_method NOT IN ('goods','voucher','service')
           OR p_delivered_quantity IS NULL OR p_delivered_quantity<=0
           OR p_delivered_quantity::text IN ('NaN','Infinity','-Infinity')
           OR p_delivered_amount IS NOT NULL OR p_currency IS NOT NULL THEN
            RAISE EXCEPTION 'Goods and service delivery requires a positive quantity and no monetary fields.' USING ERRCODE = '22023';
        END IF;
    END IF;
    SELECT COALESCE(pg_catalog.sum(d.delivered_quantity),0),COALESCE(pg_catalog.sum(d.delivered_amount),0)
      INTO v_quantity_done,v_amount_done
      FROM private.benevolence_distributions AS d WHERE d.award_id=p_award_id;
    IF (v_type='financial' AND v_amount_done+p_delivered_amount>v_amount)
       OR (v_type<>'financial' AND v_quantity_done+p_delivered_quantity>v_quantity) THEN
        RAISE EXCEPTION 'This delivery exceeds the approved award balance.' USING ERRCODE = '22023';
    END IF;
    INSERT INTO private.benevolence_distributions(
        church_id,case_id,award_id,delivered_quantity,delivered_amount,currency,
        delivery_method,recipient_confirmation,witness_profile_id,delivery_notes,delivered_by
    ) VALUES (
        v_church_id,v_case_id,p_award_id,p_delivered_quantity,p_delivered_amount,
        p_currency,p_delivery_method,p_recipient_confirmation,p_witness_profile_id,
        COALESCE(p_delivery_notes,''),auth.uid()
    ) RETURNING id INTO v_award_id;

    SELECT COALESCE(pg_catalog.sum(d.delivered_quantity),0),COALESCE(pg_catalog.sum(d.delivered_amount),0)
      INTO v_quantity_done,v_amount_done
      FROM private.benevolence_distributions AS d WHERE d.award_id=p_award_id;
    IF (v_type='financial' AND v_amount_done=v_amount)
       OR (v_type<>'financial' AND v_quantity_done=v_quantity) THEN
        UPDATE private.benevolence_awards SET status='fulfilled' WHERE id=p_award_id;
        UPDATE private.benevolence_cases AS c
           SET status='fulfilled',updated_at=pg_catalog.statement_timestamp()
         WHERE c.id=v_case_id AND NOT EXISTS (
             SELECT 1 FROM private.benevolence_awards AS other
              WHERE other.case_id=c.id AND other.status<>'fulfilled'
         );
    END IF;
    PERFORM private.benevolence_write_audit(v_church_id,v_case_id,auth.uid(),'support_distribution_recorded',
        pg_catalog.jsonb_build_object('award_id',p_award_id,'distribution_id',v_award_id));
    RETURN v_award_id;
END;
$function$;

CREATE OR REPLACE FUNCTION public.benevolence_list_finance_handoffs(p_church_id uuid)
RETURNS TABLE(
    handoff_id uuid,case_reference text,amount numeric,currency text,
    fund_name text,department_name text,status text,created_at timestamptz
)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
    IF auth.uid() IS NULL
       OR NOT public.has_church_financial_permission(p_church_id,'accounting.journals.read')
       OR NOT public.has_church_financial_permission(p_church_id,'accounting.funds.read') THEN
        RAISE EXCEPTION 'An assigned Finance role with journal and fund read permission is required.' USING ERRCODE = '42501';
    END IF;
    RETURN QUERY
    SELECT h.id,h.case_reference,h.amount,h.currency,f.fund_name,d.department_name,h.status,h.created_at
      FROM private.benevolence_finance_handoffs AS h
      JOIN public.accounting_funds AS f ON f.church_id=h.church_id AND f.id=h.fund_id
      LEFT JOIN public.accounting_departments AS d ON d.church_id=h.church_id AND d.id=h.department_id
     WHERE h.church_id=p_church_id AND h.status='awaiting_journal'
     ORDER BY h.created_at,h.id;
END;
$function$;

CREATE OR REPLACE FUNCTION public.benevolence_link_posted_journal(p_handoff_id uuid,p_journal_id uuid)
RETURNS boolean
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
    v_church_id uuid; v_reference text; v_amount numeric; v_currency text;
    v_fund_id uuid; v_status text; v_description text; v_functional_currency text;
    v_expense_total numeric;
BEGIN
    SELECT h.church_id,h.case_reference,h.amount,h.currency,h.fund_id,h.status
      INTO v_church_id,v_reference,v_amount,v_currency,v_fund_id,v_status
      FROM private.benevolence_finance_handoffs AS h WHERE h.id=p_handoff_id FOR UPDATE;
    IF NOT FOUND OR auth.uid() IS NULL
       OR NOT public.has_church_financial_permission(v_church_id,'accounting.journals.post') THEN
        RAISE EXCEPTION 'An authorized Finance role with journal posting permission is required.' USING ERRCODE = '42501';
    END IF;
    IF v_status<>'awaiting_journal' THEN
        RAISE EXCEPTION 'This Finance handoff is no longer awaiting an Accounting journal.' USING ERRCODE = '55000';
    END IF;
    SELECT j.status,j.description,j.functional_currency
      INTO v_status,v_description,v_functional_currency
      FROM public.accounting_journals AS j
     WHERE j.church_id=v_church_id AND j.id=p_journal_id
     FOR SHARE;
    IF NOT FOUND OR v_status<>'posted' OR v_functional_currency<>v_currency
       OR pg_catalog.strpos(COALESCE(v_description,''),v_reference)=0 THEN
        RAISE EXCEPTION 'Choose a posted journal in the branch functional currency whose description includes the anonymous case reference.' USING ERRCODE = '22023';
    END IF;
    SELECT COALESCE(pg_catalog.sum(line.debit_amount),0)
      INTO v_expense_total
      FROM public.accounting_journal_lines AS line
      JOIN public.accounting_accounts AS account
        ON account.church_id=line.church_id AND account.id=line.account_id
     WHERE line.church_id=v_church_id AND line.journal_id=p_journal_id
       AND line.fund_id=v_fund_id AND account.account_type='expense';
    IF v_expense_total<>v_amount THEN
        RAISE EXCEPTION 'The posted journal expense debit for the selected Benevolence fund must equal the approved assistance amount.' USING ERRCODE = '22023';
    END IF;
    UPDATE private.benevolence_finance_handoffs
       SET status='ledger_recorded',accounting_journal_id=p_journal_id,
           linked_at=pg_catalog.statement_timestamp(),linked_by=auth.uid()
     WHERE id=p_handoff_id;
    PERFORM private.benevolence_write_audit(v_church_id,NULL,auth.uid(),'finance_handoff_linked',
        pg_catalog.jsonb_build_object('handoff_id',p_handoff_id,'journal_id',p_journal_id,'case_reference',v_reference));
    RETURN true;
END;
$function$;

CREATE OR REPLACE FUNCTION public.benevolence_close_case(p_case_id uuid,p_reason text)
RETURNS boolean
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE v_church_id uuid; v_applicant uuid;
BEGIN
    SELECT c.church_id,c.applicant_profile_id INTO v_church_id,v_applicant
      FROM private.benevolence_cases AS c WHERE c.id=p_case_id FOR UPDATE;
    IF NOT FOUND OR auth.uid() IS NULL OR NOT private.benevolence_can_manage_branch(auth.uid(),v_church_id) THEN
        RAISE EXCEPTION 'Only a Branch Admin or Pastor may close this case.' USING ERRCODE = '42501';
    END IF;
    IF v_applicant=auth.uid() OR pg_catalog.length(pg_catalog.btrim(COALESCE(p_reason,''))) NOT BETWEEN 10 AND 500 THEN
        RAISE EXCEPTION 'Provide an independent closure decision and a 10–500 character reason.' USING ERRCODE = '42501';
    END IF;
    IF EXISTS (
        SELECT 1 FROM private.benevolence_awards AS a
         WHERE a.case_id=p_case_id AND a.status='approved'
    ) THEN
        RAISE EXCEPTION 'An approved assistance award must be fully delivered before the case can be closed.' USING ERRCODE = '55000';
    END IF;
    UPDATE private.benevolence_cases SET status='closed',decided_by=auth.uid(),
        decided_at=pg_catalog.statement_timestamp(),decision_reason=pg_catalog.btrim(p_reason),
        closed_at=pg_catalog.statement_timestamp(),updated_at=pg_catalog.statement_timestamp()
     WHERE id=p_case_id;
    PERFORM private.benevolence_write_audit(v_church_id,p_case_id,auth.uid(),'case_closed',
        pg_catalog.jsonb_build_object('reason',pg_catalog.btrim(p_reason)));
    RETURN true;
END;
$function$;

CREATE OR REPLACE FUNCTION public.benevolence_list_financial_options(p_church_id uuid)
RETURNS TABLE(functional_currency text,fund_id uuid,fund_name text,department_id uuid,department_name text)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
    IF auth.uid() IS NULL
       OR NOT private.benevolence_can_manage_branch(auth.uid(),p_church_id)
       OR NOT public.has_church_financial_permission(p_church_id,'accounting.funds.read') THEN
        RAISE EXCEPTION 'Branch administration and Finance fund/department read permissions are required.' USING ERRCODE = '42501';
    END IF;
    RETURN QUERY
    SELECT settings.functional_currency,fund.id,fund.fund_name,department.id,department.department_name
      FROM public.accounting_settings AS settings
      JOIN public.accounting_funds AS fund ON fund.church_id=settings.church_id AND fund.is_active IS TRUE
      LEFT JOIN public.accounting_departments AS department
        ON department.church_id=settings.church_id AND department.is_active IS TRUE
       AND public.has_church_financial_permission(p_church_id,'accounting.departments.read')
     WHERE settings.church_id=p_church_id
     ORDER BY fund.fund_name,department.department_name;
END;
$function$;

-- All private helper and RPC ownership/ACLs are explicit. RLS remains enabled;
-- only SECURITY DEFINER RPCs may access case or beneficiary information.
DO $ownership$
DECLARE
    v_signature text;
BEGIN
    FOR v_signature IN
        SELECT p.oid::regprocedure::text
          FROM pg_catalog.pg_proc AS p
          JOIN pg_catalog.pg_namespace AS n ON n.oid=p.pronamespace
         WHERE n.nspname='private'
           AND p.proname LIKE 'benevolence_%'
           AND p.prokind='f'
    LOOP
        EXECUTE pg_catalog.format('ALTER FUNCTION %s OWNER TO postgres',v_signature);
        EXECUTE pg_catalog.format('REVOKE ALL ON FUNCTION %s FROM PUBLIC,anon,authenticated,service_role',v_signature);
    END LOOP;
END;
$ownership$;

DO $rpc_grants$
DECLARE
    v_signature text;
BEGIN
    FOR v_signature IN
        SELECT p.oid::regprocedure::text
          FROM pg_catalog.pg_proc AS p
          JOIN pg_catalog.pg_namespace AS n ON n.oid=p.pronamespace
         WHERE n.nspname='public'
           AND p.proname LIKE 'benevolence_%'
           AND p.prokind='f'
    LOOP
        EXECUTE pg_catalog.format('ALTER FUNCTION %s OWNER TO postgres',v_signature);
        EXECUTE pg_catalog.format('REVOKE ALL ON FUNCTION %s FROM PUBLIC,anon,authenticated,service_role',v_signature);
        EXECUTE pg_catalog.format('GRANT EXECUTE ON FUNCTION %s TO authenticated',v_signature);
    END LOOP;
END;
$rpc_grants$;

COMMIT;
