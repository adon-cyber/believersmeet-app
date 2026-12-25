-- Read-only schema contract for event guest/manual ticket payment workflow.
-- Run only after this migration on a disposable database with the existing app schema.

DO $test$
DECLARE v_oid oid; v_definition text;
BEGIN
  IF NOT EXISTS(SELECT 1 FROM information_schema.columns WHERE table_schema='public'
      AND table_name='event_ticket_orders' AND column_name='buyer_user_id' AND is_nullable='YES') THEN
    RAISE EXCEPTION 'Ticket order member identity must be nullable for guest orders.';
  END IF;
  IF NOT EXISTS(SELECT 1 FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace
      WHERE n.nspname='private' AND c.relname='event_ticket_guest_attendees' AND c.relrowsecurity)
     OR NOT EXISTS(SELECT 1 FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace
      WHERE n.nspname='private' AND c.relname='event_ticket_manual_payments' AND c.relrowsecurity)
     OR NOT EXISTS(SELECT 1 FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace
      WHERE n.nspname='private' AND c.relname='event_ticket_guest_checkins' AND c.relrowsecurity) THEN
    RAISE EXCEPTION 'Private guest/payment/check-in tables must have RLS enabled.';
  END IF;
  SELECT p.oid INTO STRICT v_oid FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
    WHERE n.nspname='public' AND p.proname='approve_event_ticket_manual_payment'
      AND pg_get_function_identity_arguments(p.oid)='p_payment_id uuid, p_reason text';
  IF has_function_privilege('anon',v_oid,'EXECUTE') OR NOT has_function_privilege('authenticated',v_oid,'EXECUTE') THEN
    RAISE EXCEPTION 'Approval RPC execute grants are not restricted to authenticated users.';
  END IF;
  SELECT pg_get_functiondef(p.oid) INTO STRICT v_definition FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
    WHERE n.nspname='public' AND p.proname='event_ticket_check_in'
      AND pg_get_function_identity_arguments(p.oid)='p_event_id uuid, p_ticket_reference text';
  IF position('BM-GUEST-TKT-' IN v_definition)=0 OR position('event_ticket_guest_checkins' IN v_definition)=0 THEN
    RAISE EXCEPTION 'Guest ticket check-in path is missing.';
  END IF;
  SELECT p.oid INTO STRICT v_oid FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
    WHERE n.nspname='public' AND p.proname='get_event_ticket_manual_payment_inbox'
      AND pg_get_function_identity_arguments(p.oid)='p_event_id uuid, p_status text';
  IF has_function_privilege('anon',v_oid,'EXECUTE') OR NOT has_function_privilege('authenticated',v_oid,'EXECUTE') THEN
    RAISE EXCEPTION 'Manual payment inbox grants are not restricted to authenticated users.';
  END IF;
  IF NOT EXISTS(SELECT 1 FROM pg_trigger t WHERE t.tgrelid='public.transactions'::regclass
      AND t.tgname='transactions_capture_manual_event_ticket_accounting' AND NOT t.tgisinternal) THEN
    RAISE EXCEPTION 'Manual payment completion accounting trigger is missing.';
  END IF;
END;
$test$;

-- The live Finance permission catalogue previously allowed accounting.* only.
-- Event permissions must be admitted deliberately, with the audited role matrix.
DO $event_permission_catalog$
DECLARE
    v_constraint text;
BEGIN
    SELECT pg_catalog.pg_get_constraintdef(c.oid)
      INTO v_constraint
      FROM pg_catalog.pg_constraint c
     WHERE c.conrelid='public.church_financial_role_permissions'::regclass
       AND c.conname='church_financial_role_permissions_key_chk';

    IF v_constraint IS NULL OR position('events' IN v_constraint)=0 THEN
        RAISE EXCEPTION 'Finance permission key constraint was not widened to the events namespace.';
    END IF;

    IF (
        SELECT count(*)
          FROM public.church_financial_roles r
          JOIN public.church_financial_role_permissions rp ON rp.role_id=r.id
         WHERE r.role_code IN ('accountant','finance_administrator')
           AND rp.permission_key='events.payments.record'
    )<>2 OR EXISTS (
        SELECT 1
          FROM public.church_financial_roles r
          JOIN public.church_financial_role_permissions rp ON rp.role_id=r.id
         WHERE rp.permission_key='events.payments.record'
           AND r.role_code NOT IN ('accountant','finance_administrator')
    ) THEN
        RAISE EXCEPTION 'Manual event-ticket payment recording is not assigned only to Accountant and Finance Administrator.';
    END IF;

    IF (
        SELECT count(*)
          FROM public.church_financial_roles r
          JOIN public.church_financial_role_permissions rp ON rp.role_id=r.id
         WHERE rp.permission_key='events.payments.approve'
           AND r.role_code IN ('finance_administrator','financial_approver','treasurer')
    )<>3 OR EXISTS (
        SELECT 1
          FROM public.church_financial_roles r
          JOIN public.church_financial_role_permissions rp ON rp.role_id=r.id
         WHERE rp.permission_key='events.payments.approve'
           AND r.role_code NOT IN ('finance_administrator','financial_approver','treasurer')
    ) THEN
        RAISE EXCEPTION 'Manual event-ticket payment approval role mapping is incorrect.';
    END IF;

    IF (
        SELECT count(*)
          FROM public.church_financial_roles r
          JOIN public.church_financial_role_permissions rp ON rp.role_id=r.id
         WHERE rp.permission_key='events.payments.read'
           AND r.role_code IN ('accountant','finance_administrator','financial_approver','financial_viewer','treasurer')
    )<>5 OR EXISTS (
        SELECT 1
          FROM public.church_financial_roles r
          JOIN public.church_financial_role_permissions rp ON rp.role_id=r.id
         WHERE rp.permission_key='events.payments.read'
           AND r.role_code NOT IN ('accountant','finance_administrator','financial_approver','financial_viewer','treasurer')
    ) THEN
        RAISE EXCEPTION 'Event-ticket payment read role mapping is incorrect.';
    END IF;
END;
$event_permission_catalog$;


-- Exercise the venue-order RPC directly: an authenticated event manager may create
-- member orders only for active, unblocked members of the receiving church.
DO $venue_order_scope$
DECLARE
    v_church uuid := '30000000-0000-4000-8000-000000000001';
    v_other_church uuid := '30000000-0000-4000-8000-000000000002';
    v_event uuid := '30000000-0000-4000-8000-000000000003';
    v_manager uuid := '30000000-0000-4000-8000-000000000004';
    v_member uuid := '30000000-0000-4000-8000-000000000005';
    v_foreign_member uuid := '30000000-0000-4000-8000-000000000006';
    v_member_result jsonb;
    v_guest_result jsonb;
    v_cross_church_denied boolean := FALSE;
    v_missing_contact_denied boolean := FALSE;
BEGIN
    INSERT INTO public.churches(id,status) VALUES(v_church,'approved'),(v_other_church,'approved');
    INSERT INTO auth.users(id) VALUES(v_manager),(v_member),(v_foreign_member);
    INSERT INTO public.profiles(id,church_id,status,is_blocked,full_name,email)
    VALUES
      (v_manager,v_church,'active',false,'Venue Manager','manager@example.test'),
      (v_member,v_church,'active',false,'Receiving Church Member','member@receiving.example'),
      (v_foreign_member,v_other_church,'active',false,'Other Church Member','member@other.example');
    -- Use EUR so this fixture does not pre-seed UGX/KES/USD rows used by the
    -- separate Pesapal currency-capability runtime contract in the same database.
    INSERT INTO public.events(id,church_id,pricing_type,ticket_price,currency_code,event_date,title)
    VALUES(v_event,v_church,'paid',100,'EUR',pg_catalog.now()+interval '2 days','Venue Order Church Scope');
    INSERT INTO public.accounting_currency_catalog(currency_code,currency_name,minor_unit_exponent,iso_item_type)
    VALUES('EUR','Euro',2,'currency');
    INSERT INTO public.accounting_church_currencies(church_id,currency_code,is_enabled)
    VALUES(v_church,'EUR',TRUE),(v_other_church,'EUR',TRUE);
    PERFORM pg_catalog.set_config('request.jwt.claim.sub',v_manager::text,TRUE);
    PERFORM pg_catalog.set_config('request.jwt.claim.role','authenticated',TRUE);

    v_member_result:=public.create_event_ticket_venue_order(v_event,v_member,NULL,NULL,NULL);
    IF v_member_result->>'identity_type' IS DISTINCT FROM 'member'
       OR v_member_result->>'payment_status' IS DISTINCT FROM 'PENDING'
       OR v_member_result->>'ticket_status' IS DISTINCT FROM 'NOT_ISSUED' THEN
        RAISE EXCEPTION 'A same-church member venue order did not remain pending and unissued: %',v_member_result;
    END IF;
    SET CONSTRAINTS ALL IMMEDIATE;
    SET CONSTRAINTS ALL DEFERRED;

    BEGIN
        PERFORM public.create_event_ticket_venue_order(v_event,v_foreign_member,NULL,NULL,NULL);
    EXCEPTION WHEN insufficient_privilege THEN
        v_cross_church_denied:=TRUE;
    END;
    IF NOT v_cross_church_denied THEN
        RAISE EXCEPTION 'The venue-order RPC accepted a member from a different church.';
    END IF;
    IF EXISTS (SELECT 1 FROM public.event_ticket_orders WHERE event_id=v_event AND buyer_user_id=v_foreign_member) THEN
        RAISE EXCEPTION 'A rejected cross-church member created a ticket order.';
    END IF;

    BEGIN
        PERFORM public.create_event_ticket_venue_order(v_event,NULL,'Walk-in No Contact',NULL,NULL);
    EXCEPTION WHEN invalid_parameter_value THEN
        v_missing_contact_denied:=TRUE;
    END;
    IF NOT v_missing_contact_denied THEN
        RAISE EXCEPTION 'A guest order without an email or phone number was accepted.';
    END IF;
    IF EXISTS (SELECT 1 FROM private.event_ticket_guest_attendees WHERE event_id=v_event AND attendee_name='Walk-in No Contact') THEN
        RAISE EXCEPTION 'A guest order without contact details created a guest identity.';
    END IF;

    v_guest_result:=public.create_event_ticket_venue_order(v_event,NULL,'Walk-in Guest','guest@venue.example',NULL);
    IF v_guest_result->>'identity_type' IS DISTINCT FROM 'guest'
       OR v_guest_result->>'payment_status' IS DISTINCT FROM 'PENDING'
       OR v_guest_result->>'ticket_status' IS DISTINCT FROM 'NOT_ISSUED' THEN
        RAISE EXCEPTION 'A valid guest venue order did not remain pending and unissued: %',v_guest_result;
    END IF;
    IF NOT EXISTS (
        SELECT 1 FROM private.event_ticket_guest_attendees
        WHERE order_id=(v_guest_result->>'order_id')::uuid AND event_id=v_event
          AND attendee_name='Walk-in Guest' AND attendee_email='guest@venue.example' AND created_by=v_manager
    ) THEN
        RAISE EXCEPTION 'A guest venue order did not create its event-only private identity.';
    END IF;
    SET CONSTRAINTS ALL IMMEDIATE;
END;
$venue_order_scope$;

-- Exercise the deferred member-or-guest identity invariant and payment maker-checker/audit guards.
DO $behavior$
DECLARE
    v_church uuid := '10000000-0000-4000-8000-000000000001';
    v_event uuid := '10000000-0000-4000-8000-000000000002';
    v_member uuid := '10000000-0000-4000-8000-000000000003';
    v_approver uuid := '10000000-0000-4000-8000-000000000004';
    v_member_order uuid := '10000000-0000-4000-8000-000000000005';
    v_guest_order uuid := '10000000-0000-4000-8000-000000000006';
    v_missing_guest_order uuid := '10000000-0000-4000-8000-000000000007';
    v_mixed_identity_order uuid := '10000000-0000-4000-8000-000000000008';
    v_member_tx uuid := '10000000-0000-4000-8000-000000000009';
    v_guest_tx uuid := '10000000-0000-4000-8000-000000000010';
    v_missing_guest_tx uuid := '10000000-0000-4000-8000-000000000011';
    v_mixed_tx uuid := '10000000-0000-4000-8000-000000000012';
    v_payment uuid;
    v_audit_count integer;
BEGIN
    INSERT INTO public.churches(id,status) VALUES(v_church,'approved');
    INSERT INTO public.events(id,church_id,pricing_type,ticket_price,currency_code,event_date,title)
    VALUES(v_event,v_church,'paid',100,'UGX',pg_catalog.now()+interval '2 days','Guest Payment Test');
    INSERT INTO auth.users(id) VALUES(v_member),(v_approver);
    INSERT INTO public.profiles(id,church_id,status,is_blocked,full_name,email)
    VALUES(v_member,v_church,'active',false,'Member One','member@example.test'),
          (v_approver,v_church,'active',false,'Approver Two','approver@example.test');

    INSERT INTO public.transactions(id,user_id,church_id,merchant_reference,amount,currency,payment_type,payment_method,status)
    VALUES
      (v_member_tx,v_member,v_church,'BM-TICKET-10000000-0000-4000-8000-000000000101',100,'UGX','event_ticket','cash','PENDING'),
      (v_guest_tx,NULL,v_church,'BM-TICKET-10000000-0000-4000-8000-000000000102',100,'UGX','event_ticket','mobile_money','PENDING'),
      (v_missing_guest_tx,NULL,v_church,'BM-TICKET-10000000-0000-4000-8000-000000000103',100,'UGX','event_ticket','cash','PENDING'),
      (v_mixed_tx,v_member,v_church,'BM-TICKET-10000000-0000-4000-8000-000000000104',100,'UGX','event_ticket','cash','PENDING');

    -- Valid member-owned and guest-owned orders both pass the deferred constraint.
    INSERT INTO public.event_ticket_orders(id,church_id,event_id,buyer_user_id,merchant_reference,transaction_id,amount,currency_code,currency_minor_unit_exponent)
    VALUES(v_member_order,v_church,v_event,v_member,'BM-TICKET-10000000-0000-4000-8000-000000000101',v_member_tx,100,'UGX',0),
          (v_guest_order,v_church,v_event,NULL,'BM-TICKET-10000000-0000-4000-8000-000000000102',v_guest_tx,100,'UGX',0);
    INSERT INTO private.event_ticket_guest_attendees(order_id,event_id,attendee_name,attendee_email,created_by)
    VALUES(v_guest_order,v_event,'Guest One','guest@example.test',v_member);
    SET CONSTRAINTS ALL IMMEDIATE;
    SET CONSTRAINTS ALL DEFERRED;

    -- A null member link without a guest identity must fail at constraint evaluation.
    BEGIN
        INSERT INTO public.event_ticket_orders(id,church_id,event_id,buyer_user_id,merchant_reference,transaction_id,amount,currency_code,currency_minor_unit_exponent)
        VALUES(v_missing_guest_order,v_church,v_event,NULL,'BM-TICKET-10000000-0000-4000-8000-000000000103',v_missing_guest_tx,100,'UGX',0);
        SET CONSTRAINTS ALL IMMEDIATE;
        RAISE EXCEPTION 'Expected member-or-guest identity check to reject a missing guest.';
    EXCEPTION WHEN check_violation THEN
        NULL;
    END;

    -- A real member and a guest row on the same order must also fail.
    BEGIN
        INSERT INTO public.event_ticket_orders(id,church_id,event_id,buyer_user_id,merchant_reference,transaction_id,amount,currency_code,currency_minor_unit_exponent)
        VALUES(v_mixed_identity_order,v_church,v_event,v_member,'BM-TICKET-10000000-0000-4000-8000-000000000104',v_mixed_tx,100,'UGX',0);
        INSERT INTO private.event_ticket_guest_attendees(order_id,event_id,attendee_name,created_by)
        VALUES(v_mixed_identity_order,v_event,'Guest Mixed',v_member);
        SET CONSTRAINTS ALL IMMEDIATE;
        RAISE EXCEPTION 'Expected member-plus-guest identity check to reject a mixed order.';
    EXCEPTION WHEN check_violation THEN
        NULL;
    END;

    -- Payment evidence is recorded once; the maker cannot self-approve; a different approver can.
    INSERT INTO private.event_ticket_manual_payments(
        church_id,event_id,order_id,transaction_id,payment_method,payment_date,
        amount,currency_code,currency_minor_unit_exponent,status,recorded_by
    ) VALUES(
        v_church,v_event,v_member_order,v_member_tx,'cash',CURRENT_DATE,
        100,'UGX',0,'awaiting_approval',v_member
    ) RETURNING id INTO v_payment;

    BEGIN
        UPDATE private.event_ticket_manual_payments
           SET status='approved',approved_by=v_member,approved_at=pg_catalog.clock_timestamp()
         WHERE id=v_payment;
        RAISE EXCEPTION 'Expected maker-checker trigger to reject self-approval.';
    EXCEPTION WHEN check_violation THEN
        NULL;
    END;

    UPDATE private.event_ticket_manual_payments
       SET status='approved',approved_by=v_approver,approved_at=pg_catalog.clock_timestamp(),
           approval_reason='Verified venue receipt'
     WHERE id=v_payment;

    SELECT pg_catalog.count(*)::integer INTO v_audit_count
      FROM private.event_ticket_manual_payment_audit
     WHERE payment_id=v_payment;
    IF v_audit_count<>2 THEN
        RAISE EXCEPTION 'Expected exactly two audit rows (recorded and approved), found %.',v_audit_count;
    END IF;

    BEGIN
        UPDATE private.event_ticket_manual_payment_audit SET reason='tampered'
         WHERE payment_id=v_payment AND action='recorded';
        RAISE EXCEPTION 'Expected append-only audit trigger to reject mutation.';
    EXCEPTION WHEN SQLSTATE '55000' THEN
        NULL;
    END;
END;
$behavior$;


-- Exercise coupon redemption, member/guest ticket scans and the event/payment reconciliation totals.
DO $reconciliation$
DECLARE
    v_church uuid := '10000000-0000-4000-8000-000000000001';
    v_paid_event uuid := '10000000-0000-4000-8000-000000000002';
    v_member uuid := '10000000-0000-4000-8000-000000000003';
    v_approver uuid := '10000000-0000-4000-8000-000000000004';
    v_member_order uuid := '10000000-0000-4000-8000-000000000005';
    v_guest_order uuid := '10000000-0000-4000-8000-000000000006';
    v_member_tx uuid := '10000000-0000-4000-8000-000000000009';
    v_guest_tx uuid := '10000000-0000-4000-8000-000000000010';
    v_pending_order uuid := '10000000-0000-4000-8000-000000000014';
    v_pending_tx uuid := '10000000-0000-4000-8000-000000000013';
    v_free_event uuid := '10000000-0000-4000-8000-000000000015';
    v_member_registration uuid := '10000000-0000-4000-8000-000000000016';
    v_coupon_registration_1 uuid := '10000000-0000-4000-8000-000000000017';
    v_coupon_registration_2 uuid := '10000000-0000-4000-8000-000000000018';
    v_payment_id uuid;
    v_scan jsonb;
    v_summary jsonb;
    v_free_summary jsonb;
    v_method_rows integer;
    v_method_tx_count integer;
    v_method_amount numeric;
BEGIN
    PERFORM pg_catalog.set_config('request.jwt.claim.sub',v_member::text,TRUE);
    PERFORM pg_catalog.set_config('request.jwt.claim.role','authenticated',TRUE);

    INSERT INTO public.events(id,church_id,pricing_type,ticket_price,currency_code,event_date,title)
    VALUES(v_free_event,v_church,'free',0,'UGX',pg_catalog.now()+interval '2 days','Free Coupon Reconciliation Test');

    -- Complete one member ticket and one guest ticket. Keep a third member order pending.
    INSERT INTO public.transactions(id,user_id,church_id,merchant_reference,amount,currency,payment_type,payment_method,status)
    VALUES(v_pending_tx,v_member,v_church,'BM-TICKET-10000000-0000-4000-8000-000000000113',100,'UGX','event_ticket','cash','PENDING');

    INSERT INTO public.event_ticket_orders(
        id,church_id,event_id,buyer_user_id,merchant_reference,transaction_id,amount,currency_code,
        payment_status,ticket_status,expires_at,currency_minor_unit_exponent
    ) VALUES (
        v_pending_order,v_church,v_paid_event,v_member,'BM-TICKET-10000000-0000-4000-8000-000000000113',
        v_pending_tx,100,'UGX','PENDING','NOT_ISSUED',pg_catalog.now()+interval '1 day',0
    );

    INSERT INTO private.event_ticket_manual_payments(
        church_id,event_id,order_id,transaction_id,payment_method,payment_date,amount,currency_code,
        currency_minor_unit_exponent,status,recorded_by
    ) VALUES(
        v_church,v_paid_event,v_pending_order,v_pending_tx,'cash',CURRENT_DATE,100,'UGX',0,
        'awaiting_approval',v_member
    );

    INSERT INTO private.event_ticket_manual_payments(
        church_id,event_id,order_id,transaction_id,payment_method,payment_reference,payment_date,
        amount,currency_code,currency_minor_unit_exponent,status,recorded_by
    ) VALUES(
        v_church,v_paid_event,v_guest_order,v_guest_tx,'mobile_money','MOMO-RECON-001',CURRENT_DATE,
        100,'UGX',0,'awaiting_approval',v_member
    ) RETURNING id INTO v_payment_id;

    UPDATE private.event_ticket_manual_payments
       SET status='approved',approved_by=v_approver,approved_at=pg_catalog.clock_timestamp(),
           approval_reason='Verified disposable test receipt'
     WHERE id=v_payment_id;

    -- This isolated contract seeds the post-provider/payment state. Disable only the
    -- accounting capture trigger so the fixture does not need the full Accounting ledger.
    EXECUTE 'ALTER TABLE public.transactions DISABLE TRIGGER transactions_capture_manual_event_ticket_accounting';
    UPDATE public.transactions SET status='COMPLETED' WHERE id IN (v_member_tx,v_guest_tx);
    UPDATE public.event_ticket_orders
       SET payment_status='COMPLETED',ticket_status='ISSUED',
           payment_completed_at=pg_catalog.clock_timestamp(),ticket_issued_at=pg_catalog.clock_timestamp()
     WHERE id IN (v_member_order,v_guest_order);
    EXECUTE 'ALTER TABLE public.transactions ENABLE TRIGGER transactions_capture_manual_event_ticket_accounting';

    INSERT INTO public.event_registrations(
        id,event_id,profile_id,registered_at,amount_paid,coupon_number,is_free,
        attendee_name,attendee_email,user_id,event_ticket_order_id
    ) VALUES(
        v_member_registration,v_paid_event,v_member,pg_catalog.clock_timestamp(),100,NULL,FALSE,
        'Member One','member@example.test',v_member,v_member_order
    );

    INSERT INTO public.event_registrations(
        id,event_id,profile_id,registered_at,amount_paid,coupon_number,is_free,attendee_name,attendee_email,user_id
    ) VALUES
      (v_coupon_registration_1,v_free_event,v_member,pg_catalog.clock_timestamp(),0,'CPN-FREE-0001',TRUE,'Member One','member@example.test',v_member),
      (v_coupon_registration_2,v_free_event,v_approver,pg_catalog.clock_timestamp(),0,'CPN-FREE-0002',TRUE,'Approver Two','approver@example.test',v_approver);

    -- Member and guest paid check-ins must validate the completed/issued ticket and approved manual evidence.
    SELECT public.event_ticket_check_in(v_paid_event,'BM-TKT-'||v_member_registration::text) INTO v_scan;
    IF v_scan->>'status' IS DISTINCT FROM 'checked_in' OR v_scan->>'admission_type' IS DISTINCT FROM 'paid_ticket' THEN
        RAISE EXCEPTION 'Member paid ticket did not check in through the verified payment path: %',v_scan;
    END IF;

    SELECT public.event_ticket_check_in(v_paid_event,'BM-GUEST-TKT-'||v_guest_order::text) INTO v_scan;
    IF v_scan->>'status' IS DISTINCT FROM 'checked_in' OR v_scan->>'admission_type' IS DISTINCT FROM 'guest_paid_ticket' THEN
        RAISE EXCEPTION 'Guest paid ticket did not check in through its private guest ledger: %',v_scan;
    END IF;

    SELECT public.event_ticket_check_in(v_free_event,'CPN-FREE-0001') INTO v_scan;
    IF v_scan->>'status' IS DISTINCT FROM 'checked_in' OR v_scan->>'admission_type' IS DISTINCT FROM 'free_coupon' THEN
        RAISE EXCEPTION 'Free coupon did not redeem as a zero-value admission: %',v_scan;
    END IF;
    SELECT public.event_ticket_check_in(v_free_event,'CPN-FREE-0001') INTO v_scan;
    IF v_scan->>'status' IS DISTINCT FROM 'already_checked_in' THEN
        RAISE EXCEPTION 'Repeated free coupon scan was not idempotent: %',v_scan;
    END IF;

    INSERT INTO public.accounting_source_events(
        church_id,source_type,source_transaction_id,event_type,source_event_at,status,
        source_reference,source_amount,source_currency
    ) VALUES(
        v_church,'manual_event_ticket_payment',v_guest_tx,'ticket_payment_completed',
        pg_catalog.clock_timestamp(),'requires_review','BM-TICKET-10000000-0000-4000-8000-000000000102',
        100,'UGX'
    );

    v_summary := public.get_event_ticket_admission_summary(v_paid_event);
    IF (v_summary#>>'{paid_orders,total}')::integer<>3
       OR (v_summary#>>'{paid_orders,completed}')::integer<>2
       OR (v_summary#>>'{paid_orders,completed_member}')::integer<>1
       OR (v_summary#>>'{paid_orders,completed_guest}')::integer<>1
       OR (v_summary#>>'{paid_orders,pending}')::integer<>1
       OR (v_summary#>>'{paid_orders,not_issued}')::integer<>1 THEN
        RAISE EXCEPTION 'Paid-order counts do not reconcile to the issued/pending order fixture: %',v_summary;
    END IF;
    IF (v_summary#>>'{check_ins,member_paid}')::integer<>1
       OR (v_summary#>>'{check_ins,guest_paid}')::integer<>1
       OR (v_summary#>>'{check_ins,free_coupon}')::integer<>0 THEN
        RAISE EXCEPTION 'Paid check-ins were mixed with free coupons or guest admissions: %',v_summary;
    END IF;
    IF (v_summary->>'awaiting_manual_approval')::integer<>1
       OR (v_summary->>'accounting_review')::integer<>1 THEN
        RAISE EXCEPTION 'Pending approval or accounting review count is incorrect: %',v_summary;
    END IF;

    SELECT pg_catalog.count(*)::integer,
           COALESCE(pg_catalog.sum((item->>'transactions')::integer),0)::integer,
           COALESCE(pg_catalog.sum((item->>'amount')::numeric),0)
      INTO v_method_rows,v_method_tx_count,v_method_amount
      FROM pg_catalog.jsonb_array_elements(v_summary->'completed_transactions_by_method_currency') item;
    IF v_method_rows<>2 OR v_method_tx_count<>2 OR v_method_amount<>200 THEN
        RAISE EXCEPTION 'Completed payment transactions do not reconcile by method/currency: %',v_summary;
    END IF;

    v_free_summary := public.get_event_ticket_admission_summary(v_free_event);
    IF (v_free_summary#>>'{free_coupons,issued}')::integer<>2
       OR (v_free_summary#>>'{free_coupons,redeemed}')::integer<>1
       OR (v_free_summary#>>'{free_coupons,unused}')::integer<>1
       OR (v_free_summary#>>'{free_coupons,financial_value}')::numeric<>0 THEN
        RAISE EXCEPTION 'Free coupon issuance/redemption totals or financial value are incorrect: %',v_free_summary;
    END IF;
    IF (v_free_summary#>>'{check_ins,free_coupon}')::integer<>1
       OR pg_catalog.jsonb_array_length(v_free_summary->'completed_transactions_by_method_currency')<>0
       OR EXISTS(SELECT 1 FROM public.event_ticket_orders WHERE event_id=v_free_event) THEN
        RAISE EXCEPTION 'Free coupons must remain outside paid orders and transactions: %',v_free_summary;
    END IF;
END;
$reconciliation$;
