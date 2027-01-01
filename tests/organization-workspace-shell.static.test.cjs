'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const root = path.resolve(__dirname, '..');
const read = (file) => fs.readFileSync(path.join(root, file), 'utf8').replace(/\r\n/g, '\n');
const sidebar = read('js/workspace-nav.js');
const styles = read('css/organization-workspace.css');
const pages = [
    ['organization-governance.html', 'bm-org-page-governance'],
    ['governance-audit.html', 'bm-org-page-history'],
    ['branch-collaborations.html', 'bm-org-page-collaborations'],
    ['organization-intelligence.html', 'bm-org-page-intelligence'],
    ['organization-affiliations.html', 'bm-org-page-affiliations']
];

test('organization pages use the shared BelieversMeet sidebar and Inter typography', () => {
    for (const [file, pageClass] of pages) {
        const html = read(file);
        assert.match(html, /css\/workspace-nav\.css\?v=20261216-sidebar-only-v1/, file + ' must load global sidebar styles');
        assert.match(html, /css\/believersmeet-brand\.css\?v=20261211-ui-polish-v1/, file + ' must load the platform design system');
        assert.match(html, /fonts\.googleapis\.com\/css2\?family=Inter:/, file + ' must request Inter');
        assert.match(html, /<body[^>]*\bbm-org-workspace\b/, file + ' must opt into shared page refinements');
        assert.ok(html.includes(pageClass), file + ' must have the correct page style scope');
        assert.doesNotMatch(html, /js\/organization-workspace-nav\.js/, file + ' must not inject another menu');
    }
});

test('Governance and Network groups are prominent in the existing sidebar', () => {
    assert.match(sidebar, /sections\.splice\(1, 0, \.\.\.organizationSections\)/);
    assert.match(sidebar, /label: 'Organization Governance'[\s\S]*?open: true/);
    assert.match(sidebar, /label: 'Organization Network'[\s\S]*?open: true/);
    assert.match(sidebar, /sections\.splice\(resourcesIndex, 0, adminSection\)/);
    assert.match(sidebar, /if \(canManageOrganizationGovernance\)[\s\S]*?governanceItems\.push/);
    assert.match(sidebar, /if \(canAccessOrganizationGovernanceAudit\)[\s\S]*?governanceItems\.push/);
    assert.match(sidebar, /if \(canAccessBranchCollaborations\)[\s\S]*?networkItems\.push/);
    assert.match(sidebar, /if \(canAccessNetworkIntelligence\)[\s\S]*?networkItems\.push/);
    assert.match(sidebar, /if \(canAccessOrganizationAffiliations\)[\s\S]*?networkItems\.push/);
});

test('Organization pages do not create a second horizontal application menu', () => {
    for (const [file] of pages) assert.doesNotMatch(read(file), /bm-org-workspace-nav|Organization workspace pages/);
    assert.doesNotMatch(styles, /bm-org-workspace-nav/);
});

test('Organization content styling inherits the shared font and visual tokens', () => {
    assert.match(styles, /font-family: var\(--bm-font-family\)/);
    assert.match(styles, /var\(--bm-color-border/);
    assert.match(styles, /var\(--bm-radius-card/);
    assert.match(styles, /var\(--bm-control-min-height/);
    assert.match(styles, /var\(--bm-color-primary-brand/);
    assert.match(styles, /@media \(max-width: 640px\)/);
    assert.match(styles, /overflow-x: auto/);
});
