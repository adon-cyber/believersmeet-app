'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const root = path.resolve(__dirname, '..');
const read = relative => fs.readFileSync(path.join(root, relative), 'utf8');
const interFont = 'https://fonts.googleapis.com/css2?family=Inter:wght@300;400;500;600;700&display=swap';

const workspacePages = [
    'pastoral-care.html',
    'pastoral-care-admin.html',
    'leadership-inbox.html',
    'leadership-routing.html'
];

test('Pastoral Care and Leadership pages load the shared Inter webfont', () => {
    for (const page of workspacePages) {
        const html = read(page);
        assert.ok(html.includes(interFont), page + ' must load the same Inter weights used by the shared workspace');
        assert.ok(html.includes('https://fonts.googleapis.com'), page + ' must preconnect to Google Fonts');
        assert.ok(html.includes('https://fonts.gstatic.com'), page + ' must preconnect to the font asset host');
        assert.match(html, /css\/believersmeet-brand\.css/, page + ' must retain the shared BelieversMeet brand typography');
    }
});

test('the shared brand stylesheet applies Inter to every page and its controls', () => {
    const brand = read('css/believersmeet-brand.css');
    assert.match(brand, /--bm-font-family:\s*"Inter",\s*ui-sans-serif,\s*system-ui/);
    assert.match(brand, /html,\s*body\s*\{\s*font-family:\s*var\(--bm-font-family\)/);
    assert.match(brand, /button,\s*input,\s*select,\s*textarea\s*\{\s*font-family:\s*inherit/);
});

test('public church and How It Works pages remain typography references', () => {
    for (const page of ['public-church.html', 'system-flow.html', 'sermons.html']) {
        const html = read(page);
        assert.ok(html.includes(interFont), page + ' must keep loading the Inter family');
        assert.match(html, /css\/believersmeet-brand\.css/);
    }
});
