'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const root = path.resolve(__dirname, '..');
const read = relative => fs.readFileSync(path.join(root, relative), 'utf8');

test('group chat message query matches the deployed edited-message schema', () => {
    const groupChat = read('group-chat.html');
    assert.match(groupChat, /select\('id, group_id, sender_id, content, created_at, edited_at, reply_to_message_id'\)/);
    assert.match(groupChat, /msg\.edited_at/);
    assert.match(groupChat, /edit_my_message/);
});

test('message editing migration adds metadata and a hardened author-only RPC', () => {
    const migration = read('supabase/migrations/20261223072952_20261223170000_group_chat_message_editing.sql');
    assert.match(migration, /ADD COLUMN IF NOT EXISTS edited_at timestamptz/i);
    assert.match(migration, /CREATE OR REPLACE FUNCTION public\.edit_my_message\(\s*p_message_id uuid,\s*p_new_content text/s);
    assert.match(migration, /SECURITY DEFINER\s+SET search_path TO ''/);
    assert.match(migration, /FOR UPDATE/);
    assert.match(migration, /sender_id IS DISTINCT FROM v_actor_id/);
    assert.match(migration, /p\.status='active'/);
    assert.match(migration, /COALESCE\(p\.is_blocked,false\)=false/);
    assert.match(migration, /is_approved_group_member\(v_message\.group_id\)/);
    assert.match(migration, /can_manage_church_content\(g\.church_id\)/);
    assert.match(migration, /can_access_direct_message\(/);
    assert.match(migration, /department,'general'\)<>\s*'general'/);
    assert.match(migration, /BMVOICE1:/);
    assert.match(migration, /BMATTACH1:/);
    assert.match(migration, /edited_at=pg_catalog\.clock_timestamp\(\)/);
    assert.match(migration, /REVOKE ALL ON FUNCTION public\.edit_my_message\(uuid,text\) FROM PUBLIC, anon, authenticated/);
    assert.match(migration, /GRANT EXECUTE ON FUNCTION public\.edit_my_message\(uuid,text\) TO authenticated/);
});

test('stored media payloads cannot be changed through a forged edit RPC call', () => {
    const migration = read('supabase/migrations/20261223073327_20261223173000_prevent_editing_chat_media.sql');
    assert.match(migration, /left\(v_new_content,pg_catalog\.char_length\('BMVOICE1:'\)\)/);
    assert.match(migration, /left\(v_new_content,pg_catalog\.char_length\('BMATTACH1:'\)\)/);
    assert.match(migration, /left\(v_message\.content,pg_catalog\.char_length\('BMVOICE1:'\)\)/);
    assert.match(migration, /left\(v_message\.content,pg_catalog\.char_length\('BMATTACH1:'\)\)/);
});

test('group chat has a useful retry state, responsive member summary and conversational empty state', () => {
    const html = read('group-chat.html');
    const styles = read('css/chat-messaging.css');
    assert.match(html, /id="group-member-count"/);
    assert.match(html, /id="group-avatar-stack"/);
    assert.match(html, /bm-group-chat-empty-state/);
    assert.match(html, /bm-group-chat-load-error/);
    assert.match(html, /onclick="fetchGroupMessages\(\)"/);
    assert.match(html, /renderGroupChatHeaderSummary/);
    assert.match(styles, /\.bm-chat-group-page \.bm-group-chat-empty-state/);
    assert.match(styles, /\.bm-chat-group-page \.bm-group-chat-load-error/);
});

test('small group cards keep the existing membership and group chat destinations', () => {
    const groups = read('groups.html');
    assert.match(groups, /group-chat\.html\?groupId=\$\{group\.id\}/);
    assert.match(groups, /joinGroup\('\$\{group\.id\}'\)/);
    assert.match(groups, /openEditGroupModal\('\$\{group\.id\}'\)/);
    assert.match(groups, /bm-group-card-heading/);
});
