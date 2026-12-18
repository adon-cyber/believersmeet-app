/* Registers the public-shell-only service worker. */
(() => {
    'use strict';

    if (!('serviceWorker' in navigator)) return;

    window.addEventListener('load', () => {
        navigator.serviceWorker.register('/service-worker.js', { scope: '/' })
            .catch(error => {
                // PWA support is progressive enhancement; the app remains online-first.
                console.warn('BelieversMeet offline shell registration failed:', error);
            });
    }, { once: true });
})();
