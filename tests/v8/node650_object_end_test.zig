//! GitHub #650: what an object that is no node costs once its wrapper is dead.
//!
//! A young collection finds the wrapper dead; the object is freed at the agent's next safe point. Between the two its
//! record waited in a callback record of its own - 40 bytes from malloc, a place in a list, a process-wide lock and a set
//! looked in when it came off - and then the whole destruction chain ran for an Event that holds nothing: 2,900 of the
//! 9,300 instructions of `new Event('x')` were spent after its last use.
//!
//! What this file pins:
//! - a dead object waits in the agent's queue by its cache's record alone;
//! - one that holds nothing is freed without the chain, and one that holds something runs it, whatever it is that is held;
//! - those that hold nothing are ended a run at a time, up to one that holds something, whichever slice they fall in;
//! - the caches are told of a collection's dead together, when it is over, whatever held their wrappers and whichever kind
//!   it was, and of each object by the first collection that can find it dead;
//! - the rules of the safe point are what they were: nothing is freed in the collection, and in a callback's script only
//!   what no algorithm on the stack can hold;
//! - every object goes, and what the engine is told goes with it.

const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const engine = @import("engine");
const interfaces = @import("interfaces");
const dom = @import("dom");
const v8 = @import("v8");
const ffi = v8.ffi;
const page_mod = @import("evt657_page.zig");
const Page = page_mod.Page;
const ok = page_mod.ok;
const DeferredTeardown = runtime.gc.DeferredTeardown;
const SlabAllocator = runtime.SlabAllocator;

fn isolateOf(page: *const Page) *ffi.Isolate {
    return @ptrCast(@alignCast(page.agent));
}

fn counter(name: []const u8) !i64 {
    const counters = try engine.diagnosticCounters(testing.allocator);
    defer testing.allocator.free(counters);
    for (counters) |c| if (std.mem.eql(u8, c.name, name)) return c.value;
    std.debug.print("the adapter reports no counter named {s}\n", .{name});
    return error.CounterMissing;
}

/// Young collections and no safe point after them.
fn young(page: *const Page) !void {
    const full = try counter("full_gc_count");
    ffi.v8_test_Isolate_MinorGC(isolateOf(page), 2);
    try testing.expectEqual(full, try counter("full_gc_count"));
}

fn safePoint(page: *const Page) void {
    _ = ffi.v8_Isolate_RunQueuedFinalizers(isolateOf(page));
}

/// The agent's traced holds in use (its hold slab's cells).
fn liveHolds(page: *const Page) u64 {
    var live: u64 = 0;
    ffi.v8_test_TracedHolds_Stats(isolateOf(page), &live, null, null);
    return live;
}

/// Makes and drops events of each kind an event can be made.
const drop_events = "(() => { for (let i = 0; i < 1000; i++) new Event('x'); for (let i = 0; i < 1000; i++) document.createEvent('Event'); for (let i = 0; i < 1000; i++) new Event('y', { bubbles: true }); })(); 'ok'";

test "node650: a dead object waits for the safe point with no memory of its own, and none is freed in the collection" {
    var queue = DeferredTeardown.init(testing.allocator);
    defer queue.deinit();
    var page = try Page.makeWithQueue(.{}, &queue);
    defer page.end();
    try ok(page.realm, "new Event('x'); new Event('x'); document.createEvent('Event'); 'ok'");
    try young(&page);
    safePoint(&page);
    const records = try counter("wrapper_cache_entries");
    const waiting = try counter("live_weak_callback_data");

    try ok(page.realm, drop_events);
    try young(&page);
    // Dead, and there: their records left their objects, which stand.
    try testing.expect(ffi.v8_Debug_QueuedFinalizers(isolateOf(&page)) >= 2900);
    try testing.expectEqual(waiting, try counter("live_weak_callback_data"));
    safePoint(&page);
    try testing.expectEqual(@as(usize, 0), ffi.v8_Debug_QueuedFinalizers(isolateOf(&page)));
    // The last few a loop made may be named by a register still.
    try testing.expect(try counter("wrapper_cache_entries") <= records + 8);
}

test "node650: an event or an observer that holds nothing but its target is freed without its destruction chain, and one that holds something runs it" {
    var queue = DeferredTeardown.init(testing.allocator);
    defer queue.deinit();
    var page = try Page.makeWithQueue(.{}, &queue);
    defer page.end();
    try ok(page.realm,
        \\globalThis.target = new EventTarget(); globalThis.node = document.createElement('p');
        \\globalThis.taker = new MutationObserver(() => {}); taker.observe(node, { attributes: true });
        \\new Event('x'); document.createEvent('Event'); 'ok'
    );
    const Case = struct { what: []const u8, make: []const u8, plain: bool };
    for ([_]Case{
        .{ .what = "a new one", .make = "new Event('x')", .plain = true },
        .{ .what = "one with options", .make = "new Event('x', { bubbles: true, cancelable: true })", .plain = true },
        .{ .what = "one named after", .make = "(() => { const e = document.createEvent('Event'); e.initEvent('named', true, true); return e; })()", .plain = true },
        .{ .what = "one dispatched at an object", .make = "(() => { const e = new Event('x'); target.dispatchEvent(e); return e; })()", .plain = true },
        .{ .what = "one dispatched at a node", .make = "(() => { const e = new Event('x'); node.dispatchEvent(e); return e; })()", .plain = true },
        .{ .what = "one with a type of its own block", .make = "new Event('a type that is longer than the event has room for')", .plain = false },
        .{ .what = "a custom one", .make = "new CustomEvent('x')", .plain = true },
        .{ .what = "a custom one with a number", .make = "new CustomEvent('x', { detail: i })", .plain = true },
        .{ .what = "a custom one with an object", .make = "new CustomEvent('x', { detail: { n: i } })", .plain = true },
        .{ .what = "a custom one whose detail closes over it", .make = "(() => { const detail = {}; detail.of = new CustomEvent('x', { detail }); })()", .plain = true },
        .{ .what = "a custom one dispatched at an object", .make = "target.dispatchEvent(new CustomEvent('x', { detail: { n: i } }))", .plain = true },
        .{ .what = "a mouse's at a node", .make = "node.dispatchEvent(new MouseEvent('x', { clientX: 5 }))", .plain = true },
        .{ .what = "a mouse's with another target", .make = "new MouseEvent('x', { relatedTarget: node })", .plain = false },
        .{ .what = "a mutation observer", .make = "new MutationObserver(() => i)", .plain = true },
        .{ .what = "a mutation observer that closes over itself", .make = "(() => { const o = new MutationObserver(() => o); })()", .plain = true },
        .{ .what = "a mutation observer that observed", .make = "(() => { const o = new MutationObserver(() => {}); o.observe(node, { attributes: true }); o.disconnect(); })()", .plain = true },
        .{ .what = "a mutation observer that was told", .make = "(() => { const o = new MutationObserver(() => {}); o.observe(node, { attributes: true }); node.id = 'n' + i; o.disconnect(); })()", .plain = false },
        .{ .what = "a record that an observer took", .make = "(() => { node.id = 'm' + i; taker.takeRecords(); })()", .plain = true },
        .{ .what = "a mutation observer of a node that goes with it", .make = "new MutationObserver(() => {}).observe(document.createElement('p'), { childList: true })", .plain = true },
        .{ .what = "a mutation observer of two nodes that go with it", .make = "(() => { const o = new MutationObserver(() => {}); for (let j = 0; j < 2; j++) o.observe(document.createElement('p'), { childList: true }); })()", .plain = false },
        .{ .what = "a mutation observer that filters", .make = "new MutationObserver(() => {}).observe(document.createElement('p'), { attributeFilter: ['id'] })", .plain = false },
        .{ .what = "a resize observer", .make = "new ResizeObserver(() => i)", .plain = true },
        .{ .what = "a resize observer that observed", .make = "(() => { const o = new ResizeObserver(() => {}); o.observe(node); o.disconnect(); })()", .plain = true },
    }) |case| {
        try young(&page);
        safePoint(&page);
        const records = try counter("wrapper_cache_entries");
        const bytes = try counter("wrapped_instance_bytes_live");
        const before = try counter("plain_object_ends");
        const holds = liveHolds(&page);
        var source: [512]u8 = undefined;
        try ok(page.realm, try std.fmt.bufPrint(&source, "(() => {{ for (let i = 0; i < 300; i++) {s}; }})(); 'ok'", .{case.make}));
        // A value an object holds for script is a root of a young collection, and one that names its holder keeps it.
        ffi.v8_Isolate_RequestGarbageCollection(isolateOf(&page));
        safePoint(&page);
        const ended = try counter("plain_object_ends") - before;
        errdefer std.debug.print("{s}: {d} of 300 ended plainly, {d} records left\n", .{ case.what, ended, (counter("wrapper_cache_entries") catch 0) - records });
        if (case.plain) try testing.expect(ended >= 290) else try testing.expectEqual(@as(i64, 0), ended);
        try testing.expect(try counter("wrapper_cache_entries") <= records + 8);
        try testing.expect(try counter("wrapped_instance_bytes_live") <= bytes + 8 * 1024);
        // What an event held of a value goes with it.
        try testing.expect(liveHolds(&page) <= holds + 8);
    }
    // The node a dead event was dispatched at is let go of with it.
    const node = dom.instance_bridge.getNodeBase(try page_mod.platformObject(page.realm, "node")).?;
    try testing.expectEqual(@as(u32, 1), dom.refcount.count(node));
}

test "node650: dead objects with nothing to end are ended a run at a time, and one with something to end by itself" {
    var queue = DeferredTeardown.init(testing.allocator);
    defer queue.deinit();
    var page = try Page.makeWithQueue(.{}, &queue);
    defer page.end();
    try ok(page.realm, "globalThis.target = new EventTarget(); new Event('x'); 'ok'");
    const Case = struct { what: []const u8, script: []const u8, plain: i64, most_runs: i64 };
    for ([_]Case{
        .{ .what = "alike", .script = "for (let i = 0; i < 2000; i++) new Event('x');", .plain = 1990, .most_runs = 2000 / 64 + 40 },
        // One in ten has a type in a block of its own.
        .{ .what = "with others between them", .script = "for (let i = 0; i < 2000; i++) new Event(i % 10 ? 'x' : 'a type that is longer than the event has room for');", .plain = 1790, .most_runs = 2 * 200 + 40 },
    }) |case| {
        try young(&page);
        safePoint(&page);
        const records = try counter("wrapper_cache_entries");
        const ends = try counter("plain_object_ends");
        const runs = try counter("plain_object_runs");
        var source: [512]u8 = undefined;
        try ok(page.realm, try std.fmt.bufPrint(&source, "(() => {{ {s} }})(); 'ok'", .{case.script}));
        try young(&page);
        safePoint(&page);
        const ended = try counter("plain_object_ends") - ends;
        const ran = try counter("plain_object_runs") - runs;
        errdefer std.debug.print("{s}: {d} ended in {d} runs\n", .{ case.what, ended, ran });
        try testing.expect(ended >= case.plain);
        try testing.expect(ran >= 1 and ran <= case.most_runs);
        try testing.expect(try counter("wrapper_cache_entries") <= records + 8);
    }
}

test "node650: the caches are told of a young collection's dead objects together, at its end" {
    if (@import("builtin").mode != .debug) return error.SkipZigTest;
    var queue = DeferredTeardown.init(testing.allocator);
    defer queue.deinit();
    var page = try Page.makeWithQueue(.{}, &queue);
    defer page.end();
    try ok(page.realm, "globalThis.target = new EventTarget(); new Event('x'); 'ok'");
    // More than the queue has room for at first, twice: it grows while they are put there, and its places go round.
    for (0..3) |_| {
        try young(&page);
        safePoint(&page);
        const records = try counter("wrapper_cache_entries");
        const alone = try counter("lone_wrapper_deaths");
        const live = try counter("wrapped_instance_bytes_live");
        try ok(page.realm, "(() => { for (let i = 0; i < 1500; i++) { new Event('x'); if (i % 3 === 0) new URLSearchParams('a=b'); if (i % 7 === 0) target.dispatchEvent(new Event('y')); } })(); 'ok'");
        try testing.expect(try counter("wrapped_instance_bytes_live") > live);
        try young(&page);
        // Each has left its object, and what it held the figure.
        try testing.expect(ffi.v8_Debug_QueuedFinalizers(isolateOf(&page)) >= 2150);
        try testing.expect(try counter("wrapped_instance_bytes_live") <= live + 8 * 1024);
        try testing.expect(try counter("lone_wrapper_deaths") - alone <= 8);
        safePoint(&page);
        try testing.expectEqual(@as(usize, 0), ffi.v8_Debug_QueuedFinalizers(isolateOf(&page)));
        try testing.expect(try counter("wrapper_cache_entries") <= records + 8);
    }
}

test "node650: the caches are told of a full collection's dead objects together, too" {
    if (@import("builtin").mode != .debug) return error.SkipZigTest;
    var queue = DeferredTeardown.init(testing.allocator);
    defer queue.deinit();
    var page = try Page.makeWithQueue(.{}, &queue);
    defer page.end();
    try ok(page.realm, "globalThis.target = new EventTarget(); new Event('x'); 'ok'");
    for (0..3) |_| {
        ffi.v8_test_Isolate_CollectWithoutDrain(isolateOf(&page));
        safePoint(&page);
        const records = try counter("wrapper_cache_entries");
        const alone = try counter("lone_wrapper_deaths");
        const live = try counter("wrapped_instance_bytes_live");
        // An event's wrapper has a property of its own and is held by a weak handle, a URLSearchParams' by a traced reference.
        try ok(page.realm, "(() => { for (let i = 0; i < 1500; i++) { new Event('x'); if (i % 3 === 0) new URLSearchParams('a=b'); if (i % 7 === 0) target.dispatchEvent(new Event('y')); } })(); 'ok'");
        ffi.v8_test_Isolate_CollectWithoutDrain(isolateOf(&page));
        try testing.expect(ffi.v8_Debug_QueuedFinalizers(isolateOf(&page)) >= 2150);
        try testing.expect(try counter("wrapped_instance_bytes_live") <= live + 8 * 1024);
        const told = try counter("lone_wrapper_deaths") - alone;
        errdefer std.debug.print("the caches were told of {d} dead objects one at a time\n", .{told});
        try testing.expect(told <= 8);
        safePoint(&page);
        try testing.expectEqual(@as(usize, 0), ffi.v8_Debug_QueuedFinalizers(isolateOf(&page)));
        try testing.expect(try counter("wrapper_cache_entries") <= records + 8);
    }
}

test "node650: an object let go of at any age goes with the collection that can find it: a young one up to its second, a full one after" {
    var queue = DeferredTeardown.init(testing.allocator);
    defer queue.deinit();
    var page = try Page.makeWithQueue(.{}, &queue);
    defer page.end();
    // An event's wrapper is held by a weak handle from its birth, a URL's by a traced reference until the binding ties its
    // searchParams to it, and theirs with it.
    const make = "globalThis.held = Array.from({ length: 200 }, (_, i) => i % 2 ? new Event('x') : ((u) => { u.searchParams; return u; })(new URL('http://a.test/'))); 'ok'";
    try ok(page.realm, make);
    for (0..5) |age| {
        ffi.v8_test_Isolate_CollectWithoutDrain(isolateOf(&page));
        try ok(page.realm, "globalThis.held = null; 'ok'");
        ffi.v8_test_Isolate_CollectWithoutDrain(isolateOf(&page));
        safePoint(&page);
        const before = try counter("wrapper_cache_entries");
        try ok(page.realm, make);
        for (0..age) |_| ffi.v8_test_Isolate_MinorGC(isolateOf(&page), 1);
        try testing.expectEqual(@as(usize, 0), ffi.v8_Debug_QueuedFinalizers(isolateOf(&page)));
        try ok(page.realm, "globalThis.held = null; 'ok'");
        const full = try counter("full_gc_count");
        ffi.v8_test_Isolate_MinorGC(isolateOf(&page), 1);
        try testing.expectEqual(full, try counter("full_gc_count"));
        const young_found = ffi.v8_Debug_QueuedFinalizers(isolateOf(&page));
        errdefer std.debug.print("age {d}: a young collection found {d} of 300 dead\n", .{ age, young_found });
        if (age < 2) try testing.expect(young_found >= 290);
        safePoint(&page);
        ffi.v8_test_Isolate_CollectWithoutDrain(isolateOf(&page));
        safePoint(&page);
        try testing.expect(try counter("wrapper_cache_entries") <= before + 8);
    }
}

test "node650: an event native code still works on outlives its wrapper, and is its maker's to free" {
    var queue = DeferredTeardown.init(testing.allocator);
    defer queue.deinit();
    var page = try Page.makeWithQueue(.{}, &queue);
    defer page.end();
    // A listener is handed an event the user agent made, lets it go, and a collection takes the wrapper while the
    // dispatch is on the stack: the dispatch goes on with the event, and the next listener is handed it again.
    try ok(page.realm,
        \\globalThis.heard = [];
        \\document.body.addEventListener('fired', (e) => { heard.push(e.type + e.eventPhase); e = null; }, { capture: true });
        \\document.body.addEventListener('fired', (e) => { TestUtils.gc(); for (let i = 0; i < 1000; i++) new Event('x'); heard.push(e.type + e.eventPhase); });
        \\new Event('x'); 'ok'
    );
    const body = try interfaces.Document.get_body(try page_mod.platformObject(page.realm, "document")) orelse return error.NoBody;
    const event = try interfaces.Event.call_constructor(page.realm, runtime.DOMString.initInterned("fired"), .{ .was_passed = false, .value = undefined });
    const generation = SlabAllocator.generationOf(event);
    _ = try dom.fire_event.dispatchTrusted(body, event);
    try ok(page.realm, "heard.join() === 'fired2,fired2' ? 'ok' : heard.join()");
    event.releaseIfUnwrapped(generation);
    try young(&page);
    safePoint(&page);
    ffi.v8_Isolate_RequestGarbageCollection(isolateOf(&page));
    try testing.expect(SlabAllocator.generationOf(event) != generation);
}
