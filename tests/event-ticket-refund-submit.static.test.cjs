const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const root = path.join(__dirname, '..');
const read = (relative) => fs.readFileSync(path.join(root, relative), 'utf8');
const handler = read('lib/event-ticket-refund-submit-api.js');
const bodyTests = read('tests/event-ticket-refund-submit-body.test.js');
const requestBody = read('lib/event-ticket-refund-request-body.js');
const submitPolicy = read('lib/event-ticket-refund-submit-policy.js');
const dispatcher = read('api/pesapal-event-ticket-capabilities.js');
const vercel = JSON.parse(read('vercel.json'));
const migration = read('supabase/migrations/20261226180000_event_ticket_refund_v2_ledger.sql');

test('public refund-submit URL rewrites through the existing API function', () => {
  assert.ok(vercel.rewrites.some((rule) =>
    rule.source === '/api/event-ticket-refund-submit'
    && rule.destination === '/api/pesapal-event-ticket-capabilities?__mode=refund-submit'
  ));
  assert.match(dispatcher, /req\.query\?\.__mode === 'refund-submit'/);
  assert.match(dispatcher, /refundSubmitHandler\(req, res\)/);
  assert.match(handler, /await readRefundRequestBody\(req\)/);
  assert.match(handler, /from '\.\/event-ticket-refund-request-body\.js'/);
  assert.match(requestBody, /export async function readRefundRequestBody/);
  assert.match(bodyTests, /reads the streamed request used by the shared Vercel handler/);
  assert.match(requestBody, /REFUND_REQUEST_TOO_LARGE/);
  const apiFiles = fs.readdirSync(path.join(root, 'api')).filter((name) => name.endsWith('.js'));
  assert.equal(apiFiles.length, 12, 'do not exceed the existing Vercel Hobby function budget');
});

test('refund submission is dormant unless all Preview, Accounting and explicit policy gates are open', () => {
  assert.match(handler, /isRefundSubmitEnabled\(process\.env\)/);
  assert.match(submitPolicy, /EVENT_TICKET_REFUNDS_POLICY_APPROVED/);
  assert.match(submitPolicy, /EVENT_TICKET_ACCOUNTING_READY/);
  assert.match(submitPolicy, /EVENT_TICKET_REFUNDS_ENABLED/);
  assert.match(submitPolicy, /VERCEL_ENV/);
});

test('identity and refund context come from verified server-side Supabase calls', () => {
  assert.match(handler, /admin\.auth\.getUser\(accessToken\)/);
  assert.match(handler, /getSupabaseUserContext\(accessToken\)/);
  assert.match(handler, /event_ticket_refund_get_submission_context/);
  assert.match(handler, /authData\.user\.id/);
  assert.match(handler, /p_submitter_user_id: authData\.user\.id/);
  assert.match(handler, /event_ticket_refund_claim_provider_submission/);
  assert.match(handler, /admin\.rpc\(/);
  assert.doesNotMatch(handler, /userContext\.rpc\(\s*['"]event_ticket_refund_claim_provider_submission/);
});

test('private confirmation and exact tender are server-derived; browser cannot supply provider data', () => {
  assert.match(handler, /event_ticket_get_provider_refund_details/);
  assert.match(handler, /classifyPesapalTender\(providerDetails\.provider_payment_method\)/);
  assert.match(handler, /confirmation_code: providerDetails\.confirmation_code\.trim\(\)/);
  assert.match(handler, /getPesapalApiBaseUrl\('sandbox'\)/);
  assert.doesNotMatch(handler, /body\.confirmation_code/);
  assert.doesNotMatch(handler, /body\.amount/);
  assert.doesNotMatch(handler, /body\.currency/);
  assert.doesNotMatch(handler, /body\.provider_payment_method/);
});

test('provider claim is one-time and provider response persistence stays trusted-server-only', () => {
  assert.match(handler, /claim\.submit_provider_again !== true/);
  assert.match(handler, /event_ticket_refund_record_provider_outcome/);
  assert.match(migration, /REVOKE ALL ON FUNCTION public\.event_ticket_refund_record_provider_outcome\(UUID,TEXT,TEXT,TEXT,TEXT\)[\s\S]{0,100}FROM PUBLIC, anon, authenticated;/);
  assert.match(migration, /GRANT EXECUTE ON FUNCTION public\.event_ticket_refund_record_provider_outcome\(UUID,TEXT,TEXT,TEXT,TEXT\)[\s\S]{0,100}TO service_role;/);
  assert.match(handler, /12000/);
  assert.match(handler, /18000/);
  assert.match(handler, /provider_outcome_unknown/);
});

test('provider response and confirmation secrets are not returned or logged', () => {
  assert.doesNotMatch(handler, /console\.(?:log|error)\([^\n]*(?:confirmation_code|consumer_secret|token)/i);
  assert.doesNotMatch(handler, /json\(\{[^}]*confirmation_code/is);
  assert.doesNotMatch(handler, /json\(\{[^}]*consumer_secret/is);
});
