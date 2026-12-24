'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const root = path.resolve(__dirname, '..');
const read = relative => fs.readFileSync(path.join(root, relative), 'utf8');

function loadBuildSections() {
    const navigation = read('js/workspace-nav.js');
    const start = navigation.indexOf('    function buildSections(');
    const end = navigation.indexOf('\n    function iconLink(', start);
    assert.ok(start >= 0 && end > start, 'shared navigation buildSections function is present');

    const functionSource = navigation.slice(start, end).trim();
    return vm.runInNewContext(`${functionSource}\nbuildSections;`, {
        isActiveProfile: profile =>
            profile?.status === 'active' && profile?.is_blocked !== true
    });
}

function flattenLinks(sections) {
    return sections.flatMap(section => section.items || []);
}

test('only an active, explicitly unblocked church_admin sees the Church Dashboard link', () => {
    const buildSections = loadBuildSections();
    const churchAdmin = {
        role: 'church_admin',
        status: 'active',
        is_blocked: false,
        church_id: 'church-1'
    };
    const links = flattenLinks(buildSections(churchAdmin, false, false));

    assert.ok(links.some(link => link.href === 'church-dashboard.html'));
});

test('legacy admin alias keeps the Admin Panel but does not receive Church Dashboard access', () => {
    const buildSections = loadBuildSections();
    const legacyAdmin = {
        role: 'admin',
        status: 'active',
        is_blocked: false,
        church_id: 'church-1'
    };
    const links = flattenLinks(buildSections(legacyAdmin, false, false));

    assert.ok(!links.some(link => link.href === 'church-dashboard.html'));
    assert.ok(links.some(link => link.href === 'admin.html'));
});

test('finance, ministry leaders, members and platform Super Admin do not see Church Dashboard', () => {
    const buildSections = loadBuildSections();
    const profiles = [
        { role: 'finance', status: 'active', is_blocked: false },
        { role: 'pastor', status: 'active', is_blocked: false },
        { role: 'deacon', status: 'active', is_blocked: false },
        { role: 'member', status: 'active', is_blocked: false },
        { role: 'super_admin', status: 'active', is_blocked: false }
    ];

    for (const profile of profiles) {
        const isPlatformAdmin = profile.role === 'super_admin';
        const links = flattenLinks(buildSections(profile, isPlatformAdmin, false));
        assert.ok(
            !links.some(link => link.href === 'church-dashboard.html'),
            profile.role + ' must not see Church Dashboard'
        );
    }
});

test('inactive, blocked or ambiguously blocked Church Admin profiles fail closed in navigation', () => {
    const buildSections = loadBuildSections();
    const profiles = [
        { role: 'church_admin', status: 'pending', is_blocked: false },
        { role: 'church_admin', status: 'active', is_blocked: true },
        { role: 'church_admin', status: 'active', is_blocked: null },
        { role: 'church_admin', status: 'active' }
    ];

    for (const profile of profiles) {
        const links = flattenLinks(buildSections(profile, false, false));
        assert.ok(!links.some(link => link.href === 'church-dashboard.html'));
    }
});

test('Church Dashboard page keeps content hidden until exact Church Admin validation passes', () => {
    const page = read('church-dashboard.html');
    assert.match(page, /const isChurchAdmin = normalizedRole === 'church_admin';/);
    assert.match(page, /profile\.status !== 'active' \|\| profile\.is_blocked !== false/);
    assert.match(page, /id="church-dashboard-main" hidden/);
    assert.doesNotMatch(page, /const isChurchAdmin = \['admin', 'church_admin'\]/);

    const roleGuardIndex = page.indexOf('if (!isChurchAdmin || profile.status !==');
    const revealIndex = page.indexOf("removeAttribute('hidden')");
    assert.ok(roleGuardIndex >= 0 && revealIndex > roleGuardIndex);
});

test('church settings API requires church_admin or the database allowlisted platform Super Admin', () => {
    const api = read('api/pesapal-settings.js');
    const platformAdminBypass = api.indexOf('if (isPlatformAdmin) return true;');
    const roleCheck = api.indexOf("return role === 'church_admin' && profile.church_id === churchId;");

    assert.ok(platformAdminBypass >= 0);
    assert.ok(roleCheck > platformAdminBypass);
    assert.match(api, /profile\.is_blocked !== false/);
    assert.doesNotMatch(api, /return \['admin', 'church_admin'\]\.includes\(role\)/);
});

test('Church Dashboard member roster uses a narrowly scoped server RPC instead of direct profile reads', () => {
    const dashboard = read('church-dashboard.html');
    const migration = read('supabase/migrations/20261224090000_church_dashboard_member_roster_rpc.sql');
    const start = dashboard.indexOf('        async function loadMembers() {');
    const end = dashboard.indexOf('        async function saveChurchLocation', start);
    assert.ok(start >= 0 && end > start, 'member roster loader is present');

    const loader = dashboard.slice(start, end);
    assert.match(loader, /window\.sbClient\.rpc\(\s*'get_church_members_for_admin'/);
    assert.doesNotMatch(loader, /\.from\(['"]profiles['"]\)/);
    assert.match(loader, /member\.full_name/);
    assert.match(migration, /RETURNS TABLE \(\s*profile_id uuid,\s*full_name text,\s*role text\s*\)/);
    assert.match(migration, /v_actor_role IS DISTINCT FROM 'church_admin'/);
    assert.match(migration, /v_actor_status IS DISTINCT FROM 'active'/);
    assert.match(migration, /v_actor_is_blocked IS DISTINCT FROM false/);
    assert.match(migration, /v_actor_church_status IS DISTINCT FROM 'approved'/);
    assert.match(migration, /p\.church_id = v_actor_church_id/);
    assert.match(migration, /p\.is_blocked IS FALSE/);
    assert.match(migration, /FROM private\.platform_admins AS pa/);
    assert.doesNotMatch(migration, /public\.is_platform_admin\(p\.id\)/);
    assert.match(migration, /GRANT EXECUTE ON FUNCTION public\.get_church_members_for_admin\(\)\s+TO authenticated/);
    assert.match(migration, /FROM PUBLIC, anon, authenticated, service_role/);
});
