//! GitHub #650: what an object frees at its own end, in a realm that the collector took.
//!
//! When nothing reaches a frame that is gone any more, one collection takes its realm with all that is in it, and the realm's end then
//! ends its objects one after the other, as their records stand in the wrapper cache's pool (WrapperCache.finalizePending): an object
//! before the ones it made, or after them. A child that got a wrapper is its wrapper's to end, and its maker's end leaves it alone; one
//! that was made where no engine was to wrap it is its maker's. Which of the two it is, is known when the child is made. At the end it
//! can not be asked any more: a realm that the collector took has no engine, as a context has none that never had one.
//!
//! What this file pins: the lists of a DataTransfer, and the document that a template's contents are in, end once in such a realm,
//! whichever record comes first, and leave nothing in their Browser. (That a DataTransfer frees its lists where there never was an
//! engine is pinned by tests/html/cx_file_list_test.zig.)

const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const engine = @import("engine");
const v8 = @import("v8");
const ffi = v8.ffi;
const page_mod = @import("evt657_page.zig");
const Page = page_mod.Page;
const ok = page_mod.ok;
const DeferredTeardown = runtime.gc.DeferredTeardown;

fn full(page: *const Page) void {
    ffi.v8_test_Isolate_CollectWithoutDrain(@ptrCast(@alignCast(page.agent)));
}

/// How many objects of `interfaces` the page's Browser has, in whatever realm.
fn live(page: *const Page, interfaces: []const []const u8) usize {
    var count: usize = 0;
    var instances = page.browser.slab.iterateLive();
    while (instances.next()) |instance| {
        for (interfaces) |interface| count += @intFromBool(std.mem.eql(u8, instance.vtable.name, interface));
    }
    return count;
}

/// How many records of `realm`'s wrapper cache come before `globalThis[name]`'s when the realm's end ends what the collector took.
fn placeOf(realm: runtime.Context, name: []const u8) !usize {
    const cache: *v8.WrapperCache = @ptrCast(@alignCast(realm.getV8WrapperCacheStorage() orelse return error.NoCache));
    const record = cache.recordOf(try page_mod.platformObject(realm, name)) orelse return error.NoRecord;
    const Chunk = v8.wrapper_cache_mod.Chunk;
    const its = Chunk.of(record);
    var before: usize = 0;
    var at = cache.chunks;
    while (at) |chunk| : (at = chunk.next) {
        if (chunk == its) return before + chunk.placeOf(record);
        before += Chunk.count;
    }
    return error.NotInThisCache;
}

/// The frame of `realm` is gone, and nothing reaches it: the collector takes the realm, and its end follows.
fn endAsCollected(page: *const Page, realm: runtime.Context) !void {
    engine.destroyWindowRealm(realm, .navigable_destroyed);
    for (0..3) |_| if (!realm.engineGone()) full(page);
    try testing.expect(realm.engineGone());
    // The task that the collector queued on the page's event loop, or the page's own end: whichever is first.
    engine.destroyWindowRealm(realm, .global_detached);
}

test "node650: the lists of a DataTransfer end once with a realm that the collector took, whichever of their records is first" {
    const interfaces = [_][]const u8{ "DataTransfer", "DataTransferItemList", "DataTransferItem", "FileList", "File" };
    const each = 40;
    var owner_first: usize = 0;
    var list_first: usize = 0;
    for ([_][]const u8{
        // Each is asked for its lists as it is made,
        "for (let i = 0; i < 40; i++) { const d = new DataTransfer(); ask(d, i); kept.push(d); } 'ok'",
        // or all are there before the first is asked.
        "for (let i = 0; i < 40; i++) kept.push(new DataTransfer()); kept.forEach(ask); 'ok'",
    }) |make| {
        errdefer std.debug.print("{s}\n", .{make});
        var queue = DeferredTeardown.init(testing.allocator);
        defer queue.deinit();
        var page = try Page.makeWithQueue(.{}, &queue);
        defer page.end();
        const before = live(&page, &interfaces);
        const frame = try page.childRealm();
        try ok(frame,
            \\globalThis.kept = []; globalThis.lists = [];
            \\globalThis.ask = (d, i) => {
            \\  lists.push(d.items, d.files);
            \\  if (i % 4 === 1) d.setData('text/plain', 'n' + i);
            \\  if (i % 4 === 2) d.items.add(new File(['x'], 'n' + i));
            \\  if (i % 4 === 3) lists.push(d.items.add('n' + i, 'text/x-own'), d.items[0]);
            \\};
            \\'ok'
        );
        try ok(frame, make);
        for (0..each) |i| {
            var source: [128]u8 = undefined;
            try ok(frame, try std.fmt.bufPrint(&source, "globalThis.d = kept[{d}]; globalThis.items = d.items; globalThis.files = d.files; 'ok'", .{i}));
            const owner = try placeOf(frame, "d");
            for ([_][]const u8{ "items", "files" }) |name| if (try placeOf(frame, name) < owner) {
                list_first += 1;
            } else {
                owner_first += 1;
            };
        }
        try testing.expect(live(&page, &interfaces) >= before + 3 * each);
        try endAsCollected(&page, frame);
        try testing.expectEqual(before, live(&page, &interfaces));
    }
    errdefer std.debug.print("{d} lists had their record after the DataTransfer's, {d} before it\n", .{ owner_first, list_first });
    try testing.expect(owner_first != 0 and list_first != 0);
}

test "node650: the document that a template's contents are in ends once with a realm that the collector took, whatever of it script had seen" {
    const interfaces = [_][]const u8{ "Document", "XMLDocument", "DocumentFragment", "HTMLTemplateElement" };
    // An agent that frees what the counts of its nodes let go of, as a page's does, and one that has nothing to queue it on.
    for ([_]bool{ true, false }) |counted| for ([_][]const u8{
        "kept.push(d); 'ok'",
        "kept.push(t.content); 'ok'",
        "kept.push(t.content.ownerDocument, d); 'ok'",
        "kept.push(d, t, t.content, t.content.firstChild, t.content.ownerDocument); 'ok'",
        "kept.push(t.content.ownerDocument); 'ok'",
    }) |keep| {
        errdefer std.debug.print("{s}, {s}\n", .{ keep, if (counted) "with a queue" else "without one" });
        var queue = DeferredTeardown.init(testing.allocator);
        defer queue.deinit();
        var page = try Page.makeWithQueue(.{}, if (counted) &queue else null);
        defer page.end();
        const before = live(&page, &interfaces);
        const frame = try page.childRealm();
        try ok(frame, "globalThis.kept = []; globalThis.d = null; globalThis.t = null; 'ok'");
        for (0..12) |_| {
            try ok(frame, "d = new DOMParser().parseFromString('<!doctype html><template><b>x</b><i>y</i></template>', 'text/html'); t = d.querySelector('template'); 'ok'");
            try ok(frame, keep);
        }
        try testing.expect(live(&page, &interfaces) > before);
        try endAsCollected(&page, frame);
        if (!counted) continue;
        // What the counts let go of is freed in the queue's next turns.
        queue.drainAll();
        try testing.expectEqual(before, live(&page, &interfaces));
    };
}
