-- READ-ONLY VERIFICATION ONLY.
-- Safe for inspection against a disposable PostgreSQL database or Staging.
-- All statements are SELECTs; this file contains no DDL or DML.

-- 1. Event pricing column shape.
SELECT
    column_name,
    data_type,
    is_nullable,
    column_default
FROM information_schema.columns
WHERE table_schema = 'public'
  AND table_name = 'events'
  AND column_name IN ('pricing_type', 'ticket_price', 'currency_code')
ORDER BY ordinal_position;

-- 2. Event pricing constraints.
SELECT
    conname,
    pg_get_constraintdef(oid) AS definition
FROM pg_constraint
WHERE conrelid = 'public.events'::regclass
  AND conname IN ('events_pricing_type_chk', 'events_pricing_state_chk')
ORDER BY conname;

-- 3. Live function signatures, security settings and effective execute grants.
SELECT
    p.oid::regprocedure AS function_signature,
    pg_get_function_arguments(p.oid) AS arguments,
    pg_get_function_result(p.oid) AS return_type,
    p.proowner::regrole AS function_owner,
    p.prosecdef AS security_definer,
    p.proconfig AS function_settings,
    p.proacl AS function_acl,
    has_function_privilege('anon', p.oid, 'EXECUTE') AS anon_can_execute,
    has_function_privilege('authenticated', p.oid, 'EXECUTE') AS authenticated_can_execute
FROM pg_proc p
JOIN pg_namespace n ON n.oid = p.pronamespace
WHERE n.nspname = 'public'
  AND p.proname IN (
      'create_event_secure',
      'get_event_pricing_options',
      'event_ticket_create_order',
      'guard_event_ticket_order'
  )
ORDER BY p.proname, p.oid;

-- 4. Event and ticket-order RLS, ACL and policies.
SELECT
    c.oid::regclass AS table_name,
    c.relrowsecurity AS rls_enabled,
    c.relforcerowsecurity AS rls_forced,
    c.relowner::regrole AS table_owner,
    c.relacl AS table_acl,
    has_table_privilege('anon', c.oid, 'SELECT') AS anon_can_select,
    has_table_privilege('anon', c.oid, 'INSERT') AS anon_can_insert,
    has_table_privilege('authenticated', c.oid, 'SELECT') AS authenticated_can_select,
    has_table_privilege('authenticated', c.oid, 'INSERT') AS authenticated_can_insert,
    has_table_privilege('authenticated', c.oid, 'UPDATE') AS authenticated_can_update
FROM pg_class c
WHERE c.oid IN (
    to_regclass('public.events'),
    to_regclass('public.event_ticket_orders')
)
ORDER BY c.oid::regclass::text;

SELECT
    schemaname,
    tablename,
    policyname,
    permissive,
    roles,
    cmd,
    qual,
    with_check
FROM pg_policies
WHERE schemaname = 'public'
  AND tablename IN ('events', 'event_ticket_orders')
ORDER BY tablename, policyname;

-- 5. Pricing-state data health. CHECK the same accepted state combinations.
SELECT
    pricing_type,
    count(*) AS row_count,
    count(*) FILTER (
        WHERE NOT (
            (pricing_type = 'legacy_unpriced'
                AND ticket_price IS NULL
                AND currency_code IS NULL)
            OR
            (pricing_type = 'free'
                AND ticket_price IS NOT NULL
                AND ticket_price = 0
                AND currency_code IS NOT NULL
                AND currency_code ~ '^[A-Z]{3}$')
            OR
            (pricing_type = 'paid'
                AND ticket_price IS NOT NULL
                AND ticket_price > 0
                AND currency_code IS NOT NULL
                AND currency_code ~ '^[A-Z]{3}$')
        )
    ) AS invalid_rows
FROM public.events
GROUP BY pricing_type
ORDER BY pricing_type;

-- 6. Current currency precision and existing amount-limit compatibility.
SELECT
    max(c.minor_unit_exponent) AS maximum_enabled_currency_exponent,
    count(*) FILTER (WHERE c.minor_unit_exponent > 4) AS enabled_currencies_above_checkout_precision
FROM public.accounting_church_currencies cc
JOIN public.accounting_currency_catalog c
  ON c.currency_code = cc.currency_code
WHERE cc.is_enabled IS TRUE
  AND c.is_current IS TRUE
  AND c.is_platform_supported IS TRUE;

SELECT
    count(*) FILTER (WHERE pricing_type = 'paid') AS paid_event_count,
    count(*) FILTER (
        WHERE pricing_type = 'paid' AND ticket_price > 1000000000
    ) AS paid_events_above_checkout_limit,
    max(ticket_price) FILTER (WHERE pricing_type = 'paid') AS highest_paid_event_price
FROM public.events;

SELECT
    count(*) AS ticket_order_count,
    count(*) FILTER (WHERE amount > 1000000000) AS orders_above_checkout_limit,
    max(amount) AS maximum_ticket_order_amount
FROM public.event_ticket_orders;

-- 7. Ticket-order trigger and all table constraints/index definitions.
SELECT
    t.tgname AS trigger_name,
    pg_get_triggerdef(t.oid) AS trigger_definition
FROM pg_trigger t
WHERE t.tgrelid = 'public.event_ticket_orders'::regclass
  AND NOT t.tgisinternal
ORDER BY t.tgname;

SELECT
    conname,
    contype,
    pg_get_constraintdef(oid) AS definition
FROM pg_constraint
WHERE conrelid = 'public.event_ticket_orders'::regclass
ORDER BY conname;

SELECT
    indexname,
    indexdef
FROM pg_indexes
WHERE schemaname = 'public'
  AND tablename = 'event_ticket_orders'
ORDER BY indexname;
