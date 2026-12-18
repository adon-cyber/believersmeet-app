#!/usr/bin/env bash
set -euo pipefail

# Disposable PostgreSQL 17 concurrency test:
# Session A holds an account row lock and then deactivates the account.
# Session B tries to post an approved journal. It must wait, observe the
# committed inactive state, and reject rather than post against stale state.

tmp_log="$(mktemp)"
posting_log="${tmp_log}.posting"
trap 'rm -f "$tmp_log" "$posting_log"' EXIT

psql -X -v ON_ERROR_STOP=1 <<'SQL'
BEGIN;
UPDATE private.platform_finance_settings
   SET legal_entity_name='BelieversMeet Concurrent Test Entity',
       timezone_name='Africa/Kampala',
       fiscal_year_start_month=1,
       fx_rate_max_age_days=3,
       setup_status='ready',
       posting_enabled=true
 WHERE singleton_id=1;

INSERT INTO private.platform_finance_periods (
    period_id,period_code,period_type,period_start,period_end,created_by
) VALUES (
    '30000000-0000-4000-8000-000000000003',
    'CONCURRENT-POSTING-20261218','custom',CURRENT_DATE,CURRENT_DATE,
    '10000000-0000-4000-8000-000000000001'
);
UPDATE private.platform_finance_periods
   SET status='open',
       opened_by='10000000-0000-4000-8000-000000000001',
       opened_at=pg_catalog.clock_timestamp()
 WHERE period_id='30000000-0000-4000-8000-000000000003';

INSERT INTO private.platform_finance_accounts (
    account_id,account_code,account_name,account_type,normal_balance,currency_policy,created_by
) VALUES
(
    '40000000-0000-4000-8000-000000000004',
    'CONCURRENT-CLEARING','Concurrent test clearing','asset','debit','functional_only',
    '10000000-0000-4000-8000-000000000001'
),
(
    '50000000-0000-4000-8000-000000000005',
    'CONCURRENT-DEFERRED','Concurrent test deferred revenue','liability','credit','functional_only',
    '10000000-0000-4000-8000-000000000001'
);

INSERT INTO private.platform_finance_journals (
    journal_id,journal_date,period_id,journal_type,functional_currency_code,
    functional_currency_exponent_snapshot,description,created_by
) VALUES (
    '60000000-0000-4000-8000-000000000006',CURRENT_DATE,
    '30000000-0000-4000-8000-000000000003','manual','UGX',0,
    'Concurrent posting lock test','10000000-0000-4000-8000-000000000001'
);

INSERT INTO private.platform_finance_journal_lines (
    journal_id,line_number,account_id,line_description,transaction_currency_code,
    transaction_minor_unit_exponent_snapshot,native_debit,functional_currency_code,
    functional_minor_unit_exponent_snapshot,conversion_rate_snapshot,functional_debit
) VALUES (
    '60000000-0000-4000-8000-000000000006',1,
    '40000000-0000-4000-8000-000000000004','Concurrent clearing',
    'UGX',0,1000,'UGX',0,1,1000
);
INSERT INTO private.platform_finance_journal_lines (
    journal_id,line_number,account_id,line_description,transaction_currency_code,
    transaction_minor_unit_exponent_snapshot,native_credit,functional_currency_code,
    functional_minor_unit_exponent_snapshot,conversion_rate_snapshot,functional_credit
) VALUES (
    '60000000-0000-4000-8000-000000000006',2,
    '50000000-0000-4000-8000-000000000005','Concurrent deferred revenue',
    'UGX',0,1000,'UGX',0,1,1000
);

UPDATE private.platform_finance_journals
   SET status='submitted',submitted_by=created_by,submitted_at=pg_catalog.clock_timestamp()
 WHERE journal_id='60000000-0000-4000-8000-000000000006';
UPDATE private.platform_finance_journals
   SET status='approved',
       approved_by='10000000-0000-4000-8000-000000000001',
       approved_at=pg_catalog.clock_timestamp()
 WHERE journal_id='60000000-0000-4000-8000-000000000006';
COMMIT;
SQL

psql -X -v ON_ERROR_STOP=1 >"$tmp_log" 2>&1 <<'SQL' &
BEGIN;
SELECT 1
  FROM private.platform_finance_accounts
 WHERE account_id='40000000-0000-4000-8000-000000000004'
 FOR UPDATE;
SELECT pg_catalog.pg_sleep(2);
UPDATE private.platform_finance_accounts
   SET is_active=false
 WHERE account_id='40000000-0000-4000-8000-000000000004';
COMMIT;
SQL
locker_pid=$!

sleep 0.25
set +e
psql -X -v ON_ERROR_STOP=1 -c "
  SET lock_timeout='8s';
  UPDATE private.platform_finance_journals
     SET status='posted',posted_by='10000000-0000-4000-8000-000000000001'
   WHERE journal_id='60000000-0000-4000-8000-000000000006';
" >"$posting_log" 2>&1
posting_status=$?
set -e
wait "$locker_pid"

if [[ "$posting_status" -eq 0 ]]; then
  cat "$posting_log"
  echo "Expected concurrent posting to reject the account after it was deactivated."
  exit 1
fi
if ! grep -q "inactive or non-postable account" "$posting_log"; then
  cat "$posting_log"
  echo "Posting failed for an unexpected reason."
  exit 1
fi

psql -X -v ON_ERROR_STOP=1 <<'SQL'
DO $assert$
BEGIN
    IF NOT EXISTS (
        SELECT 1 FROM private.platform_finance_accounts
         WHERE account_id='40000000-0000-4000-8000-000000000004'
           AND is_active IS FALSE
    ) THEN
        RAISE EXCEPTION 'Concurrent test account did not commit its inactive state.';
    END IF;
    IF NOT EXISTS (
        SELECT 1 FROM private.platform_finance_journals
         WHERE journal_id='60000000-0000-4000-8000-000000000006'
           AND status='approved'
           AND posted_at IS NULL
    ) THEN
        RAISE EXCEPTION 'Concurrent posting passed despite account deactivation.';
    END IF;
END;
$assert$;
SQL

echo "Platform finance concurrent posting test passed."
