const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const root = path.resolve(__dirname, '..');
const page = fs.readFileSync(path.join(root, 'volunteer.html'), 'utf8');

test('Volunteer Board reads only columns exposed by the security-invoker public roster view', () => {
  assert.match(page, /from\('church_volunteer_roster'\)[\s\S]{0,260}\.select\('id, title, description, event_date, church_id, max_capacity, is_active'\)/);
  assert.doesNotMatch(page, /\.select\([^)]*\bis_archived\b/);
  assert.doesNotMatch(page, /\.select\([^)]*\barchived_at\b/);
  assert.doesNotMatch(page, /targetSlot\.is_archived|slot\.is_archived/);
  assert.match(page, /slot\.is_active === true/);
  assert.match(page, /getKampalaDateKey\(\)/);
});

test('Volunteer sign-up rechecks the selected slot using only the published view fields', () => {
  assert.match(page, /\.from\('church_volunteer_roster'\)[\s\S]{0,240}\.select\('id, title, max_capacity, is_active, event_date'\)/);
  assert.match(page, /targetSlot\.is_active !== true/);
  assert.match(page, /targetSlot\.event_date && targetSlot\.event_date < getKampalaDateKey\(\)/);
  assert.doesNotMatch(page, /targetSlot\.is_archived|archived_at/);
});
