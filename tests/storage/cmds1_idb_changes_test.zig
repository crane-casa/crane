//! What a transaction of IndexedDB changes takes as many steps with tens of thousands of changes in it as with a few (GitHub #2001).
//!
//! The changes stood in one list, in the order of their keys, and all behind a new one moved up a place. The entries of an index lie behind
//! the records, so that each put() to a store with an index moved most of them: 346,000 instructions with 20,000 in one transaction, 108,000
//! with 1,000.

const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const instruction_count = @import("instruction_count");
const backing_store = @import("storage").indexeddb.backing_store;

fn ignore(context: ?*anyopaque, event: *const platform.PlatformEvent) callconv(.c) void {
    _ = .{ context, event };
}

/// The instructions of each of `many` changes in one transaction, whose keys come in no order.
fn each(backing: *backing_store.BackingStore, many: u32) !u64 {
    const transaction = try backing.begin();
    defer transaction.destroy();
    var counter = try instruction_count.Counter.start();
    defer counter.deinit();
    for (0..many) |i| {
        var key: [4]u8 = undefined;
        // (An odd factor: no two are the same.)
        std.mem.writeInt(u32, &key, @as(u32, @intCast(i)) *% 2654435761, .big);
        try transaction.put(&key, "value");
    }
    return counter.read() / many;
}

test "a change of a transaction takes as many steps, however many it has" {
    const browser = try platform.createBrowserPlatform(testing.allocator, &.{}, .{ .context = null, .post = ignore });
    defer platform.destroyBrowserPlatform(browser);
    var backing = try backing_store.BackingStore.init(testing.allocator, browser);
    const few = try each(&backing, 1_000);
    const many = try each(&backing, 40_000);
    errdefer std.debug.print("{d} instructions each of 1,000, {d} each of 40,000\n", .{ few, many });
    try testing.expect(many < few * 3 / 2);
}
