'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const html = fs.readFileSync(path.join(__dirname, '../events.html'), 'utf8');

test('legacy fallback activates only when the branch-list RPC is missing', () => {
    assert.match(html, /function isMissingEventManagementRpc\(error, functionName\)/);
    assert.match(html, /referencesExpectedFunction/);
    assert.match(html, /message\.includes\(functionNameLower\)/);
    assert.match(html, /error\?\.code === 'PGRST202'/);
    assert.match(html, /error\?\.code === '42883'/);
    assert.match(
        html,
        /if \(isMissingEventManagementRpc\(error, 'list_my_event_management_branches'\)\s*&&\s*canUseLegacyPrimaryBranchEventApi\(\)\)/
    );
    assert.match(html, /eventManagementApiMode = 'legacy_primary_branch'/);
    assert.match(html, /church_id: currentUserProfile\.church_id/);
});

test('legacy fallback is restricted to an eligible primary-church administrator profile', () => {
    const start = html.indexOf('function canUseLegacyPrimaryBranchEventApi()');
    const end = html.indexOf('\n    function syncEventBannerCompatibility()', start);
    assert.ok(start >= 0 && end > start, 'expected a bounded legacy eligibility helper');
    const helper = html.slice(start, end);

    assert.match(helper, /profile\.status !== 'active'/);
    assert.match(helper, /profile\.is_blocked !== false/);
    assert.match(helper, /profile\.role === 'church_admin'/);
    assert.match(helper, /profile\.role === 'admin' && profile\.is_approved === true/);
    assert.match(helper, /!profile\?\.church_id/);
    assert.doesNotMatch(helper, /role === 'member'/);
});

test('legacy mode reuses server-secured single-branch pricing and event-creation RPCs', () => {
    assert.match(html, /eventManagementApiMode === 'legacy_primary_branch'[\s\S]*?rpc\('get_event_pricing_options'\)/);
    assert.match(html, /rpc\('create_event_with_capacity_secure', createEventArgs\)/);
    assert.match(html, /rpc\('create_event_with_capacity_for_branch_secure'/);
    assert.match(html, /rpc\('get_event_pricing_options_for_branch'/);
    assert.doesNotMatch(html, /from\(['"]events['"]\)\s*\.insert/);
});

test('legacy mode retains the secure primary-church event draft lifecycle', () => {
    for (const rpc of [
        "rpc('list_my_event_drafts_secure')",
        "rpc('save_event_draft_with_capacity_secure'",
        "rpc('delete_event_draft_secure'",
        "rpc('publish_event_draft_with_capacity_secure'"
    ]) {
        assert.ok(html.includes(rpc), 'missing compatibility call: ' + rpc);
    }
    assert.match(html, /draft\.church_id\s*\|\|\s*\(eventManagementApiMode === 'legacy_primary_branch' \? activeEventBranchId : null\)/);
});

test('legacy preview clearly disables event banners when its Storage bucket is absent', () => {
    assert.match(html, /id="event-banner-compatibility-note"/);
    assert.match(html, /input\.disabled = legacyMode/);
    assert.match(html, /Banner uploads are temporarily unavailable in this Preview/);
    assert.match(html, /if \(eventManagementApiMode === 'legacy_primary_branch'\)\s*\{\s*throw new Error\('Banner uploads are not available/);
});

test('Events inline JavaScript remains syntactically valid after compatibility changes', () => {
    const scripts = [...html.matchAll(/<script\b([^>]*)>([\s\S]*?)<\/script>/gi)]
        .filter(match => match[2].trim() && !/\bsrc\s*=/.test(match[1])
            && !/\btype\s*=\s*["']application\/(?:ld\+json|json)["']/i.test(match[1]));
    assert.ok(scripts.length > 0, 'expected executable inline Events scripts');
    for (let i = 0; i < scripts.length; i++) {
        assert.doesNotThrow(
            () => new vm.Script(scripts[i][2], { filename: 'events-legacy-compat-inline-' + i + '.js' }),
            'Events inline script ' + i + ' must parse'
        );
    }
});
