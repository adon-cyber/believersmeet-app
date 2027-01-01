'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const read = (file) => fs.readFileSync(path.join(__dirname, '..', file), 'utf8');
const sidebar = read('js/workspace-nav.js');
const governance = read('organization-governance.html');
const history = read('governance-audit.html');

test('Organization Governance and History share one permission-aware sidebar group', () => {
    assert.match(sidebar, /label: 'Organization Governance'[\s\S]*?items: governanceItems/);
    assert.match(sidebar, /href: 'organization-governance\.html', label: 'Governance Overview'/);
    assert.match(sidebar, /href: 'governance-audit\.html', label: 'Governance History'/);
    assert.match(sidebar, /if \(canManageOrganizationGovernance\)[\s\S]*?governanceItems\.push/);
    assert.match(sidebar, /if \(canAccessOrganizationGovernanceAudit\)[\s\S]*?governanceItems\.push/);
    assert.doesNotMatch(sidebar.slice(sidebar.indexOf('const adminItems = []'), sidebar.indexOf('// Platform-only section links')), /governance-audit|organization-governance/);
});

test('Network oversight tools are distinct from operational Administration', () => {
    assert.match(sidebar, /label: 'Organization Network'[\s\S]*?items: networkItems/);
    assert.match(sidebar, /label: 'Administration'[\s\S]*?items: adminItems/);
    const adminBlock = sidebar.slice(sidebar.indexOf('const adminItems = []'), sidebar.indexOf('// Platform-only section links'));
    assert.doesNotMatch(adminBlock, /branch-collaborations|organization-intelligence|organization-affiliations/);
});

test('Governance overview provides local navigation to its major sections and History', () => {
    assert.match(governance, /aria-label="Organization Governance sections"/);
    for (const href of ['#gov-summary', '#gov-branches-section', '#gov-members-section', '#gov-invitations-card', 'governance-audit.html']) {
        assert.ok(governance.includes('href="' + href + '"'), 'missing Governance navigation destination: ' + href);
    }
    const summary = governance.indexOf('<div id="gov-summary"');
    const branches = governance.indexOf('<section id="gov-branches-section"');
    const invitations = governance.indexOf('<section id="gov-invitations-card"');
    const members = governance.indexOf('<section id="gov-members-section"');
    assert.ok(summary >= 0 && branches > summary && invitations > branches && members > invitations,
        'Governance sections should read Overview, Branches, Invitations, then People and roles.');
});

test('Governance History has matching local navigation and returns to Governance Overview', () => {
    assert.match(history, /href="organization-governance\.html"[^>]*>\s*<i[^>]*><\/i> Back to Governance/);
    assert.match(history, /aria-label="Organization Governance sections"/);
    assert.match(history, /aria-current="page"[^>]*>[\s\S]*?Governance history/);
});

test('Auditor-only organizations do not show links to the Owner/Administrator Governance Overview', () => {
    assert.match(history, /function syncGovernanceOverviewLinks\(\)/);
    assert.match(history, /roles\.some\(\(role\) => role === 'owner' \|\| role === 'administrator'\)/);
    assert.match(history, /audit-overview-link'\)\.hidden = !canOpenOverview/);
    assert.match(history, /audit-back-link'\)\.hidden = !canOpenOverview/);
});

test('History gives explicit titles and categories to role, ownership and invitation events', () => {
    assert.match(history, /organization_owner_transferred/);
    assert.match(history, /\^\(organization\|branch\)_invitation_\(accepted\|revoked\|expired\)\$/);
    assert.match(history, /\^\(organization\|branch\)_role_\(grant\|suspend\|reactivate\|revoke\)\$/);
    assert.match(history, /return 'Invitations'/);
    assert.match(history, /return 'Roles & ownership'/);
    assert.match(history, /fa-envelope-circle-check/);
    assert.match(history, /fa-envelope-circle-xmark/);
});

test('History groups activity by Kampala date and supports search/type filtering of loaded entries', () => {
    assert.match(history, /function dayKey\(value\)/);
    assert.match(history, /timeZone: 'Africa\/Kampala'/);
    assert.match(history, /id="audit-search"/);
    assert.match(history, /id="audit-type-filter"/);
    assert.match(history, /function visibleItems\(\)/);
    assert.match(history, /groups\.map\(\(group\)/);
    assert.match(history, /matching · .* loaded/);
});

test('History keeps the permission-filtered RPC, reason visibility guard and safe text rendering', () => {
    assert.match(history, /list_my_organization_audit_options/);
    assert.match(history, /get_my_organization_governance_audit/);
    assert.match(history, /state\.canViewReasons && item\.reason/);
    assert.match(history, /escapeHtml\(eventTitle\(item\)\)/);
    assert.match(history, /escapeHtml\(item\.actor_name/);
    assert.match(history, /p_limit: 25/);
    assert.match(history, /p_before_id:/);
});


test('Governance Overview and History inline scripts remain syntactically valid', () => {
    for (const [file, html] of [
        ['organization-governance.html', governance],
        ['governance-audit.html', history]
    ]) {
        const scripts = [...html.matchAll(/<script(?:\s[^>]*)?>([\s\S]*?)<\/script>/gi)]
            .map((match) => match[1].trim())
            .filter(Boolean);
        assert.ok(scripts.length > 0, file + ' should include its page logic');
        scripts.forEach((script, index) => {
            assert.doesNotThrow(() => new vm.Script(script, { filename: file + '#inline-' + index }));
        });
    }
});
