const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const root = path.resolve(__dirname, '..');
const read = file => fs.readFileSync(path.join(root, file), 'utf8');

const migration = read('supabase/migrations/20261213194559_notification_preferences_push_devices_delivery_outbox.sql');
const settings = read('settings.html');
const controller = read('js/notification-preferences.js');

test('notification preferences, subscriptions, outbox and attempts are private', () => {
    for (const table of [
        'private.notification_preferences',
        'private.notification_push_subscriptions',
        'private.notification_delivery_outbox',
        'private.notification_delivery_attempts'
    ]) {
        assert.ok(migration.includes('CREATE TABLE ' + table));
    }

    assert.match(migration, /ALTER TABLE private\.notification_preferences ENABLE ROW LEVEL SECURITY/);
    assert.match(migration, /ALTER TABLE private\.notification_push_subscriptions ENABLE ROW LEVEL SECURITY/);
    assert.match(migration, /ALTER TABLE private\.notification_delivery_outbox ENABLE ROW LEVEL SECURITY/);
    assert.match(migration, /ALTER TABLE private\.notification_delivery_attempts ENABLE ROW LEVEL SECURITY/);
    assert.match(migration, /REVOKE ALL ON TABLE private\.notification_push_subscriptions FROM PUBLIC, anon, authenticated, service_role/);
    assert.match(migration, /REVOKE ALL ON TABLE private\.notification_delivery_outbox FROM PUBLIC, anon, authenticated, service_role/);
});

test('push endpoints and encryption keys stay private and are never returned by device RPCs', () => {
    assert.match(migration, /endpoint_sha256 text NOT NULL UNIQUE/);
    assert.match(migration, /extensions\.digest\(v_endpoint, 'sha256'\)/);
    assert.match(migration, /p256dh_key text/);
    assert.match(migration, /auth_key text/);
    assert.ok(migration.includes("v_endpoint !~ '^https://[^[:space:]]+
    assert.match(migration, /A maximum of 10 active browser devices is allowed per account/);

    const listFunction = migration.slice(
        migration.indexOf('CREATE OR REPLACE FUNCTION public.list_my_notification_push_devices'),
        migration.indexOf('CREATE OR REPLACE FUNCTION public.revoke_my_notification_push_device')
    );
    assert.match(listFunction, /RETURNS TABLE\(id uuid, user_agent text, created_at timestamptz, last_seen_at timestamptz, expires_at timestamptz\)/);
    assert.doesNotMatch(listFunction, /endpoint|p256dh_key|auth_key|endpoint_sha256/i);

    const revokeFunction = migration.slice(migration.indexOf('CREATE OR REPLACE FUNCTION public.revoke_my_notification_push_device'));
    assert.match(revokeFunction, /WHERE device\.id = p_subscription_id[\s\S]*?device\.user_id = v_user_id/);
    assert.match(revokeFunction, /endpoint = NULL[\s\S]*?p256dh_key = NULL[\s\S]*?auth_key = NULL/);
});

test('delivery queue is idempotent and respects opt-in email and push preferences', () => {
    assert.match(migration, /UNIQUE\(notification_id, channel\)/);
    assert.match(migration, /channel IN \('email','email_digest','push'\)/);
    assert.match(migration, /status IN \('queued','processing','sent','retry','failed','skipped'\)/);
    assert.match(migration, /attempt_count integer NOT NULL DEFAULT 0/);
    assert.match(migration, /max_attempts integer NOT NULL DEFAULT 5/);
    assert.match(migration, /CREATE TABLE private\.notification_delivery_attempts/);
    assert.match(migration, /UNIQUE\(outbox_id, attempt_number\)/);
    assert.match(migration, /v_email_mode = 'immediate'[\s\S]*?VALUES \(NEW\.id, NEW\.user_id, 'email'\)/);
    assert.match(migration, /v_email_mode IN \('daily_digest','weekly_digest'\)[\s\S]*?'email_digest'/);
    assert.match(migration, /IF v_push_enabled IS TRUE[\s\S]*?'push'/);
    assert.match(migration, /ON CONFLICT \(notification_id, channel\) DO NOTHING/);
    assert.match(migration, /Workers must re-check current user preference and provider configuration/);
});

test('preference RPCs are authenticated, owner-scoped and use a validated IANA time zone', () => {
    assert.match(migration, /CREATE OR REPLACE FUNCTION public\.get_my_notification_preferences\(\)/);
    assert.match(migration, /CREATE OR REPLACE FUNCTION public\.update_my_notification_preferences\(/);
    assert.match(migration, /v_user_id uuid := auth\.uid\(\)/);
    assert.match(migration, /pg_catalog\.pg_timezone_names/);
    assert.match(migration, /REVOKE ALL ON FUNCTION public\.get_my_notification_preferences\(\) FROM PUBLIC, anon, authenticated/);
    assert.match(migration, /GRANT EXECUTE ON FUNCTION public\.get_my_notification_preferences\(\) TO authenticated/);
    assert.match(migration, /GRANT EXECUTE ON FUNCTION public\.update_my_notification_preferences\(text, boolean, text\) TO authenticated/);
});

test('Settings saves email mode and digest time zone but does not request browser push permission before setup', () => {
    assert.match(settings, /id="notification-preferences"/);
    assert.match(settings, /id="notification-email-mode"/);
    assert.match(settings, /value="daily_digest"/);
    assert.match(settings, /value="weekly_digest"/);
    assert.match(settings, /id="notification-timezone"/);
    assert.match(settings, /id="notification-push-status"/);
    assert.match(settings, /js\/notification-preferences\.js/);
    assert.match(settings, /No email is sent while delivery is being configured/);

    assert.match(controller, /rpc\('get_my_notification_preferences'\)/);
    assert.match(controller, /rpc\('update_my_notification_preferences'/);
    assert.match(controller, /p_push_enabled: currentPushEnabled/);
    assert.match(controller, /p_timezone_name: timezoneName/);
    assert.match(controller, /Email and browser-push delivery remain paused/);
    assert.doesNotMatch(controller, /Notification\.requestPermission|PushManager|serviceWorker/);
    assert.doesNotMatch(controller, /\.from\(['"]notification_push_subscriptions['"]\)/);
});
"));
    assert.match(migration, /A maximum of 10 active browser devices is allowed per account/);

    const listFunction = migration.slice(
        migration.indexOf('CREATE OR REPLACE FUNCTION public.list_my_notification_push_devices'),
        migration.indexOf('CREATE OR REPLACE FUNCTION public.revoke_my_notification_push_device')
    );
    assert.match(listFunction, /RETURNS TABLE\(id uuid, user_agent text, created_at timestamptz, last_seen_at timestamptz, expires_at timestamptz\)/);
    assert.doesNotMatch(listFunction, /endpoint|p256dh_key|auth_key|endpoint_sha256/i);

    const revokeFunction = migration.slice(migration.indexOf('CREATE OR REPLACE FUNCTION public.revoke_my_notification_push_device'));
    assert.match(revokeFunction, /WHERE device\.id = p_subscription_id[\s\S]*?device\.user_id = v_user_id/);
    assert.match(revokeFunction, /endpoint = NULL[\s\S]*?p256dh_key = NULL[\s\S]*?auth_key = NULL/);
});

test('delivery queue is idempotent and respects opt-in email and push preferences', () => {
    assert.match(migration, /UNIQUE\(notification_id, channel\)/);
    assert.match(migration, /channel IN \('email','email_digest','push'\)/);
    assert.match(migration, /status IN \('queued','processing','sent','retry','failed','skipped'\)/);
    assert.match(migration, /attempt_count integer NOT NULL DEFAULT 0/);
    assert.match(migration, /max_attempts integer NOT NULL DEFAULT 5/);
    assert.match(migration, /CREATE TABLE private\.notification_delivery_attempts/);
    assert.match(migration, /UNIQUE\(outbox_id, attempt_number\)/);
    assert.match(migration, /v_email_mode = 'immediate'[\s\S]*?VALUES \(NEW\.id, NEW\.user_id, 'email'\)/);
    assert.match(migration, /v_email_mode IN \('daily_digest','weekly_digest'\)[\s\S]*?'email_digest'/);
    assert.match(migration, /IF v_push_enabled IS TRUE[\s\S]*?'push'/);
    assert.match(migration, /ON CONFLICT \(notification_id, channel\) DO NOTHING/);
    assert.match(migration, /Workers must re-check current user preference and provider configuration/);
});

test('preference RPCs are authenticated, owner-scoped and use a validated IANA time zone', () => {
    assert.match(migration, /CREATE OR REPLACE FUNCTION public\.get_my_notification_preferences\(\)/);
    assert.match(migration, /CREATE OR REPLACE FUNCTION public\.update_my_notification_preferences\(/);
    assert.match(migration, /v_user_id uuid := auth\.uid\(\)/);
    assert.match(migration, /pg_catalog\.pg_timezone_names/);
    assert.match(migration, /REVOKE ALL ON FUNCTION public\.get_my_notification_preferences\(\) FROM PUBLIC, anon, authenticated/);
    assert.match(migration, /GRANT EXECUTE ON FUNCTION public\.get_my_notification_preferences\(\) TO authenticated/);
    assert.match(migration, /GRANT EXECUTE ON FUNCTION public\.update_my_notification_preferences\(text, boolean, text\) TO authenticated/);
});

test('Settings saves email mode and digest time zone but does not request browser push permission before setup', () => {
    assert.match(settings, /id="notification-preferences"/);
    assert.match(settings, /id="notification-email-mode"/);
    assert.match(settings, /value="daily_digest"/);
    assert.match(settings, /value="weekly_digest"/);
    assert.match(settings, /id="notification-timezone"/);
    assert.match(settings, /id="notification-push-status"/);
    assert.match(settings, /js\/notification-preferences\.js/);
    assert.match(settings, /No email is sent while delivery is being configured/);

    assert.match(controller, /rpc\('get_my_notification_preferences'\)/);
    assert.match(controller, /rpc\('update_my_notification_preferences'/);
    assert.match(controller, /p_push_enabled: currentPushEnabled/);
    assert.match(controller, /p_timezone_name: timezoneName/);
    assert.match(controller, /Email and browser-push delivery remain paused/);
    assert.doesNotMatch(controller, /Notification\.requestPermission|PushManager|serviceWorker/);
    assert.doesNotMatch(controller, /\.from\(['"]notification_push_subscriptions['"]\)/);
});
