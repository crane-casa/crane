//! What the deferred teardown queue keeps is counted (lane parse2, GitHub
//! #735): `gc_bench` prints `DeferredTeardown.keptItems` beside the live
//! objects, so that no kept item is read as a leak, nor a leaked item as a
//! kept one. How items are kept: parse2_queue_items_test.zig.

const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const DeferredTeardown = runtime.gc.DeferredTeardown;

const delegates = .{};
const vtable = runtime.VTable{ .name = "KeptItemsCountTest", .deinit = null, .methods_ptr = &delegates };

fn runOne(_: *DeferredTeardown.Item, _: usize) DeferredTeardown.Progress {
    return .{ .freed = 1, .done = true };
}

const one_node: DeferredTeardown.Steps = .{ .run = runOne };

test "the kept items are those finished and not taken again, never one that waits for its tree" {
    var scope = runtime.BrowserScope.init(testing.allocator);
    defer scope.deinit();
    const root = try scope.slab.alloc(&vtable);
    defer scope.slab.free(root);
    var queue = DeferredTeardown.init(testing.allocator);
    defer queue.deinit();
    const dead: DeferredTeardown.Request = .{
        .instance = root,
        .generation = runtime.SlabAllocator.generationOf(root),
        .owner = null,
        .steps = &one_node,
        .weight = 1,
    };
    try testing.expectEqual(@as(usize, 0), queue.keptItems());
    for (0..5) |_| try testing.expect(queue.push(dead));
    // Five trees wait, each with its item.
    try testing.expectEqual(@as(usize, 5), queue.len());
    try testing.expectEqual(@as(usize, 0), queue.keptItems());
    try testing.expectEqual(@as(usize, 3), queue.runSlice(3));
    try testing.expectEqual(@as(usize, 2), queue.len());
    try testing.expectEqual(@as(usize, 3), queue.keptItems());
    try testing.expect(queue.push(dead));
    try testing.expectEqual(@as(usize, 2), queue.keptItems());
    queue.drainAll();
    try testing.expectEqual(@as(usize, 0), queue.keptItems());
}
