const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const root = path.resolve(__dirname, '..');
const read = file => fs.readFileSync(path.join(root, file), 'utf8');

test('Profile settings saves the signed-in member through the restricted owner RPC', () => {
    const html = read('profile.html');
    const migration = read('supabase/migrations/20261212134356_profile_self_update_via_owner_rpc.sql');
    const handlerStart = html.indexOf('async function handleProfileUpdateSubmission(e)');
    const handlerEnd = html.indexOf('function showSuccessToast(', handlerStart);
    assert.ok(handlerStart >= 0 && handlerEnd > handlerStart, 'Profile save handler must exist');
    const handler = html.slice(handlerStart, handlerEnd);

    assert.match(handler, /rpc\('update_my_profile', updatePayload\)/);
    assert.match(handler, /p_full_name:/);
    assert.match(handler, /p_home_cell:/);
    assert.match(handler, /p_favorite_scripture:/);
    assert.match(handler, /p_bio:/);
    assert.match(handler, /\.from\('profiles'\)\s*\.select\(/, 'the UI may re-read its own profile');
    assert.doesNotMatch(handler, /\.from\('profiles'\)[\s\S]{0,180}\.update\(/, 'member settings must not use the restricted table UPDATE');
    assert.match(handler, /role === 'church_admin'/);

    assert.match(migration, /v_actor_id uuid := auth\.uid\(\)/);
    assert.match(migration, /v_status IS DISTINCT FROM 'active'/);
    assert.match(migration, /v_is_blocked IS TRUE/);
    assert.match(migration, /v_role = 'church_admin'/);
    assert.match(migration, /UPDATE public\.profiles AS p/);
    assert.match(migration, /home_cell = v_home_cell/);
    assert.match(migration, /favorite_scripture = v_favorite_scripture/);
    assert.match(migration, /bio = v_bio/);
    assert.doesNotMatch(migration, /SET[^;]*(role|church_id|email|avatar_url)\s*=/i);
    assert.match(migration, /REVOKE ALL ON FUNCTION public\.update_my_profile/);
    assert.match(migration, /GRANT EXECUTE ON FUNCTION public\.update_my_profile[^;]*TO authenticated/);
});

test('Voice message helper rejects unsupported MIME and unsafe paths', () => {
    const source = read('js/voice-message-recorder.js');
    const sandbox = { window: {}, Blob };
    vm.runInNewContext(source, sandbox);
    const helper = sandbox.window.BelieversMeetVoiceMessages;

    assert.ok(helper, 'voice helper should be exported');
    assert.equal(helper.bucket, 'chat-voice-messages');
    assert.equal(helper.maxDurationSeconds, 120);
    assert.equal(helper.maxFileBytes, 8 * 1024 * 1024);

    const directPath = 'direct/11111111-1111-4111-8111-111111111111/22222222-2222-4222-8222-222222222222/general/voice.webm';
    const encoded = helper.createVoiceContent(directPath, 21, 'audio/webm;codecs=opus');
    const parsed = helper.parseVoiceContent(encoded);
    assert.equal(parsed.path, directPath);
    assert.equal(parsed.duration, 21);
    assert.equal(parsed.mime, 'audio/webm');

    assert.equal(helper.parseVoiceContent(helper.createVoiceContent('groups/not-a-uuid/user/voice.webm', 10, 'audio/webm')), null);
    const unsupportedMime = helper.marker + JSON.stringify({
        version: 1, path: directPath, duration: 10, mime: 'audio/x-unknown'
    });
    assert.equal(helper.parseVoiceContent(unsupportedMime), null);
    assert.equal(helper.parseVoiceContent(helper.createVoiceContent(directPath, 121, 'audio/webm')).duration, 120);
    assert.throws(() => helper.createVoiceContent(directPath, 10, 'audio/x-unknown'), /format is not supported/);
});

test('Direct chat records only in the selected authorized conversation and uses private signed playback URLs', () => {
    const html = read('chat.html');
    const helper = read('js/voice-message-recorder.js');
    assert.match(html, /id="direct-voice-record"/);
    assert.match(html, /id="direct-voice-status"/);
    assert.match(html, /id="direct-voice-cancel"/);
    assert.match(html, /function setupDirectVoiceRecorder\(\)/);
    assert.match(html, /context\.senderId !== currentUser\.id/);
    assert.match(html, /context\.receiverId !== targetUser\.id/);
    assert.match(html, /context\.department !== activeDepartment/);
    assert.match(html, /direct\/\$\{currentUser\.id\}\/\$\{targetUser\.id\}\/\$\{activeDepartment\}/);
    assert.match(html, /directVoiceRecorder\?\.cancel\(\)/);
    assert.match(helper, /latestContext = typeof getContext === 'function' \? getContext\(\) : null/);
    assert.match(helper, /contextChanged/);
    assert.match(helper, /selected conversation changed before recording started/i);
    assert.match(html, /async function renderMessages\(messages\)/);
    assert.match(helper, /createSignedUrl\(voice\.path, 3600\)/);
    assert.doesNotMatch(helper, /getPublicUrl\(/, 'voice files must never use public URLs');
});

test('Group chat supports voice messages only after an authorized group roster is loaded', () => {
    const html = read('group-chat.html');
    assert.match(html, /id="group-voice-record"/);
    assert.match(html, /id="group-voice-cancel"/);
    assert.match(html, /groupChatReady = true/);
    assert.match(html, /canRecord:\s*\(\) => Boolean\(currentUser && groupData && groupChatReady && groupIdentityReady && window\.sbClient\)/);
    assert.match(html, /groups\/\$\{groupId\}\/\$\{currentUser\.id\}/);
    assert.match(html, /async function buildGroupMessageMarkup\(msg\)/);
    assert.match(html, /await appendMessageToUI\(data, \{ forceScroll: true \}\)/);
    assert.match(html, /groupVoiceRecorder\?\.cancel\(\)/);
});

test('Voice storage is private and enforces same-church, accepted cross-church, Finance and group access', () => {
    const initial = read('supabase/migrations/20261212134427_secure_chat_voice_message_storage.sql');
    const policyFix = read('supabase/migrations/20261212134526_fix_chat_voice_group_storage_policy_scope.sql');
    const finalPolicy = read('supabase/migrations/20261212135656_restrict_chat_voice_storage_to_connection_members.sql');
    const outerStorageScopeFix = read('supabase/migrations/20261212140517_fix_chat_voice_group_manager_storage_reference.sql');

    assert.match(initial, /'chat-voice-messages'[\s\S]*?false[\s\S]*?8388608/);
    assert.match(initial, /CREATE POLICY chat_voice_messages_upload_authorized/);
    assert.match(initial, /CREATE POLICY chat_voice_messages_read_authorized/);
    assert.match(initial, /CREATE POLICY chat_voice_messages_delete_owner/);
    assert.match(policyFix, /storage\.foldername\(storage\.objects\.name\)/);
    assert.match(finalPolicy, /private\.can_access_chat_voice_direct_message/);
    assert.match(finalPolicy, /connection\.status = 'accepted'/);
    assert.match(finalPolicy, /public\.can_access_finance_message/);
    assert.match(finalPolicy, /public\.can_access_event_finance_message/);
    assert.match(finalPolicy, /public\.is_approved_group_member/);
    assert.match(finalPolicy, /public\.can_manage_church_content/);
    assert.match(outerStorageScopeFix, /storage\.foldername\(storage\.objects\.name\)/);
    assert.doesNotMatch(outerStorageScopeFix, /storage\.foldername\(g\.name\)/);
    assert.match(outerStorageScopeFix, /g\.id = \(storage\.foldername\(storage\.objects\.name\)\)\[2\]::uuid/);
    assert.match(finalPolicy, /GRANT EXECUTE ON FUNCTION private\.can_access_chat_voice_direct_message[^;]*TO authenticated/);
});

test('Budgeting uses the shared white accounting surfaces, form controls and responsive table styling', () => {
    const html = read('accounting.html');
    const script = read('js/accounting-budgets.js');
    const css = read('css/accounting-workspace-ui.css');

    assert.match(html, /id="budget-workspace" class="bm-card bm-budget-workspace/);
    assert.match(html, /accounting-workspace-ui\.css\?v=20261212-accounting-ui-v4/);
    assert.match(script, /id="budget-create-form"/);
    assert.match(script, /id="budget-select"/);
    assert.match(script, /data-action="save-allocation"/);
    assert.match(script, /Budget vs actual/);
    assert.match(css, /#budget-workspace\.bm-budget-workspace/);
    assert.match(css, /#budget-workspace input/);
    assert.match(css, /#budget-workspace table/);
    assert.match(css, /#budget-workspace tbody tr:hover td/);
    assert.match(css, /@media \(max-width: 767px\)/);
});

test('Same-church members are automatically connected while cross-church messaging requires acceptance', () => {
    const sql = read('supabase/migrations/20261212141308_same_church_auto_connection_and_cross_church_message_gate.sql');
    assert.match(sql, /target\.church_id = actor\.church_id THEN 'accepted'/);
    assert.match(sql, /THEN NULL::uuid/);
    assert.match(sql, /'same_church', true/);
    assert.match(sql, /IF v_actor_church_id = v_recipient_church_id THEN/);
    assert.match(sql, /OR EXISTS \([\s\S]*?accepted_connection\.status = 'accepted'/);
    assert.match(sql, /NOT EXISTS \([\s\S]*?public\.blocks/);
    assert.match(sql, /REVOKE ALL ON FUNCTION public\.request_connection\(uuid\) FROM PUBLIC, anon, authenticated/);
    assert.match(sql, /GRANT EXECUTE ON FUNCTION public\.request_connection\(uuid\) TO authenticated/);
    assert.match(sql, /COMMENT ON FUNCTION public\.get_chat_directory/);
});

test('Chat attachment metadata validates paths, filenames, size and MIME type and uses private signed URLs', async () => {
    const source = read('js/voice-message-recorder.js');
    const sandbox = { window: {}, Blob };
    vm.runInNewContext(source, sandbox);
    const helper = sandbox.window.BelieversMeetChatMedia;

    assert.ok(helper, 'shared chat media helper should be exported');
    assert.equal(helper.attachmentBucket, 'chat-attachments');
    assert.equal(helper.maxAttachmentBytes, 15 * 1024 * 1024);
    assert.ok(helper.allowedAttachmentMimeTypes.includes('application/pdf'));
    assert.ok(helper.allowedAttachmentMimeTypes.includes('image/png'));

    const directPath = 'direct/11111111-1111-4111-8111-111111111111/22222222-2222-4222-8222-222222222222/general/report.pdf';
    const groupPath = 'groups/33333333-3333-4333-8333-333333333333/11111111-1111-4111-8111-111111111111/image.png';
    const encoded = helper.createAttachmentContent(directPath, 'Quarterly report.pdf', 2048, 'application/pdf');
    const parsed = helper.parseAttachmentContent(encoded);
    assert.deepEqual(JSON.parse(JSON.stringify(parsed)), {
        path: directPath,
        filename: 'Quarterly report.pdf',
        size: 2048,
        mime: 'application/pdf'
    });
    assert.equal(helper.parseAttachmentContent(helper.createAttachmentContent(groupPath, 'image.png', 128, 'image/png')).path, groupPath);
    assert.equal(helper.parseAttachmentContent(helper.attachmentMarker + JSON.stringify({
        version: 1, path: 'direct/not-a-uuid/22222222-2222-4222-8222-222222222222/general/file.pdf',
        filename: 'file.pdf', size: 200, mime: 'application/pdf'
    })), null);
    assert.equal(helper.parseAttachmentContent(helper.attachmentMarker + JSON.stringify({
        version: 1, path: directPath, filename: 'file.pdf', size: 200, mime: 'application/x-unknown'
    })), null);
    assert.throws(() => helper.createAttachmentContent(directPath, '../secrets.pdf', 200, 'application/pdf'), /filename is invalid/);
    assert.throws(() => helper.createAttachmentContent(directPath, 'report.pdf', 200, 'application/x-unknown'), /not supported/);
    assert.throws(() => helper.createAttachmentContent(directPath, 'report.pdf', helper.maxAttachmentBytes + 1, 'application/pdf'), /15 MB/);

    let requestedBucket = '';
    let requestedPath = '';
    let requestedExpiry = 0;
    const client = {
        storage: {
            from(bucket) {
                requestedBucket = bucket;
                return {
                    async createSignedUrl(path, expiresIn) {
                        requestedPath = path;
                        requestedExpiry = expiresIn;
                        return { data: { signedUrl: 'https://storage.example/signed-file?token=temporary' }, error: null };
                    }
                };
            }
        }
    };
    const rendered = await helper.renderMessageContent(client, encoded);
    assert.equal(requestedBucket, 'chat-attachments');
    assert.equal(requestedPath, directPath);
    assert.equal(requestedExpiry, 3600);
    assert.match(rendered, /Quarterly report\.pdf/);
    assert.match(rendered, /storage\.example\/signed-file/);
    assert.doesNotMatch(rendered, /getPublicUrl/);
});

test('Direct and group chats attach files only to their selected authorized conversations', () => {
    const direct = read('chat.html');
    const group = read('group-chat.html');
    const helper = read('js/voice-message-recorder.js');
    const storage = read('supabase/migrations/20261212141326_secure_private_chat_file_attachments.sql');

    assert.match(direct, /id="direct-attachment-input"/);
    assert.match(direct, /id="direct-attachment-button"/);
    assert.match(direct, /async function sendDirectAttachment\(file, context\)/);
    assert.match(direct, /context\.senderId !== currentUser\.id/);
    assert.match(direct, /context\.receiverId !== targetUser\.id/);
    assert.match(direct, /context\.department !== activeDepartment/);
    assert.match(direct, /helper\.removeAttachment\(window\.sbClient, uploaded\.path\)/);

    assert.match(group, /id="group-attachment-input"/);
    assert.match(group, /id="group-attachment-button"/);
    assert.match(group, /async function sendGroupAttachment\(file, context\)/);
    assert.match(group, /context\.senderId !== currentUser\.id/);
    assert.match(group, /context\.groupId !== groupId/);
    assert.match(group, /helper\.removeAttachment\(window\.sbClient, uploaded\.path\)/);

    assert.match(helper, /createSignedUrl\(attachment\.path, 3600\)/);
    assert.match(helper, /ATTACHMENT_BUCKET = 'chat-attachments'/);
    assert.match(storage, /'chat-attachments'[\s\S]*?false[\s\S]*?15728640/);
    assert.match(storage, /CREATE POLICY chat_attachments_upload_authorized/);
    assert.match(storage, /CREATE POLICY chat_attachments_read_authorized/);
    assert.match(storage, /private\.can_access_chat_voice_direct_message/);
    assert.match(storage, /public\.is_approved_group_member/);
    assert.match(storage, /public\.can_manage_church_content/);
    assert.match(storage, /storage\.foldername\(storage\.objects\.name\)/);
});

test('Messaging UI has a consistent responsive composer, bubbles and attachment cards', () => {
    const direct = read('chat.html');
    const group = read('group-chat.html');
    const css = read('css/chat-messaging.css');
    assert.match(direct, /css\/chat-messaging\.css\?v=20261212-chat-v3/);
    assert.match(group, /css\/chat-messaging\.css\?v=20261212-chat-v3/);
    assert.match(direct, /bm-chat-composer-row/);
    assert.match(group, /bm-chat-composer-row/);
    assert.match(direct, /bm-chat-message-bubble--own/);
    assert.match(group, /bm-chat-message-bubble--other/);
    assert.match(css, /\.bm-chat-composer/);
    assert.match(css, /\.bm-chat-attachment-file/);
    assert.match(css, /\.bm-chat-message-bubble--own/);
    assert.match(css, /\.bm-chat-message-bubble--other/);
    assert.match(css, /@media \(max-width: 767px\)/);
});

test('Group-chat identity separates Church Admin personal identity from church branding and includes group creators', () => {
    const profile = read('profile.html');
    const group = read('group-chat.html');
    const baseMigration = read('supabase/migrations/20261212143812_private_chat_identity_and_message_replies.sql');
    const photoFix = read('supabase/migrations/20261212144455_fix_private_chat_identity_photo_validation_and_read_scope.sql');
    const rosterFix = read('supabase/migrations/20261212145131_include_group_creators_and_leaders_in_chat_identity_roster.sql');

    assert.match(group, /rpc\('get_group_member_roster_v2'/);
    assert.match(group, /from\('chat-identity-photos'\)/);
    assert.match(group, /createSignedUrl\(member\.chat_avatar_path, 3600\)/);
    assert.match(group, /member\.role/);
    assert.match(group, /bm-chat-person-avatar/);
    assert.match(group, /function refreshGroupIdentityGate\(\)/);
    assert.match(group, /groupIdentityReady/);
    assert.match(group, /let groupIdentityReady = false;/, 'composer starts locked until the authorized roster has loaded');
    assert.match(group, /id="message-input"[^>]*disabled/);
    assert.match(group, /id="send-btn"[^>]*disabled/);
    assert.match(group, /const canCompose = groupChatReady && groupIdentityReady/);
    assert.match(group, /if \(!groupChatReady\)/, 'text send handler must not run before group authorization completes');
    assert.match(group, /message-input/);
    assert.match(group, /profile\.html#chat-identity-settings/);
    assert.match(group, /sendGroupAttachment/);
    assert.match(group, /sendGroupVoiceMessage/);

    assert.match(profile, /id="chat-identity-form"/);
    assert.match(profile, /rpc\('get_my_chat_identity'\)/);
    assert.match(profile, /rpc\('update_my_chat_identity'/);
    assert.match(profile, /does not change your public profile, church name, church logo or event passes/i);
    assert.match(profile, /Required for your first personal chat identity/);

    assert.match(baseMigration, /CREATE TABLE IF NOT EXISTS private\.chat_identities/);
    assert.match(baseMigration, /'chat-identity-photos'[\s\S]*?false[\s\S]*?2097152/);
    assert.match(baseMigration, /p\.role='church_admin'[\s\S]*?ci\.display_name/);
    assert.match(baseMigration, /reply_to_message_id uuid/);
    assert.match(baseMigration, /messages_validate_reply_scope/);
    assert.match(photoFix, /chat-identity-\[A-Za-z0-9-\]\+\[\.\]\(jpg\|png\|webp\)/);
    assert.match(photoFix, /owner_membership|owner_profile/);
    assert.match(rosterFix, /VALUES \(g\.created_by\),\(g\.leader_user_id\),\(g\.group_admin_user_id\)/);
    assert.match(rosterFix, /owner_profile\.id IN \(g\.created_by,g\.leader_user_id,g\.group_admin_user_id\)/);
});

test('Message replies are rendered and persisted for text, voice and file messages in the same conversation', () => {
    const direct = read('chat.html');
    const group = read('group-chat.html');
    const css = read('css/chat-messaging.css');
    const replyBase = read('supabase/migrations/20261212143812_private_chat_identity_and_message_replies.sql');
    const replyFix = read('supabase/migrations/20261212145206_allow_reversed_direct_conversation_reply_scope.sql');

    assert.match(direct, /id="direct-reply-preview"/);
    assert.match(direct, /function setDirectReplyTarget\(messageId\)/);
    assert.match(direct, /reply_to_message_id: directReplyTarget\?\.id \|\| null/);
    assert.ok(direct.includes('const replyIds = [...new Set'));
    assert.match(direct, /replyToMessageId: directReplyTarget\?\.id \|\| null/);
    assert.match(direct, /reply_to_message_id: context\.replyToMessageId \|\| null/);

    assert.match(group, /id="group-reply-preview"/);
    assert.match(group, /function setGroupReplyTarget\(messageId\)/);
    assert.match(group, /reply_to_message_id: groupReplyTarget\?\.id \|\| null/);
    assert.match(group, /reply_to_message_id: context\.replyToMessageId \|\| null/);
    assert.ok(group.includes('async function hydrateGroupReplies(messages = [])'));
    assert.match(group, /reply_html|replyHtml/);
    assert.match(css, /\.bm-chat-reply-preview/);
    assert.match(css, /\.bm-chat-inline-reply/);
    assert.match(css, /\.bm-chat-reply-button/);

    assert.match(replyBase, /FOREIGN KEY\(reply_to_message_id\) REFERENCES public\.messages\(id\)/);
    assert.match(replyBase, /v_parent\.group_id IS DISTINCT FROM NEW\.group_id/);
    assert.match(replyFix, /v_parent\.sender_id=NEW\.receiver_id/);
    assert.match(replyFix, /COALESCE\(v_parent\.department,'general'\)/);
    assert.doesNotMatch(replyFix, /COALESCE\(v_parent\.recipient_id,v_parent\.receiver_id\)/);
});

test('Super Admin can manage platform announcements with an audit reason and read role history', () => {
    const html = read('super-admin.html');
    const nav = read('js/workspace-nav.js');
    const script = read('js/super-admin.js');
    const migration = read('supabase/migrations/20261212144638_secure_super_admin_announcement_management_and_audit.sql');
    const audienceFix = read('supabase/migrations/20261212144936_reject_null_super_admin_announcement_audiences.sql');
    const moderationAudit = read('supabase/migrations/20261212145841_add_super_admin_moderation_audit_history_reader.sql');
    const feed = read('js/feed.js');

    assert.match(html, /Feed → Official Announcements & Church Bulletins/);
    assert.match(html, /id="platform-announcements-tbody"/);
    assert.match(html, /id="super-admin-role-audit-tbody"/);
    assert.match(html, /id="platform-announcement-audit-tbody"/);
    assert.match(html, /id="super-admin-moderation-audit-tbody"/);
    assert.match(html, /id="broadcast-announcement-id"/);
    assert.match(html, /id="broadcast-pinned"/);
    assert.ok(html.includes('href="#super-admin-audit-section"'));
    assert.ok(nav.includes("label: 'Super Admin'"));

    assert.match(script, /rpc\('super_admin_create_platform_announcement'/);
    assert.match(script, /rpc\('super_admin_update_platform_announcement'/);
    assert.match(script, /rpc\('super_admin_expire_platform_announcement'/);
    assert.match(script, /rpc\('super_admin_delete_platform_announcement'/);
    assert.match(script, /rpc\('super_admin_list_platform_announcements'/);
    assert.match(script, /rpc\('super_admin_list_platform_announcement_audit'/);
    assert.match(script, /rpc\('super_admin_list_role_audit_log'/);
    assert.match(script, /function loadPlatformAnnouncements\(\)/);
    assert.match(script, /function loadSuperAdminRoleAudit\(\)/);
    assert.match(script, /function loadPlatformAnnouncementAudit\(\)/);
    assert.match(script, /function loadSuperAdminModerationAudit\(\)/);
    assert.match(script, /rpc\(\s*['"]super_admin_list_moderation_audit_log['"]/);
    assert.doesNotMatch(script, /from\('announcements'\)\s*\.insert\(/,
        'new broadcasts must use the Super Admin-only audited RPC');
    assert.match(script, /Account deletion is temporarily disabled/);

    assert.match(migration, /CREATE TABLE IF NOT EXISTS private\.platform_announcement_audit_log/);
    assert.match(migration, /ALTER TABLE private\.platform_announcement_audit_log ENABLE ROW LEVEL SECURITY/);
    assert.match(migration, /church_id IS NULL/);
    assert.match(migration, /public\.is_super_admin\(\)/);
    assert.match(migration, /before_data/);
    assert.match(migration, /after_data/);
    assert.match(migration, /p_reason/);
    assert.match(audienceFix, /p_target_type IS NULL OR p_target_type NOT IN/);
    assert.match(moderationAudit, /public\.is_super_admin\(\)/);
    assert.match(moderationAudit, /FROM private\.moderation_audit_log/);
    assert.match(moderationAudit, /REVOKE ALL ON FUNCTION public\.super_admin_list_moderation_audit_log/);
    assert.match(moderationAudit, /GRANT EXECUTE ON FUNCTION public\.super_admin_list_moderation_audit_log[^;]*TO authenticated/);

    assert.match(feed, /async function loadAnnouncements\(\)/);
    assert.match(feed, /from\('announcements'\)/);
    assert.match(feed, /starts_at/);
    assert.match(feed, /expires_at/);
    assert.match(feed, /church_id/);
    assert.match(feed, /const churchQuery = currentUserProfile\.church_id/);
    assert.match(feed, /Promise\.resolve\(\{ data: \[\], error: null \}\)/);
    assert.match(feed, /const platformQuery = window\.sbClient\.from\('announcements'\)/);
    assert.match(feed, /churchQuery = currentUserProfile\.church_id/);
    const announcementLoaderStart = feed.indexOf('async function loadAnnouncements()');
    const announcementLoaderEnd = feed.indexOf('async function fetchAndRenderWallTimeline()', announcementLoaderStart);
    assert.ok(announcementLoaderStart >= 0 && announcementLoaderEnd > announcementLoaderStart);
    const announcementLoader = feed.slice(announcementLoaderStart, announcementLoaderEnd);
    assert.doesNotMatch(announcementLoader, /!currentUserProfile\s*\|\|\s*!currentUserProfile\.church_id/,
        'platform recipients without a church assignment must not be excluded by the Feed loader');
});

test('Voice, direct-chat and group-chat JavaScript parse without syntax errors', () => {
    for (const file of [
        'js/voice-message-recorder.js',
        'profile.html',
        'chat.html',
        'group-chat.html',
        'js/feed.js',
        'js/super-admin.js'
    ]) {
        const content = read(file);
        const scripts = file.endsWith('.html')
            ? [...content.matchAll(/<script>([\s\S]*?)<\/script>/g)].map(match => match[1])
            : [content];
        assert.ok(scripts.length > 0, file + ' should contain executable JavaScript');
        scripts.forEach((script, index) => {
            assert.doesNotThrow(() => new vm.Script(script), file + ' script #' + index + ' must parse');
        });
    }
});


test('Group chat renders exactly one sender avatar on the correct side of each message', () => {
    const group = read('group-chat.html');
    const start = group.indexOf('async function buildGroupMessageMarkup(msg)');
    const end = group.indexOf('async function appendMessageToUI(', start);
    assert.ok(start >= 0 && end > start, 'group message renderer must exist');
    const renderer = group.slice(start, end);

    assert.equal(
        (renderer.match(/\$\{isMe \? '' : avatar\}/g) || []).length,
        1,
        'other members must have one avatar on the left'
    );
    assert.equal(
        (renderer.match(/\$\{isMe \? avatar : ''\}/g) || []).length,
        1,
        'the current member must have one avatar on the right'
    );
    assert.match(renderer, /sender\.role === 'church_admin'/);
});


test('Super Admin workspace uses clear platform-administrator wording', () => {
    const html = read('super-admin.html');
    const script = read('js/super-admin.js');
    assert.match(html, /Super Admin Control Center/);
    assert.doesNotMatch(html, /Developer Control Center/);
    assert.match(script, /Initializing Super Admin Control Center/);
    assert.doesNotMatch(script, /Initializing Developer Control Center/);
});

test('Direct inbox message history is independent from reply self-join metadata', () => {
    const direct = read('chat.html');
    const start = direct.indexOf('async function fetchMessages()');
    const end = direct.indexOf('function getDirectReplySummary', start);
    assert.ok(start >= 0 && end > start, 'direct-message loader must exist');
    const loader = direct.slice(start, end);

    assert.match(loader, /\.select\('\*'\)/);
    assert.doesNotMatch(loader, /reply_to_message:messages!messages_reply_to_message_id_fkey/);
    assert.match(loader, /const replyIds = \[\.\.\.new Set/);
    assert.match(loader, /\.in\('id', replyIds\)/);
    assert.match(loader, /await renderMessages\(conversationMessages\)/);
    assert.match(loader, /onclick="fetchMessages\(\)"/);

    assert.match(direct, /renderer = window\.BelieversMeetChatMedia\?\.renderMessageContent/);
    assert.match(direct, /Voice message preview unavailable/);
});

test('Group message pagination loads core messages before resolving reply previews separately', () => {
    const group = read('group-chat.html');
    assert.match(group, /\.select\('id, group_id, sender_id, content, created_at, reply_to_message_id'\)/);
    assert.doesNotMatch(group, /reply_to_message:messages!messages_reply_to_message_id_fkey/);
    assert.match(group, /async function hydrateGroupReplies\(messages = \[\]\)/);
    assert.match(group, /await hydrateGroupReplies\(unique\)/);
    assert.match(group, /\.in\('id', replyIds\)/);
});


test('Private chat voice storage policies have the schema and helper grants required by authenticated users', () => {
    const schemaGrant = read('supabase/migrations/20261213173039_grant_authenticated_private_schema_usage_for_chat_storage.sql');
    const groupHelperGrant = read('supabase/migrations/20261213173151_grant_authenticated_execute_group_membership_storage_helper.sql');

    assert.match(schemaGrant, /REVOKE USAGE ON SCHEMA private FROM PUBLIC, anon/);
    assert.match(schemaGrant, /GRANT USAGE ON SCHEMA private TO authenticated/);
    assert.match(schemaGrant, /This grants no table privileges/);

    assert.match(groupHelperGrant, /REVOKE ALL ON FUNCTION private\.can_manage_group_membership\(uuid\) FROM PUBLIC, anon/);
    assert.match(groupHelperGrant, /GRANT EXECUTE ON FUNCTION private\.can_manage_group_membership\(uuid\) TO authenticated/);
});

test('Direct and group chat message text stays naturally left-aligned and collapses accidental repeated spaces', () => {
    const messagingCss = read('css/chat-messaging.css');
    const group = read('group-chat.html');

    assert.match(messagingCss, /\.bm-chat-message-bubble\s*\{[\s\S]*?text-align:\s*left/);
    assert.match(messagingCss, /\.bm-message-text\s*\{[\s\S]*?white-space:\s*normal/);
    assert.match(messagingCss, /text-align-last:\s*auto/);
    assert.match(group, /#messages-list \.group-message-bubble\s*\{\s*white-space:\s*normal/);
    assert.doesNotMatch(group, /#messages-list \.group-message-bubble\s*\{[^}]*white-space:\s*pre-wrap/);
    const voiceRenderer = read('js/voice-message-recorder.js');
    assert.ok(voiceRenderer.includes(String.raw`.replace(/\r?\n/g, '<br>')`));
});
