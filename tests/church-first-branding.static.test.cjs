const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const read = file => fs.readFileSync(path.join(__dirname, '..', file), 'utf8');

test('Church registration asks for no personal administrator name and uses the church brand for account metadata', () => {
    const html = read('register-church.html');
    assert.doesNotMatch(html, /pastor-name|adminName/);
    assert.match(html, /Church Logo URL or Upload/);
    assert.match(html, /church name and logo become the public profile identity/i);
    assert.match(html, /data: \{ full_name: church\.name, display_name: church\.name \}/);
    assert.match(html, /Church Admin Account Email Address/);
    assert.match(html, /pastor-phone/);
    assert.match(html, /validateAdministrator\(\)/);
});

test('approval and church branding migration synchronizes applicant and Church Admin profiles to church name/logo', () => {
    const sql = read('supabase/migrations/20261211120000_church_first_admin_identity_and_branding.sql');
    assert.match(sql, /CREATE OR REPLACE FUNCTION public\.approve_church_application/);
    assert.match(sql, /full_name = v_church_name/);
    assert.match(sql, /avatar_url = v_church_logo_url/);
    assert.match(sql, /display_name = \$1/);
    assert.match(sql, /CREATE OR REPLACE FUNCTION public\.sync_church_admin_public_identity/);
    assert.match(sql, /p\.id = NEW\.applicant_user_id/);
    assert.match(sql, /p\.id = c\.applicant_user_id/);
    assert.match(sql, /CREATE TRIGGER trg_sync_church_admin_public_identity/);
    assert.match(sql, /CREATE OR REPLACE FUNCTION public\.update_church_branding/);
    assert.match(sql, /public\.can_manage_church_content\(p_church_id\)/);
    assert.match(sql, /GRANT EXECUTE ON FUNCTION public\.update_church_branding\(uuid, text\)[\s\S]*TO authenticated/);
    assert.match(sql, /REVOKE ALL ON FUNCTION public\.update_church_branding\(uuid, text\)[\s\S]*FROM PUBLIC, anon, authenticated, service_role/);
});

test('shared church branding applies the current church identity and offers a permission-checked logo uploader', () => {
    const branding = read('js/church-branding.js');
    assert.match(branding, /img\.bm-platform-logo/);
    assert.match(branding, /img\.bm-site-footer__logo/);
    assert.match(branding, /\.bm-workspace-brand-label/);
    assert.match(branding, /\.bm-site-footer__brand-name/);
    assert.match(branding, /\.from\('profiles'\)[\s\S]*?\.select\('church_id'\)/);
    assert.match(branding, /\.from\('churches'\)[\s\S]*?\.select\('name, logo_url'\)/);
    assert.match(branding, /async function uploadLogo/);
    assert.match(branding, /\.rpc\('update_church_branding'/);
    assert.match(branding, /MAX_LOGO_BYTES = 2 \* 1024 \* 1024/);
});

test('workspace navigation uses church name and logo rather than Church Admin personal profile fields', () => {
    const nav = read('js/workspace-nav.js');
    assert.match(nav, /const isChurchAdmin = profile\?\.role === 'church_admin'/);
    assert.match(nav, /churches\?\.name/);
    assert.match(nav, /churches\?\.logo_url/);
    assert.match(nav, /data-bm-church-logo/);
    assert.match(nav, /data-bm-church-name/);
    assert.match(nav, /churches:church_id\(name, logo_url\)/);
});

test('Church Admin profile settings present a church identity panel and protect the profile name', () => {
    const profile = read('profile.html');
    assert.match(profile, /id="church-admin-profile-branding"/);
    assert.match(profile, /id="church-admin-logo-upload"/);
    assert.match(profile, /updateChurchAdminLogo\(\)/);
    assert.match(profile, /profile-edit-form'\)\.classList\.add\('hidden'\)/);
    assert.match(profile, /member-profile-photo-section.*classList\.add\('hidden'\)/);
    assert.match(profile, /if \(loggedInUserProfile\?\.role !== 'church_admin'\)/);
    assert.match(profile, /churches:church_id\(name, logo_url, description\)/);
});

test('legacy Settings page provides church-logo settings and prevents Church Admin full-name edits', () => {
    const settings = read('settings.html');
    assert.match(settings, /id="settings-church-branding"/);
    assert.match(settings, /uploadChurchLogoFromSettings\(\)/);
    assert.match(settings, /currentSettingsProfile\?\.role !== 'church_admin'/);
    assert.match(settings, /churches:church_id\(name, logo_url\)/);
    assert.match(settings, /settings-personal-photo-section/);
});

test('legacy Edit Profile route redirects Church Admin accounts to the church-first Profile workspace', () => {
    const edit = read('edit-profile.html');
    assert.ok(edit.includes("select('full_name, bio, avatar_url, church_id, role')"));
    assert.match(edit, /profile\?\.role === 'church_admin'/);
    assert.match(edit, /window\.location\.replace\('profile\.html'\)/);
});

test('member and public profile pages show the church logo/name for Church Admin profiles', () => {
    const member = read('member-profile.html');
    const publicProfile = read('public-profile.html');

    assert.match(member, /churches!profiles_church_id_fkey\(name, id, logo_url, description\)/);
    assert.match(member, /const isChurchAdmin = data\.role === 'church_admin'/);
    assert.match(member, /data\.churches\?\.logo_url/);
    assert.match(member, /Official Church Account · Church Admin/);

    assert.match(publicProfile, /churches:church_id\(name, logo_url, description\)/);
    assert.match(publicProfile, /const isChurchAdmin = data\.role === 'church_admin'/);
    assert.match(publicProfile, /Official Church Account/);
    assert.match(publicProfile, /data\.churches\?\.logo_url/);
});

test('free event coupon pass uses the hosting church identity, never the attendee church or platform logo', () => {
    const events = read('events.html');
    const start = events.indexOf('async function renderCouponCards(regList)');
    const end = events.indexOf('function escapeHtml(value)', start);
    assert.ok(start >= 0 && end > start);
    const renderer = events.slice(start, end);

    assert.match(renderer, /from\('events'\)\.select\('id,church_id'\)/);
    assert.match(renderer, /from\('church_directory'\)\.select\('id,name,logo_url'\)/);
    assert.match(renderer, /resolvedChurchLogoUrl/);
    assert.match(renderer, /resolvedChurchName/);
    assert.match(renderer, /bm-ticket-church-logo-fallback/);
    assert.match(renderer, /Official Church Event Admission/);
    assert.doesNotMatch(renderer, /images\/BELIEVERS\.LOGO\.png/);
});

test('paid event ticket cards use the hosting church logo and name too', () => {
    const events = read('events.html');
    const start = events.indexOf('async function loadUserPaidTickets()');
    const end = events.indexOf('async function searchCoupon()', start);
    assert.ok(start >= 0 && end > start);
    const loader = events.slice(start, end);

    assert.match(loader, /church_id/);
    assert.match(loader, /from\('church_directory'\)/);
    assert.match(loader, /churchLogoUrl/);
    assert.match(loader, /churchName/);
    assert.match(loader, /Official Church Event Admission|churchIdentity/);
});

test('Events inline JavaScript still parses after church logo integration', () => {
    const html = read('events.html');
    const scripts = [...html.matchAll(/<script\b(?![^>]*\bsrc=)[^>]*>([\s\S]*?)<\/script>/gi)];
    assert.ok(scripts.length > 0);
    scripts.forEach((match, index) => {
        if (!match[1].trim()) return;
        assert.doesNotThrow(
            () => new vm.Script(match[1], { filename: 'church-branded-events-' + (index + 1) + '.js' })
        );
    });
});
