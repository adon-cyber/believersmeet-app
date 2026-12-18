'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const root = path.resolve(__dirname, '..');
const read = relative => fs.readFileSync(path.join(root, relative), 'utf8');

test('BelieversMeet AI Help Preview provides a curated local knowledge catalogue', () => {
    const context = { window: {} };
    vm.runInNewContext(read('js/believersmeet-ai-knowledge.js'), context);
    const entries = context.window.BELIEVERSMEET_HELP_CONTENT;

    assert.ok(Array.isArray(entries));
    assert.ok(entries.length >= 15);
    assert.equal(new Set(entries.map(entry => entry.id)).size, entries.length);

    for (const entry of entries) {
        assert.ok(entry.title && entry.title.trim(), `missing title for ${entry.id}`);
        assert.ok(entry.answer && entry.answer.trim(), `missing answer for ${entry.id}`);
        assert.ok(Array.isArray(entry.questions) && entry.questions.length > 0, `missing questions for ${entry.id}`);
        assert.ok(Array.isArray(entry.sources) && entry.sources.length > 0, `missing source for ${entry.id}`);
    }
});

test('all help destinations are known local product routes', () => {
    const context = { window: {} };
    vm.runInNewContext(read('js/believersmeet-ai-knowledge.js'), context);
    const entries = context.window.BELIEVERSMEET_HELP_CONTENT;
    const allowed = new Set([
        'public-church.html', 'system-flow.html', 'join-church.html', 'login.html',
        'register-church.html', 'church-status.html', 'giving.html', 'giving-history.html',
        'events.html', 'attendance.html', 'groups.html', 'chat.html', 'profile.html',
        'sermons.html', 'volunteer.html', 'accounting.html', 'admin.html',
        'privacy-notice.html'
    ]);

    for (const entry of entries) {
        for (const link of entry.links || []) {
            assert.ok(allowed.has(link.href), `unapproved destination ${link.href} in ${entry.id}`);
            assert.ok(!/^https?:/i.test(link.href), `external destination in ${entry.id}`);
        }
    }
});

test('unreleased subscriptions, benevolence and pastoral care are not presented as live', () => {
    const context = { window: {} };
    vm.runInNewContext(read('js/believersmeet-ai-knowledge.js'), context);
    const entries = context.window.BELIEVERSMEET_HELP_CONTENT;
    for (const id of [
        'subscriptions-not-yet-available',
        'benevolence-not-yet-available',
        'pastoral-care-not-yet-available'
    ]) {
        const entry = entries.find(item => item.id === id);
        assert.ok(entry, `missing ${id}`);
        assert.equal(entry.availability, 'planned');
        assert.deepEqual(Array.from(entry.links || []), []);
    }
});

test('pending donation guidance warns users not to submit duplicate payment', () => {
    const context = { window: {} };
    vm.runInNewContext(read('js/believersmeet-ai-knowledge.js'), context);
    const entry = context.window.BELIEVERSMEET_HELP_CONTENT.find(item => item.id === 'pending-giving-payment');
    assert.match(entry.answer, /Do not submit another payment/i);
    assert.match(entry.answer, /not yet been confirmed/i);
});

test('Help Preview is not connected to a model provider or private application records', () => {
    const html = read('believersmeet-ai.html');
    const search = read('js/believersmeet-ai.js');

    assert.match(html, /Generative AI is not connected yet/i);
    assert.match(html, /does not read your private church records/i);
    assert.match(html, /Do not enter passwords/i);
    assert.doesNotMatch(search, /\bfetch\s*\(|XMLHttpRequest|WebSocket|OPENAI_API_KEY|ANTHROPIC_API_KEY|SUPABASE_SERVICE_ROLE/i);
});

test('Help Preview is reachable from the shared authenticated workspace navigation', () => {
    const html = read('believersmeet-ai.html');
    const nav = read('js/workspace-nav.js');
    assert.match(html, /id="navbar"/);
    assert.match(html, /js\/auth-guard\.js/);
    assert.match(nav, /href: 'believersmeet-ai\.html', label: 'Ask BelieversMeet AI'/);
});
