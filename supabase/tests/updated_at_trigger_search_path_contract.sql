-- Read-only contract for the shared updated_at trigger function.
-- Run after 20261209094840_lock_updated_at_trigger_search_path.sql.

DO $test$
DECLARE
    v_definition TEXT;
    v_is_security_definer BOOLEAN;
    v_config TEXT[];
    v_trigger_count INTEGER;
BEGIN
    SELECT pg_get_functiondef(p.oid), p.prosecdef, p.proconfig
      INTO STRICT v_definition, v_is_security_definer, v_config
      FROM pg_proc p
     WHERE p.oid = 'public.update_updated_at_column()'::regprocedure;

    IF v_is_security_definer IS TRUE THEN
        RAISE EXCEPTION 'update_updated_at_column must remain a non-SECURITY DEFINER trigger function.';
    END IF;

    IF NOT COALESCE(v_config @> ARRAY['search_path=""'], FALSE) THEN
        RAISE EXCEPTION 'update_updated_at_column must pin an empty search_path.';
    END IF;

    IF position('NEW.updated_at = NOW()' IN v_definition) = 0
       OR position('RETURN NEW' IN v_definition) = 0 THEN
        RAISE EXCEPTION 'Timestamp trigger behavior changed unexpectedly.';
    END IF;

    SELECT count(*)::integer
      INTO v_trigger_count
      FROM pg_trigger t
     WHERE t.tgfoid = 'public.update_updated_at_column()'::regprocedure
       AND NOT t.tgisinternal;

    IF v_trigger_count < 1 THEN
        RAISE EXCEPTION 'Expected at least one trigger to use update_updated_at_column.';
    END IF;
END;
$test$;
