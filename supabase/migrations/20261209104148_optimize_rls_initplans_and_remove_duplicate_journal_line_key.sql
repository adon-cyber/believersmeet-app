BEGIN;

DO $release_readiness_policy_tuning$
DECLARE
    r record;
    v_qual text;
    v_check text;
    v_sql text;
    v_targeted integer := 0;
    v_changed integer := 0;
BEGIN
    FOR r IN
        SELECT schemaname, tablename, policyname, qual, with_check
        FROM pg_policies
        WHERE schemaname = 'public'
          AND (tablename, policyname) IN (
            ('announcements', 'announcements_scoped_select'),
            ('announcements', 'announcements_super_admin_broadcast_insert'),
            ('business_directory', 'business_directory_insert_own_pending'),
            ('church_application_status_history', 'church_application_status_history_read_own_or_platform_admin'),
            ('church_financial_user_roles', 'church_financial_user_roles_self_or_manager_read'),
            ('comments', 'feed_comments_insert'),
            ('community_needs', 'community_needs_insert_own_church'),
            ('community_needs', 'community_needs_update_own'),
            ('event_registrations', 'event_registrations_delete_own_or_managed'),
            ('event_registrations', 'event_registrations_insert_own'),
            ('event_registrations', 'event_registrations_read_own_or_managed'),
            ('important_documents', 'important_documents_insert_church_admin'),
            ('inbox', 'inbox_member_insert'),
            ('posts', 'feed_posts_insert'),
            ('rsvps', 'rsvps_delete_own'),
            ('rsvps', 'rsvps_insert_own_approved_programme'),
            ('rsvps', 'rsvps_select_own'),
            ('violations', 'violations_authenticated_insert_own_pending'),
            ('volunteer_signups', 'volunteer_signups_own_delete'),
            ('volunteer_signups', 'volunteer_signups_own_insert')
          )
    LOOP
        v_targeted := v_targeted + 1;

        v_qual := CASE
            WHEN r.qual IS NULL THEN NULL
            ELSE regexp_replace(r.qual, 'auth\.(uid|jwt)\(\)', '(select auth.\1())', 'gi')
        END;
        v_check := CASE
            WHEN r.with_check IS NULL THEN NULL
            ELSE regexp_replace(r.with_check, 'auth\.(uid|jwt)\(\)', '(select auth.\1())', 'gi')
        END;

        IF v_qual IS DISTINCT FROM r.qual OR v_check IS DISTINCT FROM r.with_check THEN
            v_sql := format('ALTER POLICY %I ON %I.%I', r.policyname, r.schemaname, r.tablename);
            IF v_qual IS NOT NULL THEN
                v_sql := v_sql || format(' USING (%s)', v_qual);
            END IF;
            IF v_check IS NOT NULL THEN
                v_sql := v_sql || format(' WITH CHECK (%s)', v_check);
            END IF;
            EXECUTE v_sql;
            v_changed := v_changed + 1;
        END IF;
    END LOOP;

    IF v_targeted <> 20 THEN
        RAISE EXCEPTION 'Expected to find all 20 targeted RLS policies; found %.', v_targeted;
    END IF;

    -- Some policies are already initplan-optimised in the canonical baseline.
    -- Only policies that still contain direct auth.uid()/auth.jwt() calls are
    -- altered; requiring 20 changes made this migration non-idempotent.
END;
$release_readiness_policy_tuning$;

-- Keep _uk: three existing foreign keys depend on it.
-- Remove only the redundant duplicate unique constraint.
ALTER TABLE public.accounting_journal_lines
    DROP CONSTRAINT IF EXISTS accounting_journal_lines_church_id_id_uq;

COMMIT;
