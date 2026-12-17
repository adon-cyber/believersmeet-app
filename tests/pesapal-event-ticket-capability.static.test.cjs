'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const root = path.resolve(__dirname, '..');
const read = relative => fs.readFileSync(path.join(root, relative), 'utf8');

test('Paid event-ticket UI uses the no-store server capability instead of a hostname-only switch', () => {
    const html = read('events.html');
    assert.match(html, /let EVENT_TICKET_CHECKOUT_UI_ENABLED = false/);
    assert.match(html, /async function loadEventTicketCheckoutCapability\(\)/);
    assert.match(html, /fetch\('\/api\/pesapal-event-ticket-capabilities'/);
    assert.match(html, /cache: 'no-store'/);
    assert.match(html, /response\.ok && result\?\.enabled === true/);
    assert.match(html, /await loadEventTicketCheckoutCapability\(\)/);
    assert.doesNotMatch(html, /window\.location\.hostname === 'believersmeet-app-git-staging/);
});

test('Event-ticket capability is restricted to Preview and requires both release controls', () => {
    const api = read('api/pesapal-event-ticket-capabilities.js');
    assert.match(api, /process\.env\.VERCEL_ENV[\s\S]{0,80}=== 'preview'/);
    assert.match(api, /EVENT_TICKET_CHECKOUT_ENABLED === 'true'/);
    assert.match(api, /EVENT_TICKET_ACCOUNTING_READY === 'true'/);
    assert.match(api, /enabled: checkoutEnabled/);
});
