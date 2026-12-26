//! Lane bst598 (GitHub #1544): an object that a page listens to and lets go of still tells what it was made for.
//!
//! The standards say it of each kind in its own place: an object "must not be garbage collected" while an event may still come that a listener of it hears (XHR
//! 3.2, DOM 3.2.1, WebSockets 7, HTML 9.2.9 for EventSource, 9.4.6 for ports and 9.5 for BroadcastChannel, IndexedDB 4.4, Permissions 6.3.5, Notifications 3.1),
//! and of others it follows from what is under way (a read, an animation, a transaction, an observer's targets). Two kinds had no such keep: a port with
//! messages and an open connection to a database. The same page in Chrome 160 and Firefox 162 hears from every kind.
//!
//! - Guarded: each kind that needs no server, each made in a function of its own and held by nothing, with collections before its event and after it is due.
const std = @import("std");
const give_up = @import("give_up");
const Browser = @import("browser").Browser;

const testing = std.testing;
const page_url = "https://forgotten.test/page.html";

/// `cases`: name: say => ..., which makes the object, listens with `say` and keeps nothing; what makes its event due, if anything has to, is what it returns.
/// The functions of one case share what they close over: what is kept for the second must not keep the object of the first.
const library =
    \\const turn = (n = 0) => new Promise(done => setTimeout(done, n));
    \\const blob = (text, type = 'text/javascript') => URL.createObjectURL(new Blob([text], { type }));
    \\const png = 'data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==';
    \\const box = document.body.appendChild(document.createElement('div')); box.style.cssText = 'width:40px;height:40px';
    \\const other = tag => document.body.appendChild(document.createElement(tag));
    \\const open = (name, then, up) => { const q = indexedDB.open(name, 1); q.onupgradeneeded = up ?? null; q.onsuccess = e => { q.onsuccess = null; then(e.target.result); }; };
    \\const cases = {
    \\  'worker, message': say => { new Worker(blob('setTimeout(() => postMessage(1), 50)')).onmessage = say; },
    \\  'worker, error': say => { new Worker(blob('setTimeout(() => { throw new Error(1); }, 50)')).onerror = e => { e.preventDefault(); say(); }; },
    \\  'worker, of a worker': say => { new Worker(blob('new Worker(URL.createObjectURL(new Blob(["setTimeout(() => postMessage(1), 50)"]))).onmessage = () => postMessage(2)')).onmessage = say; },
    \\  'shared worker': say => { new SharedWorker(blob('onconnect = e => { const p = e.ports[0]; setTimeout(() => p.postMessage(1), 50); }')).port.onmessage = say; },
    \\  'broadcast channel': say => { new BroadcastChannel('a').onmessage = say; return () => { const b = new BroadcastChannel('a'); b.postMessage(1); b.close(); }; },
    \\  'port, entangled': say => { const c = new MessageChannel(), p = c.port2; c.port1.onmessage = say; return () => p.postMessage(1); },
    \\  'port, with messages': say => { const c = new MessageChannel(); let n = 0; c.port1.onmessage = () => { if (++n === 50) say(); }; for (let i = 0; i < 50; i++) c.port2.postMessage(i); },
    \\  'database, open': say => { indexedDB.open('b').onsuccess = say; },
    \\  'database, transaction': say => { open('c', db => { const t = db.transaction('s', 'readwrite'); for (let i = 0; i < 50; i++) t.objectStore('s').put(i, i); t.oncomplete = say; }, e => e.target.result.createObjectStore('s')); },
    \\  'database, cursor': say => { open('d', db => { db.transaction('s').objectStore('s').openCursor().onsuccess = e => { const c = e.target.result; if (c) c.continue(); else say(); }; }, e => { const s = e.target.result.createObjectStore('s'); for (let i = 0; i < 20; i++) s.put(i, i); }); },
    \\  'database, versionchange': say => { open('e', db => { db.onversionchange = e => { say(); e.target.close(); }; }); return () => { indexedDB.open('e', 2); }; },
    \\  'database, blocked': say => { open('f', db => { globalThis.blocking = db; indexedDB.deleteDatabase('f').onblocked = say; }); },
    \\  'request, load': say => { const x = new XMLHttpRequest(); x.onload = say; x.open('GET', blob('a')); x.send(); },
    \\  'request, error': say => { const x = new XMLHttpRequest(); x.onerror = say; x.open('GET', 'blob:https://forgotten.test/none'); x.send(); },
    \\  'image, load': say => { const i = new Image(); i.onload = say; i.src = png; },
    \\  'image, error': say => { const i = new Image(); i.onerror = say; i.src = 'data:image/png,none'; },
    \\  'image, decode()': say => { const i = new Image(); i.src = png + '#1'; i.decode().then(say); },
    \\  'file reader': say => { const f = new FileReader(); f.onload = say; f.readAsArrayBuffer(new Blob(['x'.repeat(1000000)])); },
    \\  'signal, timeout': say => { AbortSignal.timeout(50).onabort = say; },
    \\  'signal, any of a timeout': say => { AbortSignal.any([AbortSignal.timeout(50)]).addEventListener('abort', say); },
    \\  'signal, any of a controller': say => { const c = new AbortController(); AbortSignal.any([c.signal]).onabort = say; return () => c.abort(); },
    \\  'task signal, prioritychange': say => { const c = new TaskController(); TaskSignal.any([], { priority: c.signal }).onprioritychange = say; return () => c.setPriority('background'); },
    \\  'task, with a delay': say => { scheduler.postTask(say, { delay: 50 }); },
    \\  'media query list': say => { const f = other('iframe'); f.style.width = '300px'; f.contentWindow.matchMedia('(min-width: 400px)').onchange = say; return () => { f.style.width = '500px'; }; },
    \\  'font face': say => { new FontFace('a', 'url(data:font/woff2,none)').load().then(say, say); },
    \\  'animation, finish': say => { box.animate([{ opacity: 0 }, { opacity: 1 }], 50).onfinish = say; },
    \\  'animation, finished': say => { box.animate([{ opacity: 0 }, { opacity: 1 }], 50).finished.then(say); },
    \\  'animation, of an element that nobody holds': say => { document.createElement('div').animate([{ opacity: 0 }, { opacity: 1 }], 50).onfinish = say; },
    \\  'mutation observer': say => { new MutationObserver(say).observe(box, { attributes: true }); return () => box.setAttribute('a', 1); },
    \\  'intersection observer': say => { new IntersectionObserver(say).observe(other('div')); },
    \\  'resize observer': say => { const d = other('div'); let n = 0; d.style.cssText = 'width:10px;height:10px'; new ResizeObserver(() => { if (++n === 2) say(); }).observe(d); return async () => { while (n < 1) await turn(20); d.style.width = '50px'; }; },
    \\  'performance observer': say => { new PerformanceObserver(say).observe({ type: 'mark' }); return () => performance.mark('a'); },
    \\  'stream, read()': say => { new ReadableStream({ start(c) { setTimeout(() => c.enqueue(1), 50); } }).getReader().read().then(say); },
    \\  'stream, pull': say => { let n = 0; new ReadableStream({ async pull(c) { await turn(5); if (++n === 10) { say(); c.close(); } else c.enqueue(n); } }).pipeTo(new WritableStream({})); },
    \\  'stream, through a compression': say => { new Blob(['x'.repeat(300000)]).stream().pipeThrough(new CompressionStream('gzip')).pipeThrough(new DecompressionStream('gzip')).pipeTo(new WritableStream({ close: say })); },
    \\  'stream, transferred': say => { const r = new ReadableStream({ start(c) { for (let i = 0; i < 20; i++) c.enqueue(i); c.close(); } }), c = new MessageChannel();
    \\    c.port1.onmessage = async e => { const reader = e.data.getReader(); let n = 0; while (!(await reader.read()).done) n++; if (n === 20) say(); }; c.port2.postMessage(r, [r]); },
    \\  'lock': say => { navigator.locks.request('a', () => turn(50)); navigator.locks.request('a', say); },
    \\  'cache': say => { caches.open('a').then(c => c.put('/x', new Response('a')).then(() => c.match('/x'))).then(r => r.text()).then(say); },
    \\  'digest': say => { crypto.subtle.digest('SHA-256', new Uint8Array(500000)).then(say); },
    \\  'whenDefined()': say => { customElements.whenDefined('a-one').then(say); return () => customElements.define('a-one', class extends HTMLElement {}); },
    \\  'idle callback': say => { requestIdleCallback(say); },
    \\  'dialog, toggle': say => { const d = other('dialog'); d.ontoggle = say; return () => d.show(); },
    \\  'view transition': say => { document.startViewTransition(() => {}).finished.then(say, say); },
    \\  'socket': say => { new WebSocket('ws://127.0.0.1:1/').onclose = say; },
    \\};
    \\globalThis.left = new Set(Object.keys(cases)); globalThis.failed = []; globalThis.due = false;
    \\globalThis.run = async () => { const later = [];
    \\  for (const name of [...left]) try { const then = cases[name](() => { left.delete(name); }); if (then) later.push(then); } catch (e) { failed.push(name + ': ' + e); left.delete(name); }
    \\  for (let i = 0; i < 6; i++) { TestUtils.gc(); await turn(20); }
    \\  for (const then of later) then();
    \\  due = true; };
;

test "bst598 forgotten objects: each kind that a page listens to and lets go of tells what it was made for" {
    const browser = try Browser.init(testing.allocator, .{ .snapshot_path = "", .enable_test_utils = true });
    defer browser.deinit();
    try browser.navigateWithOptions(page_url, .window, .{ .skip_load = true });
    const page = browser.current_context orelse return error.NoPage;
    try page.loadHTML("<!doctype html><body>", .{ .base_url = page_url });
    try page.runScript(library);
    try page.runScript("run().catch(e => failed.push('run: ' + e));");
    const waiting: give_up.Deadline = .default();
    while (waiting.on("each kind's event")) {
        try page.runScript("if (due) TestUtils.gc();");
        _ = try browser.runEventLoopBlocking(20);
        const over = try page.evaluateScriptToString("String((due && left.size === 0) || failed.length > 0)", testing.allocator);
        defer testing.allocator.free(over);
        if (std.mem.eql(u8, over, "true")) break;
    }
    const never = try page.evaluateScriptToString("[...failed, ...left].join('; ')", testing.allocator);
    defer testing.allocator.free(never);
    try testing.expectEqualStrings("", never);
}
