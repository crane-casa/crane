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
    .{ "/worker.js", "onmessage = async () => { const d = await navigator.storage.getDirectory(); const f = await d.getFileHandle('from a page'); postMessage(await (await f.getFile()).text()) }", "" },
};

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
