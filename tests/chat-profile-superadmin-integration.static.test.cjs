'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const root = path.resolve(__dirname, '..');
const read = relative => fs.readFileSync(path.join(root, relative), 'utf8');

test('Direct and group chats load private voice and file attachment controls', () => {
    const helper = read('js/voice-message-recorder.js');
    const direct = read('chat.html');
    const group = read('group-chat.html');

    assert.match(helper, /const BUCKET = 'chat-voice-messages'/);
    assert.match(helper, /const MAX_DURATION_SECONDS = 120/);
    assert.match(helper, /const MAX_FILE_BYTES = 8 \* 1024 \* 1024/);
    assert.match(helper, /const ATTACHMENT_BUCKET = 'chat-attachments'/);
    assert.match(helper, /const MAX_ATTACHMENT_BYTES = 15 \* 1024 \* 1024/);
    assert.match(direct, /js\/voice-message-recorder\.js/);
    assert.match(group, /js\/voice-message-recorder\.js/);
    assert.match(direct, /direct-attachment-input/);
    assert.match(group, /group-attachment-input/);
    assert.match(direct, /direct-voice/);
    assert.match(group, /group-voice/);
});

test('Group chat separates personal group identity from church branding', () => {
    const group = read('group-chat.html');
    const profile = read('profile.html');

    assert.match(group, /personal group-chat identity/i);
    assert.match(profile, /id="chat-identity-form"/);
    assert.match(profile, /chat-identity-name/);
    assert.match(profile, /chat-identity-photo/);
    assert.match(profile, /chat-identity-settings/);
});

test('Profile directory and connection actions use secured server RPCs', () => {
    const profile = read('profile.html');

    assert.match(profile, /get_chat_directory/);
    assert.match(profile, /async function sendConnectionRequest/);
    assert.match(profile, /rpc\('request_connection'/);
    assert.match(profile, /respond_to_connection/);
    assert.match(profile, /Request sent/);
    assert.match(profile, /Connected/);
    assert.match(profile, /Other Churches/);
});

test('Settings does not allow direct editing of church membership', () => {
    const settings = read('settings.html');

    assert.match(settings, /id="church-select"[^>]*disabled/);
    assert.match(settings, /join-code process/);
});

test('Super Admin governance panels remain in the redesigned shared workspace', () => {
    const html = read('super-admin.html');
    const js = read('js/super-admin.js');
    const feed = read('js/feed.js');

    for (const id of [
        'super-admin-billing-section',
        'super-admin-churches-section',
        'super-admin-users-section',
        'super-admin-announcements-section',
        'terms-violation-reports-section',
        'super-admin-moderation-section',
        'signup-attribution-section',
        'super-admin-audit-section'
    ]) assert.ok(html.includes('id="' + id + '"'), 'missing Super Admin panel: ' + id);

    assert.match(js, /loadPlatformAnnouncementAudit/);
    assert.match(js, /loadSuperAdminRoleAudit/);
    assert.match(js, /loadSuperAdminModerationAudit/);
    assert.match(js, /loadSignupAttributionSummary/);
    assert.match(feed, /Platform announcements are independent of church membership/);
    assert.match(feed, /isPlatformAnnouncement/);
});
