const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const html = fs.readFileSync(
    path.join(__dirname, '..', 'events.html'),
    'utf8'
);

const validatorStart = html.indexOf('function validateEventPricing(');
const formatterStart = html.indexOf('function formatEventCurrency(', validatorStart);
assert.ok(validatorStart >= 0, 'validateEventPricing() must exist');
assert.ok(formatterStart > validatorStart, 'formatEventCurrency() must follow the validator');

const validator = html.slice(validatorStart, formatterStart);

test('new event form requires an explicit Free or Paid selection', () => {
    assert.match(html, /<select id="event-pricing-type" required/);
    assert.match(html, /<option value="free">Free event<\/option>/);
    assert.match(html, /<option value="paid">Paid event<\/option>/);
});

test('ticket price input exposes the server checkout maximum', () => {
    assert.match(html, /id="event-ticket-price"[^>]*max="1000000000"/);
    assert.match(html, /priceInput\.max = '1000000000';/);
});

test('client validator rejects non-finite, zero, and over-limit Paid prices', () => {
    assert.match(validator, /!Number\.isFinite\(amount\) \|\| amount <= 0/);
    assert.match(validator, /amount > 1000000000/);
});

test('client validator enforces the supported currency precision range', () => {
    assert.match(validator, /exponent < 0 \|\| exponent > 4/);
    assert.match(validator, /fractionDigits > exponent/);
});

test('Free events are normalized to a zero ticket price', () => {
    assert.match(validator, /pricingType === 'free'\) return 0/);
});
