const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const root = path.resolve(__dirname, '..');
const read = file => fs.readFileSync(path.join(root, file), 'utf8');

const settings = read('settings.html');
const controller = read('js/notification-preferences.js');
const worker = read('service-worker.js');
const pushConfig = read('supabase/functions/notification-push-config/index.ts');

test('Settings exposes explicit push opt-in and owner device controls', () => {
    assert.match(settings, /id="notification-push-enable"/);
    assert.match(settings, /id="notification-push-disable"/);
    assert.match(settings, /id="notification-push-devices"/);
    assert.match(settings, /permission prompt and register this device|permission prompt/i);
    assert.match(controller, /register_my_notification_push_device/);
    assert.match(controller, /list_my_notification_push_devices/);
    assert.match(controller, /revoke_my_notification_push_device/);
    assert.match(controller, /updatePushPreference\(client, false\)/);
});

test('browser notification permission is requested only after the user clicks Enable', () => {
    const enableStart = controller.indexOf('async function enableBrowserPush');
    const removeStart = controller.indexOf('async function removePushDevice', enableStart);
    assert.ok(enableStart > 0, 'push enable handler must exist');
    assert.ok(removeStart > enableStart, 'device removal handler must follow push enable handler');

    const initializationAndLoad = controller.slice(0, enableStart);
    const explicitEnableHandler = controller.slice(enableStart, removeStart);

    assert.doesNotMatch(initializationAndLoad, /Notification\.requestPermission/);
    assert.match(explicitEnableHandler, /Notification\.requestPermission/);
    assert.match(controller, /pushEnableButton\.addEventListener\('click'/);
    assert.match(controller, /notification-push-config/);
    assert.match(controller, /decodeApplicationServerKey/);
    assert.match(controller, /navigator\.serviceWorker\.register\('\/service-worker\.js'/);
});

test('push configuration endpoint authenticates an active account and returns only the public key', () => {
    assert.match(pushConfig, /Authorization/);
    assert.match(pushConfig, /Bearer\\s\+/);
    assert.match(pushConfig, /admin\.auth\.getUser/);
    assert.match(pushConfig, /profile\.status !== "active"/);
    assert.match(pushConfig, /profile\.is_blocked === true/);
    assert.match(pushConfig, /VAPID_PUBLIC_KEY/);
    assert.match(pushConfig, /applicationServerKey: VAPID_PUBLIC_KEY/);
    assert.match(pushConfig, /Cache-Control/);
    assert.doesNotMatch(pushConfig, /VAPID_PRIVATE_KEY/);
    assert.doesNotMatch(pushConfig, /SERVICE_ROLE_KEY\s*[,}]\s*$/);
});

test('service worker displays generic private-safe text and restricts navigation to same-origin paths', () => {
    assert.match(worker, /You have a new notification\. Sign in to view it securely\./);
    assert.match(worker, /showNotification\('BelieversMeet'/);
    assert.match(worker, /target\.origin !== self\.location\.origin/);
    assert.match(worker, /clients\.matchAll/);
    assert.match(worker, /clients\.openWindow/);
    assert.doesNotMatch(worker, /payload\.body|payload\.title/);
});
