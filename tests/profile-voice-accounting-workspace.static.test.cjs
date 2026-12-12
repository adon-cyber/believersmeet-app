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
    assert.match(html, /canRecord:\s*\(\) => Boolean\(currentUser && groupData && groupChatReady && window\.sbClient\)/);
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

test('Voice, direct-chat and group-chat JavaScript parse without syntax errors', () => {
    for (const file of [
        'js/voice-message-recorder.js',
        'chat.html',
        'group-chat.html'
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
