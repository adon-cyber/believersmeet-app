const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const read = relative => fs.readFileSync(path.join(__dirname, '..', relative), 'utf8');

test('administrator event workspace uses a searchable table while preserving the member event cards', () => {
    const html = read('events.html');
    assert.match(html, /id="admin-events-listing"/);
    assert.match(html, /id="admin-events-filter-form"/);
    assert.match(html, /id="admin-events-table-body"/);
    assert.match(html, /<th scope="col">Title<\/th>/);
    assert.match(html, /<th scope="col">Category<\/th>/);
    assert.match(html, /<th scope="col">When<\/th>/);
    assert.match(html, /<th scope="col">Status<\/th>/);
    assert.match(html, /<th scope="col">RSVPs<\/th>/);
    assert.match(html, /id="events-container"/);
});

test('the administrator listing uses managed events and aggregate-only registration/capacity RPCs', () => {
    const js = read('js/events-admin-listing.js');
    assert.match(js, /rpc\('get_managed_events'/);
    assert.match(js, /rpcName, \{ p_event_ids: batch \}/);
    assert.match(js, /callBatchedRpc\('get_event_registration_stats'/);
    assert.match(js, /callBatchedRpc\('get_event_capacity_status'/);
    assert.match(js, /const PAGE_SIZE = 200/);
});

test('search, status and category filters are connected to the table renderer', () => {
    const js = read('js/events-admin-listing.js');
    assert.match(js, /admin-events-search/);
    assert.match(js, /admin-events-status-filter/);
    assert.match(js, /admin-events-category-filter/);
    assert.match(js, /function filteredEvents\(\)/);
    assert.match(js, /renderAdminEventsTable\(\)/);
});

test('row actions open the existing ticket admission tools rather than an unsupported edit API', () => {
    const js = read('js/events-admin-listing.js');
    assert.match(js, /openEventAdmissionTools/);
    assert.match(js, /loadAdminEventsDropdown/);
    assert.match(js, /switchPageView\('admin'\)/);
});

test('the calendar is a working month view over authorized managed events', () => {
    const js = read('js/events-admin-listing.js');
    const html = read('events.html');
    assert.match(html, /id="admin-events-open-calendar"/);
    assert.match(html, /id="admin-event-calendar-prev"/);
    assert.match(html, /id="admin-event-calendar-next"/);
    assert.match(js, /function renderAdminEventCalendar\(\)/);
    assert.match(js, /setCalendarVisibility\(true\)/);
});

test('published status is distinct from upcoming and past date filters', () => {
    const js = read('js/events-admin-listing.js');
    assert.match(js, /bm-admin-events-status">Published/);
    assert.match(js, /state\.status === 'upcoming'/);
    assert.match(js, /state\.status === 'past'/);
});

test('inline Events JavaScript remains syntactically valid', () => {
    const html = read('events.html');
    const scripts = [...html.matchAll(/<script\b([^>]*)>([\s\S]*?)<\/script>/gi)];
    const executable = scripts.filter(match => !/\bsrc\s*=/.test(match[1]));
    assert.ok(executable.length > 0);
    for (const [index, script] of executable.entries()) {
        assert.doesNotThrow(() => new vm.Script(script[2], { filename: 'events-admin-listing-inline-' + index + '.js' }));
    }
});
