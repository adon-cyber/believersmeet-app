const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const read = (file) => fs.readFileSync(path.join(__dirname, '..', file), 'utf8').replace(/\r\n/g, '\n');

test('new ticket orders require deferred-revenue accounting readiness before the order insert', () => {
  const migration = read('supabase/migrations/20261209091855_prevent_event_ticket_checkout_without_accounting_readiness.sql');
  const orderStart = migration.indexOf('CREATE OR REPLACE FUNCTION public.event_ticket_create_order');
  assert.notEqual(orderStart, -1);
  const orderFunction = migration.slice(orderStart);
  const readinessCall = orderFunction.indexOf('accounting_event_ticket_checkout_is_ready(');
  const insertOrder = orderFunction.indexOf('INSERT INTO public.event_ticket_orders');
  assert.ok(readinessCall >= 0, 'order RPC must call the accounting readiness guard');
  assert.ok(insertOrder > readinessCall, 'order RPC must check readiness before inserting an order');
  assert.match(orderFunction, /EVENT_TICKET_ACCOUNTING_NOT_READY/);
  assert.match(orderFunction, /USING ERRCODE = '55000'/);
});

test('accounting preflight uses the exact source-to-functional spot-rate pair on the church-local business date', () => {
  const migration = read('supabase/migrations/20261209091855_prevent_event_ticket_checkout_without_accounting_readiness.sql');
  assert.match(migration, /accounting_settings/);
  assert.match(migration, /setup_completed_at IS NULL/);
  assert.match(migration, /timezone_name/);
  assert.match(migration, /clock_timestamp\(\) AT TIME ZONE v_settings\.timezone_name/);
  assert.match(migration, /accounting_select_approved_exchange_rate\(/);
  assert.match(migration, /v_source_currency,\s*v_functional_currency,\s*v_business_date,\s*'spot'/);
  assert.match(migration, /v_rate::TEXT IN \('NaN', 'Infinity', '-Infinity'\)/);
  assert.match(migration, /accounting_currency_minor_unit/);
  assert.match(migration, /v_functional_amount/);
});

test('accounting preflight confirms exactly one open period covers the church-local business date', () => {
  const migration = read('supabase/migrations/20261209091855_prevent_event_ticket_checkout_without_accounting_readiness.sql');
  assert.match(migration, /accounting_periods/);
  assert.match(migration, /p\.status = 'open'/);
  assert.match(migration, /p\.start_date <= v_business_date/);
  assert.match(migration, /p\.end_date >= v_business_date/);
  assert.match(migration, /count\(\*\)[\s\S]*\) <> 1/);
});

test('accounting preflight validates the full deferred-revenue mapping before checkout', () => {
  const migration = read('supabase/migrations/20261209091855_prevent_event_ticket_checkout_without_accounting_readiness.sql');
  assert.match(migration, /accounting_event_ticket_mappings/);
  assert.match(migration, /clearing_account_id/);
  assert.match(migration, /deferred_revenue_account_id/);
  assert.match(migration, /ticket_income_account_id/);
  assert.match(migration, /account_type = 'asset'/);
  assert.match(migration, /account_type = 'liability'/);
  assert.match(migration, /account_type = 'income'/);
  assert.match(migration, /allow_direct_posting IS TRUE/);
  assert.match(migration, /accounting_funds/);
  assert.match(migration, /accounting_departments/);
  assert.match(migration, /WHEN OTHERS THEN\s+RETURN FALSE/);
});

test('accounting readiness helper is not executable by public, anon or authenticated clients', () => {
  const migration = read('supabase/migrations/20261209091855_prevent_event_ticket_checkout_without_accounting_readiness.sql');
  assert.match(migration, /SECURITY DEFINER/);
  assert.match(migration, /SET search_path = ''/);
  assert.match(migration, /REVOKE ALL ON FUNCTION public\.accounting_event_ticket_checkout_is_ready[\s\S]*FROM PUBLIC, anon, authenticated/);
  assert.match(migration, /GRANT EXECUTE ON FUNCTION public\.accounting_event_ticket_checkout_is_ready[\s\S]*TO service_role/);
});

test('checkout API fails closed and maps preflight failure to the Finance support route before a Pesapal submission', () => {
  const api = read('api/pesapal-event-ticket-checkout.js');
  const createFailure = api.indexOf("includes('EVENT_TICKET_ACCOUNTING_NOT_READY')");
  const runtimePreflight = api.indexOf("admin.rpc(\n            'accounting_event_ticket_checkout_is_ready'");
  const transactionAttach = api.indexOf("admin.rpc('event_ticket_attach_transaction'");
  const pesapalSubmission = api.indexOf('/api/Transactions/SubmitOrderRequest');
  assert.ok(createFailure >= 0, 'order-creation preflight failures must be mapped to a support response');
  assert.ok(api.indexOf('contact_finance: true', createFailure) > createFailure);
  assert.ok(api.indexOf('retryable: false', createFailure) > createFailure);
  assert.ok(runtimePreflight >= 0, 'API must recheck readiness for pending orders before payment submission');
  assert.ok(transactionAttach > runtimePreflight, 'readiness must be checked before attaching a transaction');
  assert.ok(pesapalSubmission > runtimePreflight, 'readiness must be checked before contacting Pesapal');
  const readinessResponse = api.slice(runtimePreflight, transactionAttach);
  assert.match(readinessResponse, /accountingReadinessError \|\| accountingReady !== true/);
  assert.match(readinessResponse, /contact_finance: true/);
  assert.match(readinessResponse, /retryable: false/);
  assert.match(readinessResponse, /No new Pesapal payment was submitted/);
});

test('the Preview-only release gates and sandbox enforcement remain in place', () => {
  const api = read('api/pesapal-event-ticket-checkout.js');
  assert.match(api, /VERCEL_ENV[\s\S]*!== 'preview'/);
  assert.match(api, /EVENT_TICKET_CHECKOUT_ENABLED !== 'true'/);
  assert.match(api, /EVENT_TICKET_ACCOUNTING_READY !== 'true'/);
  assert.match(api, /getPesapalBaseUrl\(\(process\.env\.VERCEL_ENV \|\| ''\)\.toLowerCase\(\) === 'preview' \? 'sandbox'/);
});

test('the event purchase UI preserves Finance support and does not treat accounting preflight as a retryable charge', () => {
  const events = read('events.html');
  assert.match(events, /id="ticket-checkout-contact-finance"/);
  assert.match(events, /result\?\.contact_finance === true/);
  assert.match(events, /Payment check required/);
  assert.match(events, /Do not make another payment/);
  assert.match(events, /buildFinanceContactUrl\(selectedTicketEvent/);
});
