const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const read = (relative) => fs.readFileSync(path.join(__dirname, '..', relative), 'utf8');

test('event checkout checks the receiving church merchant capability before provider work', () => {
    const api = read('api/pesapal-event-ticket-checkout.js');
    const capability = api.indexOf("is_event_pesapal_currency_enabled");
    const providerAuth = api.indexOf('await getPesapalToken(');
    const attachTransaction = api.indexOf("'event_ticket_attach_transaction'");
    assert.ok(capability >= 0, 'checkout must call the church-scoped merchant capability RPC');
    assert.ok(providerAuth > capability, 'merchant eligibility must be checked before Pesapal authentication');
    assert.ok(attachTransaction > capability, 'merchant eligibility must be checked before attaching a payment transaction');
    assert.doesNotMatch(api, /PESAPAL_EVENT_SUPPORTED_CURRENCIES/, 'a global environment allowlist must not decide every church merchant capability');
});

test('ticket currency validation delegates Accounting and precision to server-side snapshots', () => {
    const helper = read('lib/event-ticket-currency.js');
    assert.match(helper, /isValidEventTicketCurrencyCode/);
    assert.match(helper, /\^\[A-Z\]\{3\}\$/);
    assert.doesNotMatch(helper, /new Set\(\['UGX',\s*'USD'\]\)/);
    assert.match(helper, /toMinorUnits/);
});

test('private capability migration separates Super Admin controls from service checkout verification', () => {
    const sql = read('supabase/migrations/20261222100000_event_ticket_pesapal_currency_capabilities.sql');
    assert.match(sql, /private\.church_pesapal_currency_capabilities/);
    assert.match(sql, /private\.church_pesapal_currency_capability_audit/);
    assert.match(sql, /ENABLE ROW LEVEL SECURITY/);
    assert.match(sql, /FORCE ROW LEVEL SECURITY/);
    assert.match(sql, /public\.is_event_pesapal_currency_enabled/);
    assert.match(sql, /TO service_role/);
    assert.match(sql, /public\.super_admin_set_church_pesapal_currency_capability/);
    assert.match(sql, /public\.super_admin_list_church_pesapal_currency_capabilities/);
    assert.match(sql, /public\.is_super_admin\(\)/);
});

test('Super Admin controls and event pricing guidance distinguish merchant eligibility from subscription currency', () => {
    const adminHtml = read('super-admin.html');
    const adminJs = read('js/super-admin.js');
    const events = read('events.html');
    assert.match(adminHtml, /event-pesapal-currency-capabilities/);
    assert.match(adminJs, /super_admin_set_church_pesapal_currency_capability/);
    assert.match(adminJs, /super_admin_list_church_pesapal_currency_capabilities/);
    assert.match(events, /Ticket currency is independent of subscription billing/);
    assert.match(events, /this church's own merchant has been verified for the selected currency/i);
});

test('terms, How It Works and BelieversMeet AI Help explain event currency boundaries', () => {
    const terms = read('terms-of-use.html');
    const how = read('system-flow.html');
    const ai = read('js/believersmeet-ai-knowledge.js');
    assert.match(terms, /Event-ticket currency is independent of the church's BelieversMeet subscription currency/i);
    assert.match(how, /Event ticket currency/i);
    assert.match(ai, /event currency is independent of the church subscription currency/i);
    assert.match(ai, /merchant.*verified/i);
});
