/*prelude*/
addEventListener('install', (e) => { skipWaiting(); e.waitUntil(caches.open('c').then((c) => c.addAll(['/data.json', '/lib.js']))); });
addEventListener('activate', (e) => e.waitUntil(clients.claim()));
addEventListener('fetch', (e) => { if (e.request.url.includes('data')) e.respondWith(caches.match('/data.json').then((r) => r ?? fetch(e.request))); else if (any(9) === 0) e.respondWith(fetch(e.request)); });
addEventListener('message', async (e) => { for (const c of await clients.matchAll({ includeUncontrolled: true })) c.postMessage(any(9)); });
