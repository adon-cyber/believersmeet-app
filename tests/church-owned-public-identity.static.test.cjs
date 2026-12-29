const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const read = file => fs.readFileSync(path.join(__dirname, '..', file), 'utf8');

test('database forces Church Admin public profile name and avatar to the linked church identity', () => {
    const migration = read('supabase/migrations/20261211130000_church_owned_public_profile_identity.sql');

    assert.match(migration, /CREATE OR REPLACE FUNCTION public\.enforce_church_owned_profile_identity/);
    assert.match(migration, /NEW\.role = 'church_admin'/);
    assert.match(migration, /NEW\.full_name := v_church_name/);
    assert.match(migration, /NEW\.display_name := v_church_name/);
    assert.match(migration, /NEW\.avatar_url := NULLIF\(v_church_logo, ''\)/);
    assert.match(migration, /BEFORE INSERT OR UPDATE OF church_id, role, full_name, display_name, avatar_url/);
    assert.match(migration, /CREATE OR REPLACE FUNCTION public\.sync_church_owned_profile_identity/);
    assert.match(migration, /AFTER UPDATE OF name, logo_url, applicant_user_id/);
    assert.match(migration, /UPDATE auth\.users AS u/);
    assert.match(migration, /'full_name', NEW\.name/);
    assert.match(migration, /'display_name', NEW\.name/);
    assert.match(migration, /UPDATE public\.profiles AS p/);
});

test('only an active Church Admin of an approved church can change the church logo', () => {
    const migration = read('supabase/migrations/20261211130000_church_owned_public_profile_identity.sql');
    const start = migration.indexOf('CREATE OR REPLACE FUNCTION public.update_my_church_logo');
    const end = migration.indexOf('$function$;', start);
    assert.ok(start >= 0 && end > start);
    const rpc = migration.slice(start, end);

    assert.ok(rpc.includes("v_role IS DISTINCT FROM 'church_admin'"));
    assert.ok(rpc.includes("v_profile_status IS DISTINCT FROM 'active'"));
    assert.match(rpc, /v_is_blocked IS TRUE/);
    assert.ok(rpc.includes("v_church_status IS DISTINCT FROM 'approved'"));
    assert.ok(rpc.includes("v_logo_url !~* '^https://'"));
    assert.match(rpc, /UPDATE public\.churches[\s\S]*?SET logo_url = v_logo_url/);
    assert.match(migration, /GRANT EXECUTE ON FUNCTION public\.update_my_church_logo\(text\)\s*TO authenticated/);
});

test('Church registration creates a church-named account and never requests an administrator personal name', () => {
    const page = read('register-church.html');
    assert.doesNotMatch(page, /pastor-name|adminName|Church Admin Full Name/);
    assert.match(page, /full_name: church\.name/);
    assert.match(page, /display_name: church\.name/);
    assert.match(page, /account_identity_type: 'church'/);
    assert.match(page, /admin-church-name-preview/);
    assert.ok(page.includes("The church name and church logo—not an administrator's personal name or photo—will identify this account"));
});


test('Church registration identity preview keeps its church name readable on the light card in dark mode', () => {
    const page = read('register-church.html');

    assert.match(page, /bm-registration-church-identity rounded-xl border border-blue-200 bg-blue-50/);
    assert.match(page, /\.bm-registration-church-identity #admin-church-name-preview\s*\{\s*color:\s*#0f172a\s*!important;/);
});

test('Settings preserves church-owned identity and legacy Edit Profile redirects to unified Profile', () => {
    const settings = read('settings.html');
    assert.match(settings, /nameInput\.readOnly = isChurchAdmin/);
    assert.match(settings, /Church Profile Name/);
    assert.match(settings, /uploadChurchLogo\(file\)/);
    assert.match(settings, /Official Church Logo/);
    assert.match(settings, /profile-bio-field/);
    assert.match(settings, /profile-picture-heading/);

    const legacyEdit = read('edit-profile.html');
    assert.match(legacyEdit, /http-equiv="refresh" content="0;url=profile\.html"/);
    assert.match(legacyEdit, /window\.location\.replace\('profile\.html'\)/);
});
test('My Profile workspace uses the church-owned identity and church logo upload flow', () => {
    const page = read('profile.html');
    assert.match(page, /loggedInUserProfile\?\.role === 'church_admin'/);
    assert.match(page, /nameInput\.readOnly = isChurchAdmin/);
    assert.match(page, /Church Profile Name/);
    assert.match(page, /uploadChurchLogo\(file\)/);
    assert.match(page, /Official church logo/);
    assert.match(page, /profile-cell-field/);
    assert.match(page, /profile-scripture-field/);
    assert.match(page, /profile-bio-field/);
});

test('shared church branding updates workspace logos and workspace church name with a monogram fallback', () => {
    const branding = read('js/church-branding.js');
    const navigation = read('js/workspace-nav.js');
    const css = read('css/believersmeet-brand.css');

    assert.match(branding, /img\.bm-platform-logo/);
    assert.match(branding, /img\.bm-site-footer__logo/);
    assert.match(branding, /data-bm-church-name/);
    assert.match(branding, /church\.logo_url/);
    assert.match(branding, /initialsFor\(linkedChurchName\)/);
    assert.match(navigation, /data-bm-church-name/);
    assert.match(css, /\.bm-church-logo-fallback/);
});

test('event coupon passes use the event church logo and church name, not the BelieversMeet logo', () => {
    const page = read('events.html');
    assert.match(page, /async function enrichCouponChurchBranding/);
    assert.match(page, /\.from\('church_directory'\)/);
    assert.match(page, /\.select\('id, name, logo_url'\)/);
    assert.match(page, /church_logo_url/);

    const start = page.indexOf('function buildVerifiedAdmissionPassMarkup(options = {})');
    const end = page.indexOf('function printEventCoupon(index)', start);
    assert.ok(start >= 0 && end > start);
    const builder = page.slice(start, end);
    assert.match(builder, /safeCouponLogoUrl\(evt\.church_logo_url/);
    assert.match(builder, /churchMark/);
    assert.match(builder, /churchName/);
    assert.match(builder, /OFFICIAL CHURCH EVENT/);
    assert.doesNotMatch(builder, /images\/BELIEVERS\.LOGO\.png|<strong>BelieversMeet<\/strong>/);
});

test('modified inline registration, profile and settings JavaScript parses', () => {
    for (const file of ['register-church.html', 'profile.html', 'settings.html', 'edit-profile.html', 'events.html', 'giving-history.html', 'admin.html']) {
        const html = read(file);
        const scripts = [...html.matchAll(/<script\b(?![^>]*\bsrc=)[^>]*>([\s\S]*?)<\/script>/gi)];
        assert.ok(scripts.length > 0, file + ' should contain inline scripts');

        scripts.forEach((match, index) => {
            if (!match[1].trim()) return;
            assert.doesNotThrow(
                () => new vm.Script(match[1], { filename: file + '-inline-' + (index + 1) + '.js' }),
                file + ' inline script ' + (index + 1) + ' should parse'
            );
        });
    }
});

test('Admin Finance receipt uses the transaction receiving church name and logo', () => {
    const admin = read('admin.html');
    const start = admin.indexOf('async function loadFinanceTransactions()');
    const end = admin.indexOf('function formatReceiptAmount', start);
    const loader = admin.slice(start, end);
    assert.ok(loader.includes(".select('id, name, logo_url')"));
    assert.ok(loader.includes('receiving_church_logo_url'));
    assert.ok(loader.includes('receiving_church_name: receivingChurch.name'));

    const receipt = admin.slice(admin.indexOf('function populateAndShowReceipt(tx)'), admin.indexOf('function closeGivingReceipt()'));
    assert.ok(receipt.includes("setReceiptValue('receipt-brand-name', mappedChurchName"));
    assert.ok(receipt.includes("document.getElementById('receipt-church-logo')"));
    assert.ok(receipt.includes('tx.receiving_church_logo_url'));
    assert.ok(receipt.includes('receipt-brand-fallback'));
    assert.ok(!receipt.includes('images/BELIEVERS.LOGO.png'));
});

test('Giving History receipt uses the destination church logo from church_directory', () => {
    const history = read('giving-history.html');
    const start = history.indexOf('async function loadHistory()');
    const end = history.indexOf('async function checkPaymentStatus(', start);
    const loader = history.slice(start, end);
    assert.ok(loader.includes(".select('id, name, logo_url')"));
    assert.ok(loader.includes('state.receivingChurchLogosById[churchId]'));

    const receiptStart = history.indexOf('function openGivingReceipt');
    const receiptEnd = history.indexOf('function closeGivingReceipt', receiptStart);
    const receipt = history.slice(receiptStart, receiptEnd);
    assert.ok(receipt.includes('receivingChurchLogo'));
    assert.ok(receipt.includes("byId('giving-receipt-church-logo')"));
    assert.ok(receipt.includes("byId('giving-receipt-brand-name')"));
    assert.ok(receipt.includes('giving-receipt-brand-fallback'));
    assert.ok(!receipt.includes('images/BELIEVERS.LOGO.png'));
});
