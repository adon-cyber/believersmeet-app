'use strict';

const DEFAULT_NOTIFICATION_PATH = '/';

function safeSameOriginPath(value) {
    if (typeof value !== 'string' || !value.startsWith('/') || value.startsWith('//') || value.includes('\\')) {
        return DEFAULT_NOTIFICATION_PATH;
    }

    try {
        const target = new URL(value, self.location.origin);
        if (target.origin !== self.location.origin) return DEFAULT_NOTIFICATION_PATH;
        return target.pathname + target.search + target.hash;
    } catch {
        return DEFAULT_NOTIFICATION_PATH;
    }
}

self.addEventListener('install', event => {
    event.waitUntil(self.skipWaiting());
});

self.addEventListener('activate', event => {
    event.waitUntil(self.clients.claim());
});

self.addEventListener('push', event => {
    let payload = {};
    try {
        if (event.data) payload = event.data.json();
    } catch {
        payload = {};
    }

    const options = {
        body: 'You have a new notification. Sign in to view it securely.',
        data: {
            url: safeSameOriginPath(payload.url)
        },
        tag: typeof payload.tag === 'string'
            ? payload.tag.slice(0, 64)
            : 'believersmeet-notification',
        renotify: false
    };

    event.waitUntil(
        self.registration.showNotification('BelieversMeet', options)
    );
});

self.addEventListener('notificationclick', event => {
    event.notification.close();

    const targetUrl = new URL(
        safeSameOriginPath(event.notification?.data?.url),
        self.location.origin
    ).toString();

    event.waitUntil((async () => {
        const windows = await self.clients.matchAll({
            type: 'window',
            includeUncontrolled: true
        });

        for (const client of windows) {
            try {
                if (new URL(client.url).origin !== self.location.origin) continue;
                if (typeof client.navigate === 'function') {
                    await client.navigate(targetUrl);
                }
                return await client.focus();
            } catch {
                // Continue to another same-origin client or open a new one.
            }
        }

        return self.clients.openWindow(targetUrl);
    })());
});
