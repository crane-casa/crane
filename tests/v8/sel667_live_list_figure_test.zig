//! GitHub #321: what V8 is told a LIVE list holds counts the array of
//! elements it keeps, whenever that array is made.
//!
//! getElementsByTagName, getElementsByClassName and getElementsByName keep
//! the elements their last walk found in an array beside their state block,
//! 16 bytes each. The array is filled by the list, not by its wrapper: on a
//! page that grows it is made, and made again larger, long after V8 was told
//! what the wrapper keeps alive. V8 was never told of it, so a page that asks
//! for lists and drops them kept every array until something else made V8
//! collect - gigabytes of them, because a dropped list costs V8's own heap
//! forty bytes. (A static list's nodes: node784_static_list_figure_test.zig.)
//!
//! WebKit tells its collector the same array where it grows
//! (CollectionIndexCache::computeNodeCountUpdatingListCache reports the
//! difference in capacity, Source/WebCore/dom/CollectionIndexCacheInlines.h);
//! Blink's is on the heap V8 counts (CollectionItemsCache::cached_list_).
//!
//! Counts only, no time.

const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const fixture = @import("evt657_page.zig");
const v8 = @import("v8");
const ffi = v8.ffi;
const wrapper_cache = v8.wrapper_cache_mod;

const nodes = 1000;
/// What a live list keeps for one element: the element and its slab
/// generation, a word each (dom.live_collections.Link).
const link_bytes = 2 * @sizeOf(usize);

fn make(comptime tag: []const u8, comptime set: []const u8) []const u8 {
    return std.fmt.comptimePrint("for (let i = 0; i < {d}; i++) {{ const e = document.createElement('{s}'); {s}; document.body.appendChild(e); }} 'ok'", .{ nodes, tag, set });
}

fn isolateNow() !*ffi.Isolate {
    return ffi.v8_Isolate_GetCurrent() orelse error.NoIsolate;
}

/// The figure: what the instances behind the agent's live wrappers hold, as
/// far as V8 is told.
fn figure() !u64 {
    return ffi.v8_Debug_WrappedInstanceBytes(try isolateNow(), false);
}

fn fullCollections() !u64 {
    var count: u64 = 0;
    var max_us: u64 = 0;
    var p95_us: u64 = 0;
    ffi.v8_Debug_FullGCPauses(try isolateNow(), &count, &max_us, &p95_us);
    return count;
}

/// `globalThis.kept` was made on a page with no element for it; `grow` makes
/// `nodes` of them. The figure follows the list's array once script has read
/// the list, by what the record's byte says of the difference.
fn grows(page: *fixture.Page, comptime what: []const u8, comptime grow: []const u8) !void {
    const list = try fixture.platformObject(page.realm, "kept");
    const empty = wrapper_cache.instanceHeldBytes(list);
    const before = try figure();
    try fixture.ok(page.realm, grow);
    try fixture.expect(page.realm, "String(kept.length)", std.fmt.comptimePrint("{d}", .{nodes}));
    const full = wrapper_cache.instanceHeldBytes(list);
    const after = try figure();
    std.debug.print("GH321: {s}: {d} B empty, {d} B with {d} elements; the figure rose by {d} B\n", .{ what, empty, full, nodes, after - before });
    // All of the array, and an array grows by half at a time.
    try testing.expect(full >= empty + nodes * link_bytes);
    try testing.expect(full < empty + 2 * nodes * link_bytes);
    try testing.expectEqual(wrapper_cache.countedBytes(full) - wrapper_cache.countedBytes(empty), after - before);
}

test "GH321: V8 is told the array of a live list that was empty when script first saw it" {
    var page = try fixture.Page.make();
    defer page.end();
    // Every list stays alive, so that no collection moves the figure here.
    try fixture.ok(page.realm, "globalThis.lists = []; globalThis.keep = (list) => { lists.push(globalThis.kept = list); return list.length === 0 ? 'ok' : 'not empty'; }; 'ok'");

    try fixture.ok(page.realm, "keep(document.getElementsByTagName('b'))");
    try grows(&page, "getElementsByTagName", make("b", ""));

    try fixture.ok(page.realm, "keep(document.getElementsByClassName('c'))");
    try grows(&page, "getElementsByClassName", make("i", "e.className = 'c'"));

    try fixture.ok(page.realm, "keep(document.getElementsByName('n'))");
    try grows(&page, "getElementsByName", make("a", "e.setAttribute('name', 'n')"));
}

test "GH321: dropping large live lists makes the engine collect" {
    var page = try fixture.Page.make();
    defer page.end();
    try fixture.ok(page.realm, make("i", "e.className = 'c'"));
    try fixture.ok(page.realm, "globalThis.asked = 0; 'ok'");

    // 8,000 lists of the same 1,000 elements, each for a spelling of the
    // class's name no one asked before (the white space after it), read once
    // and dropped: over 128 MB of arrays, and about 5 MB of what V8 was told
    // before. V8 has a limit of its own for memory an embedder tells it (64
    // MB before a first full collection): told the arrays, it collects
    // before the page is done.
    const before = try fullCollections();
    for (0..40) |_| try fixture.ok(page.realm,
        \\for (let i = 0; i < 200; i++) {
        \\  const name = 'c' + (++asked).toString(2).replace(/0/g, ' ').replace(/1/g, '\t');
        \\  if (document.getElementsByClassName(name).length !== 1000) throw new Error(name);
        \\}
        \\'ok'
    );
    const ran = try fullCollections() - before;
    std.debug.print("GH321: 8,000 dropped lists of {d} elements: V8 ran {d} full collections, {d} B are still behind live wrappers\n", .{ nodes, ran, try figure() });
    try testing.expect(ran >= 1);
}
