const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const read = relative => fs.readFileSync(path.join(__dirname, '..', relative), 'utf8');

test('Pesapal verification and IPN both persist provider confirmation codes only for completed event tickets', () => {
    const verify = read('api/pesapal-event-ticket-verify.js');
    const ipn = read('api/pesapal-ipn.js');

    assert.match(verify, /statusData\.confirmation_code/);
    assert.match(verify, /persistEventTicketProviderConfirmationCode\([\s\S]*?'member_verification'/);
    assert.match(verify, /if \(nextStatus === 'COMPLETED'\)/);

    assert.match(ipn, /payment\.confirmation_code/);
    assert.match(ipn, /persistEventTicketProviderConfirmationCode\([\s\S]*?'ipn'/);
    assert.match(ipn, /if \(nextStatus === 'COMPLETED'\)/);
});

test('confirmation helper uses the service-only RPC, skips missing values and never logs/returns the code', () => {
    const helper = read('lib/event-ticket-provider-confirmation.js');
    assert.match(helper, /event_ticket_store_provider_confirmation_code/);
    assert.match(helper, /p_confirmation_code:\s*code/);
    assert.match(helper, /if \(!code\)/);
    assert.match(helper, /confirmation reference could not be stored securely/);
    assert.match(helper, /referenceSuffix:\s*String\(merchantReference/);
    assert.match(helper, /Do not include the confirmation code in logs or error text/);
    assert.doesNotMatch(helper, /console\.(?:log|info|warn|error)\(\s*code\s*[,)}]/);
    assert.doesNotMatch(helper, /confirmationCode:\s*code/);
});

test('provider confirmation evidence is private, immutable and inaccessible to browser roles', () => {
    const sql = read('supabase/migrations/20261224170000_event_ticket_provider_confirmation_persistence.sql');
    assert.match(sql, /CREATE TABLE private\.event_ticket_provider_confirmations/);
    assert.match(sql, /ENABLE ROW LEVEL SECURITY/);
    assert.match(sql, /FORCE ROW LEVEL SECURITY/);
    assert.match(sql, /REVOKE ALL ON TABLE private\.event_ticket_provider_confirmations\s+FROM PUBLIC, anon, authenticated, service_role/);
    assert.match(sql, /BEFORE UPDATE OR DELETE ON private\.event_ticket_provider_confirmations/);
    assert.match(sql, /GRANT EXECUTE ON FUNCTION public\.event_ticket_store_provider_confirmation_code[\s\S]*TO service_role/);
    assert.match(sql, /GRANT EXECUTE ON FUNCTION public\.event_ticket_get_provider_confirmation_code[\s\S]*TO service_role/);
    assert.doesNotMatch(sql, /ALTER TABLE public\.transactions\s+ADD COLUMN confirmation_code/i);
});

test('confirmation storage validates the completed Pesapal transaction and its linked event-ticket order', () => {
    const sql = read('supabase/migrations/20261224170000_event_ticket_provider_confirmation_persistence.sql');
    assert.match(sql, /payment_type IS DISTINCT FROM 'event_ticket'/);
    assert.match(sql, /payment_method IS DISTINCT FROM 'pesapal'/);
    assert.match(sql, /status IS DISTINCT FROM 'COMPLETED'/);
    assert.match(sql, /order_amount IS DISTINCT FROM v_transaction\.amount/);
    assert.match(sql, /order_currency IS DISTINCT FROM v_transaction\.currency_code/);
    assert.match(sql, /confirmation code is already stored/);
});

test('confirmation helper output is not returned in the public payment verification response', () => {
    const verify = read('api/pesapal-event-ticket-verify.js');
    const ipn = read('api/pesapal-ipn.js');
    assert.doesNotMatch(verify, /confirmation_code\s*:/);
    assert.doesNotMatch(ipn, /confirmation_code\s*:/);
});
