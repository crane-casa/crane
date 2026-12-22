//! The wrapper cache's map after a burst of wrappers, and inside a make-and-drop loop (lane retain1,
//! queue 87; wrapper_cache.zig `shrinkMapIfSparse`).
//!
//! The realm's cache keeps one slot (17 bytes) per live non-node wrapper. A page that once held 26,214
//! of them at once - the perf suite's dom.event-ctor row does, between two young collections - grew
//! its map to 65,536 slots, and the map never came below them: 1.1 MB, every page of it written (lane
//! retain1, 2026-12-01: mincore 1,104 KiB resident of the 1,114,136-byte block on chat2 and server1,
//! the same under libc's malloc), 6-7% of the attributes page's steady footprint. Blink keeps no map
//! for the main world at all (the wrapper is a field of the ScriptWrappable), and WTF::HashTable and
//! V8's ObjectHashTable shrink down to 8 and 16 slots. A floor of 256 slots cost 2.1% instructions on
//! dom.event-ctor: a make-and-drop loop's map emptied at each young collection and was rebuilt, then
//! regrown. So the map comes down once two whole collection epochs held no burst, and a loop never
//! rebuilds it; a page that goes quiet makes no second epoch, and its map comes down at the host's
//! critical memory-pressure notice (node650, GitHub #650).

const std = @import("std");
const test_process = @import("test_process.zig");
const testing = std.testing;
const runtime = @import("runtime");
const protocol = @import("engine");
const interfaces = @import("interfaces");
const ffi = @import("v8").ffi;
const WrapperCache = @import("v8").WrapperCache;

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

const Page = struct {
    agent: *protocol.Agent,
    realm: runtime.Context,

    fn open() !Page {
        test_process.start();
        const agent = try protocol.createAgent(.{ .can_block = false, .from_snapshot = false, .hooks = &test_process.no_hooks, .host = null, .allocator = std.heap.c_allocator });
        errdefer protocol.destroyAgent(agent);
        return openIn(agent);
    }

    /// Another window's realm of `agent`, which has its own cache.
    fn openIn(agent: *protocol.Agent) !Page {
        const realm = try protocol.createWindowRealm(&.{
            .agent_cluster_cross_origin_isolated = true,
            .agent = agent,
            .allocator = std.heap.c_allocator,
            .from_snapshot = false,
            .timer = null,
            .origin = "https://retain1.test",
            .global_this = .new_window_proxy,
            .create_global_object = WindowHost.createGlobalObject,
        });
        return .{ .agent = agent, .realm = realm };
    }

    fn close(self: Page) void {
        protocol.destroyWindowRealm(self.realm, .global_detached);
        protocol.destroyAgent(self.agent);
    }

    fn isolate(self: Page) *ffi.Isolate {
        // The adapter's Agent is the isolate (protocol.zig isolateOf).
        return @ptrCast(@alignCast(self.agent));
    }

    fn enter(self: Page) bool {
        const entered = ffi.v8_Isolate_GetCurrent() != self.isolate();
        if (entered) ffi.v8_Isolate_Enter(self.isolate());
        return entered;
    }

    fn leave(self: Page, entered: bool) void {
        if (entered) ffi.v8_Isolate_Exit(self.isolate());
    }

    fn run(self: Page, source: []const u8) !void {
        var reports: Reports = .{};
        const got = try protocol.evaluateClassicScript(self.realm, .{ .utf8 = source }, "", null, reports.reporter());
        got.release();
        try testing.expectEqual(@as(usize, 0), reports.count);
    }

    /// One requested full collection, and the finalizers it queued.
    fn oneFullGC(self: Page) void {
        const entered = self.enter();
        defer self.leave(entered);
        ffi.v8_Isolate_RequestGarbageCollection(self.isolate());
    }

    /// Two requested full collections; a forced collection's return runs the finalizers it queued.
    fn fullGC(self: Page) void {
        const entered = self.enter();
        defer self.leave(entered);
        ffi.v8_Isolate_RequestGarbageCollection(self.isolate());
        ffi.v8_Isolate_RequestGarbageCollection(self.isolate());
    }

    /// One young collection, by filling new space, and every finalizer it queued: a binding's return runs them in
    /// slices, and the collection's epoch ends with the last of them.
    fn minorGC(self: Page) void {
        const entered = self.enter();
        defer self.leave(entered);
        ffi.v8_test_Isolate_MinorGC(self.isolate(), 1);
        _ = ffi.v8_Isolate_RunQueuedFinalizers(self.isolate());
    }

    fn minorCollections(self: Page) u64 {
        const entered = self.enter();
        defer self.leave(entered);
        return ffi.v8_Debug_MinorGCCount(self.isolate());
    }

    fn cache(self: Page) !*WrapperCache {
        return @ptrCast(@alignCast(self.realm.getV8WrapperCacheStorage() orelse return error.NoCache));
    }
};

test "the map comes down after a burst of wrappers once the page goes on, below the 65,536 slots it once kept" {
    const page = try Page.open();
    defer page.close();
    const cache = try page.cache();
    // 30,000 Events alive at once: past 32,768 slots' load, so the map takes 65,536.
    try page.run("globalThis.keep = []; for (let i = 0; i < 30000; i++) keep.push(new Event('x')); 0");
    const peak = cache.cache.capacity();
    try testing.expect(cache.cache.count() >= 30000 and peak >= 65536);
    // The burst is dropped and collected: the epoch that ends held it, so nothing is rebuilt yet.
    try page.run("globalThis.keep = null; 0");
    page.fullGC();
    // The page goes on - a few wrappers made and dropped, a collection, twice - with no burst in sight.
    for (0..2) |_| {
        try page.run("for (let i = 0; i < 16; i++) void new Event('y'); 0");
        page.fullGC();
    }
    const after = cache.cache.capacity();
    std.debug.print("the map: {d} slots with the burst alive, {d} after it ({d} entries)\n", .{ peak, after, cache.cache.count() });
    try testing.expect(cache.cache.count() < 64);
    try testing.expect(after <= 1024);
    // The wrappers the realm still has are found by their records.
    try page.run("if (!(new Event('z') instanceof Event)) throw new Error('no Event'); 0");
}

test "a make-and-drop loop does not rebuild its map at each young collection" {
    const page = try Page.open();
    defer page.close();
    const cache = try page.cache();
    // The loop leaves an array young beside each Event, as a page's listener or argument does: a young collection
    // about every 23,000 Events, a burst the map holds below `map_shrink_floor`. An Event alone leaves 16 bytes, its
    // wrapper (node650, GitHub #650: a construction made a string beside it, 40 bytes), so a loop of nothing else is
    // cut every 65,536 Events of V8's first megabyte of new space - past the floor, where the map comes down at once.
    // Warm: whatever the realm makes once, and the map grown to the loop's burst.
    try page.run("globalThis.last = null; for (let i = 0; i < 60000; i++) { last = [i]; void new Event('x'); } 0");
    const shrinks_before = cache.map_shrinks;
    const minor_before = page.minorCollections();
    // One task making and dropping Events: every young collection inside it takes the burst made since
    // the one before, and the records go back at the binding's return into script (the agent's safe
    // point), where the map is asked whether to shrink.
    try page.run("for (let i = 0; i < 400000; i++) { last = [i]; void new Event('x'); } 0");
    const minors = page.minorCollections() - minor_before;
    const shrinks = cache.map_shrinks - shrinks_before;
    std.debug.print("the loop: {d} young collections, {d} map rebuilds, {d} slots\n", .{ minors, shrinks, cache.cache.capacity() });
    try testing.expect(minors >= 4);
    try testing.expect(cache.cache.capacity() <= WrapperCache.map_shrink_floor);
    try testing.expectEqual(@as(u32, 0), shrinks);
}

test "one quiet collection epoch after a burst does not rebuild the map: a full collection that follows a young one ends an epoch the loop had no time to fill" {
    // The test above meets this by the phase of the two collections alone: how soon after a young collection V8
    // asks for a full one depends on what V8 was told the loop's Events hold (lane str652, GitHub #652). Here the
    // two come in that order by hand: a loop's burst, the young collection that takes it, a few Events more, a
    // full collection.
    const page = try Page.open();
    defer page.close();
    const cache = try page.cache();
    try page.run("for (let i = 0; i < 60000; i++) void new Event('x'); 0");
    const slots = cache.cache.capacity();
    try testing.expect(slots > 8 * 1024 and slots <= WrapperCache.map_shrink_floor);
    // New space starts empty, so no young collection of V8's own cuts a burst in two.
    page.minorGC();
    for (0..4) |_| {
        // An eighth of the slots and more: a burst, which the young collection ends with its epoch.
        try page.run("for (let i = 0; i < 12000; i++) void new Event('x'); 0");
        page.minorGC();
        // The epoch the full collection ends holds these few.
        try page.run("for (let i = 0; i < 16; i++) void new Event('y'); 0");
        const shrinks_before = cache.map_shrinks;
        page.fullGC();
        try page.run("for (let i = 0; i < 16; i++) void new Event('y'); 0");
        try testing.expectEqual(shrinks_before, cache.map_shrinks);
        try testing.expectEqual(slots, cache.cache.capacity());
    }
}

test "a critical memory-pressure notice brings the map down at once: a page that goes quiet after a burst never makes the second quiet epoch" {
    const page = try Page.open();
    defer page.close();
    const cache = try page.cache();
    try page.run("globalThis.keep = []; for (let i = 0; i < 30000; i++) keep.push(new Event('x')); 0");
    const peak = cache.cache.capacity();
    try testing.expect(cache.cache.count() >= 30000 and peak >= 65536);
    try page.run("globalThis.keep = null; 0");
    page.oneFullGC();
    // Nothing of the page runs from here: no wrapper is made or dropped, so no epoch can end quiet.
    protocol.notifyMemoryPressure(page.agent, .critical);
    const after = cache.cache.capacity();
    std.debug.print("the notice: {d} slots with the burst alive, {d} after it ({d} entries)\n", .{ peak, after, cache.cache.count() });
    try testing.expect(cache.cache.count() < 64);
    try testing.expect(after <= 1024);
    // The wrappers the realm still has are found by their records.
    try page.run("if (!(new Event('z') instanceof Event)) throw new Error('no Event'); 0");
}

test "a critical memory-pressure notice brings down the map of every realm of its agent, one grown past map_shrink_floor in the same call" {
    const page = try Page.open();
    defer page.close();
    const other = try Page.openIn(page.agent);
    defer protocol.destroyWindowRealm(other.realm, .global_detached);
    const cache = try other.cache();
    try testing.expect(cache != try page.cache());
    // 60,000 at once: past 65,536 slots' load.
    try other.run("globalThis.keep = []; for (let i = 0; i < 60000; i++) keep.push(new Event('x')); 0");
    try testing.expect(cache.cache.capacity() > WrapperCache.map_shrink_floor);
    try other.run("globalThis.keep = null; 0");
    page.oneFullGC();
    protocol.notifyMemoryPressure(page.agent, .critical);
    std.debug.print("the notice, another realm: {d} slots ({d} entries)\n", .{ cache.cache.capacity(), cache.cache.count() });
    try testing.expect(cache.cache.count() < 64);
    try testing.expect(cache.cache.capacity() <= 1024);
}

/// A quiet realm's map: 60 Events alive at once have made it 128 slots, and once they are dropped it holds few enough
/// wrappers to be sparse - at the smallest size a rebuild can give it.
fn smallMap(page: Page) !*WrapperCache {
    const cache = try page.cache();
    try page.run("globalThis.keep = []; for (let i = 0; i < 60; i++) keep.push(new Event('x')); 0");
    try page.run("globalThis.keep = null; 0");
    // Three epochs: the burst's, and two quiet ones.
    for (0..3) |_| {
        page.fullGC();
        try page.run("for (let i = 0; i < 4; i++) void new Event('y'); 0");
    }
    page.fullGC();
    std.debug.print("a small realm: {d} slots, {d} entries, {d} rebuilds\n", .{ cache.cache.capacity(), cache.cache.count(), cache.map_shrinks });
    try testing.expectEqual(@as(u32, 128), cache.cache.capacity());
    try testing.expect(cache.cache.count() <= cache.cache.capacity() / 8);
    return cache;
}

test "a realm with a handful of wrappers does not rebuild its map at each record freed: a rebuild that would not make it smaller is none" {
    const page = try Page.open();
    defer page.close();
    const cache = try smallMap(page);
    const shrinks = cache.map_shrinks;
    for (0..20) |_| {
        try page.run("for (let i = 0; i < 4; i++) void new Event('y'); 0");
        page.fullGC();
    }
    try testing.expectEqual(shrinks, cache.map_shrinks);
}

test "a critical memory-pressure notice returns in a realm with a handful of wrappers, and a second one rebuilds nothing" {
    const page = try Page.open();
    defer page.close();
    const cache = try smallMap(page);
    protocol.notifyMemoryPressure(page.agent, .critical);
    const shrinks = cache.map_shrinks;
    protocol.notifyMemoryPressure(page.agent, .critical);
    try testing.expectEqual(shrinks, cache.map_shrinks);
    try testing.expectEqual(@as(u32, 128), cache.cache.capacity());
}
