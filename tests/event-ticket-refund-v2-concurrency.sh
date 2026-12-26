#!/usr/bin/env bash
set -euo pipefail

: "${DATABASE_URL:?DATABASE_URL must point to the disposable PostgreSQL 17 database}"

BUYER_ID='10000000-0000-4000-8000-000000000001'
MANAGER_ID='10000000-0000-4000-8000-000000000002'
EVENT_ID='30000000-0000-4000-8000-000000000001'
ORDER_A='50000000-0000-4000-8000-000000000001'
ORDER_B='50000000-0000-4000-8000-000000000002'
TX_A='40000000-0000-4000-8000-000000000001'
TX_B='40000000-0000-4000-8000-000000000002'
ORDER_C='50000000-0000-4000-8000-000000000003'
TX_C='40000000-0000-4000-8000-000000000003'
REG_C='60000000-0000-4000-8000-000000000003'

KEY_A1='70000000-0000-4000-8000-000000000001'
KEY_A2='70000000-0000-4000-8000-000000000002'
KEY_B='70000000-0000-4000-8000-000000000003'
KEY_C='70000000-0000-4000-8000-000000000004'

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

start_lock_holder() {
    local tx_id="$1"
    local app_name="$2"
    PGAPPNAME="$app_name" psql "$DATABASE_URL" --no-psqlrc --quiet --set ON_ERROR_STOP=1 \
        --command "BEGIN; SELECT id FROM public.transactions WHERE id='${tx_id}' FOR UPDATE; SELECT pg_sleep(3.0); COMMIT;" \
        >"$TMP_DIR/${app_name}.log" 2>&1 &
    LOCK_PID=$!
}

wait_until_lock_is_held() {
    local app_name="$1"
    local attempt
    for attempt in $(seq 1 120); do
        local active
        active="$(psql "$DATABASE_URL" --no-psqlrc --tuples-only --no-align --command \
            "SELECT EXISTS (SELECT 1 FROM pg_catalog.pg_stat_activity WHERE application_name='${app_name}' AND state='active' AND query ILIKE '%pg_sleep%');")"
        if [[ "$active" == "t" ]]; then
            return 0
        fi
        sleep 0.05
    done
    echo "FAIL: transaction lock holder did not enter its controlled wait." >&2
    cat "$TMP_DIR/${app_name}.log" >&2 || true
    return 1
}

run_request() {
    local order_id="$1"
    local amount="$2"
    local reason="$3"
    local key="$4"
    local output="$5"

    psql "$DATABASE_URL" --no-psqlrc --quiet --set ON_ERROR_STOP=1 \
        --command "SET ROLE authenticated;
                   SELECT pg_catalog.set_config('request.jwt.claim.sub','${BUYER_ID}',FALSE);
                   SELECT pg_catalog.set_config('request.jwt.claim.role','authenticated',FALSE);
                   SELECT public.event_ticket_refund_request(
                       '${order_id}'::uuid,
                       ${amount}::numeric,
                       '${reason}',
                       '${key}'::uuid
                   );" >"${output}" 2>&1
}

run_checkin() {
    local output="$1"
    PGAPPNAME='refund-v2-checkin-race' psql "$DATABASE_URL" --no-psqlrc --quiet --set ON_ERROR_STOP=1 \
        --command "SET ROLE authenticated;
                   SELECT pg_catalog.set_config('request.jwt.claim.sub','${MANAGER_ID}',FALSE);
                   SELECT pg_catalog.set_config('request.jwt.claim.role','authenticated',FALSE);
                   SELECT public.event_ticket_check_in(
                       '${EVENT_ID}'::uuid,
                       'BM-TKT-${REG_C}'
                   );" >"${output}" 2>&1
}

verify_one_active_request() {
    local tx_id="$1"
    local expected_reason_pattern="$2"
    local actual
    actual="$(psql "$DATABASE_URL" --no-psqlrc --tuples-only --no-align --command \
        "SELECT count(*) FROM private.event_ticket_refund_requests WHERE transaction_id='${tx_id}'::uuid AND request_status IN ('requested','approved','provider_pending','provider_accepted','requires_review');")"
    [[ "$actual" == "1" ]] || {
        echo "FAIL: expected exactly one active refund request for ${tx_id}, found ${actual}." >&2
        return 1
    }

    actual="$(psql "$DATABASE_URL" --no-psqlrc --tuples-only --no-align --command \
        "SELECT count(*) FROM private.event_ticket_refund_requests WHERE transaction_id='${tx_id}'::uuid AND reason LIKE '${expected_reason_pattern}';")"
    [[ "$actual" == "1" ]] || {
        echo "FAIL: the winning request for ${tx_id} did not preserve its expected payload." >&2
        return 1
    }
}

APP_A='refund-v2-ledger-concurrency-a'
start_lock_holder "$TX_A" "$APP_A"
wait_until_lock_is_held "$APP_A"

run_request "$ORDER_A" "50.00" "Concurrent refund request contender A." "$KEY_A1" "$TMP_DIR/a1.log" &
A1_PID=$!
run_request "$ORDER_A" "50.00" "Concurrent refund request contender B." "$KEY_A2" "$TMP_DIR/a2.log" &
A2_PID=$!

set +e
wait "$A1_PID"; A1_STATUS=$?
wait "$A2_PID"; A2_STATUS=$?
wait "$LOCK_PID"; LOCK_STATUS=$?
set -e

[[ "$LOCK_STATUS" == "0" ]] || {
    echo "FAIL: concurrency lock-holder session failed." >&2
    cat "$TMP_DIR/${APP_A}.log" >&2 || true
    exit 1
}

if [[ "$A1_STATUS" == "0" && "$A2_STATUS" != "0" ]]; then
    LOSER="$TMP_DIR/a2.log"
elif [[ "$A2_STATUS" == "0" && "$A1_STATUS" != "0" ]]; then
    LOSER="$TMP_DIR/a1.log"
else
    echo "FAIL: different-key concurrent requests did not yield exactly one success." >&2
    cat "$TMP_DIR/a1.log" "$TMP_DIR/a2.log" >&2
    exit 1
fi

grep -q "An active refund request already exists for this ticket payment" "$LOSER" || {
    echo "FAIL: losing request failed for a reason other than the active-request guard." >&2
    cat "$LOSER" >&2
    exit 1
}
verify_one_active_request "$TX_A" "Concurrent refund request contender %"

psql "$DATABASE_URL" --no-psqlrc --set ON_ERROR_STOP=1 --command \
    "DO \$assert_no_payment_mutation\$ BEGIN
        IF (SELECT status FROM public.transactions WHERE id='${TX_A}'::uuid) IS DISTINCT FROM 'COMPLETED'
           OR (SELECT payment_status FROM public.event_ticket_orders WHERE id='${ORDER_A}'::uuid) IS DISTINCT FROM 'COMPLETED'
           OR (SELECT ticket_status FROM public.event_ticket_orders WHERE id='${ORDER_A}'::uuid) IS DISTINCT FROM 'ISSUED' THEN
            RAISE EXCEPTION 'Concurrent request changed the original payment or ticket.';
        END IF;
    END; \$assert_no_payment_mutation\$;"

APP_B='refund-v2-ledger-idempotency-b'
start_lock_holder "$TX_B" "$APP_B"
wait_until_lock_is_held "$APP_B"

run_request "$ORDER_B" "75.00" "Concurrent same-key refund request." "$KEY_B" "$TMP_DIR/b1.log" &
B1_PID=$!
run_request "$ORDER_B" "75.00" "Concurrent same-key refund request." "$KEY_B" "$TMP_DIR/b2.log" &
B2_PID=$!

set +e
wait "$B1_PID"; B1_STATUS=$?
wait "$B2_PID"; B2_STATUS=$?
wait "$LOCK_PID"; LOCK_STATUS=$?
set -e

[[ "$LOCK_STATUS" == "0" && "$B1_STATUS" == "0" && "$B2_STATUS" == "0" ]] || {
    echo "FAIL: same-key concurrent retries did not both succeed idempotently." >&2
    cat "$TMP_DIR/b1.log" "$TMP_DIR/b2.log" "$TMP_DIR/${APP_B}.log" >&2
    exit 1
}

grep -h -q '"idempotent_replay": true' "$TMP_DIR/b1.log" "$TMP_DIR/b2.log" || {
    echo "FAIL: neither same-key concurrent response reported an idempotent replay." >&2
    cat "$TMP_DIR/b1.log" "$TMP_DIR/b2.log" >&2
    exit 1
}
verify_one_active_request "$TX_B" "Concurrent same-key refund request."


# Race a buyer refund request against event-manager paid check-in on the same
# original payment. Both operations acquire transaction then order first, so
# exactly one may win: request-first blocks admission; check-in-first blocks
# the initial refund request. Both must never commit.
run_request "$ORDER_C" "125.00" "Concurrent request competing with paid check-in." "$KEY_C" "$TMP_DIR/c_request.log" &
C_REQUEST_PID=$!
run_checkin "$TMP_DIR/c_checkin.log" &
C_CHECKIN_PID=$!

set +e
wait "$C_REQUEST_PID"; C_REQUEST_STATUS=$?
wait "$C_CHECKIN_PID"; C_CHECKIN_STATUS=$?
set -e

if [[ "$C_REQUEST_STATUS" == "0" && "$C_CHECKIN_STATUS" != "0" ]]; then
    grep -q "active refund request and cannot be checked in" "$TMP_DIR/c_checkin.log" || {
        echo "FAIL: check-in lost the race for an unexpected reason." >&2
        cat "$TMP_DIR/c_request.log" "$TMP_DIR/c_checkin.log" >&2
        exit 1
    }
elif [[ "$C_CHECKIN_STATUS" == "0" && "$C_REQUEST_STATUS" != "0" ]]; then
    grep -q "already checked in is not eligible" "$TMP_DIR/c_request.log" || {
        echo "FAIL: refund request lost the race for an unexpected reason." >&2
        cat "$TMP_DIR/c_request.log" "$TMP_DIR/c_checkin.log" >&2
        exit 1
    }
else
    echo "FAIL: check-in and refund request did not produce exactly one winner." >&2
    cat "$TMP_DIR/c_request.log" "$TMP_DIR/c_checkin.log" >&2
    exit 1
fi

ACTIVE_C="$(psql "$DATABASE_URL" --no-psqlrc --tuples-only --no-align --command \
    "SELECT count(*) FROM private.event_ticket_refund_requests WHERE transaction_id='${TX_C}'::uuid AND request_status IN ('requested','approved','provider_pending','provider_accepted','requires_review');")"
CHECKIN_C="$(psql "$DATABASE_URL" --no-psqlrc --tuples-only --no-align --command \
    "SELECT count(*) FROM private.event_checkins WHERE event_ticket_order_id='${ORDER_C}'::uuid;")"

if [[ "$ACTIVE_C" == "1" && "$CHECKIN_C" == "0" ]]; then
    echo "PASS: refund request won the race; check-in was blocked."
elif [[ "$ACTIVE_C" == "0" && "$CHECKIN_C" == "1" ]]; then
    echo "PASS: check-in won the race; refund request was blocked."
else
    echo "FAIL: race did not preserve the single-admission/refund invariant (active_refunds=${ACTIVE_C}, checkins=${CHECKIN_C})." >&2
    cat "$TMP_DIR/c_request.log" "$TMP_DIR/c_checkin.log" >&2
    exit 1
fi

echo "EVENT TICKET REFUND REQUEST / CHECK-IN MULTI-SESSION CONTRACT: PASS"

