'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const root = path.resolve(__dirname, '..');
const read = file => fs.readFileSync(path.join(root, file), 'utf8');

const profile = read('profile.html');
const settings = read('settings.html');
const legacyEdit = read('edit-profile.html');
const navigation = read('js/workspace-nav.js');
const fellowshipHtml = read('fellowship-connect.html');
const fellowshipJs = read('js/fellowship-connect.js');

test('Fellowship Connect is the single member discovery destination', () => {
    assert.match(navigation, /href: 'fellowship-connect\.html', label: 'Fellowship Connect'/);
    assert.match(fellowshipHtml, /id="connect-same-church"/);
    assert.match(fellowshipHtml, /id="connect-other-churches"/);
    assert.match(fellowshipHtml, /id="connect-same-church" aria-pressed="true"/);
    assert.match(fellowshipHtml, /id="connect-other-churches" aria-pressed="false"/);
    assert.match(fellowshipJs, /sameButton\.setAttribute\('aria-pressed'/);
    assert.match(fellowshipJs, /otherButton\.setAttribute\('aria-pressed'/);
    assert.match(fellowshipHtml, /id="fellowship-search"/);
    assert.match(fellowshipHtml, /id="discovery-filter-verification"/);
    assert.match(fellowshipJs, /get_chat_directory/);
    assert.doesNotMatch(fellowshipJs, /profile\.(?:home_cell|favorite_scripture|bio|role)\b/);
    assert.match(fellowshipJs, /discoveryProfiles = fellowshipScope === 'same' \? sameChurchProfiles : otherChurchProfiles/);
    assert.match(fellowshipJs, /rawConnectionState === 'rejected'/);
    assert.match(fellowshipJs, /requesterId === loggedInUser\.id \? 'rejected_sent' : 'rejected_received'/);
});

test('My Profile retains profile editing and incoming requests without a duplicate directory', () => {
    assert.match(profile, /id="profile-edit-form"/);
    assert.match(profile, /id="pending-requests-container"/);
    assert.match(profile, /respond_to_connection/);
    assert.match(profile, /href="fellowship-connect\.html"/);
    assert.doesNotMatch(profile, /id="fellowship-directory-section"|id="directory-container"|function renderDirectoryCards/);
});

test('Settings owns notification preferences and church branding, not a second member profile editor', () => {
    assert.match(settings, /id="notification-preferences-form"/);
    assert.match(settings, /id="personal-profile-shortcut"/);
    assert.match(settings, /profile-picture-settings/);
    assert.match(settings, /getElementById\('settings-form'\)\?\.classList\.add\('hidden'\)/);
    assert.match(settings, /BelieversMeetChurchProfile\.uploadChurchLogo/);
});

test('legacy Edit Profile route redirects to the canonical My Profile page', () => {
    assert.match(legacyEdit, /window\.location\.replace\('profile\.html'\)/);
    assert.doesNotMatch(navigation, /label: 'Edit Profile'/);
});
