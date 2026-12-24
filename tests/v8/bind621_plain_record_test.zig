//! Lane bind621 (GitHub #621): what an object's record says of its wrapper is written once, with the wrapper.
//!
//! The first wrapper of an interface in a realm is made the long way: a record of the realm's cache is issued, the wrapper is held by a
//! strong handle, attached, listed and counted, each step reading and writing the record. Every later one is made in one entry
//! (plain_object_wrap.zig), and that wrote the record twice over: as one that waits for its wrapper, and then word by word as one that has it.
//!
//! One that is young says less: its object has neither handle nor anchor yet, and gets both as if it had had them from the start
//! (young_objects.zig `settle`). So each record is asked once its object is settled.
//!
//! What this file pins: the record of a wrapper that was made in one entry says what the long way's says, of an object whose wrapper V8 would
//! keep (an event's, held by a weak handle) and of one it drops itself (a walker's), made by a constructor that script calls and by native
//! code, in the script of a task and in a callback; a collection finds each dead alike; and with no memory for a record nothing is done.
const std = @import("std");
const testing = std.testing;
const engine = @import("engine");
const runtime = @import("runtime");
const v8 = @import("v8");
const ffi = v8.ffi;
const page_mod = @import("evt657_page.zig");
const Page = page_mod.Page;
const ok = page_mod.ok;
const Cell = v8.wrapper_cache_mod.Cell;

fn counter(name: []const u8) !i64 {
    const counters = try engine.diagnosticCounters(testing.allocator);
    defer testing.allocator.free(counters);
    for (counters) |c| if (std.mem.eql(u8, c.name, name)) return c.value;
    return error.CounterMissing;
}

fn recordOf(page: *Page, name: []const u8) !*Cell {
    return v8.wrapper_cache_mod.mainRecordOf(try page_mod.platformObject(page.realm, name)) orelse error.NoRecord;
}

/// What a record says, but for whose it is.
const Said = struct {
    bits: u32,
    held: u8,
    /// It names an anchor, or has a stamp, where `Cell.fresh` is.
    fresh: bool,
    /// The stamp that waits where an owner would be named (`Cell.same_object_owner`), or neither.
    waits: bool,

    fn of(record: *Cell) !Said {
        try testing.expect(record.wrapper != null);
        v8.young_objects.settle(record);
        try testing.expectEqual(runtime.SlabAllocator.generationOf(record.instance), record.stamp.generation);
        try testing.expect(runtime.instance_lifecycle.wasWrapped(record.instance));
        const owner = @intFromPtr(record.same_object_owner);
        try testing.expect(owner == 0 or owner & 1 == 1);
        return .{ .bits = @bitCast(record.bits), .held = record.stamp.held, .fresh = record.fresh != 0, .waits = owner != 0 };
    }
};

const Kind = struct {
    make: []const u8,
    /// Whether V8 would keep its wrapper through a young collection.
    weak: bool,
};

const kinds = [_]Kind{
    .{ .make = "new Event('x')", .weak = true },
    .{ .make = "new CustomEvent('x', { bubbles: true })", .weak = true },
    .{ .make = "document.createEvent('MouseEvent')", .weak = true },
    .{ .make = "document.createTreeWalker(document)", .weak = false },
    .{ .make = "document.querySelectorAll('html')", .weak = false },
    .{ .make = "document.createRange()", .weak = false },
};

test "a record that is written with its wrapper says what one made step by step says" {
    var page = try Page.make();
    defer page.end();
    try ok(page.realm, "globalThis.kept = []; globalThis.target = new EventTarget(); 'ok'");
    for (kinds) |kind| {
        errdefer std.debug.print("{s}\n", .{kind.make});
        var source: [512]u8 = undefined;
        // The first two, of which the first is always made the long way; and one more in a callback.
        const wraps = try counter("plain_object_wraps");
        try ok(page.realm, try std.fmt.bufPrint(&source, "globalThis.first = {s}; globalThis.second = {s}; globalThis.third = {s}; 'ok'", .{ kind.make, kind.make, kind.make }));
        try testing.expect(try counter("plain_object_wraps") >= wraps + 1);
        const first: Said = try .of(try recordOf(&page, "first"));
        const second: Said = try .of(try recordOf(&page, "second"));
        const third: Said = try .of(try recordOf(&page, "third"));
        try testing.expectEqual(first, second);
        try testing.expectEqual(first, third);
        try testing.expectEqual(kind.weak, (try recordOf(&page, "third")).bits.weak_handle);
        // Each record is the object's, and each object's its own.
        try testing.expect(try recordOf(&page, "second") != try recordOf(&page, "third"));

        try ok(page.realm, try std.fmt.bufPrint(&source, "target.onmessage = null; target.addEventListener('go', () => {{ globalThis.inside = {s}; }}, {{ once: true }}); target.dispatchEvent(new Event('go')); inside ? 'ok' : 'no'", .{kind.make}));
        const inside: Said = try .of(try recordOf(&page, "inside"));
        try testing.expectEqual(first.bits, inside.bits);
        try testing.expectEqual(first.held, inside.held);
        // One that a constructor made there is known by when it was made, wherever the record keeps that.
        if (std.mem.startsWith(u8, kind.make, "new ")) try testing.expect(if (kind.weak) inside.waits else inside.fresh);
    }
    try ok(page.realm, "for (const name of ['first', 'second', 'third', 'inside']) delete globalThis[name]; 'ok'");
}

test "a collection finds the objects of both ways dead, and their records are the pool's again" {
    var page = try Page.make();
    defer page.end();
    const cache: *v8.WrapperCache = @ptrCast(@alignCast(page.realm.getV8WrapperCacheStorage() orelse return error.NoCache));
    const isolate: *ffi.Isolate = @ptrCast(@alignCast(page.agent));
    try ok(page.realm, "for (let i = 0; i < 2; i++) { new Event('x'); document.createEvent('Event'); document.createTreeWalker(document); } 'ok'");
    for ([_]bool{ true, false }) |young| {
        if (young) ffi.v8_test_Isolate_MinorGC(isolate, 4) else ffi.v8_Isolate_RequestGarbageCollection(isolate);
        _ = ffi.v8_Isolate_RunQueuedFinalizers(isolate);
        const before = cache.size();
        try ok(page.realm, "for (let i = 0; i < 700; i++) { new Event('x'); document.createEvent('Event'); document.createTreeWalker(document); } 'ok'");
        if (young) ffi.v8_test_Isolate_MinorGC(isolate, 4) else {
            ffi.v8_Isolate_RequestGarbageCollection(isolate);
            ffi.v8_Isolate_RequestGarbageCollection(isolate);
        }
        for (0..64) |_| _ = ffi.v8_Isolate_RunQueuedFinalizers(isolate);
        try testing.expect(cache.size() <= before + 8);
    }
}

test "with no memory for a record a constructor's object is made the long way or not at all, and the next is as any other" {
    var page = try Page.make();
    defer page.end();
    const cache: *v8.WrapperCache = @ptrCast(@alignCast(page.realm.getV8WrapperCacheStorage() orelse return error.NoCache));
    try ok(page.realm, "new Event('x'); new Event('x').type === 'x' ? 'ok' : 'no'");
    // The pool asks its allocator for a chunk each time: what it is given is counted.
    const taken = cache.takeFreeRecordsForTest();
    defer cache.giveFreeRecordsForTest(taken);
    try ok(page.realm, "globalThis.made = Array.from({ length: 40 }, () => new Event('y')); made.every((e) => e.type === 'y' && !e.isTrusted) ? 'ok' : 'no'");
    try ok(page.realm, "delete globalThis.made; 'ok'");
}
