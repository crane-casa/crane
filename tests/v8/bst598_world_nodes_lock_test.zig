//! A node that a client's isolated world has read is looked for in that world as it goes, and its agent says which worlds there are from its own record: no lock of the
//! whole process for each node (GitHub #2121). A page of 12,000 rows that was left had 14 of the 42 million instructions of its end there.
const std = @import("std");
const builtin = @import("builtin");
const testing = std.testing;
const runtime = @import("runtime");
const v8 = @import("v8");
const ffi = v8.ffi;
const fixture = @import("evt657_page.zig");

/// How often the agent's record is asked for under the registry's lock while a list of `count` elements goes that a world of the page has read.
fn lockedForAList(count: usize) !u64 {
    var queue = runtime.gc.DeferredTeardown.init(testing.allocator);
    defer queue.deinit();
    var page = try fixture.Page.makeWithQueue(.{}, &queue);
    defer page.end();
    const world = try page.world(7);
    var buffer: [160]u8 = undefined;
    try fixture.ok(page.realm, try std.fmt.bufPrint(&buffer, "for (let i = 0; i < {d}; i++) document.body.append(document.createElement('i')); 'ok'", .{count}));
    try fixture.ok(world, "for (const e of document.body.childNodes) e.read = true; 'ok'");
    const live = page.browser.slab.stats().currently_allocated;
    const record = try page.record();
    const isolate: *ffi.Isolate = @ptrCast(@alignCast(page.agent));
    try fixture.ok(page.realm, "document.body.replaceChildren(); 'ok'");
    const before = record.locked_record_answers.load(.monotonic);
    ffi.v8_test_Isolate_CollectWithoutDrain(isolate);
    _ = ffi.v8_Isolate_RunQueuedFinalizers(isolate);
    queue.drainAll();
    const asked = record.locked_record_answers.load(.monotonic) - before;
    // They went.
    try testing.expect(page.browser.slab.stats().currently_allocated + count <= live);
    return asked;
}

test "bst598: a list that goes is looked for in the isolated worlds of its page with no lock for each node" {
    if (builtin.mode != .debug) return error.SkipZigTest;
    const few = try lockedForAList(100);
    const many = try lockedForAList(1100);
    errdefer std.debug.print("\n{d} answers under the lock with 100 nodes, {d} with 1,100\n", .{ few, many });
    try testing.expectEqual(few, many);
}
