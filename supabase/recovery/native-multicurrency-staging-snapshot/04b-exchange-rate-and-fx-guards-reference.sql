-- STAGING LIVE EXCHANGE-RATE AND FX MAPPING FUNCTION SNAPSHOT
-- Reference only; not an executable migration. Captured 2026-12-14.
-- Includes authenticated RPCs and internal guard/selector functions.

-- accounting_approve_exchange_rate(p_rate_id uuid)
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=true; service_role=false
CREATE OR REPLACE FUNCTION public.accounting_approve_exchange_rate(p_rate_id uuid)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE v_actor uuid:=auth.uid(); v_church uuid; v_rate public.accounting_exchange_rates%ROWTYPE;
BEGIN
    SELECT er.church_id INTO v_church FROM public.accounting_exchange_rates er WHERE er.id=p_rate_id;
    IF NOT FOUND OR v_actor IS NULL THEN RAISE EXCEPTION 'Exchange rate or authenticated actor was not found.' USING ERRCODE='42501'; END IF;
    PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(v_church::text,0));
    PERFORM public.assert_church_accounting_permission(v_church,'accounting.exchange_rates.approve');
    SELECT er.* INTO v_rate FROM public.accounting_exchange_rates er
     WHERE er.church_id=v_church AND er.id=p_rate_id FOR UPDATE;
    IF NOT FOUND OR v_rate.status<>'draft' THEN RAISE EXCEPTION 'Only a draft exchange rate can be approved.' USING ERRCODE='55000'; END IF;
    IF v_rate.created_by=v_actor THEN RAISE EXCEPTION 'The creator cannot approve their own exchange rate.' USING ERRCODE='42501'; END IF;
    IF (SELECT count(*) FROM public.accounting_church_currencies cc
        WHERE cc.church_id=v_church AND cc.currency_code IN (v_rate.base_currency,v_rate.quote_currency)
          AND cc.is_enabled IS TRUE)<>2 THEN
        RAISE EXCEPTION 'Both currencies must remain enabled at approval time.' USING ERRCODE='23514';
    END IF;
    IF v_rate.supersedes_rate_id IS NOT NULL AND NOT EXISTS(
        SELECT 1 FROM public.accounting_exchange_rates parent
        WHERE parent.church_id=v_church AND parent.id=v_rate.supersedes_rate_id
          AND parent.status='approved'
    ) THEN RAISE EXCEPTION 'The approved parent correction record is missing.' USING ERRCODE='23514'; END IF;

    UPDATE public.accounting_exchange_rates
       SET status='approved',approved_by=v_actor,approved_at=pg_catalog.clock_timestamp()
     WHERE church_id=v_church AND id=p_rate_id;
    INSERT INTO public.accounting_audit_log(
        church_id,actor_user_id,action,entity_type,entity_id,description,metadata
    ) VALUES(
        v_church,v_actor,'exchange_rate_approved','exchange_rate',p_rate_id,
        'Exchange rate independently approved.',
        pg_catalog.jsonb_build_object('base_currency',v_rate.base_currency,
          'quote_currency',v_rate.quote_currency,'effective_date',v_rate.effective_date,
          'rate_type',v_rate.rate_type,'rate_value',v_rate.rate_value,
          'revision_no',v_rate.revision_no,'supersedes_rate_id',v_rate.supersedes_rate_id)
    );
END;
$function$
;

ALTER FUNCTION public.accounting_approve_exchange_rate(uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_approve_exchange_rate(uuid) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.accounting_approve_exchange_rate(uuid) TO authenticated;

-- accounting_correct_exchange_rate(p_rate_id uuid, p_corrected_rate numeric, p_rate_source text, p_source_reference text, p_reason text, p_notes text)
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=true; service_role=false
CREATE OR REPLACE FUNCTION public.accounting_correct_exchange_rate(p_rate_id uuid, p_corrected_rate numeric, p_rate_source text, p_source_reference text, p_reason text, p_notes text)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE v_actor uuid:=auth.uid(); v_church uuid; v_parent public.accounting_exchange_rates%ROWTYPE; v_id uuid;
BEGIN
    SELECT er.church_id INTO v_church FROM public.accounting_exchange_rates er WHERE er.id=p_rate_id;
    IF NOT FOUND OR v_actor IS NULL THEN RAISE EXCEPTION 'Exchange rate or authenticated actor was not found.' USING ERRCODE='42501'; END IF;
    PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(v_church::text,0));
    PERFORM public.assert_church_accounting_permission(v_church,'accounting.exchange_rates.manage');
    SELECT er.* INTO v_parent FROM public.accounting_exchange_rates er
     WHERE er.church_id=v_church AND er.id=p_rate_id FOR UPDATE;
    IF NOT FOUND OR v_parent.status<>'approved' THEN
        RAISE EXCEPTION 'Only an approved exchange rate can be corrected.' USING ERRCODE='55000';
    END IF;
    IF EXISTS(SELECT 1 FROM public.accounting_exchange_rates child
              WHERE child.church_id=v_parent.church_id AND child.supersedes_rate_id=v_parent.id) THEN
        RAISE EXCEPTION 'This revision already has a correction; continue from the latest revision.' USING ERRCODE='23505';
    END IF;
    IF p_corrected_rate IS NULL OR p_corrected_rate<=0
       OR p_corrected_rate::text IN ('NaN','Infinity','-Infinity')
       OR p_corrected_rate<>pg_catalog.round(p_corrected_rate,12) THEN
        RAISE EXCEPTION 'Corrected rate must be positive, finite and no more than 12 decimal places.' USING ERRCODE='22023';
    END IF;
    IF pg_catalog.length(pg_catalog.btrim(COALESCE(p_rate_source,''))) NOT BETWEEN 2 AND 100
       OR pg_catalog.length(pg_catalog.btrim(COALESCE(p_reason,''))) NOT BETWEEN 10 AND 500
       OR (p_source_reference IS NOT NULL AND pg_catalog.length(p_source_reference)>500)
       OR (p_notes IS NOT NULL AND pg_catalog.length(p_notes)>2000) THEN
        RAISE EXCEPTION 'Correction source, reason, reference or notes are invalid.' USING ERRCODE='22023';
    END IF;

    INSERT INTO public.accounting_exchange_rates(
        church_id,base_currency,quote_currency,effective_date,rate_type,rate_value,
        rate_source,source_reference,notes,revision_no,supersedes_rate_id,
        change_reason,status,created_by
    ) VALUES(
        v_parent.church_id,v_parent.base_currency,v_parent.quote_currency,
        v_parent.effective_date,v_parent.rate_type,p_corrected_rate,
        pg_catalog.btrim(p_rate_source),NULLIF(pg_catalog.btrim(p_source_reference),''),
        NULLIF(pg_catalog.btrim(p_notes),''),v_parent.revision_no+1,v_parent.id,
        pg_catalog.btrim(p_reason),'draft',v_actor
    ) RETURNING id INTO v_id;

    INSERT INTO public.accounting_audit_log(
        church_id,actor_user_id,action,entity_type,entity_id,description,metadata
    ) VALUES(
        v_parent.church_id,v_actor,'exchange_rate_corrected','exchange_rate',v_id,
        'A draft correction was appended; the approved parent remains immutable.',
        pg_catalog.jsonb_build_object('parent_rate_id',v_parent.id,
          'revision_no',v_parent.revision_no+1,'reason',pg_catalog.btrim(p_reason),
          'prior_rate',v_parent.rate_value,'corrected_rate',p_corrected_rate)
    );
    RETURN v_id;
END;
$function$
;

ALTER FUNCTION public.accounting_correct_exchange_rate(uuid, numeric, text, text, text, text) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_correct_exchange_rate(uuid, numeric, text, text, text, text) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.accounting_correct_exchange_rate(uuid, numeric, text, text, text, text) TO authenticated;

-- accounting_create_exchange_rate(p_church_id uuid, p_base_currency text, p_quote_currency text, p_effective_date date, p_rate_type text, p_rate numeric, p_rate_source text, p_source_reference text, p_notes text)
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=true; service_role=false
CREATE OR REPLACE FUNCTION public.accounting_create_exchange_rate(p_church_id uuid, p_base_currency text, p_quote_currency text, p_effective_date date, p_rate_type text, p_rate numeric, p_rate_source text, p_source_reference text, p_notes text)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE v_actor uuid:=auth.uid(); v_base text:=pg_catalog.upper(pg_catalog.btrim(p_base_currency));
        v_quote text:=pg_catalog.upper(pg_catalog.btrim(p_quote_currency)); v_id uuid;
BEGIN
    IF v_actor IS NULL OR p_church_id IS NULL OR p_effective_date IS NULL THEN
        RAISE EXCEPTION 'Authentication, church and effective date are required.' USING ERRCODE='22023';
    END IF;
    IF v_base IS NULL OR v_quote IS NULL OR v_base=v_quote THEN
        RAISE EXCEPTION 'Distinct base and quote currencies are required.' USING ERRCODE='22023';
    END IF;
    IF p_rate IS NULL OR p_rate<=0 OR p_rate::text IN ('NaN','Infinity','-Infinity') OR p_rate<>pg_catalog.round(p_rate,12) THEN
        RAISE EXCEPTION 'Rate must be positive, finite and no more than 12 decimal places.' USING ERRCODE='22023';
    END IF;
    IF p_rate_type IS NULL OR p_rate_type NOT IN ('spot','closing','historical') THEN
        RAISE EXCEPTION 'Rate type must be spot, closing or historical.' USING ERRCODE='22023';
    END IF;
    IF pg_catalog.length(pg_catalog.btrim(COALESCE(p_rate_source,''))) NOT BETWEEN 2 AND 100
       OR (p_source_reference IS NOT NULL AND pg_catalog.length(p_source_reference)>500)
       OR (p_notes IS NOT NULL AND pg_catalog.length(p_notes)>2000) THEN
        RAISE EXCEPTION 'Rate source, reference or notes are invalid.' USING ERRCODE='22023';
    END IF;
    PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(p_church_id::text,0));
    PERFORM public.assert_church_accounting_permission(p_church_id,'accounting.exchange_rates.manage');

    IF (SELECT count(*) FROM public.accounting_church_currencies cc
        WHERE cc.church_id=p_church_id AND cc.currency_code IN (v_base,v_quote)
          AND cc.is_enabled IS TRUE)<>2 THEN
        RAISE EXCEPTION 'Both base and quote currencies must be enabled for this church.' USING ERRCODE='23514';
    END IF;

    INSERT INTO public.accounting_exchange_rates(
        church_id,base_currency,quote_currency,effective_date,rate_type,rate_value,
        rate_source,source_reference,notes,revision_no,status,created_by
    ) VALUES(
        p_church_id,v_base,v_quote,p_effective_date,p_rate_type,p_rate,
        pg_catalog.btrim(p_rate_source),NULLIF(pg_catalog.btrim(p_source_reference),''),
        NULLIF(pg_catalog.btrim(p_notes),''),1,'draft',v_actor
    ) RETURNING id INTO v_id;

    INSERT INTO public.accounting_audit_log(
        church_id,actor_user_id,action,entity_type,entity_id,description,metadata
    ) VALUES(
        p_church_id,v_actor,'exchange_rate_created','exchange_rate',v_id,
        'Draft exchange rate created.',
        pg_catalog.jsonb_build_object('base_currency',v_base,'quote_currency',v_quote,
          'effective_date',p_effective_date,'rate_type',p_rate_type,'rate_value',p_rate,
          'rate_source',pg_catalog.btrim(p_rate_source))
    );
    RETURN v_id;
END;
$function$
;

ALTER FUNCTION public.accounting_create_exchange_rate(uuid, text, text, date, text, numeric, text, text, text) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_create_exchange_rate(uuid, text, text, date, text, numeric, text, text, text) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.accounting_create_exchange_rate(uuid, text, text, date, text, numeric, text, text, text) TO authenticated;

-- accounting_guard_exchange_rate_mutation()
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=false; service_role=false
CREATE OR REPLACE FUNCTION public.accounting_guard_exchange_rate_mutation()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE v_parent public.accounting_exchange_rates%ROWTYPE;
        v_base_enabled boolean;
        v_quote_enabled boolean;
BEGIN
    IF TG_OP='DELETE' THEN
        RAISE EXCEPTION 'Exchange-rate history cannot be deleted; corrections are append-only.'
            USING ERRCODE='55000';
    END IF;

    IF TG_OP='INSERT' THEN
        SELECT cc.is_enabled INTO v_base_enabled
          FROM public.accounting_church_currencies cc
         WHERE cc.church_id=NEW.church_id AND cc.currency_code=NEW.base_currency;
        SELECT cc.is_enabled INTO v_quote_enabled
          FROM public.accounting_church_currencies cc
         WHERE cc.church_id=NEW.church_id AND cc.currency_code=NEW.quote_currency;
        IF v_base_enabled IS DISTINCT FROM TRUE OR v_quote_enabled IS DISTINCT FROM TRUE THEN
            RAISE EXCEPTION 'Both exchange-rate currencies must be enabled for the church.'
                USING ERRCODE='23514';
        END IF;

        IF NEW.supersedes_rate_id IS NULL THEN
            IF NEW.revision_no<>1 THEN
                RAISE EXCEPTION 'A root exchange rate must start at revision 1.' USING ERRCODE='23514';
            END IF;
        ELSE
            SELECT r.* INTO v_parent
              FROM public.accounting_exchange_rates r
             WHERE r.church_id=NEW.church_id AND r.id=NEW.supersedes_rate_id
             FOR UPDATE;
            IF NOT FOUND OR v_parent.status<>'approved'
               OR v_parent.base_currency IS DISTINCT FROM NEW.base_currency
               OR v_parent.quote_currency IS DISTINCT FROM NEW.quote_currency
               OR v_parent.effective_date IS DISTINCT FROM NEW.effective_date
               OR v_parent.rate_type IS DISTINCT FROM NEW.rate_type
               OR NEW.revision_no<>v_parent.revision_no+1 THEN
                RAISE EXCEPTION 'Correction must be the next revision of an approved rate with the same church, pair, date and type.'
                    USING ERRCODE='23514';
            END IF;
            IF EXISTS (SELECT 1 FROM public.accounting_exchange_rates child
                       WHERE child.church_id=NEW.church_id
                         AND child.supersedes_rate_id=NEW.supersedes_rate_id) THEN
                RAISE EXCEPTION 'This exchange-rate revision already has a child correction.'
                    USING ERRCODE='23505';
            END IF;
        END IF;
        RETURN NEW;
    END IF;

    -- Draft rows may be amended only through the creator-controlled RPC.
    IF OLD.status<>'draft' THEN
        RAISE EXCEPTION 'Approved exchange-rate rows are immutable.' USING ERRCODE='55000';
    END IF;
    IF NEW.id IS DISTINCT FROM OLD.id
       OR NEW.church_id IS DISTINCT FROM OLD.church_id
       OR NEW.base_currency IS DISTINCT FROM OLD.base_currency
       OR NEW.quote_currency IS DISTINCT FROM OLD.quote_currency
       OR NEW.effective_date IS DISTINCT FROM OLD.effective_date
       OR NEW.rate_type IS DISTINCT FROM OLD.rate_type
       OR NEW.revision_no IS DISTINCT FROM OLD.revision_no
       OR NEW.supersedes_rate_id IS DISTINCT FROM OLD.supersedes_rate_id
       OR NEW.created_by IS DISTINCT FROM OLD.created_by
       OR NEW.created_at IS DISTINCT FROM OLD.created_at THEN
        RAISE EXCEPTION 'Exchange-rate identity and revision lineage cannot be changed.' USING ERRCODE='55000';
    END IF;

    IF NEW.status='approved' THEN
        IF NEW.rate_value IS DISTINCT FROM OLD.rate_value
           OR NEW.rate_source IS DISTINCT FROM OLD.rate_source
           OR NEW.source_reference IS DISTINCT FROM OLD.source_reference
           OR NEW.notes IS DISTINCT FROM OLD.notes
           OR NEW.change_reason IS DISTINCT FROM OLD.change_reason
           OR NEW.approved_by IS NULL OR NEW.approved_at IS NULL
           OR NEW.approved_by IS NOT DISTINCT FROM NEW.created_by THEN
            RAISE EXCEPTION 'Approval may only change status and approval actor/time; approved rate values are immutable.'
                USING ERRCODE='23514';
        END IF;
    ELSIF NEW.status='draft' THEN
        IF NEW.approved_by IS NOT NULL OR NEW.approved_at IS NOT NULL THEN
            RAISE EXCEPTION 'Draft rates cannot contain approval metadata.' USING ERRCODE='23514';
        END IF;
    ELSE
        RAISE EXCEPTION 'Unsupported exchange-rate status transition.' USING ERRCODE='23514';
    END IF;
    RETURN NEW;
END;
$function$
;

ALTER FUNCTION public.accounting_guard_exchange_rate_mutation() OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_guard_exchange_rate_mutation() FROM PUBLIC, anon, authenticated, service_role;

-- accounting_guard_fx_account_config()
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=false; service_role=false
CREATE OR REPLACE FUNCTION public.accounting_guard_fx_account_config()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE v_functional text; v_fund_active boolean;
BEGIN
    SELECT s.functional_currency INTO v_functional
      FROM public.accounting_settings s
     WHERE s.church_id=NEW.church_id AND s.setup_completed_at IS NOT NULL;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Initialized church Accounting settings are required for FX account mapping.' USING ERRCODE='55000';
    END IF;
    PERFORM 1 FROM public.accounting_accounts a
     WHERE a.church_id=NEW.church_id
       AND a.id IN (NEW.realized_gain_account_id,NEW.realized_loss_account_id,
                    NEW.unrealized_gain_account_id,NEW.unrealized_loss_account_id)
     ORDER BY a.id FOR SHARE;
    SELECT f.is_active INTO v_fund_active
      FROM public.accounting_funds f
     WHERE f.church_id=NEW.church_id AND f.id=NEW.fund_id;
    IF NOT FOUND OR v_fund_active IS NOT TRUE THEN
        RAISE EXCEPTION 'FX account mapping requires an active fund belonging to this church.' USING ERRCODE='23514';
    END IF;
    IF EXISTS (
       SELECT 1 FROM public.accounting_accounts a
       WHERE a.church_id=NEW.church_id
         AND a.id IN (NEW.realized_gain_account_id,NEW.unrealized_gain_account_id)
         AND (a.account_type<>'income' OR a.normal_balance<>'credit'
           OR a.is_active IS NOT TRUE OR a.allow_direct_posting IS NOT TRUE
           OR a.currency_code IS DISTINCT FROM v_functional OR a.is_monetary_account IS TRUE)
    ) OR (
       SELECT count(*) FROM public.accounting_accounts a
       WHERE a.church_id=NEW.church_id
         AND a.id IN (NEW.realized_gain_account_id,NEW.unrealized_gain_account_id)
    )<>2 THEN
       RAISE EXCEPTION 'Realized and unrealized FX gains must map to distinct active, direct-posting, functional-currency income accounts in the same church.' USING ERRCODE='23514';
    END IF;
    IF EXISTS (
       SELECT 1 FROM public.accounting_accounts a
       WHERE a.church_id=NEW.church_id
         AND a.id IN (NEW.realized_loss_account_id,NEW.unrealized_loss_account_id)
         AND (a.account_type<>'expense' OR a.normal_balance<>'debit'
           OR a.is_active IS NOT TRUE OR a.allow_direct_posting IS NOT TRUE
           OR a.currency_code IS DISTINCT FROM v_functional OR a.is_monetary_account IS TRUE)
    ) OR (
       SELECT count(*) FROM public.accounting_accounts a
       WHERE a.church_id=NEW.church_id
         AND a.id IN (NEW.realized_loss_account_id,NEW.unrealized_loss_account_id)
    )<>2 THEN
       RAISE EXCEPTION 'Realized and unrealized FX losses must map to distinct active, direct-posting, functional-currency expense accounts in the same church.' USING ERRCODE='23514';
    END IF;
    RETURN NEW;
END;
$function$
;

ALTER FUNCTION public.accounting_guard_fx_account_config() OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_guard_fx_account_config() FROM PUBLIC, anon, authenticated, service_role;

-- accounting_select_approved_exchange_rate(p_church_id uuid, p_base_currency text, p_quote_currency text, p_effective_on date, p_rate_type text)
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=false; service_role=false
CREATE OR REPLACE FUNCTION public.accounting_select_approved_exchange_rate(p_church_id uuid, p_base_currency text, p_quote_currency text, p_effective_on date, p_rate_type text)
 RETURNS TABLE(rate_id uuid, rate_value numeric, effective_date date, revision_no integer, rate_source text, approved_at timestamp with time zone)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
    SELECT er.id,er.rate_value,er.effective_date,er.revision_no,er.rate_source,er.approved_at
      FROM public.accounting_exchange_rates er
      JOIN public.accounting_church_currencies b
        ON b.church_id=er.church_id AND b.currency_code=er.base_currency AND b.is_enabled IS TRUE
      JOIN public.accounting_church_currencies q
        ON q.church_id=er.church_id AND q.currency_code=er.quote_currency AND q.is_enabled IS TRUE
     WHERE er.church_id=p_church_id
       AND er.base_currency=pg_catalog.upper(pg_catalog.btrim(p_base_currency))
       AND er.quote_currency=pg_catalog.upper(pg_catalog.btrim(p_quote_currency))
       AND er.effective_date<=p_effective_on
       AND er.rate_type=p_rate_type
       AND er.status='approved'
       AND NOT EXISTS(
           SELECT 1 FROM public.accounting_exchange_rates child
           WHERE child.church_id=er.church_id
             AND child.supersedes_rate_id=er.id
             AND child.status='approved'
       )
     ORDER BY er.effective_date DESC,er.revision_no DESC,er.approved_at DESC
     LIMIT 1;
$function$
;

ALTER FUNCTION public.accounting_select_approved_exchange_rate(uuid, text, text, date, text) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_select_approved_exchange_rate(uuid, text, text, date, text) FROM PUBLIC, anon, authenticated, service_role;

-- accounting_update_draft_exchange_rate(p_rate_id uuid, p_rate numeric, p_rate_source text, p_source_reference text, p_notes text)
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=true; service_role=false
CREATE OR REPLACE FUNCTION public.accounting_update_draft_exchange_rate(p_rate_id uuid, p_rate numeric, p_rate_source text, p_source_reference text, p_notes text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE v_actor uuid:=auth.uid(); v_church uuid; v_old public.accounting_exchange_rates%ROWTYPE;
BEGIN
    SELECT er.church_id INTO v_church FROM public.accounting_exchange_rates er WHERE er.id=p_rate_id;
    IF NOT FOUND OR v_actor IS NULL THEN RAISE EXCEPTION 'Exchange rate or authenticated actor was not found.' USING ERRCODE='42501'; END IF;
    PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(v_church::text,0));
    PERFORM public.assert_church_accounting_permission(v_church,'accounting.exchange_rates.manage');
    IF p_rate IS NULL OR p_rate<=0 OR p_rate::text IN ('NaN','Infinity','-Infinity') OR p_rate<>pg_catalog.round(p_rate,12) THEN
        RAISE EXCEPTION 'Rate must be positive, finite and no more than 12 decimal places.' USING ERRCODE='22023';
    END IF;
    IF pg_catalog.length(pg_catalog.btrim(COALESCE(p_rate_source,''))) NOT BETWEEN 2 AND 100
       OR (p_source_reference IS NOT NULL AND pg_catalog.length(p_source_reference)>500)
       OR (p_notes IS NOT NULL AND pg_catalog.length(p_notes)>2000) THEN
        RAISE EXCEPTION 'Rate source, reference or notes are invalid.' USING ERRCODE='22023';
    END IF;
    SELECT er.* INTO v_old FROM public.accounting_exchange_rates er
     WHERE er.church_id=v_church AND er.id=p_rate_id AND er.status='draft'
       AND er.created_by=v_actor FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Only the creator may amend their own draft rate.' USING ERRCODE='42501'; END IF;
    UPDATE public.accounting_exchange_rates
       SET rate_value=p_rate,rate_source=pg_catalog.btrim(p_rate_source),
           source_reference=NULLIF(pg_catalog.btrim(p_source_reference),''),
           notes=NULLIF(pg_catalog.btrim(p_notes),'')
     WHERE church_id=v_church AND id=p_rate_id;
    INSERT INTO public.accounting_audit_log(
        church_id,actor_user_id,action,entity_type,entity_id,description,metadata
    ) VALUES(
        v_church,v_actor,'exchange_rate_updated','exchange_rate',p_rate_id,
        'Draft exchange rate amended by its creator.',
        pg_catalog.jsonb_build_object(
          'old_rate',v_old.rate_value,'new_rate',p_rate,
          'old_rate_source',v_old.rate_source,'new_rate_source',pg_catalog.btrim(p_rate_source),
          'old_source_reference',v_old.source_reference,
          'new_source_reference',NULLIF(pg_catalog.btrim(p_source_reference),''),
          'old_notes',v_old.notes,'new_notes',NULLIF(pg_catalog.btrim(p_notes),'')
        )
    );
END;
$function$
;

ALTER FUNCTION public.accounting_update_draft_exchange_rate(uuid, numeric, text, text, text) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_update_draft_exchange_rate(uuid, numeric, text, text, text) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.accounting_update_draft_exchange_rate(uuid, numeric, text, text, text) TO authenticated;
