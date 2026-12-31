'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const events = fs.readFileSync(path.join(__dirname, '..', 'events.html'), 'utf8');

test('member Events directory defaults to list view with search, sort and a Cards alternative', () => {
    assert.match(events, /id="event-feed-search"/);
    assert.match(events, /id="event-feed-sort"/);
    assert.match(events, /option value="soonest"/);
    assert.match(events, /option value="latest"/);
    assert.match(events, /option value="title"/);
    assert.match(events, /id="event-list-view-button"[^>]*aria-pressed="true"/);
    assert.match(events, /id="event-card-view-button"[^>]*aria-pressed="false"/);
    assert.match(events, /let eventDisplayMode = 'list'/);
    assert.match(events, /function setEventDisplayMode\(mode\)/);
});

test('member Events search covers title, description, location, category and church name', () => {
    const start = events.indexOf('function renderFilteredEvents()');
    const end = events.indexOf('function filterCategory', start);
    assert.ok(start >= 0 && end > start);
    const render = events.slice(start, end);
    for (const field of ['evt.title', 'evt.description', 'evt.location', 'evt.category', 'churchName']) {
        assert.ok(render.includes(field), 'search must include ' + field);
    }
    assert.match(render, /haystack\.includes\(searchValue\)/);
    assert.match(render, /No upcoming events match your search and filters/);
});

test('member Events sorting supports soonest, latest and title order while preserving category filters', () => {
    const start = events.indexOf('function renderFilteredEvents()');
    const end = events.indexOf('function filterCategory', start);
    const render = events.slice(start, end);
    assert.match(render, /currentCategory !== 'All'/);
    assert.match(render, /sortValue === 'title'/);
    assert.match(render, /sortValue === 'latest' \? -delta : delta/);
    assert.match(render, /\.slice\(\)\.sort/);
});

test('list view contains EAT schedule, church, venue, pricing, capacity, Finance and registration actions', () => {
    const start = events.indexOf('function renderEventListMarkup(eventsToRender)');
    const end = events.indexOf('function setEventDisplayMode', start);
    assert.ok(start >= 0 && end > start);
    const renderer = events.slice(start, end);
    for (const contract of [
        'formatKampalaEventDate(evt.event_date)',
        'formatEventTimeRange(evt)',
        'evt.church_name',
        'evt.location',
        'getEventPricingLabel(evt)',
        'evt.capacity_remaining_count',
        'buildFinanceContactUrl(evt',
        'buildEventRegistrationAction(evt)',
        'bm-event-list-table'
    ]) assert.ok(renderer.includes(contract), 'list rows must include ' + contract);
});

test('Cards view remains available and preserves existing event card rendering', () => {
    const start = events.indexOf('function renderFilteredEvents()');
    const end = events.indexOf('function filterCategory', start);
    const render = events.slice(start, end);
    assert.match(render, /eventDisplayMode === 'list'/);
    assert.match(render, /eventDisplayMode === 'list'/);
    assert.match(render, /container\.className = 'grid grid-cols-1 md:grid-cols-2 lg:grid-cols-3 gap-6'/);
    assert.match(events, /onclick="setEventDisplayMode\('cards'\)"/);
    assert.match(render, /class="event-card/);
    assert.match(render, /openEventTicketCheckout/);
    assert.match(render, /openFreeEventRegistration/);
});

test('list action handlers preserve quoted event identifiers and route through existing event actions', () => {
    const start = events.indexOf('function buildEventRegistrationAction(evt)');
    const end = events.indexOf('function renderEventListMarkup', start);
    assert.ok(start >= 0 && end > start);
    const helper = events.slice(start, end);
    assert.ok(helper.includes("const handlerId = String(evt.id).replace("));
    assert.ok(helper.includes("replace(/'/g, \"\\\\'\")"));
    assert.ok(helper.includes('onclick="toggleRsvp('));
    assert.ok(helper.includes('onclick="openFreeEventRegistration('));
    assert.ok(helper.includes('onclick="openEventTicketCheckout('));
});

test('Events inline JavaScript remains syntactically valid after list-first integration', () => {
    const scriptPattern = new RegExp(String.raw`<script\b([^>]*)>([\s\S]*?)<\/script>`, 'gi');
    const scripts = [...events.matchAll(scriptPattern)]
        .filter(match => match[2].trim() && !/\bsrc\s*=/.test(match[1])
            && !/\btype\s*=\s*["']application\/(?:ld\+json|json)["']/i.test(match[1]));
    assert.ok(scripts.length > 0);
    for (let i = 0; i < scripts.length; i++) {
        assert.doesNotThrow(
            () => new vm.Script(scripts[i][2], { filename: 'events-list-first-inline-' + i + '.js' }),
            'Events inline script ' + i + ' must parse'
        );
    }
});

test('list-first changes preserve QR scanning, EAT schedule and branch-aware secure event paths', () => {
    assert.match(events, /data-event-ticket-qr/);
    assert.match(events, /Html5QrcodeSupportedFormats\.QR_CODE/);
    assert.match(events, /Html5QrcodeSupportedFormats\.CODE_128/);
    assert.match(events, /get_visible_events_with_schedule/);
    assert.match(events, /create_event_with_schedule_for_branch_secure/);
    assert.match(events, /save_event_draft_with_schedule_for_branch_secure/);
    assert.match(events, /publish_event_draft_with_schedule_for_branch_secure/);
});
