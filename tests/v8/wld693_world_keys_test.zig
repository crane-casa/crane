//! Lane wld693 (GitHub #693): the private keys isolated worlds hang on other
//! realms' objects must not outlive the worlds and world realms that made
//! them.
//!
//! protocol_worlds draws two kinds of edge as private properties:
//! - a LINK: an object's wrapper in its relevant realm (R) holds the object's
//!   wrapper in another world (W), so a world's expandos live as long as the
//!   object does (protocol_worlds.linkWrappers);
//! - a MIRROR: a promise or a FrozenArray's array of one world holds the
//!   promise or frozen array another world's realm reads for it, so that
//!   realm reads the same one every time (protocol_worlds.keepMirror).
//! Until this lane the keys were named per world (`crane:world:wrapper:<world
//! id>`) and per world realm (`crane:world-mirror:<realm key>`), and made with
//! v8::Private::ForApi, which registers each name in the isolate's API
//! private-symbol table for the isolate's life. The world realm's end took
//! the properties off; V8's table kept every name. Automation (CDP's
//! Page.createIsolatedWorld, the MCP server) makes a utility world per frame
//! and a world realm per navigation, so a long session grew the table
//! without bound.
//!
//! The first test counts V8's used heap after full collections (docs/lessons/
//! testing-a-handle-or-heap-count-reads-after-a-collection.md) across 1,000
//! worlds, each made for a page, linked to one of the page's objects and
//! reading a promise and a frozen array of it, then ended with the page; and
//! across 1,000 that do none of it (the control: whatever else a page and a
//! world leave is in both). What the edges leave over the control, per world,
//! must be less than one key's worth.
//!
//! The second counts V8's API private-symbol registry itself, from a heap
//! snapshot (v8_Debug_ApiPrivateSymbolCount): the same 1,000 worlds must add
//! no name to it.
//!
//! The others pin what a world's end must still do, before and after the
//! keys changed: two worlds on one realm each keep their own wrapper and
//! their own mirrors, across a collection; a world realm that ends while its
//! mirror waits takes only its own entry off the source, and the same world
//! made again for the next page gets a mirror of its own; a world ended
//! while its script still holds the page's objects leaves nothing of it.
//!
//! Real V8, a real agent and Window realms of it, as tests/v8/
//! sop673_same_object_keys_test.zig; a BrowserScope of the test's own, as
//! tests/v8/worlds2_world_owner_edges_test.zig, so the worlds it makes are
//! its Browser's alone.

const std = @import("std");
const test_process = @import("test_process.zig");
const testing = std.testing;
const runtime = @import("runtime");
const protocol = @import("engine");
const interfaces = @import("interfaces");
const ffi = @import("v8").ffi;

const WindowHost = struct {
    fn createGlobalObject(r: runtime.Context, global_this: runtime.JSValue, host: ?*anyopaque) ?*runtime.Instance {
        _ = global_this;
        _ = host;
        return interfaces.Window.init(std.heap.c_allocator, r) catch null;
    }
};

const Reports = struct {
    count: usize = 0,

    fn report(host: ?*anyopaque, info: *const protocol.ErrorInfo) void {
        const self: *Reports = @ptrCast(@alignCast(host.?));
        self.count += 1;
        std.debug.print("reported: {s}\n", .{info.message});
    }

    fn reporter(self: *Reports) protocol.Reporter {
        return .{ .report = report, .host = self };
    }
};

const no_hooks: protocol.HostHooks = .{};

const HeapStatistics = @typeInfo(@TypeOf(protocol.heapStatistics)).@"fn".return_type.?;

/// Run `source` in `realm`; it must complete with `expected`, nothing
/// reported.
fn expectIn(realm: runtime.Context, source: []const u8, expected: []const u8) !void {
    var reports: Reports = .{};
    const got = protocol.evaluateClassicScriptToString(realm, .{ .utf8 = source }, "", null, testing.allocator, reports.reporter()) catch |err| {
        std.debug.print("evaluating failed ({s}, {d} reported): {s}\n", .{ @errorName(err), reports.count, source });
        return err;
    };
    defer testing.allocator.free(got);
    try testing.expectEqual(@as(usize, 0), reports.count);
    if (!std.mem.eql(u8, expected, got)) std.debug.print("{s}\n  -> {s}\n", .{ source, got });
    try testing.expectEqualStrings(expected, got);
}

fn expectOk(realm: runtime.Context, source: []const u8) !void {
    try expectIn(realm, source, "ok");
}

/// The platform object `source` completes with in `realm` (BORROWED: the
/// realm's script keeps it).
fn instanceIn(realm: runtime.Context, source: []const u8) !*runtime.Instance {
    var reports: Reports = .{};
    const held = try protocol.evaluateClassicScript(realm, .{ .utf8 = source }, "", null, reports.reporter());
    defer held.release();
    try testing.expectEqual(@as(usize, 0), reports.count);
    return protocol.convertToPlatformObject(realm, held.value) orelse error.NotAPlatformObject;
}

/// `instance` given to `realm`'s script as `globalThis.<name>`: wrapped in
/// that realm's world - for a world realm, the world's wrapper W, which
/// protocol_worlds.wrapped links to the object's relevant-realm wrapper R.
fn giveTo(realm: runtime.Context, name: []const u8, instance: *runtime.Instance) !void {
    var reports: Reports = .{};
    const global = try protocol.evaluateClassicScript(realm, .{ .utf8 = "globalThis" }, "", null, reports.reporter());
    defer global.release();
    try testing.expectEqual(@as(usize, 0), reports.count);
    try protocol.setProperty(realm, global.value, name, .{ .instance = instance });
}

/// Give `to`'s global a property `name` whose value is `source` evaluated in
/// `from` (as tests/v8/sop673_same_object_keys_test.zig does).
fn share(from: runtime.Context, source: []const u8, to: runtime.Context, name: []const u8) !void {
    var reports: Reports = .{};
    const value = try protocol.evaluateClassicScript(from, .{ .utf8 = source }, "", null, reports.reporter());
    defer value.release();
    const global = try protocol.evaluateClassicScript(to, .{ .utf8 = "globalThis" }, "", null, reports.reporter());
    defer global.release();
    try testing.expectEqual(@as(usize, 0), reports.count);
    try protocol.defineOwnProperty(to, global.value, name, value.value, .{ .writable = true, .enumerable = false, .configurable = true });
}

/// A Browser scope of the test's own, an agent and one realm of it that
/// lives for the test (`home`: the realm the collections run in, while the
/// pages and worlds under test come and go).
const Page = struct {
    scope: *runtime.BrowserScope,
    agent: *protocol.Agent,
    home: runtime.Context,
    /// The next world id to give out (0 is the main world).
    next_world: protocol.WorldId = 1,

    fn open() !Page {
        test_process.start();
        const scope = try std.heap.c_allocator.create(runtime.BrowserScope);
        errdefer std.heap.c_allocator.destroy(scope);
        scope.* = runtime.BrowserScope.init(std.heap.c_allocator);
        errdefer scope.deinit();
        const agent = try protocol.createAgent(.{ .can_block = false, .from_snapshot = false, .hooks = &no_hooks, .host = null, .allocator = std.heap.c_allocator });
        errdefer protocol.destroyAgent(agent);
        const home = try windowRealm(scope, agent);
        var page: Page = .{ .scope = scope, .agent = agent, .home = home };
        errdefer protocol.destroyWindowRealm(home, .global_detached);
        // Whatever the agent's first script, pages and worlds make once is
        // made before any test counts: a page with a world that links and
        // mirrors, ended. (A count of contexts taken before any script ran
        // in `home` was one more than after, whatever the test did.)
        try expectOk(home, "'ok'");
        try page.rounds(2, true);
        try page.collect();
        return page;
    }

    fn close(self: *Page) void {
        protocol.destroyWindowRealm(self.home, .global_detached);
        protocol.destroyAgent(self.agent);
        self.scope.deinit();
        std.heap.c_allocator.destroy(self.scope);
    }

    fn windowRealm(scope: *runtime.BrowserScope, agent: *protocol.Agent) !runtime.Context {
        return protocol.createWindowRealm(&.{
            .agent_cluster_cross_origin_isolated = true,
            .agent = agent,
            .allocator = std.heap.c_allocator,
            .from_snapshot = false,
            .timer = null,
            .origin = "https://wld693.test",
            .browser_scope = scope,
            .create_global_object = WindowHost.createGlobalObject,
        });
    }

    /// A page: a Window realm of the agent.
    fn newPage(self: *Page) !runtime.Context {
        return windowRealm(self.scope, self.agent);
    }

    /// World `id`'s realm for `page`.
    fn world(page: runtime.Context, id: protocol.WorldId) !runtime.Context {
        return protocol.createWorldRealm(page, &.{ .world = id, .name = "__wld693__" });
    }

    /// `count` pages made, each with a world of a new id, its event `ev`
    /// made, and ended - its world with it. With `edges`, the world is
    /// handed `ev` (a link: its W to the page's R) and reads its data, a
    /// promise of the page's, and its ports, a frozen array of the page's
    /// (two mirrors, each kept on its source).
    fn rounds(self: *Page, count: usize, comptime edges: bool) !void {
        for (0..count) |_| {
            const page = try self.newPage();
            defer protocol.destroyWindowRealm(page, .global_detached);
            const in_world = try world(page, self.next_world);
            self.next_world += 1;
            try expectOk(page, "globalThis.ev = new MessageEvent('m', { data: new Promise(() => {}), ports: [] }); 'ok'");
            if (edges) {
                try giveTo(in_world, "ev", try instanceIn(page, "ev"));
                try expectIn(in_world, "[ev.data instanceof Promise, Object.isFrozen(ev.ports)].join()", "true,true");
            } else {
                try expectIn(in_world, "[typeof ev, Object.isFrozen([])].join()", "undefined,false");
            }
        }
    }

    /// A microtask checkpoint and two full collections, three times: what
    /// the ended realms left - their contexts, the wrappers their finalizers
    /// free - is gone, and what is left is what something still holds.
    fn collect(self: *Page) !void {
        const Collect = struct {
            fn steps(data: ?*anyopaque) void {
                protocol.requestGarbageCollection(@ptrCast(@alignCast(data.?)));
            }
        };
        for (0..3) |_| {
            try protocol.performMicrotaskCheckpoint(self.agent);
            try protocol.runInRealm(self.home, Collect.steps, self.agent);
        }
    }

    fn usedAfterCollection(self: *Page) !HeapStatistics {
        try self.collect();
        return protocol.heapStatistics(self.agent);
    }

    /// How many private symbols V8's API registry holds - the table
    /// Private::ForApi registers each name in for the isolate's life - from
    /// a heap snapshot (v8_Debug_ApiPrivateSymbolCount); -1 when V8's
    /// snapshot does not name the table.
    fn apiPrivateSymbols(self: *Page) !i64 {
        const Count = struct {
            agent: *protocol.Agent,
            count: i64 = -1,

            fn steps(data: ?*anyopaque) void {
                const out: *@This() = @ptrCast(@alignCast(data.?));
                out.count = ffi.v8_Debug_ApiPrivateSymbolCount(@ptrCast(@alignCast(out.agent)));
            }
        };
        try self.collect();
        var count: Count = .{ .agent = self.agent };
        try protocol.runInRealm(self.home, Count.steps, &count);
        return count.count;
    }

    /// The native contexts V8 holds for the agent, after collections.
    fn contextsAfterCollection(self: *Page) !usize {
        try self.collect();
        var count: usize = 0;
        ffi.v8_Isolate_GetContextCounts(@ptrCast(@alignCast(self.agent)), &count, null);
        return count;
    }
};

const worlds = 1_000;

/// Less than one key a world: a private symbol and its internalized name are
/// more than 64 bytes on the heap before the registry's own slot for them
/// (tests/v8/sop673_same_object_keys_test.zig measured about 80 bytes a key).
const bytes_per_world_bar = 64;

test "1,000 isolated worlds that each link a wrapper and mirror a promise and a frozen array leave V8's heap no larger than 1,000 that do none of it" {
    var page = try Page.open();
    defer page.close();
    // Whatever the first pages and worlds of an agent make once (templates,
    // the keys every world shares) is made before the baseline.
    try page.rounds(20, false);
    try page.rounds(20, true);
    const base = try page.usedAfterCollection();

    try page.rounds(worlds, false);
    const after_plain = try page.usedAfterCollection();

    try page.rounds(worlds, true);
    const after_edges = try page.usedAfterCollection();

    const plain_growth = @as(i64, @intCast(after_plain.used)) - @as(i64, @intCast(base.used));
    const edges_growth = @as(i64, @intCast(after_edges.used)) - @as(i64, @intCast(after_plain.used));
    const per_world = @divTrunc(edges_growth - plain_growth, worlds);
    std.debug.print("used heap {d} at the baseline; +{d} after {d} worlds with no edges, +{d} after {d} that link and mirror\n", .{ base.used, plain_growth, worlds, edges_growth, worlds });
    std.debug.print("{d} bytes a world over the control (bar {d})\n", .{ per_world, bytes_per_world_bar });
    std.debug.print("realms {d}, {d}, {d}; detached {d}, {d}, {d}\n", .{ base.realm_count, after_plain.realm_count, after_edges.realm_count, base.detached_realm_count, after_plain.detached_realm_count, after_edges.detached_realm_count });
    // Every ended page and world is gone: the comparison is of what they
    // left, not of realms the collections had yet to take.
    try testing.expectEqual(base.realm_count, after_plain.realm_count);
    try testing.expectEqual(base.realm_count, after_edges.realm_count);
    try testing.expect(per_world < bytes_per_world_bar);
}

test "1,000 isolated worlds that each link a wrapper and mirror a promise and a frozen array add no name to V8's API private-symbol registry" {
    var page = try Page.open();
    defer page.close();
    // The names every world shares are made by the first worlds.
    try page.rounds(20, true);
    const before = try page.apiPrivateSymbols();
    try page.rounds(worlds, true);
    const after = try page.apiPrivateSymbols();
    std.debug.print("V8's API private symbols: {d} before, {d} after {d} worlds that link and mirror\n", .{ before, after, worlds });
    // The count is V8's own: its heap snapshot names the registry.
    try testing.expect(before >= 0);
    try testing.expectEqual(before, after);
}

/// Each world marks what it reads of `ev` - its wrapper and its data's
/// promise - with its name, and keeps a weak reference to its ports' array,
/// which is frozen and takes no mark: the reference still reaches the array
/// after a collection only if something else kept it.
const mark_edges = "(() => {{ ev.who = '{s}'; ev.data.who = '{s}'; globalThis.portsRef = new WeakRef(ev.ports); " ++
    "return [ev.data === ev.data, ev.ports === ev.ports, Object.isFrozen(ev.ports)].join(); }})()";
const read_marks = "[ev.who, ev.data.who, portsRef.deref() === ev.ports].join()";

/// The page's event's data and ports as another realm (home) reads them once
/// the page's worlds ended: a promise of the page's realm (`instanceof` the
/// reader's Promise would answer false) and the page's empty frozen array,
/// with none of a world's marks. (They are shared before the page's frame
/// goes: in this file's realms - made with no host, document or navigable -
/// a detached page's MessageEvent getters throw "Illegal invocation", with or
/// without a world, though a page's removed frame's event reads in the crane,
/// as in Chrome, Firefox and Safari.)
const kept_as_the_page_made_it = "[typeof data.then, typeof data.who, Object.isFrozen(ports), ports.length].join()";
const keep_from_home = "globalThis.data = ev.data; globalThis.ports = ev.ports; 'ok'";
const drop_from_home = "delete globalThis.data; delete globalThis.ports; 'ok'";

test "two worlds on one page each keep their own wrapper and their own mirrors of the page's object across a collection, and both go with the page" {
    var page = try Page.open();
    defer page.close();
    const contexts_before = try page.contextsAfterCollection();

    const main = try page.newPage();
    var main_live = true;
    defer if (main_live) protocol.destroyWindowRealm(main, .global_detached);
    try expectOk(main, "globalThis.ev = new MessageEvent('m', { data: new Promise(() => {}), ports: [] }); 'ok'");
    const ev = try instanceIn(main, "ev");
    const one = try Page.world(main, 1);
    const two = try Page.world(main, 2);
    var buffer: [512]u8 = undefined;
    for ([_]runtime.Context{ one, two }, [_][]const u8{ "one", "two" }) |realm, who| {
        try giveTo(realm, "ev", ev);
        try expectIn(realm, try std.fmt.bufPrint(&buffer, mark_edges, .{ who, who }), "true,true,true");
        // The world's script lets go of all of it: only the page's object,
        // its data and its ports keep the world's wrapper and mirrors now.
        try expectOk(realm, "delete globalThis.ev; 'ok'");
    }
    _ = try page.contextsAfterCollection();
    // Each world reads its own, as it left them; the page reads its own.
    try giveTo(one, "ev", ev);
    try giveTo(two, "ev", ev);
    try expectIn(one, read_marks, "one,one,true");
    try expectIn(two, read_marks, "two,two,true");
    try expectIn(main, "[typeof ev.who, typeof ev.data.who].join()", "undefined,undefined");

    // The page's frame goes: both worlds end with it. The page's event's
    // data and ports - kept by the home realm, as anything a browser keeps of
    // a page after it goes might keep them - live on, with the page's
    // context, and keep nothing of either world.
    try share(main, "ev", page.home, "ev");
    try expectOk(page.home, keep_from_home);
    try expectOk(page.home, "delete globalThis.ev; 'ok'");
    protocol.detachWindowRealm(main);
    try testing.expectEqual(contexts_before + 1, try page.contextsAfterCollection());
    try expectIn(page.home, kept_as_the_page_made_it, "function,undefined,true,0");
    try expectOk(page.home, drop_from_home);
    main_live = false;
    protocol.destroyWindowRealm(main, .global_detached);
    try testing.expectEqual(contexts_before, try page.contextsAfterCollection());
}

test "a world realm that ends while its mirror of a promise waits takes only its own mirror off the promise, and the same world made for the next page gets a mirror of its own" {
    var page = try Page.open();
    defer page.close();
    // The promise is the home realm's, and outlives every page below.
    try expectOk(page.home, "globalThis.pending = new Promise((resolve) => { globalThis.settle = resolve; }); 'ok'");
    const contexts_before = try page.contextsAfterCollection();

    // Two pages, each with world 1, each world reading the same promise
    // through its page's event: two mirrors on one source.
    var pages: [3]?runtime.Context = .{ null, null, null };
    defer for (pages) |maybe| if (maybe) |p| protocol.destroyWindowRealm(p, .global_detached);
    var in_world: [3]runtime.Context = undefined;
    const watch = "globalThis.seen = []; ev.data.then((v) => {{ seen.push(v); }}); ev.data.who = '{s}'; String(ev.data === ev.data)";
    var buffer: [256]u8 = undefined;
    for (0..2) |i| {
        const p = try page.newPage();
        pages[i] = p;
        in_world[i] = try Page.world(p, 1);
        try share(page.home, "pending", p, "pending");
        try expectOk(p, "globalThis.ev = new MessageEvent('m', { data: pending }); 'ok'");
        try giveTo(in_world[i], "ev", try instanceIn(p, "ev"));
        try expectIn(in_world[i], try std.fmt.bufPrint(&buffer, watch, .{if (i == 0) "first" else "second"}), "true");
    }
    try testing.expectEqual(contexts_before + 4, try page.contextsAfterCollection());

    // The first page ends while its world's mirror waits: the world's
    // context goes, with nothing of it left on the promise.
    protocol.destroyWindowRealm(pages[0].?, .global_detached);
    pages[0] = null;
    try testing.expectEqual(contexts_before + 2, try page.contextsAfterCollection());
    // The other page's world still reads its own mirror.
    try expectIn(in_world[1], "[ev.data.who, ev.data === ev.data].join()", "second,true");

    // World 1 again, for a third page: a mirror of its own, not the ended
    // realm's.
    const third = try page.newPage();
    pages[2] = third;
    in_world[2] = try Page.world(third, 1);
    try share(page.home, "pending", third, "pending");
    try expectOk(third, "globalThis.ev = new MessageEvent('m', { data: pending }); 'ok'");
    try giveTo(in_world[2], "ev", try instanceIn(third, "ev"));
    try expectIn(in_world[2], "globalThis.seen = []; ev.data.then((v) => { seen.push(v); }); [typeof ev.data.who, ev.data === ev.data].join()", "undefined,true");

    // The promise settles: each live world's mirror settles with it, and the
    // ended realm's reaction finds nothing to do.
    try expectOk(page.home, "settle(7); 'ok'");
    try protocol.performMicrotaskCheckpoint(page.agent);
    try protocol.performMicrotaskCheckpoint(page.agent);
    try expectIn(in_world[1], "seen.join()", "7");
    try expectIn(in_world[2], "seen.join()", "7");
    try testing.expectEqual(contexts_before + 4, try page.contextsAfterCollection());
}

test "a world ended while its script still holds the page's object, its promise and its frozen array leaves nothing of the world behind" {
    var page = try Page.open();
    defer page.close();
    const contexts_before = try page.contextsAfterCollection();

    const main = try page.newPage();
    var main_live = true;
    defer if (main_live) protocol.destroyWindowRealm(main, .global_detached);
    try expectOk(main, "globalThis.ev = new MessageEvent('m', { data: new Promise(() => {}), ports: [] }); 'ok'");
    const one = try Page.world(main, 1);
    try giveTo(one, "ev", try instanceIn(main, "ev"));
    // Mid-use: the world's script holds the wrapper, the mirrors and a
    // reaction on its promise when its realm ends.
    try expectOk(one, "globalThis.held = [ev, ev.data, ev.ports, ev.data.then(() => {})]; ev.who = 'one'; 'ok'");
    try testing.expectEqual(contexts_before + 2, try page.contextsAfterCollection());

    // The home realm keeps the page's data and ports past the page (as in
    // the test above); the world's context goes, the page's stays with them.
    try share(main, "ev", page.home, "ev");
    try expectOk(page.home, keep_from_home);
    try expectOk(page.home, "delete globalThis.ev; 'ok'");
    protocol.detachWindowRealm(main);
    try testing.expectEqual(contexts_before + 1, try page.contextsAfterCollection());
    // The page's own data and ports are as it made them.
    try expectIn(page.home, kept_as_the_page_made_it, "function,undefined,true,0");
    try expectOk(page.home, drop_from_home);
    main_live = false;
    protocol.destroyWindowRealm(main, .global_detached);
    try testing.expectEqual(contexts_before, try page.contextsAfterCollection());
}
