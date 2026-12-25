//! GitHub #1192: `point.matrixTransform(matrix)` reads the matrix's numbers at once, also after a collection has moved what its prototypes have.
//!
//! A matrix that is given as an argument is a dictionary, whose 22 members are the getters of its prototypes. They are looked through once
//! (engines/v8 v8_wrapper.cpp, "WHAT AN OBJECT OF NUMBERS GIVES"), and from there the call takes the numbers of the object, as long as
//! the prototypes are what they were. A prototype that nothing has read through has its properties in a dictionary, which is an object
//! like any other: the first young collection copies it, the second moves it to the old generation.
//!
//! What this file pins: neither makes the call go the general way, nor does any later one. There the point would get an instance for good,
//! and each call would take 18,000 instructions for 1,600.

const std = @import("std");
const builtin = @import("builtin");
const testing = std.testing;
const runtime = @import("runtime");
const engine = @import("engine");
const v8 = @import("v8");
const ffi = v8.ffi;
const page_mod = @import("evt657_page.zig");
const Page = page_mod.Page;
const ok = page_mod.ok;

/// The adapter's counter `name` (the page's isolate is the current one).
fn counter(name: []const u8) !i64 {
    const counters = try engine.diagnosticCounters(testing.allocator);
    defer testing.allocator.free(counters);
    for (counters) |c| if (std.mem.eql(u8, c.name, name)) return c.value;
    std.debug.print("the adapter reports no counter named {s}\n", .{name});
    return error.CounterMissing;
}

test "node650: a matrix that a page keeps gives a call its numbers at once after each of the collections that move what its prototypes have" {
    // (Counted in a Debug build alone.)
    if (builtin.mode != .debug) return error.SkipZigTest;
    var queue = runtime.gc.DeferredTeardown.init(testing.allocator);
    defer queue.deinit();
    var page = try Page.makeWithQueue(.{}, &queue);
    defer page.end();
    // Nothing reads a member of the matrix by its name.
    try ok(page.realm, "globalThis.p = new DOMPoint(1, 2); globalThis.m = new DOMMatrix([1, 0, 0, 1, 2, 3]); 'ok'");
    const bound = try counter("number_objects_bound");
    for (0..8) |collections| {
        errdefer std.debug.print("after {d} young collections\n", .{collections});
        try ok(page.realm, "(() => { let k = 0; for (let i = 0; i < 20; i++) if (p.matrixTransform(m).x === 3) k++; return k === 20 ? 'ok' : 'k=' + k; })()");
        try testing.expectEqual(bound, try counter("number_objects_bound"));
        const full = try counter("full_gc_count");
        ffi.v8_test_Isolate_MinorGC(@ptrCast(@alignCast(page.agent)), 1);
        try testing.expectEqual(full, try counter("full_gc_count"));
    }
}
