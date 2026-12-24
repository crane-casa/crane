//! GitHub #650: the wrapper of an object that is no node is made in one entry into V8, as a node's is.
//!
//! A Range, a NodeList, a MutationRecord: an object native code made and script is handed. What its wrapper needs is
//! known before it is asked for - its realm's prepared object of its interface, a record of the realm's cache - and the
//! binding found each again every time: the realm by its context's id, the cache through the realm, the interface by its
//! name, a strong handle made and given back, the object's place in the cache asked for three times. 4,400 instructions a
//! MutationRecord, of which V8's own part is some 400.
//!
//! What this file pins:
//! - it engages, for the kinds native code makes most, from the second of an interface in a realm on, and script cannot
//!   tell the first from the others;
//! - the object is as any other of its kind to the collector: a young collection takes one script let go of, whether V8
//!   would have dropped it itself or not, and its record with it; what the engine is told it holds is the same;
//! - what an object holds for script before it has a wrapper, a value or a node, lives by the wrapper;
//! - what waits for an object's first wrapper keeps the long way, which sees to it: a keep, an edge to another object; so
//!   does an object another world has wrapped, and one that is more than a copy;
//! - the wrapper is of the object's own realm, and an ended realm makes none.

const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const engine = @import("engine");
const interfaces = @import("interfaces");
const v8 = @import("v8");
const ffi = v8.ffi;
const page_mod = @import("evt657_page.zig");
const Page = page_mod.Page;
const ok = page_mod.ok;
const DeferredTeardown = runtime.gc.DeferredTeardown;

fn isolateOf(page: *const Page) *ffi.Isolate {
    return @ptrCast(@alignCast(page.agent));
}

/// The adapter's counter `name` (the page's isolate is the current one).
fn counter(name: []const u8) !i64 {
    const counters = try engine.diagnosticCounters(testing.allocator);
    defer testing.allocator.free(counters);
    for (counters) |c| if (std.mem.eql(u8, c.name, name)) return c.value;
    std.debug.print("the adapter reports no counter named {s}\n", .{name});
    return error.CounterMissing;
}

/// `script` run in `realm` ("ok" its answer): the wraps that took the one entry meanwhile.
fn entriesOf(realm: runtime.Context, script: []const u8) !i64 {
    const before = try counter("plain_object_wraps");
    try ok(realm, script);
    return try counter("plain_object_wraps") - before;
}

/// Young collections, and the agent's safe point after them.
fn young(page: *const Page) !void {
    const full = try counter("full_gc_count");
    ffi.v8_test_Isolate_MinorGC(isolateOf(page), 4);
    try testing.expectEqual(full, try counter("full_gc_count"));
    _ = ffi.v8_Isolate_RunQueuedFinalizers(isolateOf(page));
}

fn fullGC(page: *const Page) void {
    ffi.v8_Isolate_RequestGarbageCollection(isolateOf(page));
    ffi.v8_Isolate_RequestGarbageCollection(isolateOf(page));
}

/// `same(list, proto)`: whether every object of `list` is another one of the same kind as the first, to script. It puts
/// none in a Set: an object with an identity hash is one script changed.
const helpers =
    \\globalThis.same = (list, proto) => {
    \\  const facts = (o) => [Object.getPrototypeOf(o) === proto, Object.isExtensible(o), Reflect.ownKeys(o).join(), Object.prototype.toString.call(o), typeof o].join();
    \\  for (const [i, o] of list.entries()) {
    \\    if (Object.getPrototypeOf(o) !== proto) return 'another prototype: ' + Object.prototype.toString.call(o);
    \\    if (facts(o) !== facts(list[0])) return 'differs: ' + facts(o) + ' from ' + facts(list[0]);
    \\    if (list.indexOf(o) !== i) return 'one object twice';
    \\  }
    \\  return 'ok';
    \\};
    \\'ok'
;

const Kind = struct {
    interface: []const u8,
    /// Makes one: an object native code made, new every time.
    make: []const u8,
    /// Whether V8 would keep a wrapper of it through a young collection: it is born with a member of its own.
    born_changed: bool = false,
};

const kinds = [_]Kind{
    // These hold the nodes they are about, by a count their wrapper names to the collector.
    .{ .interface = "Range", .make = "document.createRange()" },
    .{ .interface = "TreeWalker", .make = "document.createTreeWalker(document)" },
    .{ .interface = "NodeIterator", .make = "document.createNodeIterator(document)" },
    .{ .interface = "NodeList", .make = "document.querySelectorAll('html')" },
    .{ .interface = "DOMRectList", .make = "document.body.getClientRects()" },
    .{ .interface = "XPathResult", .make = "document.evaluate('1', document)" },
    .{ .interface = "Blob", .make = "blob.slice(0, 1)" },
    .{ .interface = "MutationRecord", .make = "(document.body.setAttribute('a', i), observer.takeRecords()[0])" },
    .{ .interface = "Event", .make = "document.createEvent('Event')", .born_changed = true },
    .{ .interface = "CustomEvent", .make = "document.createEvent('CustomEvent')", .born_changed = true },
};

/// Made with an edge to the element that keeps it (engine.traceChild), which waits for its wrapper: the long way ties the two
/// wrappers together.
const tied_when_made: Kind = .{ .interface = "ValidityState", .make = "document.createElement('input').validity" };

const setup =
    \\globalThis.blob = new Blob(['ab']);
    \\globalThis.observer = new MutationObserver(() => {});
    \\observer.observe(document.body, { attributes: true });
    \\'ok'
;

test "node650: an object native code made is wrapped in one entry from the second of its interface on, and script cannot tell them apart" {
    var queue = DeferredTeardown.init(testing.allocator);
    defer queue.deinit();
    var page = try Page.makeWithQueue(.{}, &queue);
    defer page.end();
    try ok(page.realm, helpers);
    try ok(page.realm, setup);
    inline for (kinds) |kind| {
        const taken = try entriesOf(page.realm, "globalThis.made = Array.from({ length: 10 }, (_, i) => " ++ kind.make ++ "); same(made, " ++ kind.interface ++ ".prototype)");
        errdefer std.debug.print("{s}: {d} of 10\n", .{ kind.interface, taken });
        try testing.expect(taken >= 9);
    }
    // An object keeps its one wrapper: read again it is the same, and no wrap.
    try testing.expectEqual(@as(i64, 0), try entriesOf(page.realm, "globalThis.list = document.querySelectorAll('html'); 'ok'") - 1);
    try testing.expectEqual(@as(i64, 0), try entriesOf(page.realm, "blob.stream; list === list && list.length === 1 && list[0] === document.documentElement ? 'ok' : 'no'"));
}

test "node650: a young collection takes the ones script let go of, with their records, and the engine is told what it was" {
    var queue = DeferredTeardown.init(testing.allocator);
    defer queue.deinit();
    var page = try Page.makeWithQueue(.{}, &queue);
    defer page.end();
    try ok(page.realm, setup);
    inline for (kinds) |kind| {
        try ok(page.realm, "globalThis.i = 0; globalThis.one = " ++ kind.make ++ "; 'ok'");
        try young(&page);
        const records = try counter("wrapper_cache_entries");
        const bytes = try counter("wrapped_instance_bytes_live");
        const instance = try page_mod.platformObject(page.realm, "one");
        const each: i64 = @intCast(v8.wrapper_cache_mod.countedBytes(v8.wrapper_cache_mod.instanceHeldBytes(instance)));

        // Kept: a record each, and what each holds.
        const taken = try entriesOf(page.realm, "globalThis.kept = Array.from({ length: 200 }, (_, i) => " ++ kind.make ++ "); 'ok'");
        errdefer std.debug.print("{s}: {d} of 200\n", .{ kind.interface, taken });
        try testing.expect(taken >= 200);
        try testing.expect(try counter("wrapper_cache_entries") - records >= 200);
        try testing.expect(try counter("wrapped_instance_bytes_live") - bytes >= 200 * each);
        try young(&page);
        try testing.expect(try counter("wrapper_cache_entries") - records >= 200);

        // Let go of: a few of them a register may still name.
        try ok(page.realm, "kept = null; 'ok'");
        fullGC(&page);
        try ok(page.realm, "(() => { for (let i = 0; i < 200; i++) " ++ kind.make ++ "; })(); 'ok'");
        try young(&page);
        const left = try counter("wrapper_cache_entries") - records;
        errdefer std.debug.print("{s}: {d} records more after a young collection\n", .{ kind.interface, left });
        try testing.expect(left <= 8);
        try testing.expect(try counter("wrapped_instance_bytes_live") - bytes <= 8 * each + 1024);
    }
}

test "node650: an object made with an edge to another is wrapped the long way; the nodes one holds live by its wrapper" {
    var queue = DeferredTeardown.init(testing.allocator);
    defer queue.deinit();
    var page = try Page.makeWithQueue(.{}, &queue);
    defer page.end();
    try ok(page.realm, helpers);
    try testing.expectEqual(@as(i64, 0), try entriesOf(page.realm, "globalThis.made = Array.from({ length: 10 }, () => " ++ tied_when_made.make ++ "); same(made, " ++ tied_when_made.interface ++ ".prototype)"));
    // Nodes no script holds, each named by an object script does: what script put on them lives.
    try ok(page.realm, "document.createRange(); document.createTreeWalker(document); document.createNodeIterator(document); 'ok'");
    try ok(page.realm,
        \\{
        \\  const root = document.createElement('p');
        \\  root.append('text');
        \\  root.mark = 'root';
        \\  root.firstChild.mark = 'text';
        \\  globalThis.range = document.createRange();
        \\  range.setStart(root.firstChild, 1);
        \\  globalThis.walker = document.createTreeWalker(root);
        \\  globalThis.iterator = document.createNodeIterator(root);
        \\  const input = document.createElement('input');
        \\  input.mark = 'input';
        \\  input.required = true;
        \\  globalThis.validity = input.validity;
        \\}
        \\'ok'
    );
    fullGC(&page);
    try young(&page);
    try page_mod.expect(page.realm, "[range.startContainer.mark, walker.root.mark, iterator.root.mark, validity.valueMissing].join()", "text,root,root,true");
}

/// A DOMRect native code makes in the page's realm, whose wrapper nothing has asked for.
fn nativeRect(page: *Page) !*runtime.Instance {
    return interfaces.DOMRect.call_constructor(page.realm, .passed(1), .passed(2), .notPassed(), .notPassed());
}

test "node650: an object kept for pending activity before script saw it is wrapped the long way, and its wrapper stays while it is kept" {
    var queue = DeferredTeardown.init(testing.allocator);
    defer queue.deinit();
    var page = try Page.makeWithQueue(.{}, &queue);
    defer page.end();
    try ok(page.realm, "DOMRect.fromRect(); 'ok'");
    const rect = try nativeRect(&page);
    engine.keepPlatformObjectAlive(rect);
    const before = try counter("plain_object_wraps");
    const wrapper = try engine.retainValue(page.realm, .{ .instance = rect });
    try testing.expectEqual(before, try counter("plain_object_wraps"));
    wrapper.release();
    fullGC(&page);
    try young(&page);
    try testing.expect(engine.hasWrapper(rect));
    engine.releasePlatformObject(rect);
    // The next, which nothing waits for, is in one entry.
    const next = try engine.retainValue(page.realm, .{ .instance = try nativeRect(&page) });
    defer next.release();
    try testing.expectEqual(before + 1, try counter("plain_object_wraps"));
}

test "node650: a value an object kept for script before it had a wrapper lives by that wrapper, made in one entry" {
    var queue = DeferredTeardown.init(testing.allocator);
    defer queue.deinit();
    var page = try Page.makeWithQueue(.{}, &queue);
    defer page.end();
    try ok(page.realm, "document.createEvent('CustomEvent'); globalThis.value = { mark: 1 }; 'ok'");
    const value = try page_mod.global(page.realm, "value");
    const event = made: {
        defer ffi.v8_Global_Dispose(value);
        break :made try interfaces.CustomEvent.call_constructor(page.realm, runtime.DOMString.initInterned("x"), .{ .was_passed = true, .value = .{ .base = .{}, .detail = runtime.JSValue.fromHandle(@ptrCast(value)) } });
    };
    const before = try counter("plain_object_wraps");
    fullGC(&page);
    const wrapper = try engine.retainValue(page.realm, .{ .instance = event });
    defer wrapper.release();
    try testing.expectEqual(before + 1, try counter("plain_object_wraps"));
    // Not `event`: Window has one of its own.
    try page_mod.setGlobal(page.realm, "made", @ptrCast(@alignCast(wrapper.value.handle.ptr)));
    try ok(page.realm, "value = null; 'ok'");
    fullGC(&page);
    try ok(page.realm, "made.detail.mark === 1 ? 'ok' : 'the value went before the event that keeps it'");
}

test "node650: in a Browser that made an isolated world the page's objects take the one entry, and one the world wrapped first does not" {
    var queue = DeferredTeardown.init(testing.allocator);
    defer queue.deinit();
    var page = try Page.makeWithQueue(.{}, &queue);
    defer page.end();
    try ok(page.realm, helpers);
    try ok(page.realm, "document.querySelectorAll('html'); DOMRect.fromRect(); 'ok'");
    const world = try engine.createWorldRealm(page.realm, &.{ .world = 7, .name = "__node650_world__" });
    try testing.expectEqual(@as(i64, 10), try entriesOf(page.realm, "globalThis.made = Array.from({ length: 10 }, () => document.querySelectorAll('html')); same(made, NodeList.prototype)"));

    // The world's wrapper of the page's object is the world's own; it is made by its cache's rules.
    const rect = try nativeRect(&page);
    const theirs = try engine.retainValue(world, .{ .instance = rect });
    defer theirs.release();
    const before = try counter("plain_object_wraps");
    const mine = try engine.retainValue(page.realm, .{ .instance = rect });
    defer mine.release();
    try testing.expectEqual(before, try counter("plain_object_wraps"));
}

test "node650: a frame's object read by the page is the frame's, and the page's own kind stays the page's" {
    var queue = DeferredTeardown.init(testing.allocator);
    defer queue.deinit();
    var page = try Page.makeWithQueue(.{}, &queue);
    defer page.end();
    try ok(page.realm, helpers);
    const frame = try page.frameRealm();
    try ok(page.realm, "document.querySelectorAll('html'); 'ok'");
    try ok(frame, "globalThis.d = new Document(); d.querySelectorAll('html'); globalThis.proto = NodeList.prototype; 'ok'");
    for ([_][]const u8{ "d", "proto" }) |name| {
        const value = try page_mod.global(frame, name);
        defer ffi.v8_Global_Dispose(value);
        try page_mod.setGlobal(page.realm, if (name.len == 1) "theirs" else "theirProto", value);
    }
    try testing.expectEqual(@as(i64, 10), try entriesOf(page.realm, "globalThis.made = Array.from({ length: 10 }, () => theirs.querySelectorAll('html')); theirProto === NodeList.prototype ? 'one realm' : same(made, theirProto)"));
    try testing.expectEqual(@as(i64, 10), try entriesOf(page.realm, "globalThis.made = Array.from({ length: 10 }, () => document.querySelectorAll('html')); same(made, NodeList.prototype)"));
}

test "node650: an object that is more than a copy keeps the long way: a location, a window, an owner's one child" {
    var queue = DeferredTeardown.init(testing.allocator);
    defer queue.deinit();
    var page = try Page.makeWithQueue(.{}, &queue);
    defer page.end();
    try page_mod.expect(page.realm, "[location === location, document.defaultView === document.defaultView, document.defaultView === window].join()", "true,true,true");
    // A class list is its element's: tied to it by an edge each way, so an expando on it lives as long as the element.
    try ok(page.realm, "globalThis.all = Array.from({ length: 20 }, () => document.createElement('p')); all.forEach((e, i) => { e.classList.mark = i; }); 'ok'");
    fullGC(&page);
    try young(&page);
    try ok(page.realm, "all.every((e, i) => e.classList.mark === i && e.classList === e.classList) ? 'ok' : 'a class list was made again'");
}

test "node650: an object wrapped through its realm's end has a wrapper of it until then, and none after" {
    var queue = DeferredTeardown.init(testing.allocator);
    defer queue.deinit();
    var page = try Page.makeWithQueue(.{}, &queue);
    defer page.end();
    try ok(page.realm, "document.querySelectorAll('html'); 'ok'");
    const child = try page.childRealm();
    try ok(child, "globalThis.d = new Document(); globalThis.made = [1, 2, 3].map(() => d.querySelectorAll('html')); made[2] instanceof NodeList ? 'ok' : 'no'");
    engine.destroyWindowRealm(child, .global_detached);
    try testing.expectEqual(@as(i64, 3), try entriesOf(page.realm, "globalThis.made = [1, 2, 3].map(() => document.querySelectorAll('html')); made.every((list) => list instanceof NodeList) ? 'ok' : 'no'"));
    fullGC(&page);
}
