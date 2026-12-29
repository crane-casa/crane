//! What a page and a client hear of the room that a site takes (GitHub #1565, #2161): `navigator.storage`'s estimate(), persisted() and
//! persist() rejected each time, and Storage.getUsageAndQuota, which Lighthouse asks before it loads a page, was refused. What Chrome 160 and
//! Firefox 162 answer to the same script: wpt-results/lanes/cmds1/evidence/estimate/chrome-firefox.txt.

const std = @import("std");
const testing = std.testing;
const cdp = @import("cdp_client.zig");
const events = @import("page_events.zig");
const Tab = @import("cmds1_tabs.zig").Tab;

const pages = [_]events.Page{
    .{ "/page", "<!doctype html><title>page</title>", "" },
    .{ "/worker.js", "const answer = async port => port.postMessage([(await navigator.storage.estimate()).usage, await navigator.storage.persisted(), 'persist' in navigator.storage].join(' ')); if (self.onconnect === null) onconnect = e => answer(e.ports[0]); else answer(self)", "" },
    .{ "/service.js", "onfetch = () => {} //" ++ &@as([20_000]u8, @splat('x')), "" },
};

/// A step of a page's, and which of the kinds of a site's storage is larger by how much then: the bytes of what it put there, and at most a
/// little more for its names.
const Step = struct { script: []const u8, kind: []const u8, bytes: u64 };

const fills = [_]Step{
    .{ .script = "localStorage.k = 'v'.repeat(100000), 1", .kind = "local_storage", .bytes = 100_000 },
    .{ .script = "new Promise((done, failed) => { const r = indexedDB.open('d', 1); r.onerror = failed; r.onupgradeneeded = () => r.result.createObjectStore('s').put(new Uint8Array(1000000), 'one'); r.onsuccess = () => { r.result.close(); done(1) } })", .kind = "indexeddb", .bytes = 1_000_000 },
    .{ .script = "caches.open('c').then(c => c.put('/x', new Response('y'.repeat(500000)))).then(() => 1)", .kind = "cache_storage", .bytes = 500_000 },
    .{ .script = "navigator.serviceWorker.register('/service.js').then(() => navigator.serviceWorker.ready).then(() => 1)", .kind = "service_workers", .bytes = 20_000 },
};

const empties = [_][]const u8{
    "localStorage.clear(), 1",
    "new Promise(done => { indexedDB.deleteDatabase('d').onsuccess = () => done(1) })",
    "caches.delete('c').then(() => 1)",
    "navigator.serviceWorker.getRegistration().then(r => r.unregister()).then(() => 1)",
};

fn usage(tab: Tab) !u64 {
    return std.fmt.parseInt(u64, try tab.says("navigator.storage.estimate().then(e => e.usage)"), 10);
}

/// Storage.getUsageAndQuota's answer for the site of `tab`.
fn told(tab: Tab) !std.json.Value {
    return tab.ok("Storage.getUsageAndQuota", .{ .origin = tab.fx.origin });
}

fn ofKind(answer: std.json.Value, kind: []const u8) !u64 {
    for (cdp.at(answer, "usageBreakdown").?.array.items) |one| {
        if (std.mem.eql(u8, cdp.stringAt(one, "storageType").?, kind)) return @intCast(cdp.at(one, "usage").?.integer);
    }
    return error.NoSuchKind;
}

fn counts(in_own_process: bool, shares: bool) !void {
    errdefer std.debug.print("a process for each page: {}, a Profile that is shared: {}\n", .{ in_own_process, shares });
    var fx: events.Fixture = .{ .own_processes = in_own_process, .shares = shares };
    try fx.start(.{}, &pages);
    defer fx.stop();
    const tab: Tab = .first(&fx);
    try tab.go("/page");
    try testing.expectEqual(0, try usage(tab));
    var before: u64 = 0;
    for (fills) |fill| {
        errdefer std.debug.print("{s}\n", .{fill.kind});
        try tab.expect("1", fill.script);
        const now = try usage(tab);
        try testing.expect(now >= before + fill.bytes and now <= before + fill.bytes + 2000);
        const answer = try told(tab);
        try testing.expectEqual(now, @as(u64, @intCast(cdp.at(answer, "usage").?.integer)));
        try testing.expectEqual(now - before, try ofKind(answer, fill.kind));
        before = now;
    }
    // A page's quota is one number for everybody, and holds what is there. (Local storage has no name among the details, as in Chrome.)
    try tab.expect("true quota,usage,usageDetails", "navigator.storage.estimate().then(e => `${e.quota >= 1e9 + e.usage} ${Object.keys(e).sort()}`)");
    try tab.expect("caches,indexedDB,serviceWorkerRegistrations", "navigator.storage.estimate().then(e => Object.keys(e.usageDetails).sort())");
    // Another site has nothing of it.
    try testing.expectEqual(0, cdp.at(try tab.ok("Storage.getUsageAndQuota", .{ .origin = "https://a.test" }), "usage").?.integer);
    for (empties) |script| try tab.expect("1", script);
    try testing.expectEqual(0, try usage(tab));
    try tab.expect("quota,usage,usageDetails 0", "navigator.storage.estimate().then(e => `${Object.keys(e).sort()} ${Object.keys(e.usageDetails).length}`)");
}

test "an estimate counts what a site has in its local storage, databases, caches and service workers, and nothing once they are gone" {
    for (events.forms) |in_own_process| try counts(in_own_process, true);
}

test "the same in a Browser that has its storages to itself" {
    try counts(false, false);
}

test "a worker asks too, but for persist(), and a page of no site is refused" {
    for (events.forms) |in_own_process| {
        errdefer std.debug.print("a process for each page: {}\n", .{in_own_process});
        var fx: events.Fixture = .{ .own_processes = in_own_process };
        try fx.start(.{}, &pages);
        defer fx.stop();
        const tab: Tab = .first(&fx);
        try tab.go("/page");
        try tab.expect("0 false false", "new Promise(done => { const w = new Worker('/worker.js'); w.onmessage = e => { w.terminate(); done(e.data) } })");
        try tab.expect("0 false false", "new Promise(done => { new SharedWorker('/worker.js').port.onmessage = e => done(e.data) })");
        const refused = "Promise.all(['estimate', 'persisted', 'persist'].map(n => navigator.storage[n]().then(() => 'answered', e => e.name))).then(all => all.join(' '))";
        try tab.expect("TypeError TypeError TypeError", "new Promise(done => { onmessage = e => done(e.data); const f = document.createElement('iframe'); f.sandbox = 'allow-scripts'; f.srcdoc = `<script>" ++ refused ++ ".then(said => parent.postMessage(said, '*'))</` + 'script>'; document.body.append(f) })");
    }
}

test "a site's storage is kept for good once it has asked with leave, until it is emptied" {
    for (events.forms) |in_own_process| {
        errdefer std.debug.print("a process for each page: {}\n", .{in_own_process});
        var fx: events.Fixture = .{ .own_processes = in_own_process };
        try fx.start(.{}, &pages);
        defer fx.stop();
        const tab: Tab = .first(&fx);
        try tab.go("/page");
        const asks = "Promise.all([navigator.storage.persisted(), navigator.storage.persist(), navigator.storage.persisted()]).then(all => all.join(' '))";
        // Nobody is there who could give leave.
        try tab.expect("false false false", asks);
        const browser = Tab.browser(&fx);
        _ = try browser.ok("Browser.grantPermissions", .{ .permissions = .{"durableStorage"}, .origin = fx.origin });
        try tab.expect("false true true", asks);
        _ = try browser.ok("Browser.resetPermissions", .{});
        try tab.expect("true true true", asks);
        // It takes no room that the site has put something into.
        try testing.expectEqual(0, try usage(tab));
        const context = cdp.stringAt(try browser.ok("Target.createBrowserContext", .{}), "browserContextId").?;
        try (try tab.opened("/page", context)).expect("false", "navigator.storage.persisted()");
        _ = try tab.ok("Storage.clearDataForOrigin", .{ .origin = fx.origin, .storageTypes = "all" });
        try tab.expect("false false false", asks);
    }
}

test "a client asks for the room of a site by any address of it, and what is no site is refused" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    const tab: Tab = .first(&fx);
    try tab.go("/page");
    try tab.expect("1", fills[0].script);
    const answer = try tab.ok("Storage.getUsageAndQuota", .{ .origin = try tab.format("{s}/a/b?c", .{fx.origin}) });
    try testing.expectEqual(100_001, cdp.at(answer, "usage").?.integer);
    try testing.expect(cdp.at(answer, "quota").?.integer >= 1_000_000_000);
    try testing.expect(!cdp.at(answer, "overrideActive").?.bool);
    for ([_][]const u8{ "nonsense", "null", "" }) |origin|
        try tab.refused("Storage.getUsageAndQuota", .{ .origin = origin }, -32602, try tab.format("{s} is not a valid URL", .{origin}));
    try tab.refused("Storage.getUsageAndQuota", .{}, -32602, "Invalid parameters");
    try Tab.browser(&fx).refused("Storage.getUsageAndQuota", .{ .origin = fx.origin }, -32000, "Only a page's session has a site's storage");
}
