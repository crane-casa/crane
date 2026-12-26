/*prelude*/
const ports = []; onconnect = (e) => { const p = e.ports[0]; ports.push(p); p.onmessage = (m) => ports.forEach((q) => q.postMessage(m.data)); };
often(() => ports.forEach((p) => p.postMessage(performance.now())), 7);
fetch('/data.json').then((r) => r.text()).catch(() => {});
forever(async () => { const c = await caches.open('shared'); c.put('/y' + any(9), new Response('y'.repeat(any(9999)))); await c.keys(); });
