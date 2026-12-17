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
        SET CONSTRAINTS event_ticket_order_identity_deferred_trg IMMEDIATE;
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
        SET CONSTRAINTS event_ticket_guest_identity_deferred_trg IMMEDIATE;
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
    EXCEPTION WHEN check_violation THEN
        NULL;
    END;
END;
$behavior$;
