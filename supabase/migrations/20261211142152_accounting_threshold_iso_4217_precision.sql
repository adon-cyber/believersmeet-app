-- Keep journal approval threshold precision aligned with the ISO 4217
-- currency catalogue rather than assuming every non-UGX currency has two decimals.

CREATE OR REPLACE FUNCTION public.accounting_update_journal_approval_threshold(
    p_church_id uuid,
    p_threshold numeric
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_actor uuid := auth.uid();
    v_currency text;
    v_minor_unit smallint;
BEGIN
    IF p_threshold::text IN ('NaN', 'Infinity', '-Infinity') THEN
        RAISE EXCEPTION 'Approval threshold must be a finite numeric amount'
            USING ERRCODE = '22023';
    END IF;

    IF v_actor IS NULL
       OR p_church_id IS NULL
       OR p_threshold IS NULL
       OR p_threshold < 0
    THEN
        RAISE EXCEPTION 'Authentication, church, and a finite non-negative approval threshold are required'
            USING ERRCODE = '22023';
    END IF;

    PERFORM pg_catalog.pg_advisory_xact_lock(
        pg_catalog.hashtextextended(p_church_id::text, 0)
    );

    PERFORM public.assert_church_accounting_permission(
        p_church_id,
        'accounting.approvals.rules.manage'
    );

    SELECT s.functional_currency
      INTO v_currency
      FROM public.accounting_settings s
     WHERE s.church_id = p_church_id
       AND s.setup_completed_at IS NOT NULL
     FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Church accounting must be initialized first'
            USING ERRCODE = '55000';
    END IF;

    v_minor_unit := public.accounting_currency_minor_unit(v_currency);

    IF pg_catalog.round(p_threshold, v_minor_unit) <> p_threshold THEN
        RAISE EXCEPTION 'Approval threshold exceeds the ISO 4217 precision supported by %', v_currency
            USING ERRCODE = '22023';
    END IF;

    UPDATE public.accounting_settings
       SET journal_approval_threshold = p_threshold
     WHERE church_id = p_church_id;

    INSERT INTO public.accounting_audit_log (
        church_id, actor_user_id, action, entity_type, entity_id,
        description, metadata
    ) VALUES (
        p_church_id, v_actor, 'journal_approval_threshold_updated',
        'accounting_settings', p_church_id,
        'Journal approval threshold updated.',
        pg_catalog.jsonb_build_object(
            'threshold', p_threshold,
            'currency', v_currency,
            'minor_unit_exponent', v_minor_unit
        )
    );
END;
$function$;

COMMENT ON FUNCTION public.accounting_update_journal_approval_threshold(uuid,numeric)
IS 'Updates the non-negative journal approval threshold using the current ISO 4217 minor-unit exponent; permission-checked and append-audited.';
