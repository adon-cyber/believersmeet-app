const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const read = relative => fs.readFileSync(path.join(__dirname, '..', relative), 'utf8');

test('Pesapal verification and IPN persist confirmation code and provider tender only for completed event tickets', () => {
    const verify = read('api/pesapal-event-ticket-verify.js');
    const ipn = read('api/pesapal-ipn.js');

    assert.match(verify, /statusData\\.confirmation_code/);
    assert.match(verify, /statusData\\.payment_method/);
    assert.match(verify, /persistEventTicketProviderConfirmationCode\\([\\s\\S]*?statusData\\.confirmation_code,\\s*statusData\\.payment_method,\\s*'member_verification'/);
    assert.match(verify, /if \\(nextStatus === 'COMPLETED'\\)/);

    assert.match(ipn, /payment\\.confirmation_code/);
    assert.match(ipn, /payment\\.payment_method/);
    assert.match(ipn, /persistEventTicketProviderConfirmationCode\\([\\s\\S]*?payment\\.confirmation_code,\\s*payment\\.payment_method,\\s*'ipn'/);
    assert.match(ipn, /if \\(nextStatus === 'COMPLETED'\\)/);
});

test('confirmation helper stores both private values through the service-only RPC without logging or returning either', () => {
    const helper = read('lib/event-ticket-provider-confirmation.js');
    assert.match(helper, /event_ticket_store_provider_confirmation_code/);
    assert.match(helper, /p_confirmation_code:\\s*code/);
    assert.match(helper, /p_provider_payment_method:\\s*paymentMethod/);
    assert.match(helper, /if \\(!code \\|\\| !paymentMethod\\)/);
    assert.match(helper, /confirmation reference/i);
    assert.match(helper, /referenceSuffix:\\s*String\\(merchantReference/);
    assert.match(helper, /Do not include either provider value in logs or error text/);
    assert.doesNotMatch(helper, /console\\.(?:log|info|warn|error)\\(\\s*(?:code|paymentMethod)\\s*[,)}]/);
    assert.doesNotMatch(helper, /(?:confirmationCode|providerPaymentMethod):\\s*(?:code|paymentMethod)/);
});

test('provider confirmation evidence is private, immutable and inaccessible to browser roles', () => {
    const sql = read('supabase/migrations/20261224170000_event_ticket_provider_confirmation_persistence.sql');
    assert.match(sql, /CREATE TABLE private\\.event_ticket_provider_confirmations/);
    assert.match(sql, /provider_payment_method text NOT NULL/);
    assert.match(sql, /ENABLE ROW LEVEL SECURITY/);
    assert.match(sql, /FORCE ROW LEVEL SECURITY/);
    assert.match(sql, /REVOKE ALL ON TABLE private\\.event_ticket_provider_confirmations\\s+FROM PUBLIC, anon, authenticated, service_role/);
    assert.match(sql, /BEFORE UPDATE OR DELETE ON private\\.event_ticket_provider_confirmations/);
    assert.match(sql, /GRANT EXECUTE ON FUNCTION public\\.event_ticket_store_provider_confirmation_code\\(uuid,text,text,text,text\\)[\\s\\S]*TO service_role/);
    assert.match(sql, /GRANT EXECUTE ON FUNCTION public\\.event_ticket_get_provider_confirmation_code\\(uuid\\)[\\s\\S]*TO service_role/);
    assert.match(sql, /GRANT EXECUTE ON FUNCTION public\\.event_ticket_get_provider_refund_details\\(uuid\\)[\\s\\S]*TO service_role/);
    assert.doesNotMatch(sql, /ALTER TABLE public\\.transactions\\s+ADD COLUMN confirmation_code/i);
});

test('confirmation storage validates a completed Pesapal transaction and its linked ticket order', () => {
    const sql = read('supabase/migrations/20261224170000_event_ticket_provider_confirmation_persistence.sql');
    assert.match(sql, /payment_type IS DISTINCT FROM 'event_ticket'/);
    assert.match(sql, /payment_method IS DISTINCT FROM 'pesapal'/);
    assert.match(sql, /status IS DISTINCT FROM 'COMPLETED'/);
    assert.match(sql, /order_amount IS DISTINCT FROM v_transaction\\.amount/);
    assert.match(sql, /order_currency IS DISTINCT FROM v_transaction\\.currency_code/);
    assert.match(sql, /provider_payment_method IS DISTINCT FROM v_provider_method/);
    assert.match(sql, /CREATE FUNCTION public\\.event_ticket_get_provider_refund_details\\(p_transaction_id uuid\\)/);
});

test('confirmation code and tender values are never added to public transactions or verification responses', () => {
    const verify = read('api/pesapal-event-ticket-verify.js');
    const ipn = read('api/pesapal-ipn.js');
    const sql = read('supabase/migrations/20261224170000_event_ticket_provider_confirmation_persistence.sql');
    assert.doesNotMatch(verify, /confirmation_code\\s*:/);
    assert.doesNotMatch(ipn, /confirmation_code\\s*:/);
    assert.doesNotMatch(sql, /ALTER TABLE public\\.transactions\\s+ADD COLUMN (?:confirmation_code|provider_payment_method)/i);
});
