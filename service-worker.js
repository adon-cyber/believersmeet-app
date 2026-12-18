/* BelieversMeet PWA service worker.
 * Deliberately does not cache authenticated pages, API responses, Supabase data,
 * member records, attendance records, or payment content.
 */
'use strict';

const CACHE_PREFIX = 'believersmeet-public-shell-';
const CACHE_NAME = CACHE_PREFIX + 'v1';
const OFFLINE_URL = '/offline.html';
const ICON_URL = '/images/pwa-icon.svg';

self.addEventListener('install', event => {
  event.waitUntil((async () => {
    const cache = await caches.open(CACHE_NAME);
    await cache.addAll([OFFLINE_URL, ICON_URL]);
    await self.skipWaiting();
  })());
});

self.addEventListener('activate', event => {
  event.waitUntil((async () => {
    const keys = await caches.keys();
    await Promise.all(keys
      .filter(key => key.startsWith(CACHE_PREFIX) && key !== CACHE_NAME)
      .map(key => caches.delete(key)));
    await self.clients.claim();
  })());
});

self.addEventListener('fetch', event => {
  const request = event.request;
  if (request.method !== 'GET') return;

  const url = new URL(request.url);
  if (url.origin !== self.location.origin) return;

  if (request.mode === 'navigate') {
    event.respondWith((async () => {
      try {
        return await fetch(request);
      } catch (_) {
        const cache = await caches.open(CACHE_NAME);
        return (await cache.match(OFFLINE_URL)) || Response.error();
      }
    })());
    return;
  }

  // Only the non-sensitive app icon is served from Cache Storage.
  if (url.pathname === ICON_URL) {
    event.respondWith((async () => {
      const cache = await caches.open(CACHE_NAME);
      const cached = await cache.match(ICON_URL);
      if (cached) return cached;
      const response = await fetch(request);
      if (response.ok) await cache.put(ICON_URL, response.clone());
      return response;
    })());
  }
});
