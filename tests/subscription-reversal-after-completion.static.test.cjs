const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const root = path.resolve(__dirname, '..');
const read = file => fs.readFileSync(path.join(root, file), 'utf8');
const migration = fs.readFileSync(
  path.join(root, 'supabase/migrations/20261219132512_church_subscription_checkout_and_renewal.sql'),
  'utf8'
);
const runtime = fs.readFileSync(
  path.join(root, 'tests/subscription-checkout.runtime.sql'),
  'utf8'
);

test('completed subscription payments process verified reversals before the completed shortcut', () => {
  const start = migration.indexOf('CREATE OR REPLACE FUNCTION public.settle_church_subscription_payment');
  const end = migration.indexOf('$function$;', start);
  assert.ok(start >= 0 && end > start);
  const fn = migration.slice(start, end);

  const reversal = fn.indexOf("IF v_status = 'REVERSED' THEN");
  const completedShortcut = fn.indexOf("IF v_attempt.state = 'completed' OR v_payment.status = 'completed' THEN");
  assert.ok(reversal >= 0 && completedShortcut > reversal);
  assert.match(fn, /SET provider_status = 'REVERSED'/);
  assert.match(fn, /SET state = 'review'/);
  assert.match(fn, /subscription access was not changed/);
  assert.match(fn, /subscription_payment_review/);
});

test('stale completion callbacks cannot clear an already recorded reversal review in both subscription migrations', () => {
  const alignment = fs.readFileSync(
    path.join(root, 'supabase/migrations/20261220184350_subscription_verified_at_statement_timestamp_alignment.sql'),
    'utf8'
  );
  for (const source of [migration, alignment]) {
    const start = source.indexOf('CREATE OR REPLACE FUNCTION public.settle_church_subscription_payment');
    const end = source.indexOf('$function$;', start);
    const fn = source.slice(start, end);
    const reviewGuard = fn.indexOf("IF v_attempt.state = 'review'");
    const completionShortcut = fn.indexOf("IF v_attempt.state = 'completed' OR v_payment.status = 'completed' THEN");
    assert.ok(start >= 0 && end > start);
    assert.ok(reviewGuard >= 0 && completionShortcut > reviewGuard);
    assert.ok(fn.includes("last_error = 'Pesapal returned REVERSED; subscription access was not changed.'"));
  }
  const alignedFunctionStart = alignment.indexOf('CREATE OR REPLACE FUNCTION public.settle_church_subscription_payment');
  const alignedFunctionEnd = alignment.indexOf('$function$;', alignedFunctionStart);
  assert.match(alignment.slice(alignedFunctionStart, alignedFunctionEnd), /verified_at = statement_timestamp\(\)/);
});

test('runtime settlement fixture verifies post-completion reversal and stale replay behavior', () => {
  assert.match(runtime, /A reversal after completion must enter manual review/);
  assert.match(runtime, /A stale COMPLETED callback must not clear a previously reported reversal/);
  assert.match(runtime, /Duplicate reversal notification must remain idempotent/);
  assert.match(runtime, /Reversal review must preserve the verified receipt while recording the provider reversal/);
});

test('additive Staging repair migration preserves reversal review and statement timestamp semantics', () => {
  const repair = read('supabase/migrations/20261228140000_fix_completed_subscription_reversal_review.sql');
  assert.ok(repair.includes('CREATE OR REPLACE FUNCTION public.settle_church_subscription_payment'));
  assert.match(repair, /IF v_status = 'REVERSED' THEN/);
  assert.match(repair, /provider_status = 'REVERSED'/);
  assert.match(repair, /last_error = 'Pesapal returned REVERSED; subscription access was not changed.'/);
  assert.ok(repair.includes('verified_at = statement_timestamp()'));
  assert.match(repair, /OWNER TO postgres/);
  assert.ok(repair.includes('GRANT EXECUTE ON FUNCTION public.settle_church_subscription_payment'));
  assert.ok(!repair.includes('GRANT EXECUTE ON FUNCTION public.settle_church_subscription_payment(text, text, text, text, numeric, text) TO authenticated'));
});

test('all applied and repair settlement definitions require amount and currency for reversals', () => {
  const alignment = fs.readFileSync(
    path.join(root, 'supabase/migrations/20261220184350_subscription_verified_at_statement_timestamp_alignment.sql'),
    'utf8'
  );
  const repair = fs.readFileSync(
    path.join(root, 'supabase/migrations/20261228140000_fix_completed_subscription_reversal_review.sql'),
    'utf8'
  );
  for (const source of [migration, alignment, repair]) {
    const start = source.indexOf('CREATE OR REPLACE FUNCTION public.settle_church_subscription_payment');
    const end = source.indexOf('$function$;', start);
    const fn = source.slice(start, end);
    const reversal = fn.indexOf("IF v_status = 'REVERSED' THEN");
    const requiredDetails = fn.indexOf("IF p_amount IS NULL OR p_currency IS NULL THEN");
    assert.ok(reversal >= 0 && requiredDetails > reversal);
    assert.ok(fn.slice(requiredDetails, requiredDetails + 250).includes('Pesapal amount and currency are required'));
  }
  assert.match(runtime, /provider reversal without amount and currency must be rejected/);
});

test('stale PENDING subscription responses preserve failed and manual-review checkout states', () => {
  const alignment = read('supabase/migrations/20261220184350_subscription_verified_at_statement_timestamp_alignment.sql');
  const reversalRepair = read('supabase/migrations/20261228140000_fix_completed_subscription_reversal_review.sql');
  const pendingRepair = read('supabase/migrations/20261228170000_fix_subscription_stale_pending_response_contract.sql');

  for (const source of [migration, alignment, reversalRepair, pendingRepair]) {
    const start = source.indexOf('CREATE OR REPLACE FUNCTION public.settle_church_subscription_payment');
    const end = source.indexOf('$function$;', start);
    const fn = source.slice(start, end);
    const pending = fn.indexOf("IF v_status = 'PENDING' THEN");
    const reviewGuard = fn.indexOf("IF v_attempt.state = 'review' THEN", pending);
    const failedGuard = fn.indexOf("IF v_attempt.state = 'failed' OR v_payment.status = 'failed' THEN", pending);
    const genericPending = fn.indexOf("payment_status', 'pending'", pending);
    assert.ok(start >= 0 && end > start);
    assert.ok(pending >= 0 && reviewGuard > pending && failedGuard > reviewGuard && genericPending > failedGuard);
    assert.ok(fn.slice(reviewGuard, failedGuard).includes("payment_status', 'review'"));
    assert.ok(fn.slice(failedGuard, genericPending).includes("payment_status', 'failed'"));
  }

  assert.match(runtime, /A stale PENDING response must report the previously saved failed state/);
  assert.match(runtime, /A stale PENDING response must preserve the saved review state/);
});

test('subscription checkout return UI distinguishes failed, pending and manual-review API results', () => {
  const page = read('payment-checkout.html');
  assert.match(page, /data\.status === 'pending' \|\| data\.payment_status === 'pending'/);
  assert.match(page, /data\.status === 'failed' \|\| data\.payment_status === 'failed'/);
  assert.match(page, /data\.status === 'review' \|\| data\.payment_status === 'review'/);
  assert.match(page, /Payment was not completed/);
  assert.match(page, /Payment needs review/);
  assert.match(page, /Do not pay again/);
});
