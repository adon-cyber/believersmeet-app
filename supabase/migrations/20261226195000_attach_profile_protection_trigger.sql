-- Restore the canonical V4 profile protection trigger in clean replays.
-- The V4 baseline carries the reviewed guard function and transaction-scoped
-- authorization tables, but intentionally defers attaching the trigger until
-- Super Admin setup. This forward migration makes that prerequisite explicit.
-- It is safe when an equivalent enabled BEFORE UPDATE row trigger already
-- exists on shared Staging.

BEGIN;

DO $profile_protection_trigger$
DECLARE
    v_guard_function oid;
    v_attached_count integer;
    v_valid_count integer;
BEGIN
    IF to_regclass('public.profiles') IS NULL THEN
        RAISE EXCEPTION 'Profile protection requires public.profiles.';
    END IF;

    v_guard_function := to_regprocedure('public.prevent_admin_role_change()');

    IF v_guard_function IS NULL THEN
        RAISE EXCEPTION
            'The canonical public.prevent_admin_role_change() guard function is missing.';
    END IF;

    SELECT
        pg_catalog.count(*),
        pg_catalog.count(*) FILTER (
            WHERE t.tgtype = 19
              AND t.tgenabled IN ('O', 'A')
        )
    INTO v_attached_count, v_valid_count
    FROM pg_catalog.pg_trigger AS t
    WHERE t.tgrelid = 'public.profiles'::regclass
      AND NOT t.tgisinternal
      AND (
          t.tgfoid = v_guard_function
          OR t.tgname = 'prevent_admin_role_change'
      );

    IF v_attached_count = 0 THEN
        EXECUTE
            'CREATE TRIGGER prevent_admin_role_change
             BEFORE UPDATE ON public.profiles
             FOR EACH ROW
             EXECUTE FUNCTION public.prevent_admin_role_change()';
    ELSIF v_attached_count <> 1 OR v_valid_count <> 1 THEN
        RAISE EXCEPTION
            'Expected exactly one enabled BEFORE UPDATE row trigger using public.prevent_admin_role_change() on public.profiles; found % candidate(s), % valid.',
            v_attached_count,
            v_valid_count;
    END IF;

    -- Verify the final state, including a trigger created in this migration.
    SELECT
        pg_catalog.count(*),
        pg_catalog.count(*) FILTER (
            WHERE t.tgtype = 19
              AND t.tgenabled IN ('O', 'A')
              AND t.tgfoid = v_guard_function
        )
    INTO v_attached_count, v_valid_count
    FROM pg_catalog.pg_trigger AS t
    WHERE t.tgrelid = 'public.profiles'::regclass
      AND NOT t.tgisinternal
      AND (
          t.tgfoid = v_guard_function
          OR t.tgname = 'prevent_admin_role_change'
      );

    IF v_attached_count <> 1 OR v_valid_count <> 1 THEN
        RAISE EXCEPTION
            'Profile protection trigger did not reach its required enabled BEFORE UPDATE row-trigger state.';
    END IF;
END;
$profile_protection_trigger$;

COMMENT ON FUNCTION public.prevent_admin_role_change() IS
    'Protects profile role, church membership and administrative fields using allowlist and transaction-scoped one-use authorization records.';

COMMIT;
