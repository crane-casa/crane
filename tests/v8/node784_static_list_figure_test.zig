//! GitHub #784: what V8 is told a static NodeList holds counts the list's
//! nodes.
//!
//! querySelectorAll's result keeps the address of each node, and once an
//! element left their tree a hold on each, in storage beside its state block
//! (dom.node_holds.ListNodes). V8 was told of the block and not
//! of that storage - about 300 bytes for a result of 300 nodes, which held
//! 7,500 - so a page that asks for large results and drops them left every
//! one of them on the heap until something else made V8 collect: 153 MB for
//! 13,000 dropped results, back only at the idle collection 18 to 24 seconds
//! later (2026-12-22, on the perf suite's page). WebKit tells its collector
//! the same storage (StaticNodeList::memoryCost,
//! Source/WebCore/dom/StaticNodeList.h, and [ReportExtraMemoryCost] on
//! NodeList.idl); Blink's is on the heap V8 counts.
//!
//! Counts only, no time: what is told, and whether V8 collected.

const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const engine = @import("engine");
const fixture = @import("evt657_page.zig");
const v8 = @import("v8");
const ffi = v8.ffi;
const wrapper_cache = v8.wrapper_cache_mod;

/// `source`'s value in `realm`: a platform object's instance, kept by the
/// page's `globalThis.kept`.
fn keptInstance(realm: runtime.Context, source: []const u8) !*runtime.Instance {
    const got = try engine.evaluateClassicScript(realm, .{ .utf8 = source }, "", null, .{ .report = ignore, .host = null });
    defer got.release();
    return engine.convertToPlatformObject(realm, got.value) orelse error.NoInstance;
}

fn ignore(_: ?*anyopaque, info: *const engine.ErrorInfo) void {
    std.debug.print("reported: {s}\n", .{info.message});
}

fn fullCollections(isolate: *ffi.Isolate) u64 {
    var count: u64 = 0;
    var max_us: u64 = 0;
    var p95_us: u64 = 0;
    ffi.v8_Debug_FullGCPauses(isolate, &count, &max_us, &p95_us);
    return count;
}

const nodes = 1000;
/// What a list keeps for one node: its address, in the array that the search
/// filled, which has room for half as many more at most, and once an element
/// has left their tree the node and its slab generation, a word each.
const address_bytes = @sizeOf(usize);
const hold_bytes = 2 * @sizeOf(usize);

const make_nodes = std.fmt.comptimePrint("for (let i = 0; i < {d}; i++) document.body.appendChild(document.createElement('b')); 'ok'", .{nodes});

test "GH784: V8 is told what a static list keeps for each of its nodes" {
    var page = try fixture.Page.make();
    defer page.end();
    try fixture.ok(page.realm, make_nodes);

    const none = wrapper_cache.instanceHeldBytes(try keptInstance(page.realm, "globalThis.kept = document.querySelectorAll('i')"));
    const all = wrapper_cache.instanceHeldBytes(try keptInstance(page.realm, "globalThis.kept = document.querySelectorAll('b')"));
    std.debug.print("GH784: V8 is told {d} B for a result of no node, {d} B for one of {d}\n", .{ none, all, nodes });
    try testing.expect(all >= none + nodes * address_bytes and all <= none + 3 * nodes / 2 * address_bytes);
    const kept = try keptInstance(page.realm, "globalThis.kept = document.querySelectorAll('b')");
    try fixture.ok(page.realm, "document.body.appendChild(document.createElement('u')).remove(); 'ok'");
    try testing.expectEqual(none + nodes * hold_bytes, wrapper_cache.instanceHeldBytes(kept));

    // A live list keeps its root alone.
    const live = wrapper_cache.instanceHeldBytes(try keptInstance(page.realm, "globalThis.kept = document.body.childNodes"));
    try testing.expectEqual(none, live);
}

test "GH784: a record's byte keeps a large share to within an eighth, never more than the share" {
    // Every share up to 127 units of 8 bytes is kept exactly.
    var bytes: usize = 0;
    while (bytes <= 1016) : (bytes += 8) try testing.expectEqual(bytes, wrapper_cache.countedBytes(bytes));
    // Above, never more than it is and short of it by less than an eighth;
    // a larger share never counts as less.
    var last: usize = 0;
    bytes = 1024;
    while (bytes <= 32 * 1024 * 1024) : (bytes += bytes / 7) {
        const counted = wrapper_cache.countedBytes(bytes);
        try testing.expect(counted <= bytes + wrapper_cache.held_unit);
        try testing.expect(counted + bytes / 8 + wrapper_cache.held_unit >= bytes);
        try testing.expect(counted >= last);
        last = counted;
    }
    // The largest a byte says, for anything larger still.
    try testing.expectEqual(wrapper_cache.countedBytes(1 << 40), wrapper_cache.countedBytes(1 << 41));
}

test "GH784: dropping large results makes the engine collect" {
    var page = try fixture.Page.make();
    defer page.end();
    try fixture.ok(page.realm, make_nodes);
    const isolate = ffi.v8_Isolate_GetCurrent() orelse return error.NoIsolate;

    // 15,000 results of 1,000 nodes, each dropped at once, 200 to a script:
    // 120 MB of addresses, and a few hundred bytes of V8's own heap each. V8
    // has a limit of its own for memory an embedder tells it (64 MB before a
    // first full collection), and the newest 32 MB may wait to be told
    // (runtime.gc.ExternalMemory.untold_most): told the arrays, it collects
    // before the page is done.
    const before = fullCollections(isolate);
    for (0..75) |_| try fixture.ok(page.realm, "for (let i = 0; i < 200; i++) document.querySelectorAll('b'); 'ok'");
    const ran = fullCollections(isolate) - before;
    const live = ffi.v8_Debug_WrappedInstanceBytes(isolate, false);
    std.debug.print("GH784: 15,000 dropped results of 1,000 nodes: V8 ran {d} full collections, {d} B are still behind live wrappers\n", .{ ran, live });
    try testing.expect(ran >= 1);
}
