const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const read = file => fs.readFileSync(path.join(__dirname, '..', file), 'utf8').replace(/^\uFEFF/, '').replace(/\r\n/g, '\n');

test('homepage exposes How It Works and Public Church discovery from desktop and mobile navigation', () => {
  const home = read('index.html');
  assert.match(home, /href="system-flow\.html"/);
  assert.match(home, /href="public-church\.html"/);
  assert.match(home, /<summary[^>]*>Explore<\/summary>[\s\S]*?How It Works[\s\S]*?Find a Church/);
  assert.match(home, /<a href="public-church\.html"[^>]*>[\s\S]*?<h3[^>]*>Find a Church<\/h3>/i);
});

test('How It Works describes the current product journey and links directly to Public Church', () => {
  const flow = read('system-flow.html');
  for (const phrase of [
    'How BelieversMeet Works',
    'Public Church directory',
    'Create your account',
    'verify your email',
    'membership',
    'Guest giving',
    'My Giving History',
    'Finance and accounting roles',
    'Welcome people, take attendance and care for your church family',
    'Upcoming Sessions',
    'Recent Sessions',
    'Saved on this device — not synced',
    'Visitors &amp; Follow-Up',
    'Pastoral Care',
    'anonymous totals',
    'short-lived QR check-in link'
  ]) assert.ok(flow.includes(phrase), 'How It Works must include: ' + phrase);
  assert.match(flow, /href="public-church\.html"/);
  assert.match(flow, /href="register-church\.html"/);
  assert.doesNotMatch(flow, /Singles Corner|Singles Meetup/i);
});

test('Public Church page offers direct links back to Home and How It Works', () => {
  const church = read('public-church.html');
  assert.match(church, /href="index\.html"[^>]*aria-label="BelieversMeet home"/);
  assert.match(church, /href="system-flow\.html"[^>]*>How It Works<\/a>/);
  assert.match(church, /id="showcase-section"/);
  assert.match(church, /id="churches-showcase-container"/);
  assert.match(church, /<script src="js\/public-church\.js"><\/script>/);
});

test('public directory uses approved, display-safe views and does not query private church data directly', () => {
  const js = read('js/public-church.js');
  assert.match(js, /\.from\('church_directory'\)/);
  assert.match(js, /\.from\('church_giving_directory'\)/);
  assert.match(js, /const safeColumns = 'id, name, location, description, address, latitude, longitude, logo_url, created_at'/);
  assert.doesNotMatch(js, /\.from\('churches'\)/);
});
