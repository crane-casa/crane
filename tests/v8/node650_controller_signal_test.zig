//! GitHub #650: what `new AbortController().signal` ties its two objects together with.
//!
//! The controller keeps its signal, and script hands the signal out: to a fetch, to a stream, to a listener. The tie was
//! three properties: one that the controller's impl put on its wrapper, one that the generated cache put there, and one back
//! from the signal's wrapper to the controller's. Each moves its wrapper to another map, so V8 takes neither object for an
//! untouched one any more, and the first read of a signal cost 18,000 instructions of the 20,500 that
//! `new AbortController().signal` took; Chrome 160 takes 3,900 for both.
//!
//! What this file pins:
//! - the tie is one place in the controller's wrapper, and neither wrapper has a property for it;
//! - a signal lives as long as its controller, whoever reads it and when;
//! - a controller lives as long as script names it: a signal that is kept keeps none, as in the browsers;
//! - both go with the young collection that finds them dropped, and an isolated world's read ties them as before.

const std = @import("std");
const builtin = @import("builtin");
const testing = std.testing;
const runtime = @import("runtime");
const engine = @import("engine");
const v8 = @import("v8");
const ffi = v8.ffi;
const wrapper_cache = v8.wrapper_cache_mod;
const page_mod = @import("evt657_page.zig");
const Page = page_mod.Page;
const ok = page_mod.ok;
const DeferredTeardown = runtime.gc.DeferredTeardown;

fn isolateOf(page: *const Page) *ffi.Isolate {
    return @ptrCast(@alignCast(page.agent));
}

fn liveObjects(page: *const Page) usize {
    return page.browser.slab.stats().currently_allocated;
}

fn safePoint(page: *const Page) void {
    _ = ffi.v8_Isolate_RunQueuedFinalizers(isolateOf(page));
}

fn fullGC(page: *const Page) void {
    ffi.v8_Isolate_RequestGarbageCollection(isolateOf(page));
    safePoint(page);
}

test "node650: a controller's signal is tied to it by a place in the controller's wrapper, and by no property of either" {
    var page = try Page.make();
    defer page.end();
    try ok(page.realm, "globalThis.kept = [new AbortController()]; kept[0].signal.aborted === false ? 'ok' : 'aborted'");
    const writes = ffi.v8_Isolate_GetSameObjectEdgeWrites(isolateOf(&page));
    const links = if (comptime builtin.mode == .debug) (try page.record()).read_path_counts.same_object_links else 0;
    try ok(page.realm,
        \\for (let i = 0; i < 100; i++) { const c = new AbortController(); kept.push(c); if (c.signal !== c.signal || !(c.signal instanceof AbortSignal)) throw new Error('not one signal'); }
        \\globalThis.controller = kept[50]; globalThis.signal = controller.signal; 'ok'
    );
    try testing.expectEqual(writes, ffi.v8_Isolate_GetSameObjectEdgeWrites(isolateOf(&page)));
    if (comptime builtin.mode == .debug) try testing.expectEqual(links, (try page.record()).read_path_counts.same_object_links);
    // Neither was moved to another map than its interface's objects have: V8 may drop either in a young collection, as it drops an
    // object nobody touched.
    for ([_][]const u8{ "controller", "signal" }) |name| {
        errdefer std.debug.print("{s}\n", .{name});
        const record = wrapper_cache.mainRecordOf(try page_mod.platformObject(page.realm, name)) orelse return error.NoRecord;
        const known = record.cache().plain_objects.find(record.instance.vtable) orelse return error.NotPrepared;
        const object: *align(1) const v8.v8_layout.Tagged = @ptrCast(record.wrapper.?);
        try testing.expect(v8.v8_layout.sameMap(known.prepared, object.*));
    }
}

test "node650: a signal lives as long as its controller, and a controller only as long as script names it" {
    var queue = DeferredTeardown.init(testing.allocator);
    defer queue.deinit();
    var page = try Page.makeWithQueue(.{}, &queue);
    defer page.end();
    try ok(page.realm,
        \\globalThis.controller = new AbortController();
        \\controller.signal.mark = 'marked';
        \\globalThis.signal = (() => { const c = new AbortController(); globalThis.gone = new WeakRef(c); return c.signal; })();
        \\globalThis.told = (() => { const c = new AbortController(); c.signal.onabort = () => { throw new Error('heard'); }; c.abort('why'); return c.signal; })();
        \\'ok'
    );
    for (0..3) |_| fullGC(&page);
    try ok(page.realm,
        \\controller.signal.mark !== 'marked' ? 'another signal' : gone.deref() !== undefined ? 'the signal keeps its controller' :
        \\  signal.aborted || !(signal instanceof AbortSignal) ? 'not the signal' : told.reason !== 'why' ? 'lost its reason' : 'ok'
    );
    // The controller's own abort reaches a signal first read long after, and one read long before.
    try ok(page.realm,
        \\controller.abort(1); const late = new AbortController(); late.abort(2);
        \\controller.signal.reason !== 1 || late.signal.reason !== 2 || !late.signal.aborted ? 'not told' : 'ok'
    );
}

test "node650: controllers and their signals that script dropped go with a young collection" {
    var queue = DeferredTeardown.init(testing.allocator);
    defer queue.deinit();
    var page = try Page.makeWithQueue(.{}, &queue);
    defer page.end();
    try ok(page.realm, "for (let i = 0; i < 4; i++) new AbortController().signal; 'ok'");
    fullGC(&page);
    const before = liveObjects(&page);
    const full = try fullCollections(&page);
    try ok(page.realm, "for (let i = 0; i < 1000; i++) if (new AbortController().signal.aborted) throw new Error('aborted'); 'ok'");
    ffi.v8_test_Isolate_MinorGC(isolateOf(&page), 2);
    safePoint(&page);
    // The last few a loop made may be named by a register still.
    errdefer std.debug.print("{d} objects are left of 2,000, {d} full collections ran\n", .{ liveObjects(&page) -| before, (fullCollections(&page) catch 0) - full });
    try testing.expect(liveObjects(&page) <= before + 16);
}

test "node650: a signal that an isolated world reads first is the page's too" {
    var page = try Page.make();
    defer page.end();
    try ok(page.realm, "globalThis.controller = new AbortController(); 'ok'");
    const world = try page.world(7);
    // The world's own controller, and its signal read in the world alone; then collections, and the same signal.
    try ok(world, "globalThis.mine = new AbortController(); mine.signal.mark = 'world'; 'ok'");
    fullGC(&page);
    fullGC(&page);
    try ok(world, "mine.signal.mark === 'world' && mine.signal === mine.signal ? 'ok' : 'another signal'");
    try ok(world, "mine.abort('here'); mine.signal.reason === 'here' ? 'ok' : 'not told'");
    try ok(page.realm, "controller.signal.mark = 1; 'ok'");
    fullGC(&page);
    try ok(page.realm, "controller.signal.mark === 1 ? 'ok' : 'another signal'");
}

fn fullCollections(page: *const Page) !u64 {
    var count: u64 = 0;
    var max_us: u64 = 0;
    var p95_us: u64 = 0;
    ffi.v8_Debug_FullGCPauses(isolateOf(page), &count, &max_us, &p95_us);
    return count;
}
