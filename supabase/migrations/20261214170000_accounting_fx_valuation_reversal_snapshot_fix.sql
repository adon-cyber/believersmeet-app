-- BelieversMeet Accounting: allow exact zero-native FX valuation reversal snapshots.
-- FX valuation asset lines intentionally carry no native debit/credit movement.
-- The existing functional-compatibility trigger validates that a zero-native
-- reversal_snapshot is linked to an original fx_revaluation line, keeps the
-- closing/rate/position snapshot and uses the ordinary exact-reversal RPC.
BEGIN;
SET LOCAL lock_timeout = '5s';
SET LOCAL statement_timeout = '180s';

DO $preflight$
DECLARE
  v_guard text;
BEGIN
  IF pg_catalog.to_regclass('public.accounting_journal_lines') IS NULL
     OR NOT EXISTS (
       SELECT 1 FROM pg_catalog.pg_constraint
        WHERE conrelid='public.accounting_journal_lines'::regclass
          AND conname='accounting_journal_lines_account_native_amount_chk'
     )
     OR NOT EXISTS (
       SELECT 1 FROM pg_catalog.pg_trigger
        WHERE tgrelid='public.accounting_journal_lines'::regclass
          AND tgname='accounting_journal_lines_10_native_compat_trg'
          AND NOT tgisinternal
     ) THEN
    RAISE EXCEPTION 'FX valuation reversal fix preflight failed: native journal amount constraint or compatibility trigger is missing.';
  END IF;

  SELECT pg_catalog.pg_get_functiondef(t.tgfoid) INTO v_guard
    FROM pg_catalog.pg_trigger t
   WHERE t.tgrelid='public.accounting_journal_lines'::regclass
     AND t.tgname='accounting_journal_lines_10_native_compat_trg'
     AND NOT t.tgisinternal;

  IF v_guard IS NULL
     OR pg_catalog.strpos(v_guard,'Reversals of FX revaluation lines preserve their zero-native snapshot.')=0
     OR pg_catalog.strpos(v_guard,'original_line.account_movement_basis=''fx_revaluation''')=0 THEN
    RAISE EXCEPTION 'FX valuation reversal fix preflight failed: the guarded exact-reversal branch is not installed.';
  END IF;
END;
$preflight$;

ALTER TABLE public.accounting_journal_lines
  DROP CONSTRAINT accounting_journal_lines_account_native_amount_chk;

ALTER TABLE public.accounting_journal_lines
  ADD CONSTRAINT accounting_journal_lines_account_native_amount_chk
  CHECK (
    (
      account_movement_basis='fx_revaluation'
      AND account_debit_amount=0
      AND account_credit_amount=0
    )
    OR
    (
      account_movement_basis<>'fx_revaluation'
      AND (
        (account_debit_amount>0 AND account_credit_amount=0)
        OR (account_credit_amount>0 AND account_debit_amount=0)
        OR (
          account_movement_basis='reversal_snapshot'
          AND account_debit_amount=0
          AND account_credit_amount=0
          AND reversal_of_line_id IS NOT NULL
        )
      )
    )
  );

COMMIT;
