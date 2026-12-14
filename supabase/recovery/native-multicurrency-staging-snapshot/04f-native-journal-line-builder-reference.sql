-- STAGING LIVE NATIVE JOURNAL-LINE BUILDER
-- Reference only; not an executable migration. Captured 2026-12-14.
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=false; service_role=false
-- Validates client input, derives approved FX rate snapshots, initializes
-- foreign positions, and creates the functional/native journal lines and
-- realized FX lines server-side.

CREATE OR REPLACE FUNCTION public.accounting_replace_journal_lines(p_church_id uuid, p_journal_id uuid, p_lines jsonb)
 RETURNS TABLE(total_debits numeric, total_credits numeric, line_count integer)
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
    v_line JSONB;
    v_account_id UUID;
    v_fund_id UUID;
    v_department_id UUID;
    v_account_currency TEXT;
    v_account_type TEXT;
    v_normal_balance TEXT;
    v_account_active BOOLEAN;
    v_direct_posting BOOLEAN;
    v_is_monetary BOOLEAN;
    v_monetary_kind TEXT;
    v_fund_active BOOLEAN;
    v_department_active BOOLEAN;
    v_functional_currency TEXT;
    v_journal_date DATE;
    v_multicurrency_enabled BOOLEAN;
    v_account_minor SMALLINT;
    v_functional_minor SMALLINT;
    v_debit NUMERIC;
    v_credit NUMERIC;
    v_native_debit NUMERIC;
    v_native_credit NUMERIC;
    v_spot_rate NUMERIC(28,12);
    v_rate_id UUID;
    v_rate_effective_date DATE;
    v_rate_source TEXT;
    v_spot_functional NUMERIC(20,4);
    v_carrying_functional NUMERIC(20,4);
    v_wac_rate NUMERIC(28,12);
    v_fx_difference NUMERIC(20,4);
    v_position_id UUID;
    v_position_version BIGINT;
    v_position_native NUMERIC(20,4);
    v_position_carrying NUMERIC(20,4);
    v_realized_gain_account UUID;
    v_realized_loss_account UUID;
    v_line_id UUID;
    v_description TEXT;
    v_transaction_reference TEXT;
    v_seen_positions TEXT[] := ARRAY[]::TEXT[];
    v_position_key TEXT;
    v_position RECORD;
    v_total_debits NUMERIC(20,4) := 0;
    v_total_credits NUMERIC(20,4) := 0;
    v_count INTEGER := 0;
BEGIN
    IF p_church_id IS NULL OR p_journal_id IS NULL
       OR pg_catalog.jsonb_typeof(p_lines) IS DISTINCT FROM 'array'
       OR pg_catalog.jsonb_array_length(p_lines) NOT BETWEEN 2 AND 500 THEN
        RAISE EXCEPTION 'A journal must contain between 2 and 500 input lines.' USING ERRCODE='22023';
    END IF;

    SELECT j.functional_currency,j.journal_date,s.native_multicurrency_journals_enabled
      INTO v_functional_currency,v_journal_date,v_multicurrency_enabled
      FROM public.accounting_journals j
      JOIN public.accounting_settings s ON s.church_id=j.church_id
     WHERE j.church_id=p_church_id AND j.id=p_journal_id AND j.status='draft'
     FOR UPDATE OF j,s;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Draft journal or initialized church settings were not found.' USING ERRCODE='P0002';
    END IF;

    v_functional_minor:=public.accounting_currency_minor_unit(v_functional_currency);
    IF v_functional_minor IS NULL THEN
        RAISE EXCEPTION 'Functional-currency precision metadata is missing.' USING ERRCODE='23514';
    END IF;

    -- First pass: validate ownership, active dimensions and the input denomination.
    -- Server-owned snapshots/rates/functional amounts are never accepted from JSON.
    FOR v_line IN SELECT value FROM pg_catalog.jsonb_array_elements(p_lines) LOOP
        v_account_id:=NULLIF(pg_catalog.btrim(v_line->>'account_id'),'')::UUID;
        v_fund_id:=NULLIF(pg_catalog.btrim(v_line->>'fund_id'),'')::UUID;
        v_department_id:=NULLIF(pg_catalog.btrim(v_line->>'department_id'),'')::UUID;
        v_description:=NULLIF(pg_catalog.btrim(COALESCE(v_line->>'description','')),'');
        IF v_account_id IS NULL OR v_fund_id IS NULL THEN
            RAISE EXCEPTION 'Each journal line requires an account and fund.' USING ERRCODE='22023';
        END IF;
        IF v_description IS NOT NULL AND pg_catalog.length(v_description)>500 THEN
            RAISE EXCEPTION 'Journal line description cannot exceed 500 characters.' USING ERRCODE='22023';
        END IF;

        SELECT a.currency_code,a.account_type,a.normal_balance,a.is_active,a.allow_direct_posting,
               a.is_monetary_account,a.monetary_account_kind
          INTO v_account_currency,v_account_type,v_normal_balance,v_account_active,v_direct_posting,
               v_is_monetary,v_monetary_kind
          FROM public.accounting_accounts a
         WHERE a.church_id=p_church_id AND a.id=v_account_id
         FOR SHARE;
        IF NOT FOUND OR v_account_active IS NOT TRUE OR v_direct_posting IS NOT TRUE THEN
            RAISE EXCEPTION 'Every journal line must use an active, direct-posting account belonging to this church.' USING ERRCODE='23514';
        END IF;
        SELECT f.is_active INTO v_fund_active FROM public.accounting_funds f
         WHERE f.church_id=p_church_id AND f.id=v_fund_id FOR SHARE;
        IF NOT FOUND OR v_fund_active IS NOT TRUE THEN
            RAISE EXCEPTION 'Every journal line must use an active fund belonging to this church.' USING ERRCODE='23514';
        END IF;
        IF v_department_id IS NOT NULL THEN
            SELECT d.is_active INTO v_department_active FROM public.accounting_departments d
             WHERE d.church_id=p_church_id AND d.id=v_department_id FOR SHARE;
            IF NOT FOUND OR v_department_active IS NOT TRUE THEN
                RAISE EXCEPTION 'Journal department must be active and belong to this church.' USING ERRCODE='23514';
            END IF;
        END IF;

        IF v_account_currency=v_functional_currency THEN
            v_debit:=COALESCE(NULLIF(pg_catalog.btrim(v_line->>'debit_amount'),'')::NUMERIC,0);
            v_credit:=COALESCE(NULLIF(pg_catalog.btrim(v_line->>'credit_amount'),'')::NUMERIC,0);
            IF v_debit<0 OR v_credit<0
               OR v_debit::TEXT IN ('NaN','Infinity','-Infinity')
               OR v_credit::TEXT IN ('NaN','Infinity','-Infinity')
               OR ((v_debit>0)=(v_credit>0)) THEN
                RAISE EXCEPTION 'Functional-currency line requires exactly one positive finite debit or credit.' USING ERRCODE='22023';
            END IF;
            v_account_minor:=public.accounting_currency_minor_unit(v_account_currency);
            IF v_account_minor IS NULL OR pg_catalog.round(v_debit,v_functional_minor)<>v_debit
               OR pg_catalog.round(v_credit,v_functional_minor)<>v_credit THEN
                RAISE EXCEPTION 'Functional journal amounts exceed the currency catalogue precision.' USING ERRCODE='22023';
            END IF;
            IF v_line ?| ARRAY['account_debit_amount','account_credit_amount','transaction_currency',
                  'transaction_debit_amount','transaction_credit_amount','transaction_rate_to_functional',
                  'transaction_exchange_rate_id','transaction_rate_effective_date'] THEN
                RAISE EXCEPTION 'Functional-account line payloads must not provide server-owned native or transaction snapshots.' USING ERRCODE='22023';
            END IF;
        ELSE
            IF v_multicurrency_enabled IS NOT TRUE THEN
                RAISE EXCEPTION 'Foreign-currency journal posting remains disabled until the accounting UI and release controls are approved.' USING ERRCODE='55000';
            END IF;
            IF v_is_monetary IS NOT TRUE OR v_monetary_kind NOT IN ('cash','bank','mobile_money')
               OR v_account_type<>'asset' OR v_normal_balance<>'debit' THEN
                RAISE EXCEPTION 'Phase 1 foreign denomination is limited to explicitly classified cash, bank and mobile-money monetary assets.' USING ERRCODE='23514';
            END IF;
            v_debit:=COALESCE(NULLIF(pg_catalog.btrim(v_line->>'debit_amount'),'')::NUMERIC,0);
            v_credit:=COALESCE(NULLIF(pg_catalog.btrim(v_line->>'credit_amount'),'')::NUMERIC,0);
            IF v_debit<>0 OR v_credit<>0 THEN
                RAISE EXCEPTION 'Foreign-account functional amounts are server-calculated; send account_debit_amount/account_credit_amount only.' USING ERRCODE='22023';
            END IF;
            v_native_debit:=COALESCE(NULLIF(pg_catalog.btrim(v_line->>'account_debit_amount'),'')::NUMERIC,0);
            v_native_credit:=COALESCE(NULLIF(pg_catalog.btrim(v_line->>'account_credit_amount'),'')::NUMERIC,0);
            IF v_native_debit<0 OR v_native_credit<0
               OR v_native_debit::TEXT IN ('NaN','Infinity','-Infinity')
               OR v_native_credit::TEXT IN ('NaN','Infinity','-Infinity')
               OR ((v_native_debit>0)=(v_native_credit>0)) THEN
                RAISE EXCEPTION 'Foreign-account line requires exactly one positive finite native debit or credit.' USING ERRCODE='22023';
            END IF;
            v_account_minor:=public.accounting_currency_minor_unit(v_account_currency);
            IF v_account_minor IS NULL OR pg_catalog.round(v_native_debit,v_account_minor)<>v_native_debit
               OR pg_catalog.round(v_native_credit,v_account_minor)<>v_native_credit THEN
                RAISE EXCEPTION 'Native journal amounts exceed the currency catalogue precision for %.',v_account_currency USING ERRCODE='22023';
            END IF;
            IF v_account_currency NOT IN (
                SELECT cc.currency_code FROM public.accounting_church_currencies cc
                 WHERE cc.church_id=p_church_id AND cc.is_enabled IS TRUE
            ) THEN
                RAISE EXCEPTION 'Foreign account currency is not enabled for this church.' USING ERRCODE='23514';
            END IF;
            v_position_key:=v_account_id::TEXT||'|'||v_fund_id::TEXT;
            IF v_position_key=ANY(v_seen_positions) THEN
                RAISE EXCEPTION 'A journal may contain only one foreign movement per account/fund position. Split sequential movements into separate journals.' USING ERRCODE='23514';
            END IF;
            v_seen_positions:=array_append(v_seen_positions,v_position_key);
        END IF;
    END LOOP;

    -- Create zero-balance position rows if needed, then lock all affected positions
    -- in deterministic account/fund order before calculating any carrying values.
    INSERT INTO public.accounting_fx_account_fund_positions(
        church_id,ledger_account_id,fund_id,currency_code,native_balance,functional_carrying_amount,position_version
    )
    SELECT p_church_id,a.id,x.fund_id,a.currency_code,0,0,0
      FROM (
          SELECT DISTINCT (e.value->>'account_id')::UUID AS account_id,
                          (e.value->>'fund_id')::UUID AS fund_id
            FROM pg_catalog.jsonb_array_elements(p_lines) e(value)
      ) x
      JOIN public.accounting_accounts a
        ON a.church_id=p_church_id AND a.id=x.account_id
     WHERE a.currency_code<>v_functional_currency
     ORDER BY a.id,x.fund_id
    ON CONFLICT(church_id,ledger_account_id,fund_id,currency_code) DO NOTHING;

    FOR v_position IN
        SELECT p.id
          FROM public.accounting_fx_account_fund_positions p
          JOIN (
              SELECT DISTINCT (e.value->>'account_id')::UUID AS account_id,
                              (e.value->>'fund_id')::UUID AS fund_id
                FROM pg_catalog.jsonb_array_elements(p_lines) e(value)
          ) x ON x.account_id=p.ledger_account_id AND x.fund_id=p.fund_id
         WHERE p.church_id=p_church_id
         ORDER BY p.id
    LOOP
        PERFORM 1 FROM public.accounting_fx_account_fund_positions p
         WHERE p.church_id=p_church_id AND p.id=v_position.id FOR UPDATE;
    END LOOP;

    DELETE FROM public.accounting_journal_lines l
     WHERE l.church_id=p_church_id AND l.journal_id=p_journal_id;

    PERFORM pg_catalog.set_config('app.accounting_allow_native_journal_write','on',TRUE);

    FOR v_line IN SELECT value FROM pg_catalog.jsonb_array_elements(p_lines) LOOP
        v_account_id:=NULLIF(pg_catalog.btrim(v_line->>'account_id'),'')::UUID;
        v_fund_id:=NULLIF(pg_catalog.btrim(v_line->>'fund_id'),'')::UUID;
        v_department_id:=NULLIF(pg_catalog.btrim(v_line->>'department_id'),'')::UUID;
        v_description:=NULLIF(pg_catalog.btrim(COALESCE(v_line->>'description','')),'');
        v_transaction_reference:=NULLIF(pg_catalog.btrim(COALESCE(v_line->>'transaction_reference','')),'');
        SELECT a.currency_code INTO v_account_currency FROM public.accounting_accounts a
         WHERE a.church_id=p_church_id AND a.id=v_account_id;

        IF v_account_currency=v_functional_currency THEN
            v_debit:=COALESCE(NULLIF(pg_catalog.btrim(v_line->>'debit_amount'),'')::NUMERIC,0);
            v_credit:=COALESCE(NULLIF(pg_catalog.btrim(v_line->>'credit_amount'),'')::NUMERIC,0);
            v_count:=v_count+1;
            INSERT INTO public.accounting_journal_lines(
                church_id,journal_id,line_number,account_id,fund_id,department_id,line_description,debit_amount,credit_amount
            ) VALUES(p_church_id,p_journal_id,v_count,v_account_id,v_fund_id,v_department_id,v_description,v_debit,v_credit);
            v_total_debits:=v_total_debits+v_debit;
            v_total_credits:=v_total_credits+v_credit;
        ELSE
            v_native_debit:=COALESCE(NULLIF(pg_catalog.btrim(v_line->>'account_debit_amount'),'')::NUMERIC,0);
            v_native_credit:=COALESCE(NULLIF(pg_catalog.btrim(v_line->>'account_credit_amount'),'')::NUMERIC,0);
            SELECT p.id,p.position_version,p.native_balance,p.functional_carrying_amount
              INTO v_position_id,v_position_version,v_position_native,v_position_carrying
              FROM public.accounting_fx_account_fund_positions p
             WHERE p.church_id=p_church_id AND p.ledger_account_id=v_account_id
               AND p.fund_id=v_fund_id AND p.currency_code=v_account_currency
             FOR UPDATE;
            IF NOT FOUND THEN RAISE EXCEPTION 'Foreign monetary account position was not initialized.' USING ERRCODE='23503'; END IF;

            IF EXISTS(
                SELECT 1
                  FROM public.accounting_journal_lines prior_line
                  JOIN public.accounting_journals prior_journal
                    ON prior_journal.church_id=prior_line.church_id AND prior_journal.id=prior_line.journal_id
                 WHERE prior_line.church_id=p_church_id
                   AND prior_line.account_position_id=v_position_id
                   AND prior_line.journal_id<>p_journal_id
                   AND prior_journal.status IN ('posted','reversed')
                   AND prior_journal.journal_date>v_journal_date
            ) THEN
                RAISE EXCEPTION 'Foreign monetary movements cannot be backdated ahead of a later posted movement for the same account/fund position.' USING ERRCODE='23514';
            END IF;

            SELECT r.rate_id,r.rate_value,r.effective_date,r.rate_source
              INTO v_rate_id,v_spot_rate,v_rate_effective_date,v_rate_source
              FROM public.accounting_select_approved_exchange_rate(
                p_church_id,v_account_currency,v_functional_currency,v_journal_date,'spot'
              ) r;
            IF NOT FOUND OR v_rate_id IS NULL OR v_spot_rate<=0 THEN
                RAISE EXCEPTION 'No approved effective spot rate exists for % to % on %.',
                    v_account_currency,v_functional_currency,v_journal_date USING ERRCODE='23514';
            END IF;

            IF v_native_debit>0 THEN
                v_debit:=pg_catalog.round(v_native_debit*v_spot_rate,v_functional_minor);
                v_credit:=0;
                v_carrying_functional:=v_debit;
                v_wac_rate:=v_spot_rate;
                v_fx_difference:=0;
                v_count:=v_count+1;
                INSERT INTO public.accounting_journal_lines(
                    church_id,journal_id,line_number,account_id,fund_id,department_id,line_description,
                    debit_amount,credit_amount,account_currency,account_debit_amount,account_credit_amount,
                    account_movement_basis,account_rate_basis,account_rate_to_functional,account_exchange_rate_id,
                    account_rate_effective_date,transaction_currency,transaction_debit_amount,transaction_credit_amount,
                    transaction_rate_to_functional,transaction_exchange_rate_id,transaction_rate_effective_date,
                    transaction_reference,account_position_id,account_position_version_snapshot,
                    account_position_native_balance_snapshot,account_position_functional_carrying_snapshot
                ) VALUES(
                    p_church_id,p_journal_id,v_count,v_account_id,v_fund_id,v_department_id,v_description,
                    v_debit,v_credit,v_account_currency,v_native_debit,0,
                    'foreign_inflow_spot','spot',v_spot_rate,v_rate_id,v_rate_effective_date,
                    v_account_currency,v_native_debit,0,v_spot_rate,v_rate_id,v_rate_effective_date,
                    v_transaction_reference,v_position_id,v_position_version,v_position_native,v_position_carrying
                ) RETURNING id INTO v_line_id;
                v_total_debits:=v_total_debits+v_debit;
            ELSE
                IF v_position_native<=0 OR v_position_carrying<=0 OR v_native_credit>v_position_native THEN
                    RAISE EXCEPTION 'Foreign monetary outflow exceeds the available account/fund native balance.' USING ERRCODE='23514';
                END IF;
                v_wac_rate:=pg_catalog.round(v_position_carrying/v_position_native,12);
                IF v_native_credit=v_position_native THEN
                    v_carrying_functional:=v_position_carrying;
                ELSE
                    v_carrying_functional:=pg_catalog.round(v_native_credit*v_wac_rate,v_functional_minor);
                END IF;
                v_spot_functional:=pg_catalog.round(v_native_credit*v_spot_rate,v_functional_minor);
                v_fx_difference:=v_spot_functional-v_carrying_functional;
                v_debit:=0;
                v_credit:=v_carrying_functional;
                v_count:=v_count+1;
                INSERT INTO public.accounting_journal_lines(
                    church_id,journal_id,line_number,account_id,fund_id,department_id,line_description,
                    debit_amount,credit_amount,account_currency,account_debit_amount,account_credit_amount,
                    account_movement_basis,account_rate_basis,account_rate_to_functional,account_exchange_rate_id,
                    account_rate_effective_date,transaction_currency,transaction_debit_amount,transaction_credit_amount,
                    transaction_rate_to_functional,transaction_exchange_rate_id,transaction_rate_effective_date,
                    transaction_reference,account_position_id,account_position_version_snapshot,
                    account_position_native_balance_snapshot,account_position_functional_carrying_snapshot
                ) VALUES(
                    p_church_id,p_journal_id,v_count,v_account_id,v_fund_id,v_department_id,v_description,
                    v_debit,v_credit,v_account_currency,0,v_native_credit,
                    'foreign_outflow_moving_average','moving_average',v_wac_rate,NULL,v_journal_date,
                    v_account_currency,0,v_native_credit,v_spot_rate,v_rate_id,v_rate_effective_date,
                    v_transaction_reference,v_position_id,v_position_version,v_position_native,v_position_carrying
                ) RETURNING id INTO v_line_id;
                v_total_credits:=v_total_credits+v_credit;

                IF v_fx_difference>0 THEN
                    SELECT c.realized_gain_account_id INTO v_realized_gain_account
                      FROM public.accounting_fx_account_config c
                     WHERE c.church_id=p_church_id AND c.fund_id=v_fund_id;
                    IF NOT FOUND THEN RAISE EXCEPTION 'Realized FX gain account mapping is missing for fund %.',v_fund_id USING ERRCODE='23514'; END IF;
                    v_count:=v_count+1;
                    INSERT INTO public.accounting_journal_lines(
                        church_id,journal_id,line_number,account_id,fund_id,department_id,line_description,
                        debit_amount,credit_amount,generated_fx_from_line_id
                    ) VALUES(
                        p_church_id,p_journal_id,v_count,v_realized_gain_account,v_fund_id,v_department_id,
                        'Realized foreign-exchange gain on account outflow',0,v_fx_difference,v_line_id
                    );
                    v_total_credits:=v_total_credits+v_fx_difference;
                ELSIF v_fx_difference<0 THEN
                    SELECT c.realized_loss_account_id INTO v_realized_loss_account
                      FROM public.accounting_fx_account_config c
                     WHERE c.church_id=p_church_id AND c.fund_id=v_fund_id;
                    IF NOT FOUND THEN RAISE EXCEPTION 'Realized FX loss account mapping is missing for fund %.',v_fund_id USING ERRCODE='23514'; END IF;
                    v_count:=v_count+1;
                    INSERT INTO public.accounting_journal_lines(
                        church_id,journal_id,line_number,account_id,fund_id,department_id,line_description,
                        debit_amount,credit_amount,generated_fx_from_line_id
                    ) VALUES(
                        p_church_id,p_journal_id,v_count,v_realized_loss_account,v_fund_id,v_department_id,
                        'Realized foreign-exchange loss on account outflow',pg_catalog.abs(v_fx_difference),0,v_line_id
                    );
                    v_total_debits:=v_total_debits+pg_catalog.abs(v_fx_difference);
                END IF;
            END IF;
        END IF;
    END LOOP;

    PERFORM pg_catalog.set_config('app.accounting_allow_native_journal_write','off',TRUE);

    IF v_count<2 OR v_total_debits<=0 OR v_total_debits<>v_total_credits THEN
        RAISE EXCEPTION 'Journal is not balanced after native conversion and generated FX lines: debits %, credits %.',
            v_total_debits,v_total_credits USING ERRCODE='23514';
    END IF;
    IF EXISTS(
        SELECT l.fund_id FROM public.accounting_journal_lines l
         WHERE l.church_id=p_church_id AND l.journal_id=p_journal_id
         GROUP BY l.fund_id
        HAVING pg_catalog.sum(l.debit_amount)<>pg_catalog.sum(l.credit_amount)
    ) THEN
        RAISE EXCEPTION 'Every fund must balance independently after realized FX lines are included.' USING ERRCODE='23514';
    END IF;

    UPDATE public.accounting_journals
       SET total_debits=v_total_debits,total_credits=v_total_credits
     WHERE church_id=p_church_id AND id=p_journal_id;
    RETURN QUERY SELECT v_total_debits,v_total_credits,v_count;
END;
$function$
;

ALTER FUNCTION public.accounting_replace_journal_lines(uuid, uuid, jsonb) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_replace_journal_lines(uuid, uuid, jsonb) FROM PUBLIC, anon, authenticated, service_role;
