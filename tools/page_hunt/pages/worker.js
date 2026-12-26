/*prelude*/
importScripts('/lib.js');
const inner = self.Worker ? new Worker(blob('postMessage(1); setInterval(() => postMessage(Date.now()), 3); onmessage = (e) => { if (e.data === "end") close(); };')) : null;
if (inner) inner.onmessage = () => { if (any(200) === 0) inner.postMessage('end'); };
let n = 0; const channel = new BroadcastChannel('all'); channel.onmessage = () => n++;
often(() => { postMessage({ n, at: performance.now() }); channel.postMessage(n); }, 5);
forever(async () => { const r = await fetch('/data.json?' + any(1e6)); await r.json(); });
forever(() => crypto.subtle.digest('SHA-256', new Uint8Array(1 << 20)));
forever(async () => { const c = await caches.open('w' + any(3)); c.put('/x' + any(9), new Response(new Uint8Array(any(100000)))); await c.match('/x' + any(9)); });
(async () => {
  const db = await new Promise((done, fail) => { const q = indexedDB.open('w' + any(3), 1); q.onupgradeneeded = () => q.result.createObjectStore('s', { autoIncrement: true }); q.onsuccess = () => done(q.result); q.onerror = fail; });
  for (;;) { const t = db.transaction('s', 'readwrite'); for (let i = 0; i < 20; i++) t.objectStore('s').add({ i, b: new Uint8Array(1000) }); await new Promise((done) => { t.oncomplete = done; t.onabort = done; }); }
})().catch(() => {});
quietly(() => new OffscreenCanvas(200, 200).getContext('2d')?.fillRect(0, 0, 10, 10));
onmessage = (e) => { const p = e.data?.port; if (p) p.onmessage = (m) => p.postMessage(m.data); if (e.data === 'close') close(); };
if (any(4) === 0) later(() => close(), any(3000));
