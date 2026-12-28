'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const root = path.resolve(__dirname, '..');
const read = file => fs.readFileSync(path.join(root, file), 'utf8');

const page = read('profile.html');
const fellowship = read('js/fellowship-connect.js');
const memberProfile = read('member-profile.html');
const migration = read('supabase/migrations/20261228194758_20261228201500_profile_visibility_privacy_controls.sql');

test('Members can choose everyone or connected-members-only profile visibility', () => {
    assert.match(page, /id="profile-privacy-settings"/);
    assert.match(page, /id="profile-privacy-form"/);
    assert.match(page, /id="profile-visibility-select"/);
    assert.match(page, /value="everyone"/);
    assert.match(page, /value="connected_only"/);
    assert.match(page, /handleProfileVisibilitySubmission/);
    assert.match(page, /profile_visibility: visibility/);
    assert.match(page, /profile_visibility/);
});

test('Profile privacy can only be changed on the signed-in member profile row', () => {
    assert.match(migration, /GRANT SELECT \(profile_visibility\), UPDATE \(profile_visibility\)/);
    assert.match(migration, /profiles_update_own_avatar/);
    assert.match(page, /\.eq\('id', loggedInUser\.id\)/);
    assert.match(page, /\.select\('id, profile_visibility'\)/);
});

test('Directory hides connected-only profiles from unconnected members at database level', () => {
    assert.match(migration, /target\.profile_visibility = 'connected_only'/);
    assert.match(migration, /conn\.status = 'accepted'/);
    assert.match(migration, /COALESCE\(target\.profile_visibility, 'everyone'\) = 'everyone'/);
    assert.match(migration, /OR target\.church_id = actor\.church_id/);
    assert.match(migration, /get_chat_directory/);
});

test('An unconnected member cannot start a new cross-church request to a private profile', () => {
    assert.match(migration, /v_recipient_visibility = 'connected_only'/);
    assert.match(migration, /existing_connection\.status IN \('pending', 'accepted'\)/);
    assert.match(migration, /This member only accepts connection requests from connected members/);
});

test('Pending requests from private members are masked but can still be accepted or declined', () => {
    assert.match(migration, /'Private member'::text/);
    assert.match(migration, /THEN NULL::uuid/);
    assert.match(migration, /connection_status/);
    assert.match(page, /acceptRequest\('\$\{sender\.connection_id\}'\)/);
    assert.match(page, /declineRequest\('\$\{sender\.connection_id\}'\)/);
});

test('Masked pending requests are not rendered as Fellowship Connect discovery cards', () => {
    assert.match(fellowship, /otherChurchProfiles = Array\.isArray\(otherResult\.data\)[\s\S]*?filter\(member => member && member\.id\)/);
});

test('Full-profile details remain behind the approved directory projection', () => {
    assert.match(memberProfile, /get_fellowship_profile_details/);
    assert.match(fellowship, /get_chat_directory/);
    assert.match(migration, /REVOKE ALL ON FUNCTION public\.get_chat_directory\(boolean\) FROM PUBLIC, anon, authenticated/);
});
