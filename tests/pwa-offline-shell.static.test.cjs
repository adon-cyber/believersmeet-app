const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const root = path.resolve(__dirname, '..');
const read = file => fs.readFileSync(path.join(root, file), 'utf8');

test('PWA manifest is installable and same-origin scoped', () => {
  const manifest = JSON.parse(read('manifest.webmanifest'));
  assert.equal(manifest.start_url, '/');
  assert.equal(manifest.scope, '/');
  assert.equal(manifest.display, 'standalone');
  assert.ok(manifest.icons.some(icon => icon.src === '/images/pwa-icon.svg'));
});

test('service worker pre-caches only the static offline page and app icon', () => {
  const source = read('service-worker.js');
  assert.match(source, /cache\.addAll\(\[OFFLINE_URL, ICON_URL\]\)/);
  assert.match(source, /const OFFLINE_URL = '\/offline\.html'/);
  assert.match(source, /const ICON_URL = '\/images\/pwa-icon\.svg'/);
  assert.doesNotMatch(source, /cache\.addAll\([^)]*(?:attendance|giving|profile|church-dashboard|api\/)/i);
});

test('service worker never caches non-GET writes or cross-origin requests', () => {
  const source = read('service-worker.js');
  assert.match(source, /if \(request\.method !== 'GET'\) return/);
  assert.match(source, /if \(url\.origin !== self\.location\.origin\) return/);
  assert.match(source, /if \(request\.mode === 'navigate'\)/);
});

test('service worker does not store authenticated navigation or API responses', () => {
  const source = read('service-worker.js');
  assert.match(source, /return await fetch\(request\)/);
  assert.match(source, /cache\.match\(OFFLINE_URL\)/);
  assert.doesNotMatch(source, /cache\.put\(request,\s*response/i);
  assert.doesNotMatch(source, /cache\.put\(url\.href/i);
});

test('offline fallback clearly warns that attendance and financial actions are not saved', () => {
  const source = read('offline.html');
  assert.match(source, /attendance and financial actions have not been saved offline/i);
});

test('homepage and attendance page link the manifest and register the service worker', () => {
  for (const file of ['index.html', 'attendance.html']) {
    const source = read(file);
    assert.match(source, /rel="manifest" href="\/manifest\.webmanifest"/);
    assert.match(source, /js\/pwa-register\.js/);
  }
});
