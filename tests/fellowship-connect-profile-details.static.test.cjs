'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const root = path.resolve(__dirname, '..');
const read = file => fs.readFileSync(path.join(root, file), 'utf8');

const fellowship = read('js/fellowship-connect.js');
const memberProfile = read('member-profile.html');
const chat = read('chat.html');
const migration = read('supabase/migrations/20261228193145_20261228100000_fellowship_profile_details_rpc.sql');

test('Fellowship Connect cards open the full public member profile', () => {
    assert.match(fellowship, /role="link"/);
    assert.match(fellowship, /tabindex="0"/);
    assert.match(fellowship, /openFellowshipMemberProfile/);
    assert.match(fellowship, /View full profile/);
    assert.match(fellowship, /member-profile\.html\?id=/);
});

test('Message action is exposed only for same-church or accepted connections', () => {
    assert.match(fellowship, /const canMessage = sameChurch \|\| connectionState === 'accepted'/);
    assert.match(fellowship, /openFellowshipChat/);
    assert.match(fellowship, /get_chat_contact/);
    assert.match(fellowship, /contact\.connection_status !== 'accepted'/);
    assert.match(fellowship, /event\.stopPropagation\(\)/);
});

test('Member profile uses a public-safe RPC rather than selecting another member profile row', () => {
    assert.match(memberProfile, /get_fellowship_profile_details/);
    assert.match(memberProfile, /home_cell/);
    assert.match(memberProfile, /favorite_scripture/);
    assert.match(memberProfile, /church_logo_url/);
    assert.match(memberProfile, /id="message-member-btn"/);
    assert.match(memberProfile, /state === 'accepted'/);
    assert.match(memberProfile, /get_chat_contact/);
    assert.doesNotMatch(memberProfile, /from\('profiles'\)\s*\.select\('\*'/);
});

test('Member profile inline scripts are syntactically valid', () => {
    const inlineScripts = [...memberProfile.matchAll(/<script(?:\s[^>]*)?>([\s\S]*?)<\/script>/gi)]
        .map(match => match[1])
        .filter(source => source.trim());
    assert.ok(inlineScripts.length > 0, 'expected member-profile inline JavaScript');
    inlineScripts.forEach(source => assert.doesNotThrow(() => new Function(source)));
});

test('Public profile details RPC is restricted to authenticated directory members', () => {
    assert.match(migration, /SECURITY DEFINER/);
    assert.match(migration, /SET search_path TO ''/);
    assert.match(migration, /public\.get_chat_directory\(true\)/);
    assert.match(migration, /public\.get_chat_directory\(false\)/);
    assert.match(migration, /REVOKE ALL ON FUNCTION public\.get_fellowship_profile_details\(uuid\) FROM PUBLIC, anon, authenticated/);
    assert.match(migration, /GRANT EXECUTE ON FUNCTION public\.get_fellowship_profile_details\(uuid\) TO authenticated/);
    assert.doesNotMatch(migration, /target\.(email|phone)\b/i);
});

test('Chat page continues to reject cross-church chats before an accepted connection', () => {
    assert.match(chat, /profile\.connection_status !== 'accepted'/);
    assert.match(chat, /Cross-church messaging requires an accepted connection first/);
});
