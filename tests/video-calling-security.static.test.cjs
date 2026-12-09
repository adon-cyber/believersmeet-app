'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const read = (relative) => fs.readFileSync(path.join(process.cwd(), relative), 'utf8');

const directPage = read('video-call.html');
const directFunction = read('supabase/functions/agora-token/index.ts');
const groupChat = read('group-chat.html');
const groupPage = read('group-video-call.html');
const groupClient = read('js/group-video-call.js');
const groupFunction = read('supabase/functions/group-agora-token/index.ts');
const adminAccessMigration = read('supabase/migrations/20261201100000_group_video_call_church_admin_access.sql');
const realtimeMigration = read('supabase/migrations/20261202100000_group_video_call_realtime_features.sql');
const notifications = read('js/notifications.js');

test('one-to-one calls request credentials by invitation ID, never a browser-selected channel or UID', () => {
  assert.match(directPage, /body:\s*\{\s*invitationId\s*\}/);
  assert.match(directPage, /data\.invitationId\s*!==\s*invitationId/);
  assert.doesNotMatch(directPage, /channelName:\s*options\.channel/);
  assert.doesNotMatch(directPage, /const currentUserId = Math\.floor\(Math\.random/);
});

test('one-to-one token issuance verifies invitation participation, acceptance, account eligibility and blocks', () => {
  assert.match(directFunction, /const invitationId\s*=\s*\(requestBody as Record<string, unknown>\)\.invitationId/);
  assert.match(directFunction, /invitation\.status\s*!==\s*["']accepted["']/);
  assert.match(directFunction, /isParticipant/);
  assert.match(directFunction, /video_call_invitations/);
  assert.match(directFunction, /callerBlock/);
  assert.match(directFunction, /recipientBlock/);
  assert.match(directFunction, /remainingCallSeconds/);
  assert.match(directFunction, /TOKEN_LIFETIME_SECONDS\s*=\s*60\s*\*\s*5/);
  assert.match(directFunction, /Cache-Control/);
  assert.match(directFunction, /no-store/);
});

test('one-to-one token endpoint authenticates the caller and rejects the old browser-selected token payload', () => {
  assert.match(directFunction, /Authorization/);
  assert.match(directFunction, /adminClient\.auth\.getUser\(callerToken\)/);
  assert.match(directFunction, /getAllowedOrigin/);
  assert.match(directFunction, /typeof invitationId !== "string"/);
  assert.doesNotMatch(directFunction, /requestBody as Record<string, unknown>\)\.channelName/);
});

test('group chat checks shared group-call authorization before exposing start and join actions', () => {
  assert.match(groupChat, /can_access_group_video_call/);
  assert.match(groupChat, /create_group_video_call/);
  assert.match(groupChat, /group_video_call_sessions/);
  assert.match(groupChat, /Only approved group members and authorized Church Admins/);
});

test('group call uses a private session-scoped Realtime channel and scoped camera/screen tokens', () => {
  assert.match(groupClient, /group-call:\$\{sessionId\}/);
  assert.match(groupClient, /private:\s*true/);
  assert.match(groupClient, /getCallAuthorization\('screen',\s*newShareId\)/);
  assert.match(groupClient, /getCallAuthorization\('camera'\)/);
  assert.match(groupPage, /js\/group-video-call\.js/);
});

test('group token function validates the real user JWT and rechecks database authorization', () => {
  assert.match(groupFunction, /adminClient\.auth\.getUser\(accessToken\)/);
  assert.match(groupFunction, /userClient\.rpc\("can_access_group_video_call"/);
  assert.match(groupFunction, /freshAccessResult\.data !== true/);
  assert.match(groupFunction, /mediaRole !== "camera" && mediaRole !== "screen"/);
  assert.match(groupFunction, /screenShareId/);
  assert.match(groupFunction, /AGORA_APP_CERTIFICATE/);
});

test('group-call database functions grant only authenticated access and lock down search_path', () => {
  assert.match(adminAccessMigration, /CREATE OR REPLACE FUNCTION public\.can_access_group_video_call/);
  assert.match(adminAccessMigration, /CREATE OR REPLACE FUNCTION public\.create_group_video_call/);
  assert.match(adminAccessMigration, /SET search_path TO ''/);
  assert.match(adminAccessMigration, /REVOKE ALL ON FUNCTION public\.create_group_video_call\(uuid\)[\s\S]*?FROM PUBLIC, anon, authenticated, service_role/);
  assert.match(adminAccessMigration, /GRANT EXECUTE ON FUNCTION public\.create_group_video_call\(uuid\)[\s\S]*?TO authenticated/);
});

test('group-call Realtime policies restrict presence and broadcast to authorized active sessions', () => {
  assert.match(realtimeMigration, /group_video_call_realtime_receive/);
  assert.match(realtimeMigration, /group_video_call_realtime_send/);
  assert.match(realtimeMigration, /realtime\.topic\(\)/);
  assert.match(realtimeMigration, /s\.status = 'active'/);
  assert.match(realtimeMigration, /public\.can_access_group_video_call\(s\.group_id\)/);
});

test('incoming one-to-one invitation listener remains available', () => {
  assert.match(notifications, /video_call_invitations/);
  assert.match(notifications, /respond_to_video_call_invitation/);
  assert.match(notifications, /bm-incoming-call-overlay/);
});

test('one-to-one call page shares the group meeting visual system and responsive layout', () => {
  const oneToOneCss = read('css/video-call.css');

  assert.match(directPage, /css\/video-call\.css/);
  assert.match(directPage, /class="meeting-page"/);
  assert.match(directPage, /class="meeting-layout"/);
  assert.match(directPage, /class="video-grid"/);
  assert.match(directPage, /id="remote-player"/);
  assert.match(directPage, /id="local-player"/);
  assert.match(directPage, /id="call-status"[^>]*aria-live="polite"/);
  assert.match(directPage, /id="btn-mic"/);
  assert.match(directPage, /id="btn-cam"/);
  assert.match(directPage, /id="btn-leave"/);
  assert.match(groupPage, /class="meeting-page"/);

  for (const sharedClass of [
    'meeting-topbar',
    'meeting-brand',
    'meeting-heading',
    'meeting-meta',
    'meeting-pill',
    'meeting-layout',
    'video-grid',
    'video-tile',
    'tile-player',
    'tile-placeholder',
    'tile-overlay',
    'tile-nameplate',
    'meeting-card',
    'meeting-card-head',
    'participants-list',
    'participant-row',
    'control-dock',
    'control-btn',
    'meeting-footnote'
  ]) {
    assert.match(oneToOneCss, new RegExp('\\\\.' + sharedClass + '(?:[\\\\s:{.,#]|$)'), sharedClass);
  }

  assert.match(oneToOneCss, /--meeting-panel:#?111c2e|--meeting-panel:\\s*#111c2e/);
  assert.match(oneToOneCss, /@media\\s*\\(max-width:\\s*820px\\)/);
  assert.match(oneToOneCss, /@media\\s*\\(max-width:\\s*560px\\)/);
});
