const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const source = fs.readFileSync(path.join(process.cwd(), 'js/accounting-currency.js'), 'utf8');
const sandbox = { window: {} };
vm.runInNewContext(source, sandbox, { filename: 'js/accounting-currency.js' });

const currency = sandbox.window.BelieversMeetAccountingCurrency.createContext([
    { currency_code: 'USD', currency_name: 'US Dollar', minor_unit_exponent: 2, iso_item_type: 'C' },
    { currency_code: 'UGX', currency_name: 'Uganda Shilling', minor_unit_exponent: 0, iso_item_type: 'C' },
    { currency_code: 'BHD', currency_name: 'Bahraini Dinar', minor_unit_exponent: 3, iso_item_type: 'C' },
    { currency_code: 'CLF', currency_name: 'Unidad de Fomento', minor_unit_exponent: 4, iso_item_type: 'C' }
], []);

test('canonical amount parsing preserves NUMERIC(20,4) values without Number conversion', () => {
    assert.equal(currency.parseAmountText('9999999999999999.99', 'USD'), '9999999999999999.99');
    assert.equal(currency.parseAmountText('9999999999999999.9999', 'CLF'), '9999999999999999.9999');
    assert.equal(currency.parseAmountText('1234567890123.456', 'BHD'), '1234567890123.456');
    assert.equal(currency.parseAmountText('4500.0000', 'UGX'), '4500');
});

test('minor-unit conversion and round-trip arithmetic remain exact for large balances', () => {
    const units = currency.minorUnits('9999999999999999.99', 'USD');
    assert.equal(units, 999999999999999999n);
    assert.equal(currency.amountFromMinorUnits(units, 'USD'), '9999999999999999.99');
    assert.equal(currency.multiplyAmount('1234567890123456.78', 3, 'USD'), '3703703670370370.34');
    assert.equal(currency.amountFromMinorUnits(
        currency.minorUnits('12.345', 'BHD') * 4n,
        'BHD'
    ), '49.38');
});

test('amount input rejects non-zero precision beyond ISO minor units and unsupported numeric range', () => {
    assert.throws(() => currency.parseAmountText('1.001', 'USD'), /up to 2 decimal places/);
    assert.throws(() => currency.parseAmountText('1.1', 'UGX'), /whole units/);
    assert.throws(() => currency.parseAmountText('-1.00', 'USD'), /non-negative/);
    assert.throws(() => currency.parseAmountText('1e6', 'USD'), /non-negative/);
    assert.throws(() => currency.parseAmountText('10000000000000000', 'USD'), /NUMERIC\(20,4\)/);
    assert.throws(() => currency.amountFromMinorUnits(1000000000000000000n, 'USD'), /NUMERIC\(20,4\)/);
});

test('signed report amounts remain exact while non-negative input validation stays strict', () => {
    assert.equal(currency.signedMinorUnits('-1234567890123456.78', 'USD'), -123456789012345678n);
    assert.equal(currency.amountFromMinorUnits(-123456789012345678n, 'USD'), '-1234567890123456.78');
    assert.match(currency.format('-1234567890123456.78', 'USD'), /-.*1,234,567,890,123,456/);
    assert.throws(() => currency.minorUnits('-1.23', 'USD'), /valid non-negative decimal amount/);
});

test('currency formatter retains large integer and fractional digits from decimal strings', () => {
    const formatted = currency.format('1234567890123456.78', 'USD');
    assert.match(formatted, /1,234,567,890,123,456/);
    assert.match(formatted, /78/);
    assert.notEqual(currency.format('1234567890123456.78', 'USD'), currency.format(Number('1234567890123456.78'), 'USD'));
});
