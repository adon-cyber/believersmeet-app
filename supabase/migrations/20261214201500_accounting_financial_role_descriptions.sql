-- BelieversMeet Accounting
-- Align the Finance Team role description with the expanded approval grants
-- recovered from Staging. This is a metadata-only correction; it changes no
-- assignments, role permissions, financial records, or approval behavior.
--
-- The Financial Approver's period-reopen grant is disclosed explicitly here.
-- Any decision to remove/reassign that grant requires a separate policy review
-- and migration; this migration intentionally does not change it.

BEGIN;

SET LOCAL lock_timeout = '5s';
SET LOCAL statement_timeout = '30s';

DO $preflight$
BEGIN
    IF current_user <> 'postgres' THEN
        RAISE EXCEPTION 'Preflight failed: execute this migration as postgres';
    END IF;

    IF pg_catalog.to_regclass('public.church_financial_roles') IS NULL THEN
        RAISE EXCEPTION 'Preflight failed: public.church_financial_roles is missing';
    END IF;

    IF (
        SELECT count(*)
          FROM public.church_financial_roles
         WHERE role_code IN ('finance_administrator','accountant','treasurer','financial_approver')
           AND is_active IS TRUE
    ) <> 4 THEN
        RAISE EXCEPTION 'Preflight failed: one or more required active Finance roles are missing';
    END IF;
END;
$preflight$;

UPDATE public.church_financial_roles
   SET description =
       'Leads the church Accounting function and manages financial configuration and oversight, including the chart of accounts, funds, departments, accounting settings and periods. Does not assign or revoke financial staff roles; that authority belongs to the active Church Admin of the same approved church.'
 WHERE role_code = 'finance_administrator'
   AND is_active IS TRUE;

UPDATE public.church_financial_roles
   SET description =
       'Maintains accounting records, prepares journals, and performs authorized posting. Supplier-bill and expense workspaces are not part of the current Accounting release.'
 WHERE role_code = 'accountant'
   AND is_active IS TRUE;

UPDATE public.church_financial_roles
   SET description =
       'Oversees treasury activity, cash and bank reconciliation, and approves submitted budgets within delegated controls. Expense and supplier-bill approval workspaces are not part of the current Accounting release.'
 WHERE role_code = 'treasurer'
   AND is_active IS TRUE;

UPDATE public.church_financial_roles
   SET description =
       'Independently reviews and approves eligible submitted journals, budgets, bank and cash reconciliations, exchange rates, and foreign-exchange valuations within delegated controls. The reviewer must not be the original creator/preparer or submitter of the work being reviewed. This role also has permission to reopen eligible closed accounting periods with a mandatory reason and audit record; the user who closed a period cannot reopen it, and periods must be reopened in reverse chronological order. This role cannot assign or revoke financial staff roles.'
 WHERE role_code = 'financial_approver'
   AND is_active IS TRUE;

COMMIT;
;
