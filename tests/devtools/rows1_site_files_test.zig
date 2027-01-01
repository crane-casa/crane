//! The files of a site (File System; GitHub #273), as its pages have them: navigator.storage.getDirectory(), in one process and with a process for
//! each page. What the three browsers do with open files when a site is cleared and when a private context's last tab closes was asked of
//! Chrome 160, Firefox 162 and Safari 27.3 on January 1, 2027.

const std = @import("std");
const testing = std.testing;
const cdp = @import("cdp_client.zig");
const events = @import("page_events.zig");
const Tab = @import("cmds1_tabs.zig").Tab;

const helpers =
    \\<!doctype html><title>page</title><script>
    \\const name = e => e.name;
    \\const root = () => navigator.storage.getDirectory();
    \\const file = async (path, create = true) => { const names = path.split('/'); let at = await root(); for (const n of names.slice(0, -1)) at = await at.getDirectoryHandle(n, { create }); return at.getFileHandle(names.at(-1), { create }); };
    \\const put = async (path, data) => { const s = await (await file(path)).createWritable(); await s.write(data); await s.close(); return 'put'; };
    \\const text = async path => (await (await file(path, false)).getFile()).text();
    \\const names = async dir => { const out = []; for await (const [n, h] of dir ?? await root()) out.push(n + (h.kind === 'directory' ? '/' : '')); return out.join(); };
    \\</script>
;

const pages = [_]events.Page{
    .{ "/page", helpers, "" },
    .{ "/clear", "x", "Clear-Site-Data: \"storage\"\r\n" },
    .{ "/eval.js", "const name = e => e.name, text = (b, n) => new TextDecoder().decode(b.slice(0, n)), bytes = s => new TextEncoder().encode(s); const open = async n => (await (await navigator.storage.getDirectory()).getFileHandle(n, { create: true })).createSyncAccessHandle(); onmessage = async e => postMessage(String(await new Function('return (async () => {' + e.data + '})()').call().catch(x => 'threw:' + x.name)))", "" },
    .{ "/worker.js", "onmessage = async () => { const d = await navigator.storage.getDirectory(); const f = await d.getFileHandle('from a page'); postMessage(await (await f.getFile()).text()) }", "" },
};

/// In a dedicated worker of the page: what the async function `body` comes to, with `h` a synchronous handle on the file `f`.
fn inWorker(comptime body: []const u8) []const u8 {
    return "new Promise(done => { const w = new Worker('/eval.js'); w.onmessage = e => { w.terminate(); done(e.data) }; w.postMessage(" ++ "`" ++ body ++ "`" ++ ") })";
}

fn eachForm(steps: *const fn (tab: Tab) anyerror!void) !void {
    for (events.forms) |in_own_process| {
        errdefer std.debug.print("a process for each page: {}\n", .{in_own_process});
        var fx: events.Fixture = .{ .own_processes = in_own_process };
        try fx.start(.{}, &pages);
        defer fx.stop();
        const tab: Tab = .first(&fx);
        try tab.go("/page");
        try steps(tab);
    }
}

test "a page writes files, finds them by name and by going through a directory, and another page and a worker read them" {
    try eachForm(struct {
        fn steps(tab: Tab) !void {
            try tab.expect("directory  true", "root().then(async d => `${d.kind} ${d.name} ${await d.isSameEntry(await root())}`)");
            try tab.expect("put", "put('a/b/c.txt', 'hello')");
            try tab.expect("put", "put('from a page', new Blob(['x'.repeat(5), 'y']))");
            try tab.expect("put", "put('bytes', new Uint8Array([104, 105]).subarray(1))");
            try tab.expect("a/,bytes,from a page", "names()");
            try tab.expect("hello i xxxxxy", "Promise.all([text('a/b/c.txt'), text('bytes'), text('from a page')]).then(all => all.join(' '))");
            try tab.expect("c.txt 5 text/plain true", "file('a/b/c.txt').then(h => h.getFile()).then(f => `${f.name} ${f.size} ${f.type} ${f.lastModified > 1e12}`)");
            try tab.expect("[\"a\",\"b\",\"c.txt\"] [] null", "Promise.all([root(), file('a/b/c.txt')]).then(async ([d, f]) => [await d.resolve(f), await d.resolve(d), await (await d.getDirectoryHandle('a')).resolve(d)].map(x => JSON.stringify(x)).join(' '))");
            try tab.expect("xxxxxy", "new Promise(done => { const w = new Worker('/worker.js'); w.onmessage = e => { w.terminate(); done(e.data) }; w.postMessage(1) })");
            const second = try tab.opened("/page", null);
            try second.expect("hello", "text('a/b/c.txt')");
            try second.expect("InvalidModificationError", "root().then(d => d.removeEntry('a')).catch(name)");
            try second.expect("undefined", "root().then(d => d.removeEntry('a', { recursive: true }))");
            try tab.expect("NotFoundError", "text('a/b/c.txt').catch(name)");
            try tab.expect("TypeError TypeError TypeError", "root().then(d => Promise.all(['', '..', 'a/b'].map(n => d.getFileHandle(n, { create: true }).catch(name)))).then(all => all.join(' '))");
            try tab.expect("TypeMismatchError", "root().then(d => d.getDirectoryHandle('bytes')).catch(name)");
        }
    }.steps);
}

test "a directory of many entries is gone through whole, and each of entries, keys and values gives what it is called" {
    try eachForm(struct {
        fn steps(tab: Tab) !void {
            try tab.expect("300 true", "(async () => { const d = await root(); for (let i = 0; i < 300; i++) await d.getFileHandle('f' + i, { create: true }); const all = []; for await (const k of d.keys()) all.push(k); return `${all.length} ${new Set(all).size === 300}` })()");
            try tab.expect("string FileSystemFileHandle true true", "(async () => { const d = await root(); const first = async i => { for await (const x of i) return x }; return [typeof await first(d.keys()), (await first(d.values())).constructor.name, Array.isArray(await first(d.entries())), d.entries === d[Symbol.asyncIterator]].join(' ') })()");
        }
    }.steps);
}

test "a stream writes at its place, and the file has it once it is closed; an aborted one and a page that closes leave it as it was" {
    try eachForm(struct {
        fn steps(tab: Tab) !void {
            try tab.expect("put", "put('a', '0123456789')");
            try tab.expect("0123456789 01AB456\x00\x00Z", "(async () => { const h = await file('a'); const s = await h.createWritable({ keepExistingData: true }); await s.seek(2); await s.write('AB'); await s.truncate(7); await s.write({ type: 'write', position: 9, data: 'Z' }); const before = await text('a'); await s.close(); return before + ' ' + await text('a') })()");
            try tab.expect("undefined 01AB456\x00\x00Z", "(async () => { const s = await (await file('a')).createWritable(); await s.write('no'); const ended = await s.abort(); return ended + ' ' + await text('a') })()");
            try tab.expect("SyntaxError TypeError", "(async () => { const say = async data => { const s = await (await file('a')).createWritable(); return s.write({ type: 'write', data }).catch(name) }; return await say() + ' ' + await say(null) })()");
            // (The stream that failed has let the file go.)
            try tab.expect("undefined", "root().then(d => d.removeEntry('a'))");
            try tab.expect("put", "put('b', 'old')");
            const second = try tab.opened("/page", null);
            try second.expect("open", "(async () => { globalThis.s = await (await file('b')).createWritable(); await s.write('never'); return 'open' })()");
            try tab.expect("NoModificationAllowedError", "root().then(d => d.removeEntry('b')).catch(name)");
            _ = try Tab.browser(tab.fx).ok("Target.closeTarget", .{ .targetId = second.target });
            try tab.expect("old", "(async () => { const d = await root(); for (;;) { const was = await text('b'); try { await d.removeEntry('b'); return was } catch (e) { if (e.name !== 'NoModificationAllowedError') return e.name } } })()");
        }
    }.steps);
}

test "a File has the bytes of its moment, and none once its file has others or is gone" {
    try eachForm(struct {
        fn steps(tab: Tab) !void {
            try tab.expect("put", "put('a', 'x'.repeat(3e6))");
            try tab.expect("3000000 xx", "(async () => { globalThis.f = await (await file('a')).getFile(); return (await f.arrayBuffer()).byteLength + ' ' + await f.slice(-2).text() })()");
            try tab.expect("put", "put('a', 'new')");
            try tab.expect("NotReadableError new", "(async () => (await f.text().catch(name)) + ' ' + await text('a'))()");
            try tab.expect("NotFoundError", "(async () => { const g = await (await file('a')).getFile(); await (await root()).removeEntry('a'); return g.text().catch(name) })()");
        }
    }.steps);
}

test "the files of a site count for its room, which a client may set, and go when the site is cleared, whoever has them open" {
    try eachForm(struct {
        fn steps(tab: Tab) !void {
            try tab.expect("put", "put('a', new Uint8Array(1e6))");
            try tab.expect("true fileSystem", "navigator.storage.estimate().then(e => `${e.usage >= 1e6 && e.usage < 1e6 + 300} ${Object.keys(e.usageDetails)}`)");
            _ = try tab.ok("Storage.overrideQuotaForOrigin", .{ .origin = tab.fx.origin, .quotaSize = 2_000_000 });
            const answer = try tab.ok("Storage.getUsageAndQuota", .{ .origin = tab.fx.origin });
            try testing.expectEqual(2_000_000, cdp.at(answer, "quota").?.integer);
            try testing.expect(cdp.at(answer, "overrideActive").?.bool);
            try tab.expect("QuotaExceededError 2000000", "(async () => { const s = await (await file('b')).createWritable(); const said = await s.write(new Uint8Array(1e6)).catch(name); return said + ' ' + (await navigator.storage.estimate()).quota })()");
            _ = try tab.ok("Storage.overrideQuotaForOrigin", .{ .origin = tab.fx.origin });
            try tab.expect("put", "put('b', new Uint8Array(1e6))");
            // A client empties nothing but what it names.
            _ = try tab.ok("Storage.clearDataForOrigin", .{ .origin = tab.fx.origin, .storageTypes = "indexeddb" });
            try tab.expect("a,b", "names()");
            const clears = [_][]const u8{ "client", "fetch" };
            for (clears) |how| {
                try tab.expect("put", "put('a', 'old')");
                try tab.expect("open", "(async () => { globalThis.h = await file('a'); globalThis.f = await h.getFile(); globalThis.s = await h.createWritable(); await s.write('never'); return 'open' })()");
                if (std.mem.eql(u8, how, "client")) {
                    _ = try tab.ok("Storage.clearDataForOrigin", .{ .origin = tab.fx.origin, .storageTypes = "file_systems" });
                } else try tab.expect("200", "fetch('/clear').then(r => r.status)");
                try tab.expect(" 0", "(async () => await names() + ' ' + (await navigator.storage.estimate()).usage)()");
                try tab.expect("NotFoundError NotFoundError NotFoundError", "(async () => [await s.write('x').catch(name), await f.text().catch(name), await h.getFile().catch(name)].join(' '))()");
                try tab.expect("put", "put('a', 'new')");
                try tab.expect("new", "text('a')");
            }
        }
    }.steps);
}

test "a private context has files of its own, which stay when its last tab closes and go with it" {
    try eachForm(struct {
        fn steps(tab: Tab) !void {
            try tab.expect("put", "put('mine', 'x')");
            const browser = Tab.browser(tab.fx);
            const context = cdp.stringAt(try browser.ok("Target.createBrowserContext", .{}), "browserContextId").?;
            const private = try tab.opened("/page", context);
            try private.expect("", "names()");
            try private.expect("put", "put('its', 'kept')");
            _ = try browser.ok("Target.closeTarget", .{ .targetId = private.target });
            const again = try tab.opened("/page", context);
            try again.expect("its kept", "(async () => await names() + ' ' + await text('its'))()");
            _ = try browser.ok("Target.disposeBrowserContext", .{ .browserContextId = context });
            try tab.expect("mine", "names()");
        }
    }.steps);
}

test "a page of no site is refused" {
    try eachForm(struct {
        fn steps(tab: Tab) !void {
            try tab.expect("SecurityError", "new Promise(done => { onmessage = e => done(e.data); const f = document.createElement('iframe'); f.sandbox = 'allow-scripts'; f.srcdoc = `<script>navigator.storage.getDirectory().then(() => 'answered', e => e.name).then(said => parent.postMessage(said, '*'))</` + 'script>'; document.body.append(f) })");
        }
    }.steps);
}

test "a worker reads and writes a file in its own calls, alone, and what it wrote is the file's" {
    try eachForm(struct {
        fn steps(tab: Tab) !void {
            try tab.expect("put", "put('f', 'hello world')");
            try tab.expect("11 hello 5 world 6 0 11", inWorker("const h = await open('f'); const b = new Uint8Array(8); const out = [h.getSize()]; h.read(b.subarray(0, 5)); out.push(text(b, 5), 5); const n = h.read(b, { at: 6 }); out.push(text(b, n)); out.push(6, h.read(b, { at: 100 })); h.write(bytes('')); out.push(h.getSize()); h.close(); return out.join(' ')"));
            // The cursor goes on behind what was read and written; a gap is zeros.
            try tab.expect("3 3 12 HEY\x00\x00\x00\x00\x00\x00END 2 HE", inWorker("const h = await open('f'); h.truncate(0); const out = [h.write(bytes('HEY')), h.write(bytes('END'), { at: 9 })]; h.flush(); out.push(h.getSize()); const b = new Uint8Array(20); out.push(text(b, h.read(b, { at: 0 }))); h.truncate(2); out.push(h.getSize(), text(b, h.read(b, { at: 0 }))); h.close(); h.close(); return out.join(' ')"));
            try tab.expect("HE", "text('f')");
            try tab.expect("InvalidStateError InvalidStateError TypeError TypeError", inWorker("const h = await open('f'); const say = f => { try { return f() } catch (e) { return e.name } }; const big = say(() => h.truncate(2 ** 53 * 1024)), less = say(() => h.read(new Uint8Array(1), { at: -1 })); h.close(); return [say(() => h.getSize()), say(() => h.write(bytes('x'))), big, less].join(' ')"));
            // Shared memory too, as a program in WebAssembly has it.
            try tab.expect("HE", inWorker("const h = await open('f'); const b = new Uint8Array(new WebAssembly.Memory({ initial: 1, maximum: 1, shared: true }).buffer, 8, 4); const n = h.read(b, { at: 0 }); h.close(); return String.fromCharCode(...[...b].slice(0, n))"));
            // One has it, and no other, and no stream.
            try tab.expect("NoModificationAllowedError NoModificationAllowedError NotReadableError true", inWorker("const d = await navigator.storage.getDirectory(), f = await d.getFileHandle('f'); const was = await f.getFile(); const h = await open('f'); const out = [await open('f').catch(name), await f.createWritable().catch(name)]; h.write(bytes('x'), { at: 0 }); out.push(await was.text().catch(name)); h.close(); const again = await open('f'); out.push(again.getSize() === 2); again.close(); return out.join(' ')"));
            // A worker that ends with a handle gives it back, and the file has what was written.
            try tab.expect("ended", inWorker("const h = await open('f'); h.write(bytes('last words'), { at: 0 }); return 'ended'"));
            try tab.expect("last words", "(async () => { const h = await file('f'); for (;;) { try { const s = await h.createWritable(); await s.abort(); return text('f') } catch (e) { if (e.name !== 'NoModificationAllowedError') return e.name } } })()");
            // Only a dedicated worker has it.
            try tab.expect("undefined false", "file('f').then(h => typeof h.createSyncAccessHandle + ' ' + ('FileSystemSyncAccessHandle' in self))");
        }
    }.steps);
}

test "a site's room and its clearing hold for a handle as well" {
    try eachForm(struct {
        fn steps(tab: Tab) !void {
            _ = try tab.ok("Storage.overrideQuotaForOrigin", .{ .origin = tab.fx.origin, .quotaSize = 1_000_000 });
            try tab.expect("QuotaExceededError QuotaExceededError 900000", inWorker("const h = await open('f'); const say = f => { try { return f() } catch (e) { return e.name } }; h.write(new Uint8Array(900000)); const out = [say(() => h.write(new Uint8Array(200000))), say(() => h.truncate(2e6)), h.getSize()]; h.close(); return out.join(' ')"));
            _ = try tab.ok("Storage.overrideQuotaForOrigin", .{ .origin = tab.fx.origin });
            try tab.expect("InvalidStateError InvalidStateError closed", inWorker("const h = await open('f'); await fetch('/clear'); const say = f => { try { return f() } catch (e) { return e.name } }; return [say(() => h.write(new Uint8Array(1))), say(() => h.getSize()), h.close() ?? 'closed'].join(' ')"));
            try tab.expect(" 0", "(async () => await names() + ' ' + (await navigator.storage.estimate()).usage)()");
        }
    }.steps);
}

test "a handle is sent to another window and kept in a database, and is the same file there" {
    try eachForm(struct {
        fn steps(tab: Tab) !void {
            try tab.expect("put", "put('a/b', 'text')");
            try tab.expect("true text", "(async () => { const h = await file('a/b'); const c = new MessageChannel(); const got = new Promise(done => c.port2.onmessage = e => done(e.data.h)); c.port1.postMessage({ h }); const g = await got; return await g.isSameEntry(h) + ' ' + await (await g.getFile()).text() })()");
            // Another page of the site, in a process of its own where each has one.
            const second = try tab.opened("/page", null);
            try second.expect("ready", "(async () => { globalThis.b = new BroadcastChannel('h'); globalThis.got = new Promise(done => b.onmessage = e => done(e.data)); return 'ready' })()");
            try tab.expect("sent", "(async () => { const b = new BroadcastChannel('h'); b.postMessage(await (await root()).getDirectoryHandle('a')); return 'sent' })()");
            try second.expect("directory a b", "(async () => { const d = await got; return [d.kind, d.name, await names(d)].join(' ') })()");
            try tab.expect("kept", "(async () => { const db = await new Promise(done => { const r = indexedDB.open('d', 1); r.onupgradeneeded = () => r.result.createObjectStore('s'); r.onsuccess = () => done(r.result) }); const t = db.transaction('s', 'readwrite'); const h = await file('a/b'); const u = db.transaction('s', 'readwrite'); u.objectStore('s').put(h, 1); await new Promise(done => u.oncomplete = done); db.close(); return 'kept' })()");
            try second.expect("b text", "(async () => { const db = await new Promise(done => { const r = indexedDB.open('d', 1); r.onsuccess = () => done(r.result) }); const h = await new Promise(done => { const r = db.transaction('s').objectStore('s').get(1); r.onsuccess = () => done(r.result) }); db.close(); return h.name + ' ' + await (await h.getFile()).text() })()");
            // To another origin it does not go, and the event there has no data (HTML 9.3.3).
            try tab.expect("messageerror null", "new Promise(done => { onmessage = e => done(e.data); const f = document.createElement('iframe'); f.sandbox = 'allow-scripts'; f.srcdoc = `<script>onmessageerror = e => parent.postMessage(e.type + ' ' + e.data, '*')</` + 'script>'; f.onload = async () => f.contentWindow.postMessage(await root(), '*'); document.body.append(f) })");
            try tab.expect("messageerror null", "(async () => { const w = new Worker('data:text/javascript,' + encodeURIComponent(`onmessageerror = e => postMessage(e.type + ' ' + e.data)`)); const said = new Promise(done => w.onmessage = e => done(e.data)); w.postMessage(await root()); return said })()");
        }
    }.steps);
}

test "a handle that is moved stands for its file still, and a directory moves with all that is in it" {
    try eachForm(struct {
        fn steps(tab: Tab) !void {
            try tab.expect("put", "put('a/b', 'text')");
            try tab.expect("c c text  a/,c", "(async () => { const h = await file('a/b'); await h.move(await root(), 'c'); return [h.name, (await h.getFile()).name, await (await h.getFile()).text(), await names(await (await root()).getDirectoryHandle('a')), await names()].join(' ') })()");
            try tab.expect("InvalidModificationError TypeError NotFoundError", "(async () => { const d = await root(); const a = await d.getDirectoryHandle('a'); return [await a.move(a).catch(name), await a.move('x/y').catch(name), await (await file('gone')).getFile().then(async () => { const h = await file('gone'); await d.removeEntry('gone'); return h.move('back').catch(name) })].join(' ') })()");
            try tab.expect("put", "put('from/in/f', 'deep')");
            try tab.expect("to/deeper true", "(async () => { const d = await root(), h = await d.getDirectoryHandle('from'), to = await d.getDirectoryHandle('to', { create: true }); await h.move(to, 'deeper'); return (await d.resolve(h)).join('/') + ' ' + (await text('to/deeper/in/f') === 'deep') })()");
        }
    }.steps);
}

test "a page that is kept for going back gives up the files that another page wants, and only then" {
    try eachForm(struct {
        fn steps(tab: Tab) !void {
            const take = "new Promise(done => { globalThis.w = new Worker('/eval.js'); w.onmessage = e => done(e.data); w.postMessage(\"globalThis.h = await open('f'); h.write(bytes('mine'), { at: 0 }); return 'has it'\") })";
            try tab.expect("has it", take);
            // Nobody wants it: the page is shown again, and its worker has the file.
            try tab.go("/page?1");
            try tab.expect("put", "put('another', 'x')");
            try tab.fx.goToEntry(-1);
            try tab.expect("NoModificationAllowedError", "file('f').then(h => h.createWritable()).catch(name)");
            try tab.expect("mine", "new Promise(done => { w.onmessage = e => done(e.data); w.postMessage(\"const b = new Uint8Array(9); return text(b, h.read(b, { at: 0 }))\") })");
            // As a site whose every page opens its database.
            try tab.go("/page?2");
            try tab.expect("mine", inWorker("const h = await open('f'); const b = new Uint8Array(9); const n = h.read(b, { at: 0 }); h.close(); return text(b, n)"));
            try tab.fx.goToEntry(-1);
            try tab.expect("undefined", "typeof w");
            // A stream of the page's own.
            try tab.expect("open", "(async () => { globalThis.s = await (await file('another')).createWritable(); await s.write('never'); return 'open' })()");
            try tab.go("/page?3");
            try tab.expect("x undefined", "(async () => await text('another') + ' ' + await (await root()).removeEntry('another'))()");
            try tab.fx.goToEntry(-1);
            try tab.expect("undefined", "typeof s");
            // One that is shown gives nothing up.
            try tab.expect("has it", take);
            const second = try tab.opened("/page", null);
            try second.expect("NoModificationAllowedError", "file('f').then(h => h.createWritable()).catch(name)");
            try tab.expect("mine", "new Promise(done => { w.onmessage = e => done(e.data); w.postMessage(\"const b = new Uint8Array(9); return text(b, h.read(b, { at: 0 }))\") })");
        }
    }.steps);
}
