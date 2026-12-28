//! The DOMStorage domain (GitHub #714): what a client reads and writes of the tab's localStorage and sessionStorage, and what it hears of each
//! change. What Chrome 160 answers and tells is in wpt-results/lanes/cmds1/evidence/domstorage714/chrome160.txt; the tests have its words, but for
//! a value that there is no room for (src/devtools/domains/dom_storage.zig `write`).

const std = @import("std");
const testing = std.testing;
const cdp = @import("cdp_client.zig");
const events = @import("page_events.zig");
const Tab = @import("cmds1_tabs.zig").Tab;

const pages = [_]events.Page{
    .{ "/page", "<!doctype html><title>page</title>", "" },
    .{ "/other", "<!doctype html><title>other</title>", "" },
};

const Id = struct { securityOrigin: ?[]const u8 = null, storageKey: ?[]const u8 = null, isLocalStorage: bool = true };

const Client = struct {
    tab: Tab,
    /// How much of the log `hears` has told.
    told: usize = 0,

    /// The area `id`, as the client is told of it: "key=value", sorted. (HTML leaves the order to the browser.)
    fn items(self: *const Client, id: Id) ![]const u8 {
        const answer = try self.tab.ok("DOMStorage.getDOMStorageItems", .{ .storageId = id });
        const arena = self.tab.fx.arena_state.allocator();
        const all = try arena.alloc([]const u8, cdp.at(answer, "entries").?.array.items.len);
        for (cdp.at(answer, "entries").?.array.items, all) |item, *one| one.* = try std.fmt.allocPrint(arena, "{s}={s}", .{ item.array.items[0].string, item.array.items[1].string });
        std.mem.sort([]const u8, all, {}, struct {
            fn before(_: void, a: []const u8, b: []const u8) bool {
                return std.mem.lessThan(u8, a, b);
            }
        }.before);
        return std.mem.join(arena, " ", all);
    }

    /// The domain's events of the session that came since the last call, a line each: what, "local" or "session", the key, the values.
    fn hears(self: *Client, expected: []const u8) !void {
        const fx = self.tab.fx;
        const arena = fx.arena_state.allocator();
        // What the page has done is told before the answer to what it is asked next, and what another tab has once its own thread was told.
        const wanted = std.mem.count(u8, expected, "\n") + @intFromBool(expected.len > 0);
        var out: std.ArrayList(u8) = .empty;
        const waiting: @import("give_up").Deadline = .default();
        while (waiting.on("the changes of storage")) {
            _ = try self.tab.says("1");
            out.clearRetainingCapacity();
            for (fx.rec.log.items[self.told..]) |message| {
                const method = cdp.stringAt(message.value, "method") orelse continue;
                if (!std.mem.startsWith(u8, method, "DOMStorage.") or !std.mem.eql(u8, cdp.stringAt(message.value, "sessionId") orelse "", self.tab.session)) continue;
                const params = cdp.at(message.value, "params").?;
                try testing.expect(std.mem.startsWith(u8, cdp.stringAt(params, "storageId.storageKey").?, cdp.stringAt(params, "storageId.securityOrigin").?));
                if (out.items.len > 0) try out.append(arena, '\n');
                try out.print(arena, "{s} {s}", .{ method["DOMStorage.domStorageItem".len..], if (cdp.at(params, "storageId.isLocalStorage").?.bool) "local" else "session" });
                for ([_][]const u8{ "key", "oldValue", "newValue" }) |name| if (params.object.get(name)) |value| try out.print(arena, " {s}", .{value.string});
            }
            if (std.mem.count(u8, out.items, "\n") + @intFromBool(out.items.len > 0) >= wanted) break;
        }
        self.told = fx.rec.log.items.len;
        try testing.expectEqualStrings(expected, out.items);
    }
};

const no_frame = "Frame not found for the given storage id";

test "DOMStorage: an area is read by the origin or the key of a frame that has it" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    const tab: Tab = .first(&fx);
    const client: Client = .{ .tab = tab };
    try tab.go("/page");
    try tab.run("localStorage.a = '1'; localStorage.b = '2'; localStorage.setItem('l', '\\ud800'); localStorage.removeItem('l'); sessionStorage.s = 'x'");
    const key = try tab.format("{s}/", .{fx.origin});
    const elsewhere = "http://localhost:1";
    // Enabled or not.
    try testing.expectEqualStrings("a=1 b=2", try client.items(.{ .securityOrigin = fx.origin }));
    _ = try tab.ok("DOMStorage.enable", .{});
    try testing.expectEqualStrings("a=1 b=2", try client.items(.{ .securityOrigin = fx.origin }));
    try testing.expectEqualStrings("a=1 b=2", try client.items(.{ .storageKey = key }));
    // The key is the one that counts.
    try testing.expectEqualStrings("a=1 b=2", try client.items(.{ .storageKey = key, .securityOrigin = elsewhere }));
    try testing.expectEqualStrings("s=x", try client.items(.{ .storageKey = key, .isLocalStorage = false }));
    for ([_]Id{ .{ .securityOrigin = key }, .{ .storageKey = fx.origin }, .{ .storageKey = elsewhere ++ "/" }, .{ .securityOrigin = elsewhere }, .{ .storageKey = "x" }, .{} }) |id| {
        try tab.refused("DOMStorage.getDOMStorageItems", .{ .storageId = id }, -32000, no_frame);
        try tab.refused("DOMStorage.setDOMStorageItem", .{ .storageId = id, .key = "a", .value = "2" }, -32000, no_frame);
        try tab.refused("DOMStorage.removeDOMStorageItem", .{ .storageId = id, .key = "a" }, -32000, no_frame);
        try tab.refused("DOMStorage.clear", .{ .storageId = id }, -32000, no_frame);
    }
    try testing.expectEqualStrings("a=1 b=2", try client.items(.{ .storageKey = key }));
    // A document without an origin has none.
    _ = try tab.ok("Page.navigate", .{ .url = "data:text/html,x" });
    try fx.settle();
    try tab.refused("DOMStorage.getDOMStorageItems", .{ .storageId = Id{ .storageKey = key } }, -32000, no_frame);
    try tab.refused("DOMStorage.getDOMStorageItems", .{ .storageId = Id{ .securityOrigin = "null" } }, -32000, no_frame);
}

test "DOMStorage: a frame of another site has an area of its own, named by the page's site too" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    const tab: Tab = .first(&fx);
    var client: Client = .{ .tab = tab };
    try tab.go("/page");
    _ = try tab.ok("DOMStorage.enable", .{});
    const port = fx.site.listener.port();
    try tab.expect("there", try tab.format("new Promise(r => {{ f = document.createElement('iframe'); f.onload = () => r('there'); f.src = 'http://localhost:{d}/other'; document.body.append(f) }})", .{port}));
    const tree = try tab.ok("Page.getFrameTree", .{});
    const frame = cdp.stringAt(cdp.at(tree, "frameTree.childFrames").?.array.items[0], "frame.id").?;
    const world = cdp.at(try tab.ok("Page.createIsolatedWorld", .{ .frameId = frame }), "executionContextId").?.integer;
    try tab.runIn(world, "localStorage.f = 'x'; sessionStorage.f = 'y'");
    const own = try tab.format("http://localhost:{d}/", .{port});
    const partitioned = try tab.format("http://localhost:{d}/^0http://127.0.0.1", .{port});
    try tab.refused("DOMStorage.getDOMStorageItems", .{ .storageId = Id{ .storageKey = own } }, -32000, no_frame);
    try testing.expectEqualStrings("f=x", try client.items(.{ .storageKey = partitioned }));
    try testing.expectEqualStrings("f=y", try client.items(.{ .securityOrigin = own[0 .. own.len - 1], .isLocalStorage = false }));
    try client.hears("Added local f x\nAdded session f y");
}

test "DOMStorage: a client hears of each change of its tab's areas, another tab's and another client's among them" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    const tab: Tab = .first(&fx);
    var client: Client = .{ .tab = tab };
    try tab.go("/page");
    try tab.run("localStorage.before = '1'");
    try client.hears("");
    _ = try tab.ok("DOMStorage.enable", .{});
    _ = try tab.ok("DOMStorage.enable", .{});
    for ([_][2][]const u8{
        .{ "localStorage.c = '3'", "Added local c 3" },
        .{ "localStorage.c = '3'", "" },
        .{ "localStorage.c = '4'", "Updated local c 3 4" },
        .{ "localStorage.removeItem('c')", "Removed local c" },
        .{ "localStorage.removeItem('c')", "" },
        .{ "sessionStorage.t = 'y'", "Added session t y" },
        .{ "sessionStorage.clear()", "sCleared session" },
        .{ "sessionStorage.clear()", "" },
        .{ "try { localStorage.big = 'x'.repeat(6e6) } catch {}", "" },
    }) |case| {
        errdefer std.debug.print("{s}\n", .{case[0]});
        try tab.run(case[0]);
        try client.hears(case[1]);
    }
    // Another tab's local storage is this one's too, and its session storage is not.
    const other = try tab.beside("/other");
    var second: Client = .{ .tab = other, .told = fx.rec.log.items.len };
    try other.run("localStorage.o = '1'; sessionStorage.o = '1'; localStorage.o = '2'");
    try client.hears("Added local o 1\nUpdated local o 1 2");
    try second.hears("");
    _ = try other.ok("DOMStorage.enable", .{});
    try tab.run("localStorage.o = '3'; sessionStorage.o = '3'");
    try client.hears("Updated local o 2 3\nAdded session o 3");
    try second.hears("Updated local o 2 3");
    // The domain stays enabled in the next page, and until the client is done with it.
    try tab.go("/other");
    try client.hears("");
    try tab.run("localStorage.n = '1'");
    try client.hears("Added local n 1");
    _ = try tab.ok("DOMStorage.disable", .{});
    try tab.run("localStorage.n = '2'");
    try second.hears("Added local n 1\nUpdated local n 1 2");
    try client.hears("");
}

test "DOMStorage: what a client writes is there for the page, which hears of it" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    const tab: Tab = .first(&fx);
    var client: Client = .{ .tab = tab };
    try tab.go("/page");
    _ = try tab.ok("DOMStorage.enable", .{});
    try tab.run("told = []; onstorage = e => told.push([e.key, e.oldValue, e.newValue, e.url == location.href, e.storageArea == localStorage].join())");
    const id: Id = .{ .storageKey = try tab.format("{s}/", .{fx.origin}) };
    _ = try tab.ok("DOMStorage.setDOMStorageItem", .{ .storageId = id, .key = "d", .value = "5" });
    try client.hears("Added local d 5");
    try tab.expect("5", "localStorage.d");
    _ = try tab.ok("DOMStorage.setDOMStorageItem", .{ .storageId = id, .key = "d", .value = "5" });
    _ = try tab.ok("DOMStorage.setDOMStorageItem", .{ .storageId = id, .key = "d", .value = "6" });
    try client.hears("Updated local d 5 6");
    _ = try tab.ok("DOMStorage.removeDOMStorageItem", .{ .storageId = id, .key = "d" });
    _ = try tab.ok("DOMStorage.removeDOMStorageItem", .{ .storageId = id, .key = "d" });
    try client.hears("Removed local d");
    _ = try tab.ok("DOMStorage.setDOMStorageItem", .{ .storageId = Id{ .storageKey = id.storageKey, .isLocalStorage = false }, .key = "e", .value = "7" });
    _ = try tab.ok("DOMStorage.clear", .{ .storageId = Id{ .storageKey = id.storageKey, .isLocalStorage = false } });
    _ = try tab.ok("DOMStorage.clear", .{ .storageId = id });
    try client.hears("Added session e 7\nsCleared session");
    try tab.expect("d,,5,true,true;d,5,6,true,true;d,6,,true,true;e,,7,true,false;,,,true,false", "new Promise(r => { const l = () => told.length == 5 ? r(told.join(';')) : setTimeout(l, 1); l() })");
    // There is no room, and the client hears that.
    const big = try testing.allocator.alloc(u8, 6 * 1024 * 1024);
    defer testing.allocator.free(big);
    @memset(big, 'x');
    try tab.refused("DOMStorage.setDOMStorageItem", .{ .storageId = id, .key = "big", .value = big }, -32000, "The storage of this origin has no room for the value");
    try tab.expect("0", "localStorage.length");
    try client.hears("");
}
