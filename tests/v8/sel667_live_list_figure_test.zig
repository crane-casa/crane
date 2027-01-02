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
const engine = @import("engine");
const interfaces = @import("interfaces");
const dom = @import("dom");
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

test "GH321: a live list asked again and again tells V8 nothing, nor does one walked again with room for what it found" {
    var page = try fixture.Page.make();
    defer page.end();
    try fixture.ok(page.realm, make("b", "e.className = 'c'; e.setAttribute('name', 'n')"));
    try fixture.ok(page.realm,
        \\globalThis.lists = [document.getElementsByTagName('b'), document.getElementsByClassName('c'), document.getElementsByName('n')];
        \\globalThis.ask = (length) => { for (const list of lists) if (list.length !== length || list[length] !== undefined || !list[length - 1]) throw new Error('not ' + length); return 'ok'; };
        \\ask(1000)
    );
    const told = wrapper_cache.liveToldAgainCount();
    const held = try figure();

    try fixture.ok(page.realm, "for (let i = 0; i < 1000; i++) ask(1000); 'ok'");
    try testing.expectEqual(told, wrapper_cache.liveToldAgainCount());

    // The tree moves and each list is walked again, into the array it has.
    try fixture.ok(page.realm, "for (let i = 0; i < 20; i++) { const e = document.body.lastChild; e.remove(); ask(999); document.body.appendChild(e); ask(1000); } 'ok'");
    try testing.expectEqual(told, wrapper_cache.liveToldAgainCount());
    try testing.expectEqual(held, try figure());

    // The page grows and so does each array: told once each.
    try fixture.ok(page.realm, make("b", "e.className = 'c'; e.setAttribute('name', 'n')"));
    try fixture.ok(page.realm, "ask(2000)");
    try testing.expectEqual(told + 3, wrapper_cache.liveToldAgainCount());
    try testing.expect(try figure() > held);
}

test "GH321: telling the engine the same storage twice adds nothing, and an object with no wrapper is not told of" {
    var page = try fixture.Page.make();
    defer page.end();
    try fixture.ok(page.realm, make("b", ""));
    try fixture.ok(page.realm, "globalThis.kept = document.getElementsByTagName('b'); kept.length === 1000 ? 'ok' : 'not 1000'");
    const list = try fixture.platformObject(page.realm, "kept");
    const told = wrapper_cache.liveToldAgainCount();
    const held = try figure();
    for (0..3) |_| engine.instanceStorageChanged(list);
    try testing.expectEqual(held, try figure());
    try testing.expectEqual(told, wrapper_cache.liveToldAgainCount());

    // A list only native code has, filled before any wrapper is made.
    const document = try fixture.platformObject(page.realm, "document");
    const bare = try dom.live_collections.newCollection(document, .{ .qualified_name = "b" });
    try testing.expectEqual(@as(u32, nodes), try interfaces.HTMLCollection.get_length(bare));
    engine.instanceStorageChanged(bare);
    try testing.expectEqual(held, try figure());
    try testing.expectEqual(told, wrapper_cache.liveToldAgainCount());
    // Its wrap counts what it holds then.
    const wrapped = try engine.retainValue(page.realm, runtime.JSValue.fromInstance(bare));
    defer wrapped.release();
    try testing.expectEqual(held + wrapper_cache.countedBytes(wrapper_cache.instanceHeldBytes(bare)), try figure());
    try testing.expect(wrapper_cache.instanceHeldBytes(bare) > nodes * link_bytes);
}

test "GH321: a page that asks for large live lists and drops them keeps few of their arrays" {
    var page = try fixture.Page.make();
    defer page.end();
    try fixture.ok(page.realm, make("i", "e.className = 'c'"));
    // V8 has a limit of its own for what an embedder tells it, 64 MB before a first full collection, and most of that is a buffer's from the
    // start, which the page keeps.
    const ballast = 60 * 1024 * 1024;
    try fixture.ok(page.realm, std.fmt.comptimePrint("globalThis.asked = 0; globalThis.ballast = new ArrayBuffer({d}); 'ok'", .{ballast}));

    // 3,000 lists of the same 1,000 elements, each for a spelling of the
    // class's name no one asked before (the white space after it), read once
    // and dropped: 48 MB of arrays, on less than one of V8's own heap. A young
    // collection takes them, and V8 hears of an array at the first one its
    // list outlives; of what is made between two collections past
    // `untold_most` it hears at once (node650, GitHub #650), and then it is
    // soon at its limit. So never more than the two waits.
    const most = runtime.gc.ExternalMemory.untold_most + 64 * 1024 * 1024 - ballast;
    comptime std.debug.assert(3_000 * nodes * link_bytes > most + most / 4);
    const before = try fullCollections();
    var peak: u64 = 0;
    for (0..30) |_| {
        try fixture.ok(page.realm,
            \\for (let i = 0; i < 100; i++) {
            \\  const name = 'c' + (++asked).toString(2).replace(/0/g, ' ').replace(/1/g, '\t');
            \\  if (document.getElementsByClassName(name).length !== 1000) throw new Error(name);
            \\}
            \\'ok'
        );
        peak = @max(peak, try figure());
    }
    std.debug.print("GH321: 3,000 dropped lists of {d} elements: V8 ran {d} full collections, never more than {d} B were behind live wrappers\n", .{ nodes, try fullCollections() - before, peak });
    try testing.expect(peak < most);
}
