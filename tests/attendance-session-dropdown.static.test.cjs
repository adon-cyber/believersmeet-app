'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const root = path.resolve(__dirname, '..');
const read = relative => fs.readFileSync(path.join(root, relative), 'utf8');
const page = read('attendance.html');
const client = read('js/attendance.js');

test('Upcoming and Recent Sessions are separate collapsed native dropdowns', () => {
    assert.match(client, /dropdown\('upcoming', 'Upcoming Sessions', upcoming/);
    assert.match(client, /dropdown\('recent', 'Recent Sessions', recent/);
    assert.match(client, /sessionDropdownState = \{ upcoming: false, recent: false \}/);
    assert.match(client, /<details id="attendance-/);
    assert.match(client, /<summary aria-label=/);
    assert.match(page, /Choose a dropdown to browse upcoming or recent sessions/);
});

test('session dropdowns preserve the selected open/closed state when sessions refresh', () => {
    assert.match(client, /function captureSessionDropdownState\(\)/);
    assert.match(client, /sessionDropdownState\.upcoming = upcoming\.open/);
    assert.match(client, /sessionDropdownState\.recent = recent\.open/);
    assert.match(client, /captureSessionDropdownState\(\);\s*container\.innerHTML = '<div class="bm-attendance-empty"/);
    assert.match(client, /upcomingDetails\?\.addEventListener\('toggle'/);
    assert.match(client, /recentDetails\?\.addEventListener\('toggle'/);
});

test('Upcoming is chronological and Recent is newest-first', () => {
    assert.match(client, /upcoming\.sort\(\(a, b\) => new Date\(a\.starts_at\)\.getTime\(\) - new Date\(b\.starts_at\)\.getTime\(\)\)/);
    assert.match(client, /recent\.sort\(\(a, b\) => new Date\(b\.starts_at\)\.getTime\(\) - new Date\(a\.starts_at\)\.getTime\(\)\)/);
});

test('selecting a session opens the matching dropdown and preserves session actions', () => {
    assert.match(client, /sessionDropdownState\[Number\.isFinite\(startsAt\) && startsAt >= Date\.now\(\) \? 'upcoming' : 'recent'\] = true/);
    assert.match(client, /data-select-session=/);
    assert.match(client, /data-set-session-status=/);
    assert.match(client, /async function handleSessionListClick\(event\)/);
    assert.match(client, /await loadSessionRoster\(selectButton\.dataset\.selectSession\)/);
    assert.match(client, /Open/);
    assert.match(client, /Close/);
});
