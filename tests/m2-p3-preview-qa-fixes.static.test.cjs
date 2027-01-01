'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const root = path.resolve(__dirname, '..');
const read = relative => fs.readFileSync(path.join(root, relative), 'utf8');

const pastoralCare = read('js/pastoral-care-admin.js');
const pastoralCarePage = read('pastoral-care-admin.html');
const signup = read('signup.html');
const assistant = read('js/believersmeet-ai-global.js');
const assistantCss = read('css/believersmeet-ai-global.css');
const workspaceCss = read('css/workspace-nav.css');

test('Pastoral Care browser code delegates permission checks to guarded SECURITY DEFINER RPCs', () => {
    assert.doesNotMatch(pastoralCare, /rpc\(\s*['"]can_manage_pastoral_care_configuration['"]/);
    assert.match(pastoralCare, /get_pastoral_care_admin_policy/);
    assert.match(pastoralCare, /get_pastoral_care_routes/);
    assert.match(pastoralCare, /get_pastoral_care_route_roster/);
    assert.match(pastoralCare, /state\.branchScopeMode = state\.branchContext \? 'branch' : 'legacy-primary'/);
    assert.match(pastoralCare, /state\.churchId === state\.profile\.church_id/);
    assert.doesNotMatch(pastoralCare, /state\.churchId === state\.churchId/);
});

test('Pastoral Care page refreshes the shared workspace shell assets for the QA release', () => {
    assert.match(pastoralCarePage, /workspace-nav\.css\?v=20270101-preview-qa-fixes-v1/);
    assert.match(pastoralCarePage, /workspace-nav\.js\?v=20270101-preview-qa-fixes-v1/);
});

test('signup cards use a wider responsive grid and a separate organisation badge', () => {
    assert.match(signup, /max-w-6xl w-full/);
    assert.match(signup, /grid gap-5 sm:grid-cols-2 lg:grid-cols-3/);
    assert.match(signup, /Multi-branch organisation/);
    assert.match(signup, /<div class="space-y-2">[\s\S]*?Multi-branch organisation[\s\S]*?Register an Organisation/);
    assert.equal((signup.match(/mt-auto block w-full/g) || []).length, 3);
    assert.equal((signup.match(/flex h-full flex-col gap-4/g) || []).length, 3);
});

test('floating profile control is tied only to the authenticated user and has a safe initial fallback', () => {
    assert.match(assistant, /status,is_blocked,display_name,full_name,avatar_url,profile_picture/);
    assert.match(assistant, /bm-ai-global-profile-launcher/);
    assert.match(assistant, /href="profile\.html"/);
    assert.match(assistant, /aria-label="Open your profile"/);
    assert.match(assistant, /profile\.avatar_url \|\| profile\.profile_picture/);
    assert.match(assistant, /\['https:', 'http:'\]\.includes\(avatarUrl\.protocol\)/);
    assert.match(assistant, /bm-ai-global-profile-initial/);
    assert.match(assistant, /bm-ai-global-launcher/);
});

test('floating AI and profile controls share one responsive dock without losing keyboard focus styles', () => {
    assert.match(assistant, /bm-ai-global-tools/);
    assert.match(assistantCss, /\.bm-ai-global-tools\s*\{[\s\S]*?position:\s*fixed/);
    assert.match(assistantCss, /\.bm-ai-global-profile-launcher\s*\{[\s\S]*?border-radius:\s*50%/);
    assert.match(assistantCss, /\.bm-ai-global-launcher\s*\{[\s\S]*?border-radius:\s*50%/);
    assert.match(assistantCss, /@media\(max-width:767px\)/);
    assert.match(assistantCss, /:focus-visible/);
});

test('workspace profile and theme controls stay in a visible fixed top bar', () => {
    assert.match(workspaceCss, /#navbar > \.bm-workspace-topbar\s*\{[\s\S]*?position:\s*fixed !important/);
    assert.match(workspaceCss, /display:\s*flex !important/);
    assert.match(workspaceCss, /\.bm-workspace-avatar-link/);
});
