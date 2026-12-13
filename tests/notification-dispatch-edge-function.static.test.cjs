const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const root = path.resolve(__dirname, '..');
const read = file => fs.readFileSync(path.join(root, file), 'utf8');
const worker = read('supabase/functions/notification-dispatch/index.ts');
const deno = read('supabase/functions/notification-dispatch/deno.json');
const config = read('supabase/config.toml');
const docs = read('supabase/functions/notification-dispatch/README.md');

test('dispatcher uses Supabase secret-key auth and pinned Edge Function dependencies', () => {
    assert.match(worker, /withSupabase\(\{ auth: "secret" \}/);
    assert.match(worker, /ctx\.supabaseAdmin\.rpc/);
    assert.match(deno, /@supabase\/server@1\.10\.0/);
    assert.match(deno, /web-push@4\.0\.0/);
    assert.match(config, /\[functions\.notification-dispatch\][\s\S]*?enabled = true[\s\S]*?verify_jwt = false[\s\S]*?entrypoint = "\.\/functions\/notification-dispatch\/index\.ts"/);
});

test('dispatcher fails closed before claiming any queue work when providers are missing', () => {
    const configurationCheck = worker.indexOf('if (!config.channels.length)');
    const claim = worker.indexOf('claim_notification_delivery_batch_for_channels');
    assert.ok(configurationCheck >= 0 && claim > configurationCheck);
    assert.match(worker, /status: "not_configured"/);
    assert.match(worker, /Queued jobs were left untouched/);
    for (const name of [
        'RESEND_API_KEY',
        'NOTIFICATION_FROM_EMAIL',
        'NOTIFICATION_APP_BASE_URL',
        'VAPID_PUBLIC_KEY',
        'VAPID_PRIVATE_KEY',
        'VAPID_SUBJECT'
    ]) {
        assert.ok(worker.includes('Deno.env.get("' + name + '")'), 'Missing configuration check for ' + name);
    }
});

test('dispatcher selects only configured channels and handles immediate and digest email', () => {
    assert.match(worker, /channels\.push\("email", "email_digest"\)/);
    assert.match(worker, /channels\.push\("push"\)/);
    assert.match(worker, /claim_notification_delivery_batch_for_channels/);
    assert.match(worker, /item\.channel === "email_digest"/);
    assert.match(worker, /Your BelieversMeet notification digest/);
    assert.match(worker, /api\.resend\.com\/emails/);
});

test('Web Push uses VAPID, generic lock-screen payloads and revokes permanently expired devices', () => {
    assert.match(worker, /webPush\.setVapidDetails/);
    assert.match(worker, /webPush\.sendNotification/);
    assert.match(worker, /body: "You have a new notification\. Sign in to view it\."/);
    assert.match(worker, /statusCode === 404 \|\| statusCode === 410/);
    assert.match(worker, /revoke_notification_push_device_for_worker/);
    assert.match(worker, /auth_key: device\.auth_key/);
    assert.match(worker, /p256dh: device\.p256dh_key/);
});

test('notification links are kept same-origin and provider output does not log personal data', () => {
    assert.match(worker, /candidate\.origin === base\.origin/);
    assert.match(worker, /rawLink\.startsWith\("\/\/"\)/);
    assert.doesNotMatch(worker, /console\.(?:log|error)\([^)]*(?:email_address|endpoint|p256dh_key|auth_key|notification_message)/i);
    assert.match(docs, /It does not log email addresses, endpoints, keys, payloads or notification content/);
    assert.match(docs, /default secret API key/i);
});
