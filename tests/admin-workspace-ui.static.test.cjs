const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const root = path.resolve(__dirname, '..');
const read = file => fs.readFileSync(path.join(root, file), 'utf8');
const sharedCss = 'css/admin-workspace-ui.css?v=20261211-admin-visual-v2';

test('all administrative workspace pages load the shared visual system', () => {
  const pages = [
    'admin.html',
    'super-admin.html',
    'church-dashboard.html',
    'accounting-team.html',
    'accounting.html',
    'leadership-inbox.html'
  ];

  for (const page of pages) {
    const html = read(page);
    assert.ok(html.includes(sharedCss), page + ' must load the shared admin stylesheet');
    assert.match(html, /<body[^>]*bm-admin-workspace-page/);
  }
});

test('shared admin styles use the BelieversMeet light workspace and blue focus system', () => {
  const css = read('css/admin-workspace-ui.css');
  assert.match(css, /body\.bm-admin-workspace-page[\s\S]*?background: #f1f3f8 !important/);
  assert.match(css, /background-color: #fff !important/);
  assert.match(css, /border-color: #e5e7eb !important/);
  assert.match(css, /outline: 3px solid #2563eb/);
  assert.match(css, /prefers-reduced-motion/);
});

test('Church Dashboard fields and primary buttons retain readable contrast', () => {
  const css = read('css/admin-workspace-ui.css');
  assert.match(css, /\.bm-dashboard-field:focus/);
  assert.match(css, /:is\(button, a\)\.text-white/);
  assert.match(css, /#fff !important/);
});

test('legacy admin shortcut pages route into the common Admin Console', () => {
  assert.match(read('admin-events.html'), /admin\.html\?tab=registrations/);
  assert.match(read('admin-counseling.html'), /admin\.html\?tab=counseling/);
  assert.match(read('admin-bulletins.html'), /admin\.html\?tab=dashboard/);
});
