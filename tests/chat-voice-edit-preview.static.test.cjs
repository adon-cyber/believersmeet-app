const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const root = path.resolve(__dirname, '..');
const read = file => fs.readFileSync(path.join(root, file), 'utf8');

test('voice recorder stops into a local preview and uploads only after explicit Send', () => {
    const recorder = read('js/voice-message-recorder.js');
    const direct = read('chat.html');
    const group = read('group-chat.html');
    const stopStart = recorder.indexOf("recorder.addEventListener('stop'");
    const stopEnd = recorder.indexOf("}, { once: true });", stopStart);
    assert.ok(stopStart >= 0 && stopEnd > stopStart);
    const stopHandler = recorder.slice(stopStart, stopEnd);
    assert.match(stopHandler, /showPreview\(blob, audioMime, duration, previewContext\)/);
    assert.doesNotMatch(stopHandler, /onComplete|sendPending|\.upload\(/);
    assert.match(recorder, /function sendPending\(\)/);
    assert.match(recorder, /await onComplete\(/);
    assert.match(recorder, /data-voice-preview-send/);
    assert.match(recorder, /URL\.createObjectURL\(blob\)/);
    assert.match(recorder, /URL\.revokeObjectURL/);
    assert.match(recorder, /sameContext\(pendingPreview\.context, currentContext\)/);
    assert.match(direct, /id="direct-voice-preview"/);
    assert.match(group, /id="group-voice-preview"/);
    assert.match(direct, /previewContainer: document\.getElementById\('direct-voice-preview'\)/);
    assert.match(group, /previewContainer: document\.getElementById\('group-voice-preview'\)/);
    assert.match(recorder, /MAX_FILE_BYTES/);
});

test('direct and group chat expose text edit controls only for the current author', () => {
    const direct = read('chat.html');
    const group = read('group-chat.html');
    for (const source of [direct, group]) {
        assert.match(source, /BMVOICE1:/);
        assert.match(source, /BMATTACH1:/);
        assert.match(source, /edit_chat_message/);
        assert.match(source, /edited_at/);
        assert.match(source, /edit_count/);
        assert.match(source, /Save changes/);
        assert.match(source, /Edited/);
    }
    assert.match(direct, /msg\.sender_id === currentUser\?\.id && isPlainTextChatMessage\(msg\.content\)/);
    assert.match(group, /msg\.sender_id === currentUser\?\.id && isPlainGroupChatMessage\(msg\.content\)/);
    assert.match(direct, /async function saveDirectMessageEdit/);
    assert.match(group, /async function saveGroupMessageEdit/);
    assert.match(direct, /event: 'UPDATE'/);
    assert.match(group, /event: 'UPDATE'.*schema: 'public', table: 'messages'/);
    assert.match(group, /replaceGroupMessageInUI/);
    assert.doesNotMatch(direct, /10\s*minute|600000/);
    assert.doesNotMatch(group, /10\s*minute|600000/);
});

test('message edit RPC is author-only, conversation-scoped and has no age cutoff', () => {
    const sql = read('supabase/migrations/20261222150000_chat_voice_preview_message_edit.sql');
    assert.match(sql, /CREATE OR REPLACE FUNCTION public\.edit_chat_message/);
    assert.match(sql, /SECURITY DEFINER/);
    assert.match(sql, /SET search_path TO ''/);
    assert.match(sql, /v_message\.sender_id IS DISTINCT FROM v_actor_id/);
    assert.match(sql, /private\.can_access_chat_voice_direct_message/);
    assert.match(sql, /public\.can_access_group_chat/);
    assert.match(sql, /BMVOICE1:%/);
    assert.match(sql, /BMATTACH1:%/);
    assert.match(sql, /private\.chat_message_edit_audit/);
    assert.match(sql, /ENABLE ROW LEVEL SECURITY/);
    assert.match(sql, /FORCE ROW LEVEL SECURITY/);
    assert.match(sql, /REVOKE ALL ON TABLE private\.chat_message_edit_audit/);
    assert.match(sql, /GRANT EXECUTE ON FUNCTION public\.edit_chat_message\(uuid, text\)\s+TO authenticated/);
    assert.doesNotMatch(sql, /created_at\s*(?:<|>|<=|>=)\s*pg_catalog\.clock_timestamp/i);
    assert.doesNotMatch(sql, /INTERVAL\s*'10 minutes'/i);
});

test('PostgreSQL 17 runtime contract covers old edits, non-authors, media immutability and private audit', () => {
    const runtime = read('tests/chat-voice-edit-preview.runtime.sql');
    assert.match(runtime, /45 days/);
    assert.match(runtime, /Second correction to the same old message/);
    assert.match(runtime, /voice message was editable/);
    assert.match(runtime, /file attachment message was editable/);
    assert.match(runtime, /recipient edited a message authored by someone else/);
    assert.match(runtime, /unrelated member edited another user's direct message/);
    assert.match(runtime, /private audit table exposes direct API-role access/);
    assert.match(runtime, /did not widen direct client UPDATE privileges/);
});

test('chat pages load the shared voice preview CSS and recorder helper', () => {
    const direct = read('chat.html');
    const group = read('group-chat.html');
    const css = read('css/chat-messaging.css') + read('css/voice-messages.css');
    for (const source of [direct, group]) {
        assert.match(source, /js\/voice-message-recorder\.js/);
        assert.match(source, /css\/voice-messages\.css/);
        assert.match(source, /css\/chat-messaging\.css/);
    }
    assert.match(css, /bm-voice-preview-card/);
    assert.match(css, /bm-message-edit-form/);
    assert.match(css, /bm-message-edited-label/);
});

test('CI runs syntax, static and isolated PostgreSQL 17 tests', () => {
    const workflow = read('.github/workflows/chat-voice-edit-preview-postgres.yml');
    assert.match(workflow, /node --check js\/voice-message-recorder\.js/);
    assert.match(workflow, /node --test tests\/chat-voice-edit-preview\.static\.test\.cjs/);
    assert.match(workflow, /tests\/chat-voice-edit-preview\.setup\.sql/);
    assert.match(workflow, /tests\/chat-voice-edit-preview\.runtime\.sql/);
});
