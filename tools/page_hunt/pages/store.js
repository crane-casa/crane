/*prelude*/
const name = () => 'n' + any(3);
const open = (which, version) => new Promise((done, fail) => {
  const q = indexedDB.open(which, version);
  q.onupgradeneeded = () => quietly(() => {
    for (const s of [...q.result.objectStoreNames]) if (any(3) === 0) q.result.deleteObjectStore(s);
    const s = q.result.createObjectStore('s' + any(5), { autoIncrement: true }); s.createIndex('i', 'x');
    for (let i = any(40); i > 0; i--) s.add({ x: i, b: new Uint8Array(500) });
    if (any(8) === 0) q.transaction.abort();
  });
  q.onsuccess = () => done(q.result); q.onerror = fail; q.onblocked = () => { if (any(2)) fail(); };
});
const asks = [
  async () => {
    const db = await open(name(), 1 + any(4)), all = [...db.objectStoreNames]; db.onversionchange = () => { if (any(4)) db.close(); };
    if (all.length) {
      const t = db.transaction(all, any(3) ? 'readwrite' : 'readonly'), s = t.objectStore(pick(all)), c = s.openCursor();
      c.onsuccess = () => { const at = c.result; if (!at) return; quietly(() => { if (any(3) === 0) at.delete(); else at.update({ x: any(9) }); }); at.continue(); };
      s.getAll(); s.count(); if (any(3) === 0) t.commit(); if (any(9) === 0) t.abort();
    }
    later(() => db.close(), any(60));
  },
  async () => { indexedDB.deleteDatabase(name()); await indexedDB.databases(); },
  async () => { const c = await caches.open(name()); c.put('/x' + any(9), new Response(new Uint8Array(any(200000)))); c.match('/x' + any(9)); c.keys(); if (any(3) === 0) caches.delete(name()); caches.keys(); caches.match('/x1'); },
  async () => { const a = new AbortController(); navigator.locks.request(name(), { mode: pick(['shared', 'exclusive']), signal: a.signal }, () => new Promise((done) => later(done, any(60)))).catch(() => {}); if (any(3) === 0) a.abort(); if (any(5) === 0) navigator.locks.request(name(), { steal: true }, () => {}).catch(() => {}); navigator.locks.query(); },
  async () => { const b = new BroadcastChannel(name()); b.onmessage = () => { if (any(30) === 0) b.postMessage(1); }; b.postMessage({ a: new Blob(['x'.repeat(any(5000))]), n: any(9) }); later(() => b.close(), any(80)); },
  async () => { if (self.localStorage) { localStorage[name()] = 'v'.repeat(any(20000)); delete localStorage[name()]; if (any(20) === 0) localStorage.clear(); } if (self.cookieStore) { cookieStore.set(name(), String(any(99))); cookieStore.getAll(); cookieStore.delete(name()); } },
  async () => { const d = await navigator.storage.getDirectory(), h = await d.getFileHandle(name(), { create: true }), w = await h.createWritable(); await w.write('x'.repeat(5000)); await w.close(); if (any(5) === 0) await d.removeEntry(name()); },
  async () => { await navigator.storage.estimate(); await navigator.storage.persisted(); (await navigator.permissions.query({ name: 'notifications' })).onchange = () => {}; },
];
for (let i = 0; i < 6; i++) forever(() => pick(asks)());
self.onconnect = (e) => e.ports[0].start();
