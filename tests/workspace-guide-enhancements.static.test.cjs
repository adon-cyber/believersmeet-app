'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const root = path.resolve(__dirname, '..');
const read = relative => fs.readFileSync(path.join(root, relative), 'utf8');
const guide = read('workspace-guide.html');
const guideJs = read('js/workspace-guide.js');
const developer = read('about-developer.html');
const footer = read('js/footer.js');
const terms = read('terms-of-use.html');

test('guide provides a working searchable task and help-topic interface', () => {
    assert.match(guide, /id="guide-search"/);
    assert.match(guide, /id="guide-search-status"/);
    assert.match(guide, /id="guide-faq-list"/);
    assert.match(guideJs, /addEventListener\('input', updateSearch\)/);
    assert.match(guideJs, /querySelectorAll\(':scope > article'\)/);
    assert.match(guideJs, /data-guide-help/);
    assert.match(guide, /guide-search-empty/);
});

test('quick-start checklist is account-scoped and stores only completion identifiers', () => {
    assert.match(guide, /id="guide-checklist"/);
    assert.match(guide, /id="guide-progress"/);
    assert.match(guideJs, /believersmeet:guide-checklist:v1:/);
    assert.match(guideJs, /window\.localStorage\.setItem\(storageKey, JSON\.stringify\(selected\)\)/);
    assert.match(guideJs, /profile\.html/);
    assert.match(guideJs, /settings\.html/);
    assert.match(guideJs, /system-flow\.html/);
    assert.doesNotMatch(guideJs, /localStorage\.(?:setItem|getItem)\([^\n]*(?:note_text|case_narrative|giving_amount|payment_reference)/i);
});

test('guide answers explain permission boundaries and safe pending-payment behaviour', () => {
    assert.match(guide, /Do not submit another payment while the first attempt is pending/i);
    assert.match(guide, /Follow-up notes are restricted to the currently assigned Pastor/i);
    assert.match(guide, /each workspace checks your current account status/i);
    assert.match(guide, /notification preferences/i);
});

test('developer profile publishes both approved contact numbers for calls and WhatsApp', () => {
    for (const number of ['+256 777 778 843', '+256 774 288 710']) {
        assert.ok(developer.includes(number), 'visible number missing: ' + number);
    }
    for (const link of [
        'tel:+256777778843','https://wa.me/256777778843',
        'tel:+256774288710','https://wa.me/256774288710'
    ]) assert.ok(developer.includes(link), 'developer profile link missing: ' + link);
    assert.doesNotMatch(developer, /256777778443|256751522766/);
});

test('shared footer and Terms of Use use the same developer contact numbers', () => {
    for (const link of [
        'tel:+256777778843','https://wa.me/256777778843',
        'tel:+256774288710','https://wa.me/256774288710'
    ]) {
        assert.ok(footer.includes(link), 'shared footer link missing: ' + link);
        assert.ok(terms.includes(link) || (link.startsWith('tel:') && terms.includes(link)), 'Terms contact link missing: ' + link);
    }
    assert.doesNotMatch(footer, /256777778443|256751522766/);
});

test('all public and authenticated support surfaces use both updated developer contacts', () => {
    const pages = [
        'admin.html', 'change-password.html', 'church-dashboard.html', 'counseling.html',
        'directory.html', 'documents.html', 'events.html', 'feed.html', 'forgot-password.html',
        'gallery.html', 'giving-history.html', 'giving.html', 'groups.html', 'join-church.html',
        'member-menu.html', 'prayer-wall.html', 'profile.html', 'public-profile.html',
        'reset-password.html', 'sermons.html', 'subscription-expired.html', 'super-admin.html',
        'testimonies.html', 'volunteer.html', 'member-profile.html', 'index.html', 'signup.html',
        'login.html', 'register-church.html', 'church-status.html', 'privacy-notice.html',
        'public-church.html'
    ];
    for (const page of pages) {
        const content = read(page);
        assert.match(content, /256777778843/, page + ' must publish the first updated number');
        assert.match(content, /256774288710/, page + ' must publish the second updated number');
        assert.doesNotMatch(content, /256777778443|256751522766|\+256 777 778 443|\+256 751 522 766/, page + ' contains an obsolete support number');
    }
});
