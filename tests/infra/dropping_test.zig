//! src/base/dropping.zig: a list lets go of items and keeps its room (GitHub #1124).
const std = @import("std");
const dropping = @import("dropping");
const testing = std.testing;

/// The bytes that the room of `list` has behind its items.
fn behind(list: *const std.ArrayList(u32)) []const u8 {
    return std.mem.sliceAsBytes(list.allocatedSlice()[list.items.len..]);
}

fn allAre(bytes: []const u8, byte: u8) bool {
    for (bytes) |one| if (one != byte) return false;
    return true;
}

test "what a list drops and may still be read is written over, in every safe build" {
    if (!std.debug.runtime_safety) return error.SkipZigTest;
    const allocator = testing.allocator;
    var list: std.ArrayList(u32) = try .initCapacity(allocator, 8);
    defer list.deinit(allocator);
    list.appendSliceAssumeCapacity(&.{ 1, 2, 3, 4 });
    const room = list.capacity;

    dropping.from(&list, 3);
    try testing.expectEqualSlices(u32, &.{ 1, 2, 3 }, list.items);
    try testing.expect(allAre(behind(&list)[0..4], 0xaa));

    dropping.all(&list);
    try testing.expectEqual(@as(usize, 0), list.items.len);
    try testing.expectEqual(room, list.capacity);
    try testing.expect(allAre(behind(&list)[0..16], 0xaa));
}

test "a list with nothing to drop is left as it is" {
    const allocator = testing.allocator;
    var none: std.ArrayList(u32) = .empty;
    dropping.all(&none);
    dropping.from(&none, 0);
    try testing.expectEqual(@as(usize, 0), none.capacity);

    var list: std.ArrayList(u32) = .empty;
    defer list.deinit(allocator);
    try list.appendSlice(allocator, &.{ 1, 2, 3 });
    dropping.from(&list, 3);
    try testing.expectEqualSlices(u32, &.{ 1, 2, 3 }, list.items);
}

test "a list may be named by a pointer to it, and by a variable that holds one" {
    const allocator = testing.allocator;
    var list: std.ArrayList(u8) = .empty;
    defer list.deinit(allocator);
    const held = &list;
    try list.appendSlice(allocator, "abc");
    dropping.from(&held, 1);
    try testing.expectEqualStrings("a", list.items);
    dropping.all(held);
    try testing.expectEqualStrings("", list.items);
}

test "a map is emptied as std empties it" {
    const allocator = testing.allocator;
    var map: std.AutoHashMapUnmanaged(u32, u32) = .empty;
    defer map.deinit(allocator);
    for (0..20) |i| try map.put(allocator, @intCast(i), 1);
    dropping.all(&map);
    try testing.expectEqual(@as(usize, 0), map.count());
    try testing.expect(!map.contains(3));
    var in_order: std.array_hash_map.Auto(u32, u32) = .empty;
    defer in_order.deinit(allocator);
    try in_order.put(allocator, 1, 1);
    dropping.all(&in_order);
    try testing.expectEqual(@as(usize, 0), in_order.count());
}
