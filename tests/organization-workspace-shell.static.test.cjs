'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const root = path.resolve(__dirname, '..');
const read = (file) => fs.readFileSync(path.join(root, file), 'utf8').replace(/\r\n/g, '\n');
const shell = read('js/organization-workspace-nav.js');
const styles = read('css/organization-workspace.css');
const pages = [
    'organization-governance.html',
    'governance-audit.html',
    'branch-collaborations.html',
    'organization-intelligence.html',
    'organization-affiliations.html'
];

test('all organization governance and network pages load the same workspace shell assets', () => {
    for (const page of pages) {
        const html = read(page);
        assert.match(html, /css\/organization-workspace\.css\?v=20270101-org-workspace-v1/, page + ' must load shared workspace styles');
        assert.match(html, /js\/organization-workspace-nav\.js\?v=20270101-org-workspace-v1/, page + ' must load shared workspace navigation');
    }
});

test('organization navigation is derived from the permission-filtered sidebar, not a hard-coded link list', () => {
    assert.match(shell, /querySelectorAll\('\.bm-workspace-section'\)/);
    assert.match(shell, /sidebarLabel: 'Organization Governance'/);
    assert.match(shell, /sidebarLabel: 'Organization Network'/);
    assert.match(shell, /ALLOWED_PAGES\.has/);
    assert.match(shell, /source\.querySelector\('span'\)/);
    assert.match(shell, /anchor\.setAttribute\('aria-current', 'page'\)/);
    assert.doesNotMatch(shell, /anchor\.setAttribute\('href',\s*'organization-governance\.html'/);
});

test('the workspace shell preserves a distinct second-level Overview navigation and removes duplicate History tabs', () => {
    assert.match(shell, /page === 'governance-audit\.html'[\s\S]*?localNav\.hidden = true/);
    assert.match(shell, /page === 'organization-governance\.html'[\s\S]*?historyLink\.hidden = true/);
    assert.match(styles, /bm-org-page-governance main > nav\[aria-label="Organization Governance sections"\]/);
    assert.match(styles, /bm-org-page-history main > nav\[aria-label="Organization Governance sections"\]/);
});

test('shared organization workspace styles normalize headings, cards, controls and responsive navigation', () => {
    assert.match(styles, /main > header:first-of-type/);
    assert.match(styles, /\.bm-org-workspace-nav-link\[aria-current="page"\]/);
    assert.match(styles, /\.bm-gov-card[\s\S]*?\.bm-aff-card/);
    assert.match(styles, /@media \(max-width: 640px\)/);
    assert.match(styles, /overflow-x: auto/);
});

test('organization workspace navigation is mounted only on the five supported organization pages', () => {
    assert.match(shell, /PAGE_META = new Map/);
    assert.match(shell, /function readAuthorizedGroups\(sidebar\)/);
    assert.match(shell, /if \(!meta\) return false/);
    assert.match(shell, /new MutationObserver/);
    assert.match(shell, /function mount\(\)/);
});
