//! What a client empties of a site with the Storage domain (GitHub #1737): Lighthouse sends Storage.clearDataForOrigin before it loads the
//! page that it audits. Chrome 160's answers, and what each kind takes there: wpt-results/lanes/cmds1/evidence/clearsite1737/chrome160.txt and
//! storagekey-chrome160.txt. Firefox and Safari have no such commands.

const std = @import("std");
const testing = std.testing;
const cdp = @import("cdp_client.zig");
const events = @import("page_events.zig");
const Tab = @import("cmds1_tabs.zig").Tab;

const pages = [_]events.Page{
    .{ "/page", "<!doctype html><title>page</title>", "" },
    .{ "/leaf", "<!doctype html><title>leaf</title>", "" },
    .{ "/worker.js", "onfetch = () => {}", "" },
};

/// Something of each kind that a site can keep.
const fill =
    \\(async () => {
    \\  localStorage.a = 1; sessionStorage.a = 1; document.cookie = 'c=1; path=/';
    \\  await new Promise((resolve, reject) => { const r = indexedDB.open('d'); r.onsuccess = () => { r.result.close(); resolve() }; r.onerror = reject });
    \\  await caches.open('k');
    \\  await navigator.serviceWorker.register('/worker.js', { scope: '/nowhere/' });
    \\  return 'filled';
    \\})()
;

const left =
    \\(async () => {
    \\  const its = [];
    \\  if (localStorage.a) its.push('local'); if (sessionStorage.a) its.push('session'); if (document.cookie) its.push('cookies');
    \\  if ((await indexedDB.databases()).length) its.push('databases'); if ((await caches.keys()).length) its.push('caches');
    \\  if ((await navigator.serviceWorker.getRegistrations()).length) its.push('workers');
    \\  return its.join(' ');
    \\})()
;

const Named = struct { origin: []const u8, storageTypes: []const u8 };
const Keyed = struct { storageKey: []const u8, storageTypes: []const u8 };

/// `types`, and what a site still has once they are cleared.
const kinds = [_][2][]const u8{
    .{ "cookies", "local session databases caches workers" },
    .{ "local_storage", "cookies databases caches workers" },
    .{ "indexeddb", "local session cookies caches workers" },
    .{ "cache_storage", "local session cookies databases workers" },
    .{ "service_workers", "local session cookies databases caches" },
    // There is nothing of these.
    .{ "file_systems", "local session cookies databases caches workers" },
    .{ "shader_cache", "local session cookies databases caches workers" },
    // As Lighthouse asks, and one that nobody knows among others.
    .{ "file_systems, shader_cache ,service_workers,cache_storage,bogus", "local session cookies databases" },
    .{ "all", "" },
};

fn clearsEachKind(shares: bool) !void {
    var fx: events.Fixture = .{ .shares = shares };
    try fx.start(.{}, &pages);
    defer fx.stop();
    const tab: Tab = .first(&fx);
    try tab.go("/page");
    const key = cdp.stringAt(try tab.ok("Storage.getStorageKey", .{}), "storageKey").?;
    for (kinds) |kind| {
        errdefer std.debug.print("{s}\n", .{kind[0]});
        try tab.expect("filled", fill);
        // Any URL of the origin names it.
        _ = try tab.ok("Storage.clearDataForOrigin", Named{ .origin = try tab.format("{s}/leaf?x", .{fx.origin}), .storageTypes = kind[0] });
        try tab.expect(kind[1], left);
        try tab.expect("filled", fill);
        _ = try tab.ok("Storage.clearDataForStorageKey", Keyed{ .storageKey = key, .storageTypes = kind[0] });
        try tab.expect(kind[1], left);
    }
    // Another site's word is about that one.
    try tab.expect("filled", fill);
    _ = try tab.ok("Storage.clearDataForOrigin", Named{ .origin = "https://a.test", .storageTypes = "all" });
    _ = try tab.ok("Storage.clearDataForStorageKey", Keyed{ .storageKey = try tab.format("{s}^31", .{key}), .storageTypes = "local_storage,indexeddb,cache_storage,service_workers" });
    try tab.expect("local session cookies databases caches workers", left);
}

test "a client empties the kinds that it names of a site, and no others" {
    try clearsEachKind(true);
}

test "the same in a Browser that has its storages to itself" {
    try clearsEachKind(false);
}

test "a site is emptied for every tab of the page's context, whichever asks, and for no other context" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    const tab: Tab = .first(&fx);
    try tab.go("/page");
    const second = try tab.beside("/page");
    const context = cdp.stringAt(try Tab.browser(&fx).ok("Target.createBrowserContext", .{}), "browserContextId").?;
    const apart = try tab.opened("/page", context);
    for ([_]Tab{ tab, second, apart }) |one| try one.run("localStorage.a = 1; sessionStorage.a = 1; heard = []; addEventListener('storage', e => heard.push(e.storageArea === localStorage ? 'local' : 'session'))");
    const third = try tab.beside("/page");
    _ = try third.ok("Page.navigate", .{ .url = "about:blank" });
    try fx.settle();
    _ = try third.ok("Storage.clearDataForOrigin", Named{ .origin = fx.origin, .storageTypes = "local_storage" });
    for ([_]Tab{ tab, second }) |one| try one.expect("0 0", "localStorage.length + ' ' + sessionStorage.length");
    try apart.expect("1 1", "localStorage.length + ' ' + sessionStorage.length");
}

test "a client names cookies by the host that has them" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    const tab: Tab = .first(&fx);
    try tab.go("/page");
    const Partition = struct { topLevelSite: []const u8, hasCrossSiteAncestor: bool };
    const Cookie = struct { name: []const u8, value: []const u8 = "1", url: ?[]const u8 = null, domain: ?[]const u8 = null, path: ?[]const u8 = null, httpOnly: ?bool = null, secure: ?bool = null, partitionKey: ?Partition = null };
    for ([_]Cookie{
        .{ .name = "hidden", .url = "http://example.test/", .httpOnly = true },
        .{ .name = "deep", .url = "http://example.test/", .path = "/deep" },
        .{ .name = "secure", .url = "https://example.test/", .secure = true },
        .{ .name = "wide", .domain = ".example.test", .path = "/" },
        .{ .name = "sub", .url = "http://a.example.test/" },
        .{ .name = "own", .url = "https://example.test/", .secure = true, .partitionKey = .{ .topLevelSite = "https://example.test", .hasCrossSiteAncestor = false } },
        .{ .name = "framed", .url = "https://example.test/", .secure = true, .partitionKey = .{ .topLevelSite = "https://other.test", .hasCrossSiteAncestor = true } },
    }) |cookie| try testing.expect(cdp.at(try tab.ok("Network.setCookie", cookie), "success").?.bool);
    const Step = struct { []const u8, []const u8, []const u8 };
    for ([_]Step{
        .{ "Origin", "http://a.example.test", "deep framed hidden own secure wide" },
        // The port is nobody's.
        .{ "Origin", "http://example.test:81", "framed own wide" },
        .{ "Origin", "https://example.test", "framed wide" },
        .{ "StorageKey", "https://example.test/^0https://other.test", "wide" },
    }) |step| {
        errdefer std.debug.print("{s}\n", .{step[1]});
        if (std.mem.eql(u8, step[0], "Origin"))
            _ = try tab.ok("Storage.clearDataForOrigin", Named{ .origin = step[1], .storageTypes = "cookies" })
        else
            _ = try tab.ok("Storage.clearDataForStorageKey", Keyed{ .storageKey = step[1], .storageTypes = "cookies" });
        const all = cdp.at(try tab.ok("Storage.getCookies", .{}), "cookies").?.array.items;
        const names = try fx.arena_state.allocator().alloc([]const u8, all.len);
        for (all, names) |cookie, *name| name.* = cdp.stringAt(cookie, "name").?;
        std.mem.sort([]const u8, names, {}, struct {
            fn before(_: void, a: []const u8, b: []const u8) bool {
                return std.mem.lessThan(u8, a, b);
            }
        }.before);
        try testing.expectEqualStrings(step[2], try std.mem.join(fx.arena_state.allocator(), " ", names));
    }
}

test "a frame's storage key, and which words are one" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    const tab: Tab = .first(&fx);
    try tab.go("/page");
    const port = fx.site.listener.port();
    try tab.expect("there", try tab.format("new Promise(r => {{ f = document.createElement('iframe'); f.onload = () => r('there'); f.src = 'http://localhost:{d}/leaf'; document.body.append(f) }})", .{port}));
    const own = try tab.format("{s}/", .{fx.origin});
    try testing.expectEqualStrings(own, cdp.stringAt(try tab.ok("Storage.getStorageKey", .{}), "storageKey").?);
    const tree = try tab.ok("Page.getFrameTree", .{});
    for ([_]struct { []const u8, []const u8 }{
        .{ cdp.stringAt(tree, "frameTree.frame.id").?, own },
        .{ cdp.stringAt(cdp.at(tree, "frameTree.childFrames").?.array.items[0], "frame.id").?, try tab.format("http://localhost:{d}/^0http://127.0.0.1", .{port}) },
    }) |frame| for ([_][]const u8{ "Storage.getStorageKey", "Storage.getStorageKeyForFrame" }) |method| {
        try testing.expectEqualStrings(frame[1], cdp.stringAt(try tab.ok(method, .{ .frameId = frame[0] }), "storageKey").?);
    };
    try tab.refused("Storage.getStorageKey", .{ .frameId = "none" }, -32602, "Frame tree node for given frame not found");
    _ = try tab.ok("Page.navigate", .{ .url = "data:text/html,x" });
    try fx.settle();
    try tab.refused("Storage.getStorageKey", .{}, -32000, "Frame corresponds to an opaque origin and its storage key cannot be serialized");
    for ([_][]const u8{ own, "http://a.test/^0http://b.test", "http://a.test/^31", "file:///" }) |key| _ = try tab.ok("Storage.clearDataForStorageKey", Keyed{ .storageKey = key, .storageTypes = "all" });
    for ([_][]const u8{ fx.origin, "nothing", "", "about:blank", "http://a.test/x", "http://a.test/^30", "http://a.test/^0", "http://a.test/^0http://a.test", "http://a.test/^0http://b.test/", "http://a.test/^0http://www.b.test", "http://a.test/^11^22^33^44^55^66" }) |key| {
        errdefer std.debug.print("{s}\n", .{key});
        try tab.refused("Storage.clearDataForStorageKey", Keyed{ .storageKey = key, .storageTypes = "all" }, -32602, "Unable to deserialize storage key");
    }
}

test "what names no site or no kind is refused" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    const tab: Tab = .first(&fx);
    try tab.go("/page");
    for ([_][]const u8{ "", "bogus", "websql", "all of it" }) |types| {
        try tab.refused("Storage.clearDataForOrigin", Named{ .origin = fx.origin, .storageTypes = types }, -32602, "No valid storage type specified");
        try tab.refused("Storage.clearDataForStorageKey", Keyed{ .storageKey = "http://a.test/", .storageTypes = types }, -32602, "No valid storage type specified");
    }
    for ([_][]const u8{ "", "nothing", "data:text/html,x", "about:blank" }) |origin|
        try tab.refused("Storage.clearDataForOrigin", Named{ .origin = origin, .storageTypes = "all" }, -32602, try tab.format("{s} is not a valid URL", .{origin}));
    try tab.refused("Storage.clearDataForOrigin", .{ .origin = fx.origin }, -32602, "Invalid parameters");
    try tab.refused("Storage.clearDataForOrigin", .{ .storageTypes = "all" }, -32602, "Invalid parameters");
    // The browser's own session is of no page's context.
    try Tab.browser(&fx).refused("Storage.clearDataForOrigin", Named{ .origin = fx.origin, .storageTypes = "all" }, -32000, "Only a page's session has a site's storage");
}
