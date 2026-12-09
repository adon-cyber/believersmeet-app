-- Read-only contract for security-invoker public church directory views.
-- Run after 20261209094036_secure_public_church_directory_views.sql.

DO $test$
DECLARE
    v_options TEXT[];
    v_policy TEXT;
BEGIN
    SELECT c.reloptions
      INTO v_options
      FROM pg_class c
      JOIN pg_namespace n ON n.oid = c.relnamespace
     WHERE n.nspname = 'public'
       AND c.relname = 'church_directory';

    IF NOT COALESCE(v_options @> ARRAY['security_invoker=true'], FALSE)
       OR NOT COALESCE(v_options @> ARRAY['security_barrier=true'], FALSE) THEN
        RAISE EXCEPTION 'church_directory must be security_invoker and security_barrier.';
    END IF;

    SELECT c.reloptions
      INTO v_options
      FROM pg_class c
      JOIN pg_namespace n ON n.oid = c.relnamespace
     WHERE n.nspname = 'public'
       AND c.relname = 'church_giving_directory';

    IF NOT COALESCE(v_options @> ARRAY['security_invoker=true'], FALSE)
       OR NOT COALESCE(v_options @> ARRAY['security_barrier=true'], FALSE) THEN
        RAISE EXCEPTION 'church_giving_directory must be security_invoker and security_barrier.';
    END IF;

    IF NOT has_table_privilege('anon', 'public.church_directory', 'SELECT')
       OR NOT has_table_privilege('authenticated', 'public.church_directory', 'SELECT')
       OR NOT has_table_privilege('anon', 'public.church_giving_directory', 'SELECT')
       OR NOT has_table_privilege('authenticated', 'public.church_giving_directory', 'SELECT') THEN
        RAISE EXCEPTION 'Both public directory views must remain readable to anon and authenticated roles.';
    END IF;

    IF NOT (SELECT relrowsecurity FROM pg_class WHERE oid = 'public.churches'::regclass)
       OR NOT (SELECT relrowsecurity FROM pg_class WHERE oid = 'public.church_giving_settings'::regclass) THEN
        RAISE EXCEPTION 'Base directory tables must keep RLS enabled.';
    END IF;

    SELECT COALESCE(qual, '')
      INTO v_policy
      FROM pg_policies
     WHERE schemaname = 'public'
       AND tablename = 'churches'
       AND policyname = 'churches_public_directory_anon_read'
       AND cmd = 'SELECT';

    IF position('status = ''approved''' IN COALESCE(v_policy, '')) = 0 THEN
        RAISE EXCEPTION 'Anonymous church rows must be limited to approved churches.';
    END IF;

    SELECT COALESCE(qual, '')
      INTO v_policy
      FROM pg_policies
     WHERE schemaname = 'public'
       AND tablename = 'church_giving_settings'
       AND policyname = 'church_giving_settings_published_public_read'
       AND cmd = 'SELECT';

    IF position('is_published IS TRUE' IN COALESCE(v_policy, '')) = 0
       OR position('status = ''approved''' IN COALESCE(v_policy, '')) = 0 THEN
        RAISE EXCEPTION 'Giving settings must be both published and attached to an approved church.';
    END IF;

    IF NOT has_column_privilege('anon', 'public.churches', 'name', 'SELECT')
       OR NOT has_column_privilege('authenticated', 'public.churches', 'name', 'SELECT')
       OR NOT has_column_privilege('anon', 'public.church_giving_settings', 'account_number', 'SELECT') THEN
        RAISE EXCEPTION 'Expected narrowly scoped public directory columns are missing.';
    END IF;

    IF has_column_privilege('anon', 'public.churches', 'join_code', 'SELECT')
       OR has_column_privilege('authenticated', 'public.churches', 'join_code', 'SELECT')
       OR has_column_privilege('anon', 'public.churches', 'pesapal_consumer_key', 'SELECT')
       OR has_column_privilege('anon', 'public.churches', 'pesapal_consumer_secret', 'SELECT')
       OR has_column_privilege('authenticated', 'public.churches', 'pesapal_consumer_secret', 'SELECT')
       OR has_column_privilege('anon', 'public.churches', 'trial_ends_at', 'SELECT')
       OR has_column_privilege('anon', 'public.churches', 'admin_feedback', 'SELECT')
       OR has_column_privilege('anon', 'public.church_giving_settings', 'updated_at', 'SELECT')
       OR has_column_privilege('authenticated', 'public.church_giving_settings', 'updated_at', 'SELECT') THEN
        RAISE EXCEPTION 'A non-public church or giving-settings column is accessible to anon/authenticated.';
    END IF;
END;
$test$;
