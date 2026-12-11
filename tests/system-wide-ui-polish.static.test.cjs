const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const root = path.resolve(__dirname, '..');
const read = file => fs.readFileSync(path.join(root, file), 'utf8');

test('Shared BelieversMeet stylesheet provides a consistent control, text-area and button system', () => {
    const css = read('css/believersmeet-brand.css');

    assert.match(css, /BelieversMeet System-wide UI Finish v1\.2/);
    assert.match(css, /--bm-control-radius:\s*0\.75rem/);
    assert.match(css, /textarea/);
    assert.match(css, /min-height:\s*7\.5rem/);
    assert.match(css, /input\[type="password"\]/);
    assert.match(css, /button:not\(\[class\]\)/);
    assert.match(css, /--bm-color-primary-brand/);
    assert.match(css, /focus-visible/);
    assert.match(css, /prefers-reduced-motion/);
});

test('Control polish preserves intentional pill, icon, video-call and page-scoped controls', () => {
    const css = read('css/believersmeet-brand.css');

    assert.match(css, /not\(\[class\*="rounded-full"\]\)/);
    assert.match(css, /not\(\[class\*="absolute"\]\)/);
    assert.match(css, /not\(\[class\*="fixed"\]\)/);
    assert.match(css, /not\(\[class\*="control-btn"\]\)/);
    assert.match(css, /not\(\[style\*="border-radius"\]\)/);
});

test('Legacy Admin, Chat, public payment status and church registration load the shared design system', () => {
    for (const file of [
        'admin.html',
        'chat.html',
        'event-payment-success.html',
        'events.html',
        'register-church.html',
        'admin-bulletins.html'
    ]) {
        const html = read(file);
        if (file === 'admin-bulletins.html') {
            assert.match(html, /admin\.html\?tab=dashboard/);
        } else {
            assert.match(html, /css\/believersmeet-brand\.css\?v=20261211-ui-polish-v1/);
        }
    }
    for (const file of ['admin.html', 'chat.html']) {
        const html = read(file);
        const links = html.match(/believersmeet-brand\\.css/g) || [];
        assert.equal(links.length, 1, `${file} should load the shared stylesheet exactly once`);
    }
});

test('Shared CSS keeps existing primary brand actions aligned to BelieversMeet blue', () => {
    const css = read('css/believersmeet-brand.css');

    assert.match(css, /\.bg-blue-600,[\s\S]*?\.bg-indigo-600/);
    assert.match(css, /\.btn-primary,[\s\S]*?background-color:\s*var\(--bm-color-primary-brand\)/);
    assert.match(css, /\.bm-btn-primary/);
    assert.match(css, /\.bm-btn-secondary/);
});
