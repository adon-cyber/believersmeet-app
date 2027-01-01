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

test('Every active application page loads the current shared BelieversMeet design system exactly once', () => {
    const activePages = [
        'about-developer.html', 'accounting-team.html', 'accounting.html', 'activate-trial.html',
        'admin.html', 'change-password.html', 'chat.html', 'church-dashboard.html',
        'church-status.html', 'counseling.html', 'directory.html', 'documents.html',
        'branch-collaborations.html', 'governance-audit.html', 'organization-affiliations.html',
        'organization-governance.html', 'organization-intelligence.html',
        'event-payment-success.html', 'events.html', 'feed.html',
        'fellowship-connect.html', 'gallery.html', 'giving-history.html', 'giving.html',
        'group-chat.html', 'group-video-call.html', 'groups.html', 'index.html',
        'join-church.html', 'leadership-inbox.html', 'leadership-routing.html', 'login.html',
        'member-menu.html', 'member-profile.html', 'payment-success.html', 'prayer-wall.html',
        'privacy-notice.html', 'profile.html', 'programmes.html', 'public-church.html',
        'public-profile.html', 'register-church.html', 'reset-password.html', 'sermons.html',
        'settings.html', 'signup.html', 'subscription-expired.html', 'super-admin.html',
        'system-flow.html', 'terms-of-use.html', 'testimonies.html', 'video-call.html',
        'volunteer.html'
    ];

    for (const file of activePages) {
        const html = read(file);
        const links = html.match(/believersmeet-brand\.css/g) || [];
        assert.equal(links.length, 1, `${file} should load the shared stylesheet exactly once`);
        assert.ok(
            html.includes('css/believersmeet-brand.css?v=20261211-ui-polish-v1') ||
            html.includes('css/believersmeet-brand.css?v=20261211-church-owned-brand-v2'),
            `${file} must use a current shared-brand cache key`
        );
    }

    // These legacy routes intentionally redirect into the Admin Console.
    for (const file of ['admin-bulletins.html', 'admin-counseling.html', 'admin-events.html']) {
        assert.match(read(file), /admin\.html\?tab=/);
    }
});

test('Shared CSS keeps existing primary brand actions aligned to BelieversMeet blue', () => {
    const css = read('css/believersmeet-brand.css');

    assert.match(css, /\.bg-blue-600,[\s\S]*?\.bg-indigo-600/);
    assert.match(css, /\.btn-primary,[\s\S]*?background-color:\s*var\(--bm-color-primary-brand\)/);
    assert.match(css, /\.bm-btn-primary/);
    assert.match(css, /\.bm-btn-secondary/);
});

test('Legacy edit-profile route redirects to Profile without loading a duplicate application shell', () => {
    const html = read('edit-profile.html');
    assert.match(html, /http-equiv="refresh" content="0;url=profile\.html"/);
    assert.match(html, /window\.location\.replace\('profile\.html'\)/);
    assert.match(html, /Your profile has moved/);
    assert.doesNotMatch(html, /css\/believersmeet-brand\.css/);
});
test('OTP-first password recovery preserves its dedicated auth design and secure email-code-password flow', () => {
    const html = read('forgot-password.html');
    assert.match(html, /href="css\/style\.css"/);
    assert.match(html, /id="email-form"/);
    assert.match(html, /id="otp-form"/);
    assert.match(html, /id="password-form"/);
    assert.match(html, /id="resend-code-button"/);
    assert.match(html, /authClient\.auth\.resetPasswordForEmail\(email\)/);
    assert.match(html, /authClient\.auth\.verifyOtp\([\s\S]*?type:\s*'recovery'/);
    assert.match(html, /authClient\.auth\.updateUser\(\{\s*password\s*\}\)/);
});
