\set ON_ERROR_STOP on
INSERT INTO auth.users VALUES
 ('00000000-0000-4000-8000-000000000001'),
 ('00000000-0000-4000-8000-000000000002');
INSERT INTO public.churches (id, status, pesapal_consumer_key, pesapal_consumer_secret) VALUES
 ('20000000-0000-4000-8000-000000000001','approved','key-one','secret-one'),
 ('20000000-0000-4000-8000-000000000002','approved',NULL,NULL);
INSERT INTO public.accounting_currency_catalog
 (currency_code,currency_name,minor_unit_exponent,iso_item_type,is_fund,is_current,is_platform_supported)
VALUES
 ('UGX','Uganda Shilling',0,'currency',false,true,true),
 ('KES','Kenyan Shilling',2,'currency',false,true,true),
 ('USD','US Dollar',2,'currency',false,true,true),
 ('ZZZ','Unsupported',2,'currency',false,true,false);
INSERT INTO public.accounting_church_currencies VALUES
 ('20000000-0000-4000-8000-000000000001','UGX',true),
 ('20000000-0000-4000-8000-000000000001','KES',true),
 ('20000000-0000-4000-8000-000000000001','USD',false),
 ('20000000-0000-4000-8000-000000000002','UGX',true);

SELECT set_config('request.jwt.claim.sub','00000000-0000-4000-8000-000000000001',false);
SELECT set_config('app.test_super_admin','true',false);
SET ROLE authenticated;
SELECT public.super_admin_set_church_pesapal_currency_capability(
 '20000000-0000-4000-8000-000000000001','KES',true,
 'PESAPAL-SUPPORT-CASE-2026-1001',
 'Pesapal confirmed this church merchant can charge KES through API 3.');
RESET ROLE;

SET ROLE service_role;
DO $test$
BEGIN
 IF public.is_event_pesapal_currency_enabled('20000000-0000-4000-8000-000000000001','KES') IS NOT TRUE
 THEN RAISE EXCEPTION 'Verified KES capability not accepted for Church One'; END IF;
 IF public.is_event_pesapal_currency_enabled('20000000-0000-4000-8000-000000000002','KES') IS NOT FALSE
 THEN RAISE EXCEPTION 'Church One capability leaked to Church Two'; END IF;
 IF public.is_event_pesapal_currency_enabled('20000000-0000-4000-8000-000000000001','USD') IS NOT FALSE
 THEN RAISE EXCEPTION 'Unverified USD capability was accepted'; END IF;
END $test$;
RESET ROLE;

UPDATE public.accounting_church_currencies SET is_enabled=false
 WHERE church_id='20000000-0000-4000-8000-000000000001' AND currency_code='KES';
SET ROLE service_role;
DO $test$
BEGIN
 IF public.is_event_pesapal_currency_enabled('20000000-0000-4000-8000-000000000001','KES') IS NOT FALSE
 THEN RAISE EXCEPTION 'Accounting disablement did not block checkout'; END IF;
END $test$;
RESET ROLE;
UPDATE public.accounting_church_currencies SET is_enabled=true
 WHERE church_id='20000000-0000-4000-8000-000000000001' AND currency_code='KES';

SET ROLE authenticated;
SELECT public.super_admin_set_church_pesapal_currency_capability(
 '20000000-0000-4000-8000-000000000001','KES',false,NULL,
 'Merchant capability was withdrawn pending a new provider review.');
RESET ROLE;
SET ROLE service_role;
DO $test$
BEGIN
 IF public.is_event_pesapal_currency_enabled('20000000-0000-4000-8000-000000000001','KES') IS NOT FALSE
 THEN RAISE EXCEPTION 'Disabled Pesapal capability still permits checkout'; END IF;
END $test$;
RESET ROLE;

DO $test$
BEGIN
 BEGIN
  PERFORM public.super_admin_set_church_pesapal_currency_capability(
   '20000000-0000-4000-8000-000000000002','UGX',true,
   'PESAPAL-SUPPORT-CASE-2026-1002','Attempt to enable without merchant credentials.');
  RAISE EXCEPTION 'Missing merchant credentials did not block enablement';
 EXCEPTION WHEN SQLSTATE '55000' THEN NULL;
 END;
 BEGIN
  PERFORM public.super_admin_set_church_pesapal_currency_capability(
   '20000000-0000-4000-8000-000000000001','ZZZ',true,
   'PESAPAL-SUPPORT-CASE-2026-1003','Attempt to enable unsupported test currency.');
  RAISE EXCEPTION 'Unsupported currency did not block enablement';
 EXCEPTION WHEN SQLSTATE '22023' THEN NULL;
 END;
END $test$;

SELECT set_config('app.test_super_admin','false',false);
SET ROLE authenticated;
DO $test$
BEGIN
 BEGIN
  PERFORM * FROM public.super_admin_list_church_pesapal_currency_capabilities(
   '20000000-0000-4000-8000-000000000001');
  RAISE EXCEPTION 'Non-Super Admin could list merchant capabilities';
 EXCEPTION WHEN SQLSTATE '42501' THEN NULL;
 END;
END $test$;
RESET ROLE;

DO $test$
DECLARE n integer; rls boolean; forced boolean;
BEGIN
 IF has_table_privilege('anon','private.church_pesapal_currency_capabilities','SELECT')
 OR has_table_privilege('authenticated','private.church_pesapal_currency_capabilities','SELECT')
 OR has_table_privilege('service_role','private.church_pesapal_currency_capabilities','SELECT')
 OR has_table_privilege('authenticated','private.church_pesapal_currency_capability_audit','SELECT')
 THEN RAISE EXCEPTION 'API roles received direct private-table access'; END IF;
 SELECT relrowsecurity,relforcerowsecurity INTO rls,forced
 FROM pg_class WHERE oid='private.church_pesapal_currency_capabilities'::regclass;
 IF rls IS NOT TRUE OR forced IS NOT TRUE THEN RAISE EXCEPTION 'RLS is not enabled and forced'; END IF;
 SELECT count(*)::integer INTO n FROM private.church_pesapal_currency_capability_audit
 WHERE church_id='20000000-0000-4000-8000-000000000001' AND currency_code='KES';
 IF n<>2 THEN RAISE EXCEPTION 'Expected enable/disable audit rows, found %',n; END IF;
 IF has_function_privilege('anon','public.super_admin_set_church_pesapal_currency_capability(uuid,text,boolean,text,text)','EXECUTE')
 OR has_function_privilege('service_role','public.super_admin_set_church_pesapal_currency_capability(uuid,text,boolean,text,text)','EXECUTE')
 THEN RAISE EXCEPTION 'Super Admin mutation RPC grants are too broad'; END IF;
 IF has_function_privilege('authenticated','public.is_event_pesapal_currency_enabled(uuid,text)','EXECUTE')
 OR has_function_privilege('anon','public.is_event_pesapal_currency_enabled(uuid,text)','EXECUTE')
 OR NOT has_function_privilege('service_role','public.is_event_pesapal_currency_enabled(uuid,text)','EXECUTE')
 THEN RAISE EXCEPTION 'Checkout verification RPC grants are incorrect'; END IF;
END $test$;

SELECT 'EVENT PESAPAL CURRENCY CAPABILITY RUNTIME TESTS PASSED' AS result;
