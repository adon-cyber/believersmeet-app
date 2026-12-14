const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const root = path.resolve(__dirname, '..');
const read = file => fs.readFileSync(path.join(root, file), 'utf8');
const migration = read('supabase/migrations/20261213195405_notification_delivery_worker_claim_and_retry_controls.sql');
const compatibility = read('supabase/migrations/20261213195851_notification_worker_secret_key_compatibility.sql');
const channelMigration = read('supabase/migrations/20261213200009_notification_worker_channel_selection_and_push_cleanup.sql');


test('delivery worker claim RPC is service-role-only and uses concurrency-safe row locks', () => {
    const claim = migration.slice(
        migration.indexOf('CREATE OR REPLACE FUNCTION public.claim_notification_delivery_batch'),
        migration.indexOf('CREATE OR REPLACE FUNCTION public.complete_notification_delivery')
    );

    assert.match(claim, /SECURITY DEFINER[\s\S]*?SET search_path TO ''/);
    assert.match(claim, /auth\.jwt\(\)->>'role'/);
    assert.match(claim, /v_role <> 'service_role'/);
    assert.match(claim, /p_limit integer/);
    assert.match(claim, /v_limit > 100/);
    assert.match(claim, /FOR UPDATE OF outbox SKIP LOCKED/);
    assert.match(claim, /status = 'processing'/);
    assert.match(claim, /attempt_count = outbox\.attempt_count \+ 1/);
    assert.match(claim, /locked_at = pg_catalog\.now\(\)/);
    assert.match(claim, /lock_token = p_lock_token/);
    assert.match(claim, /worker_lock_expired/);
    assert.match(claim, /INTERVAL '5 minutes'/);
    assert.match(claim, /email_confirmed_at IS NOT NULL/);
    assert.match(claim, /device\.revoked_at IS NULL/);
    assert.match(claim, /p256dh_key/);
    assert.match(claim, /auth_key/);
    assert.match(claim, /GRANT EXECUTE ON FUNCTION public\.claim_notification_delivery_batch\(integer, uuid\) TO service_role/);
    assert.match(claim, /REVOKE ALL ON FUNCTION public\.claim_notification_delivery_batch\(integer, uuid\) FROM PUBLIC, anon, authenticated/);
});

test('claim RPC rechecks opt-in preferences and respects local digest delivery windows', () => {
    assert.match(migration, /prefs\.email_mode = 'immediate'/);
    assert.match(migration, /prefs\.email_mode = 'daily_digest'/);
    assert.match(migration, /prefs\.email_mode = 'weekly_digest'/);
    assert.match(migration, /EXTRACT\(ISODOW FROM pg_catalog\.now\(\) AT TIME ZONE prefs\.timezone_name\) = 1/);
    assert.match(migration, /TIME '08:00'/);
    assert.match(migration, /TIME '09:00'/);
    assert.match(migration, /prefs\.push_enabled IS TRUE/);
    assert.match(migration, /preference_or_destination_unavailable/);
    assert.match(migration, /status = 'skipped'/);
});

test('delivery completion requires the active lock token and records bounded retries', () => {
    const complete = migration.slice(migration.indexOf('CREATE OR REPLACE FUNCTION public.complete_notification_delivery'));

    assert.match(complete, /SECURITY DEFINER[\s\S]*?SET search_path TO ''/);
    assert.match(complete, /v_role <> 'service_role'/);
    assert.match(complete, /outbox\.status = 'processing'/);
    assert.match(complete, /outbox\.lock_token = p_lock_token/);
    assert.match(complete, /IF NOT FOUND THEN\s+RETURN false/);
    assert.match(complete, /INSERT INTO private\.notification_delivery_attempts/);
    assert.match(complete, /LEAST\(\s*21600/);
    assert.match(complete, /make_interval\(secs => v_retry_delay_seconds\)/);
    assert.match(complete, /v_outbox\.attempt_count >= v_outbox\.max_attempts/);
    assert.match(complete, /lock_token = NULL/);
    assert.match(complete, /GRANT EXECUTE ON FUNCTION public\.complete_notification_delivery\(uuid, uuid, text, text, integer, text, text\) TO service_role/);
    assert.match(complete, /REVOKE ALL ON FUNCTION public\.complete_notification_delivery\(uuid, uuid, text, text, integer, text, text\) FROM PUBLIC, anon, authenticated/);
});

test('worker RPC authorization is compatible with the non-JWT Supabase secret key model', () => {
    const executableSql = compatibility.replace(/^\s*--.*$/gm, '').replace(/COMMENT ON FUNCTION[\s\S]*?;/g, '');
    assert.doesNotMatch(executableSql, /auth\.jwt\(\)/);
    assert.match(compatibility, /REVOKE ALL ON FUNCTION public\.claim_notification_delivery_batch\(integer,uuid\) FROM PUBLIC,anon,authenticated/);
    assert.match(compatibility, /GRANT EXECUTE ON FUNCTION public\.claim_notification_delivery_batch\(integer,uuid\) TO service_role/);
    assert.match(compatibility, /GRANT EXECUTE ON FUNCTION public\.complete_notification_delivery\(uuid,uuid,text,text,integer,text,text\) TO service_role/);
});

test('channel-aware claims leave work queued when its provider is not configured', () => {
    assert.match(channelMigration, /FUNCTION public\.claim_notification_delivery_batch_for_channels\(/);
    assert.match(channelMigration, /outbox\.channel = ANY\(p_channels\)/);
    assert.match(channelMigration, /REVOKE ALL ON FUNCTION public\.claim_notification_delivery_batch_for_channels\(integer, uuid, text\[\]\) FROM PUBLIC, anon, authenticated/);
    assert.match(channelMigration, /GRANT EXECUTE ON FUNCTION public\.claim_notification_delivery_batch_for_channels\(integer, uuid, text\[\]\) TO service_role/);
    assert.match(channelMigration, /FUNCTION public\.revoke_notification_push_device_for_worker\(p_subscription_id uuid\)/);
    assert.match(channelMigration, /GRANT EXECUTE ON FUNCTION public\.revoke_notification_push_device_for_worker\(uuid\) TO service_role/);
});
