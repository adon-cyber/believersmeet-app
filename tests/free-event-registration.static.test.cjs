'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const read = file => fs.readFileSync(path.join(process.cwd(), file), 'utf8');

test('Events inline scripts parse after adding Free registration confirmation', () => {
  const html = read('events.html');
  const scripts = [...html.matchAll(/<script\b(?![^>]*\bsrc=)[^>]*>([\s\S]*?)<\/script>/gi)];
  assert.ok(scripts.length > 0);
  for (const [index, match] of scripts.entries()) {
    if (match[1].trim()) {
      assert.doesNotThrow(() => new vm.Script(match[1], { filename: 'events-inline-' + (index + 1) + '.js' }));
    }
  }
});

test('only explicitly Free unregistered events open the confirmation dialog', () => {
  const html = read('events.html');
  assert.match(html, /pricingType === 'free'/);
  assert.ok(html.includes('function buildEventRegistrationAction(evt)'));
  assert.ok(html.includes('openFreeEventRegistration'));
  assert.match(html, /if \(registered && pricingType === 'free'\)/);
  assert.match(html, /else if \(pricingType === 'paid'\)/);
  assert.match(html, /Only events explicitly marked Free can use free registration/);
});

test('confirmation modal displays the event and submits through the existing server registration RPC', () => {
  const html = read('events.html');
  assert.match(html, /id="free-registration-modal"/);
  assert.match(html, /id="free-registration-event-title"/);
  assert.match(html, /id="free-registration-event-date"/);
  assert.match(html, /id="free-registration-event-location"/);
  assert.match(html, /window\.confirmFreeEventRegistration/);
  assert.match(html, /await toggleRsvp\(String\(selectedFreeRegistrationEvent\.id\)\)/);
  assert.match(html, /window\.sbClient\.rpc\('register_for_event'/);
  assert.match(html, /if \(success\) window\.closeFreeEventRegistration\(\)/);
});

test('failed Free registration keeps the confirmation open and unlocks the confirm button', () => {
  const html = read('events.html');
  const start = html.indexOf('window.confirmFreeEventRegistration = async function()');
  const end = html.indexOf('function closeEventTicketCheckout()', start);
  assert.ok(start >= 0 && end > start);
  const handler = html.slice(start, end);
  assert.match(handler, /if \(success\) window\.closeFreeEventRegistration\(\)/);
  assert.match(handler, /Registration was not completed/);
  assert.match(handler, /button\.disabled = false/);
});
