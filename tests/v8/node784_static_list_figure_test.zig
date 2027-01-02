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
const interfaces = @import("interfaces");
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

    // A live list keeps its root alone. (The childNodes that script reads has no instance: native code's has.)
    const live = try interfaces.Node.get_childNodes(try keptInstance(page.realm, "globalThis.kept = document.body"));
    try testing.expectEqual(none, wrapper_cache.instanceHeldBytes(live));
}

test "GH784: V8 is told once of the nodes that the lists of one search share" {
    var page = try fixture.Page.make();
    defer page.end();
    try fixture.ok(page.realm, make_nodes);
    const none = wrapper_cache.instanceHeldBytes(try keptInstance(page.realm, "globalThis.kept = document.querySelectorAll('i')"));

    // The same search with nothing changed between: each call has a list of its own, and all have the array of the first.
    try fixture.ok(page.realm, "globalThis.lists = []; for (let i = 0; i < 50; i++) lists.push(document.querySelectorAll('b')); 'ok'");
    try fixture.ok(page.realm, "new Set(lists).size === 50 && lists.every((list) => list instanceof NodeList && list.length === 1000) ? 'ok' : 'one list twice'");
    try testing.expect(wrapper_cache.instanceHeldBytes(try keptInstance(page.realm, "lists[0]")) >= none + nodes * address_bytes);
    inline for (.{ "lists[1]", "lists[49]" }) |other| try testing.expectEqual(none, wrapper_cache.instanceHeldBytes(try keptInstance(page.realm, other)));

    // A list that lets its tree go holds each node by itself, and that is its own.
    try fixture.ok(page.realm, "document.body.appendChild(document.createElement('u')).remove(); 'ok'");
    inline for (.{ "lists[0]", "lists[49]" }) |each| try testing.expectEqual(none + nodes * hold_bytes, wrapper_cache.instanceHeldBytes(try keptInstance(page.realm, each)));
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
    // The page changes between two searches: each looks for its nodes and has an array of its own.
    try expectCollected("for (let i = 0; i < 100; i++) { document.body.id = i; document.querySelectorAll('*'); } 'ok'", .full);
}

test "GH784: the large results of different searches that are dropped go" {
    // Nothing changes, and no search is one of the last few hundred: a document keeps the last answer for a text
    // (selector.answer, GitHub #2354), whose nodes are the lists' alone. The texts fill V8's young generation, so a small collection may come first.
    try expectCollected("globalThis.asked ??= 0; for (let i = 0; i < 100; i++) document.querySelectorAll(`*,x${asked++}`); 'ok'", .any);
}

/// Results of 1,000 nodes, each of a search that no other was like and dropped at once, 100 to a run of `drop`: 8 KB of
/// addresses and a few hundred bytes of V8's own heap each. V8 collects for
/// memory that an embedder tells it once its limit is passed by a margin
/// (heap.cc Heap::UpdateExternalMemory, AllocationLimitOvershotByLargeMargin),
/// and a buffer that the page keeps is most of that from the start, though it
/// is no reason to collect by itself. So the page goes on until V8 has, and no
/// further than 96 MB. It was told of 36 MB when it did, of 70: the newest 32
/// may wait (runtime.gc.ExternalMemory.untold_most). Of half of what the lists
/// have it would hear too little in 96.
/// `.any`: until a collection of any kind has ended some of them.
fn expectCollected(drop: []const u8, which: enum { full, any }) !void {
    var page = try fixture.Page.make();
    defer page.end();
    try fixture.ok(page.realm, make_nodes);
    const isolate = ffi.v8_Isolate_GetCurrent() orelse return error.NoIsolate;

    try fixture.ok(page.realm, "globalThis.ballast = new ArrayBuffer(48e6); 'ok'");
    const most = 96 * 1000 * 1000 / (nodes * address_bytes);
    const before = fullCollections(isolate);
    var results: usize = 0;
    var live: u64 = 0;
    var told: u64 = 0;
    var gone = false;
    while (fullCollections(isolate) == before and results < most) : (results += 100) {
        const now = ffi.v8_Debug_WrappedInstanceBytes(isolate, false);
        gone = now + 100 * address_bytes * nodes < live;
        if (which == .any and gone) break;
        live = @max(live, now);
        told = @max(told, ffi.v8_Debug_WrappedInstanceBytes(isolate, true));
        try fixture.ok(page.realm, drop);
    }
    const ran = fullCollections(isolate) - before;
    std.debug.print("GH784: {d} dropped results of 1,000 nodes: V8 ran {d} full collections, {d} B were behind live wrappers and {d} B told\n", .{ results, ran, live, told });
    // V8 heard of them: all but what may wait.
    try testing.expect(told + runtime.gc.ExternalMemory.untold_most + 100 * 2 * address_bytes * nodes >= live);
    try testing.expect(ran >= 1 or (which == .any and gone));
}
