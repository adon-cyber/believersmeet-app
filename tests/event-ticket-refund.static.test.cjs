const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const read = relative => fs.readFileSync(path.join(__dirname, '..', relative), 'utf8');

test('Refund V1 endpoint is Preview-gated, bearer-authenticated and accepts only a refund request ID', () => {
    const api = read('api/pesapal-event-ticket-refund.js');
    assert.match(api, /VERCEL_ENV[\s\S]*preview/);
    assert.match(api, /EVENT_TICKET_REFUNDS_ENABLED/);
    assert.match(api, /EVENT_TICKET_ACCOUNTING_READY/);
    assert.match(api, /admin\.auth\.getUser\(accessToken\)/);
    assert.match(api, /getSupabaseUserContext\(accessToken\)/);
    assert.match(api, /refund_request_id/);
    assert.doesNotMatch(api, /body\.amount|body\.confirmation_code|body\.currency_code|body\.merchant_reference/);
});

test('Refund V1 claims the only provider attempt before RefundRequest and locks duplicate submission', () => {
    const api = read('api/pesapal-event-ticket-refund.js');
    assert.ok(api.indexOf('claim_event_ticket_refund_provider_submission') < api.indexOf('/api/Transactions/RefundRequest'));
    assert.match(api, /record_event_ticket_refund_provider_result/);
    assert.match(api, /provider_outcome_unknown/);
    const sql = read('supabase/migrations/20261224180000_event_ticket_refund_workflow_v1.sql');
    assert.match(sql, /event_ticket_refund_provider_one_attempt_uidx/);
    assert.match(sql, /resolve_event_ticket_refund_not_settled/);
    assert.match(sql, /merchant_confirmed_not_refunded/);
    assert.match(sql, /resubmission_allowed',false/);
    assert.match(sql, /A provider refund request has already been attempted/);
});

test('Pesapal accepted response is not treated as a completed refund', () => {
    const api = read('api/pesapal-event-ticket-refund.js');
    assert.match(api, /provider_accepted/);
    assert.match(api, /merchant must approve it; the money has not yet been confirmed as returned/);
    const sql = read('supabase/migrations/20261224180000_event_ticket_refund_workflow_v1.sql');
    assert.match(sql, /status='REFUNDED'/);
    assert.match(sql, /status='confirmed'/);
    assert.match(sql, /provider_accepted/);
});

test('Original confirmation code stays server-side and no response includes the code', () => {
    const api = read('api/pesapal-event-ticket-refund.js');
    assert.match(api, /event_ticket_get_provider_confirmation_code/);
    assert.match(api, /confirmation_code:\s*confirmationCode\.trim\(\)/);
    assert.doesNotMatch(api, /confirmationCode:\s*confirmationCode/);
    assert.equal((api.match(/confirmation_code\s*:/g) || []).length, 1);
    assert.ok(api.indexOf('confirmation_code: confirmationCode.trim()') > api.indexOf("body: JSON.stringify({", api.indexOf('/api/Transactions/RefundRequest') - 300));
    assert.doesNotMatch(api, /console\.(?:log|info|warn|error)[\s\S]{0,300}confirmationCode/);
});

test('Refund request/approval/submission/settlement have separate maker-checker gates', () => {
    const sql = read('supabase/migrations/20261224180000_event_ticket_refund_workflow_v1.sql');
    assert.match(sql, /requested_by IS DISTINCT FROM|v_actor=v_request\.requested_by/);
    assert.match(sql, /v_actor IN \(v_request\.requested_by,v_request\.reviewed_by\)/);
    assert.match(sql, /v_actor IN \(v_request\.requested_by,v_request\.reviewed_by,v_request\.submitted_by\)/);
    assert.match(sql, /events\.refunds\.approve/);
    assert.match(sql, /events\.refunds\.submit/);
    assert.match(sql, /events\.refunds\.confirm/);
});

test('Refund settlement preserves original payment and records a separate Accounting review source event', () => {
    const sql = read('supabase/migrations/20261224180000_event_ticket_refund_workflow_v1.sql');
    assert.match(sql, /UPDATE public\.event_ticket_orders[\s\S]*payment_status='REFUNDED'[\s\S]*ticket_status='REVOKED'/);
    assert.match(sql, /ticket_refund_confirmed/);
    assert.match(sql, /'ticket_refund_confirmed'/);
    assert.match(sql, /'requires_review'/);
    assert.match(sql, /p_confirmed_amount IS DISTINCT FROM v_request\.refund_amount/);
    assert.match(sql, /v_currency IS DISTINCT FROM v_request\.currency_code/);
    assert.doesNotMatch(sql, /UPDATE public\.transactions[\s\S]{0,500}status\s*=/);
});

test('Refund workflow serializes paid-ticket check-in and excludes already checked-in tickets', () => {
    const sql = read('supabase/migrations/20261224180000_event_ticket_refund_workflow_v1.sql');
    assert.match(sql, /FOR UPDATE OF o, t/);
    assert.match(sql, /refund\.status IN \([\s\S]*'provider_outcome_unknown'/);
    assert.match(sql, /A ticket that has already been checked in is not eligible/);
    assert.match(sql, /A checked-in ticket cannot be submitted for refund/);
});

test('Refund migration keeps guest/manual refunds out of V1 and enforces unique one-request-per-ticket', () => {
    const sql = read('supabase/migrations/20261224180000_event_ticket_refund_workflow_v1.sql');
    assert.equal(sql.split(String.fromCharCode(10)).filter(line => line.trim() === 'COMMIT;').length, 1);
    assert.equal(sql.trimEnd().endsWith('COMMIT;'), true);
    assert.match(sql, /order_id uuid NOT NULL UNIQUE/);
    assert.match(sql, /payment_method IS DISTINCT FROM 'pesapal'/);
    assert.match(sql, /buyer_user_id IS DISTINCT FROM v_actor/);
    assert.match(sql, /full_refund_only_v1/);
});

test('Refund provider endpoint uses church merchant credentials and forces sandbox in Preview', () => {
    const api = read('api/pesapal-event-ticket-refund.js');
    assert.match(api, /pesapal_consumer_key,pesapal_consumer_secret,pesapal_env/);
    assert.match(api, /const environment = 'sandbox'/);
    assert.match(api, /RefundRequest/);
    assert.match(api, /formatOriginalAmount/);
    assert.match(api, /Number\.MAX_SAFE_INTEGER/);
    assert.match(api, /return Number\(formatted\)/);
});
