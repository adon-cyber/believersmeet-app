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

test('Profile privacy and Fellowship Connect keep member discovery on approved server projections', () => {
    const profile = read('profile.html');
    const connectPage = read('fellowship-connect.html');
    const connectScript = read('js/fellowship-connect.js');

    assert.match(profile, /id="profile-visibility-select"/);
    assert.match(profile, /profile_visibility/);
    assert.match(profile, /href="fellowship-connect\.html"/);
    assert.match(profile, /async function fetchPendingRequests/);
    assert.match(profile, /rpc\('respond_to_connection'/);
    assert.match(connectPage, /fellowship-connect-feedback/);
    assert.match(connectScript, /rpc\('get_chat_directory'/);
    assert.match(connectScript, /rpc\('request_connection'/);
    assert.match(connectScript, /Your connection request has been sent/);
    assert.doesNotMatch(connectScript, /from\('profiles'\)\.select\('\*'\)/);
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

test('Saved chat media is never deleted because a post-insert UI refresh fails', () => {
    const direct = read('chat.html');
    const group = read('group-chat.html');

    const directVoiceStart = direct.indexOf('async function sendDirectVoiceMessage(');
    const directVoiceEnd = direct.indexOf('function setupDirectVoiceRecorder(', directVoiceStart);
    assert.ok(directVoiceStart >= 0 && directVoiceEnd > directVoiceStart);
    assert.match(direct.slice(directVoiceStart, directVoiceEnd), /Direct voice message was sent, but the conversation view could not refresh/);

    const directAttachmentStart = direct.indexOf('async function sendDirectAttachment(');
    assert.ok(directAttachmentStart >= 0);
    const directAttachment = direct.slice(directAttachmentStart);
    assert.match(directAttachment, /let messageSaved = false/);
    assert.match(directAttachment, /messageSaved = true/);
    assert.match(directAttachment, /if \(!messageSaved && uploaded\?\.path\)/);
    assert.match(directAttachment, /Attachment sent\. Refresh the conversation if it does not appear/);

    const groupVoiceStart = group.indexOf('async function sendGroupVoiceMessage(');
    const groupVoiceEnd = group.indexOf('function setupGroupVoiceRecorder(', groupVoiceStart);
    assert.ok(groupVoiceStart >= 0 && groupVoiceEnd > groupVoiceStart);
    const groupVoice = group.slice(groupVoiceStart, groupVoiceEnd);
    assert.match(groupVoice, /messageSaved = true/);
    assert.match(groupVoice, /if \(!messageSaved\)/);
    assert.match(groupVoice, /Group voice message was sent, but the chat view could not update/);

    const groupAttachmentStart = group.indexOf('async function sendGroupAttachment(');
    const groupAttachmentEnd = group.indexOf('function setupGroupRealtimeSubscription(', groupAttachmentStart);
    assert.ok(groupAttachmentStart >= 0 && groupAttachmentEnd > groupAttachmentStart);
    const groupAttachment = group.slice(groupAttachmentStart, groupAttachmentEnd);
    assert.match(groupAttachment, /messageSaved = true/);
    assert.match(groupAttachment, /if \(!messageSaved && uploaded\?\.path\)/);
    assert.match(groupAttachment, /Attachment sent\. Refresh the group if it does not appear/);
});

test('Shared workspace shell loads and anchors the notification bell in its top bar', () => {
    const workspaceNav = read('js/workspace-nav.js');
    const notifications = read('js/notifications.js');

    assert.match(workspaceNav, /function ensureWorkspaceNotifications\(\)/);
    assert.ok(workspaceNav.includes('js/notifications.js?v='));
    assert.match(workspaceNav, /ensureWorkspaceNotifications\(\);/);
    assert.match(notifications, /querySelector\('\.bm-workspace-topbar-actions'\)/);
    assert.match(notifications, /workspaceNavLoaded/);
    assert.match(notifications, /workspaceAnchor && workspaceAnchor\.parentNode === targetContainer/);
    assert.match(notifications, /workspaceProfileLink && workspaceProfileLink\.parentNode === targetContainer/);
});
