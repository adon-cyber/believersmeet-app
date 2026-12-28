'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const root = path.resolve(__dirname, '..');
const read = file => fs.readFileSync(path.join(root, file), 'utf8');

test('BelieversMeet AI launcher uses an avatar and supports pointer dragging', () => {
    const js = read('js/believersmeet-ai-global.js');
    const css = read('css/believersmeet-ai-global.css');
    assert.match(js, /fa-user-astronaut/);
    assert.match(js, /pointerdown/);
    assert.match(js, /pointermove/);
    assert.match(js, /pointerup/);
    assert.match(js, /saveLauncherPosition\(user\.id/);
    assert.match(js, /readLauncherPosition\(user\.id/);
    assert.match(css, /touch-action:none/);
});

test('BelieversMeet AI is not a workspace sidebar destination', () => {
    const nav = read('js/workspace-nav.js');
    assert.doesNotMatch(nav, /href:\s*['"]believersmeet-ai\.html['"][^\n]*Ask BelieversMeet AI/);
});

test('local guide search ranks all reviewed topics and displays direct guide links', () => {
    const js = read('js/believersmeet-ai-global.js');
    const knowledge = read('js/believersmeet-ai-knowledge.js');
    assert.match(js, /function rankLocalHelp\(question\)/);
    assert.match(js, /function appendLocalHelpResults\(thread, question\)/);
    assert.match(js, /appendLocalHelpResults\(thread, cleanQuestion\)/);
    assert.match(js, /normalizeHelpText/);
    assert.match(knowledge, /coupon expiry/);
    assert.match(knowledge, /coupon expiration/);
    assert.match(knowledge, /single use coupon/);
});

test('assistant transcript storage is isolated by verified user and cleared on account change', () => {
    const js = read('js/believersmeet-ai-global.js');
    assert.match(js, /historyStorageKey\(userId\)/);
    assert.match(js, /historyStorageKey\(user\.id\)/);
    assert.match(js, /clearLegacyHistory\(\)/);
    assert.match(js, /onAuthStateChange/);
    assert.match(js, /activeRequestController\?\.abort\(\)/);
    assert.match(js, /saveHistory\(history, historyKey\)/);
});


test('guide indexing retries failed guide pages instead of permanently marking a partial index ready', () => {
    const js = read('js/believersmeet-ai-global.js');
    assert.match(js, /BM_GUIDE_INDEX_PROMISE/);
    assert.match(js, /completedRoutes === routes\.length/);
    assert.match(js, /allow a later retry for this route/);
    assert.match(js, /additions\.length >= 180/);
});

test('guide links include the curated product routes while remaining same-origin allowlisted', () => {
    const js = read('js/believersmeet-ai-global.js');
    for (const route of ['register-church.html','church-status.html','attendance.html','chat.html','subscriptions.html','visitors.html','prayer-wall.html']) {
        assert.ok(js.includes(route), 'missing safe guide route: ' + route);
    }
    assert.match(js, /function safeRoute\(value\)/);
    assert.match(js, /SAFE_ROUTES\.has\(route\)/);
});

test('event help explains time zone, start/end schedule, next-midnight expiry and single redemption', () => {
    const knowledge = read('js/believersmeet-ai-knowledge.js');
    assert.match(knowledge, /date, start time and end time in Kampala time/);
    assert.match(knowledge, /00:00 \(midnight\) Africa\/Kampala/);
    assert.match(knowledge, /not the event start or end hour/);
    assert.match(knowledge, /Once a coupon is redeemed at check-in, it cannot be used again/);
});
