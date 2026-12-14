const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const root = path.resolve(__dirname, '..');
const read = file => fs.readFileSync(path.join(root, file), 'utf8');

const migration = read('supabase/migrations/20261213193645_repair_message_notification_triggers.sql');
const notifications = read('js/notifications.js');
const groupRoster = read('supabase/migrations/20261212145131_include_group_creators_and_leaders_in_chat_identity_roster.sql');
const directChat = read('chat.html');
const groupChat = read('group-chat.html');

test('direct-message notifications are created by a trusted, pinned-search-path trigger', () => {
    assert.match(migration, /CREATE OR REPLACE FUNCTION public\.create_notification_trigger\(\)/);
    assert.match(migration, /RETURNS trigger[\s\S]*?SECURITY DEFINER[\s\S]*?SET search_path TO ''/);
    assert.match(migration, /COALESCE\(NEW\.receiver_id, NEW\.recipient_id\)/);
    assert.match(migration, /v_recipient_id = NEW\.sender_id/);
    assert.match(migration, /p\.status = 'active'[\s\S]*?COALESCE\(p\.is_blocked, false\) = false/);
    assert.match(migration, /INSERT INTO public\.notifications\s*\([\s\S]*?user_id, title, message, is_read, type, actor_id, church_id, link/);
    assert.match(migration, /'New message'[\s\S]*?'You received a new message\.'/);
    assert.match(migration, /'\/chat\.html\?user=' \|\| NEW\.sender_id::text/);
    assert.match(migration, /CASE WHEN v_department = 'finance' THEN '&department=finance'/);
    assert.match(migration, /REVOKE ALL ON FUNCTION public\.create_notification_trigger\(\) FROM PUBLIC, anon, authenticated/);
    assert.doesNotMatch(migration, /EXCEPTION\s+WHEN\s+OTHERS/i);
    assert.match(directChat, /urlParams\.get\('user'\)/);
    assert.match(directChat, /urlParams\.get\('department'\)/);
});

test('group notifications mirror the approved group chat roster and exclude the sender', () => {
    assert.match(migration, /CREATE OR REPLACE FUNCTION public\.create_group_message_notification\(\)/);
    assert.match(migration, /RETURNS trigger[\s\S]*?SECURITY DEFINER[\s\S]*?SET search_path TO ''/);
    assert.match(migration, /FROM public\.group_members AS gm[\s\S]*?gm\.status = 'approved'/);
    assert.match(migration, /VALUES\s*\(\s*g\.created_by\s*\),\s*\(g\.leader_user_id\),\s*\(g\.group_admin_user_id\)/);
    assert.match(migration, /c\.status = 'approved'/);
    assert.match(migration, /p\.church_id = g\.church_id[\s\S]*?p\.status = 'active'[\s\S]*?COALESCE\(p\.is_blocked, false\) = false/);
    assert.match(migration, /candidates\.user_id <> NEW\.sender_id/);
    assert.match(migration, /SELECT DISTINCT[\s\S]*?recipients\.user_id/);
    assert.match(migration, /'\/group-chat\.html\?groupId=' \|\| g\.id::text/);
    assert.match(migration, /REVOKE ALL ON FUNCTION public\.create_group_message_notification\(\) FROM PUBLIC, anon, authenticated/);
    assert.match(groupRoster, /VALUES \(g\.created_by\),\(g\.leader_user_id\),\(g\.group_admin_user_id\)/);
    assert.match(groupChat, /urlParams\.get\('groupId'\)/);
});

test('browser-side notification creation is disabled and the private inbox stays owner-scoped', () => {
    const helperStart = notifications.indexOf('window.sendNotification = async function');
    const helperEnd = notifications.indexOf('function formatTimeAgo', helperStart);
    assert.ok(helperStart >= 0 && helperEnd > helperStart);
    const helper = notifications.slice(helperStart, helperEnd);
    assert.match(helper, /Direct client-side notification creation is disabled/);
    assert.doesNotMatch(helper, /\.from\(['"]notifications['"]\)/);
    assert.doesNotMatch(helper, /\.insert\(/);
    assert.match(notifications, /\.eq\('user_id', currentUser\.id\)/);
    assert.match(notifications, /table: 'notifications'[\s\S]*?filter: `user_id=eq\.\$\{currentUser\.id\}`/);
});
