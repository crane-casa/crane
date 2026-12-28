//! A Blob's bytes never change once it has them: one that is made of a part of another one's, or of all of them, has a reference to them and no copy. A page
//! that uploads a file of its own in pieces takes slice after slice of one large Blob.
//!
//! - Counted: the memory that a slice of a large Blob asks for, and that a Blob made of several parts does.
//! - Guarded: a slice's bytes when the Blob that it was made of has gone, that a slice of a slice keeps only the first one, and that a few bytes of a large Blob
//!   keep nothing of it.
const std = @import("std");
const testing = std.testing;
const file = @import("file");

const BlobData = file.BlobData;
const Counting = std.testing.FailingAllocator;

fn large(allocator: std.mem.Allocator) !*BlobData {
    const bytes = try allocator.alloc(u8, 1 << 20);
    for (bytes, 0..) |*byte, i| byte.* = @truncate(i *% 31 +% i / 256);
    errdefer allocator.free(bytes);
    return BlobData.initTaking(allocator, bytes, "a/b");
}

test "a slice of a large Blob is made with no copy of its bytes, and has them when that Blob has gone" {
    var counting: Counting = .init(testing.allocator, .{});
    const allocator = counting.allocator();
    const whole = try large(allocator);
    const before = counting.allocated_bytes;
    const part = try file.algorithms.sliceBlob(allocator, whole, 1000, -1000, "Text/Plain");
    defer part.deinit();
    const again = try file.algorithms.sliceBlob(allocator, part, 24, 500_024, null);
    try testing.expect(counting.allocated_bytes - before < 1024);
    try testing.expectEqual(whole.memoryBytes().?.ptr + 1000, part.memoryBytes().?.ptr);
    // The slice of a slice refers to the first one, and to nothing between.
    try testing.expectEqual(@as(u32, 3), whole.ref_count.load(.monotonic));
    try testing.expectEqual(@as(u32, 1), part.ref_count.load(.monotonic));
    whole.deinit();
    try testing.expectEqual(@as(usize, (1 << 20) - 2000), part.memoryBytes().?.len);
    try testing.expectEqual(@as(usize, 500_000), again.memoryBytes().?.len);
    for (again.memoryBytes().?, 1024..) |byte, i| if (byte != @as(u8, @truncate(i *% 31 +% i / 256))) return error.OtherBytes;
    try testing.expectEqualStrings("text/plain", part.getType());
    try testing.expectEqualStrings("", again.getType());
    again.deinit();
}

test "a few bytes of a large Blob keep nothing of it, and any of a small one do" {
    const allocator = testing.allocator;
    const whole = try large(allocator);
    defer whole.deinit();
    const head = try file.algorithms.sliceBlob(allocator, whole, 0, 16, null);
    defer head.deinit();
    try testing.expectEqual(@as(u32, 1), whole.ref_count.load(.monotonic));
    try testing.expectEqualSlices(u8, whole.memoryBytes().?[0..16], head.memoryBytes().?);

    const small = try BlobData.init(allocator, "a small one", "");
    const word = try file.algorithms.sliceBlob(allocator, small, 2, 7, null);
    defer word.deinit();
    const none = try file.algorithms.sliceBlob(allocator, small, 7, 2, null);
    defer none.deinit();
    try testing.expectEqual(@as(u32, 2), small.ref_count.load(.monotonic));
    small.deinit();
    try testing.expectEqualStrings("small", word.memoryBytes().?);
    try testing.expectEqual(@as(u64, 0), none.size());
}

test "a Blob of several parts asks for its bytes once, and one of a Blob alone not at all" {
    var counting: Counting = .init(testing.allocator, .{});
    const allocator = counting.allocator();
    const whole = try large(allocator);
    defer whole.deinit();
    var before = counting.allocated_bytes;
    const made = try file.algorithms.processBlobPartsToData(allocator, &.{ .{ .string = "head" }, .{ .blob = whole }, .{ .buffer = "tail" } }, .{}, "a/b");
    defer made.deinit();
    try testing.expect(counting.allocated_bytes - before < (1 << 20) + 1024);
    try testing.expectEqual(@as(u64, (1 << 20) + 8), made.size());

    before = counting.allocated_bytes;
    const same = try file.algorithms.processBlobPartsToData(allocator, &.{.{ .blob = whole }}, .{}, "c/d");
    defer same.deinit();
    try testing.expect(counting.allocated_bytes - before < 1024);
    try testing.expectEqualStrings("c/d", same.getType());
    try testing.expectEqual(whole.memoryBytes().?.ptr, same.memoryBytes().?.ptr);
}

test "no step of a slice or a Blob of parts leaves anything when memory is out" {
    try testing.checkAllAllocationFailures(testing.allocator, struct {
        fn run(allocator: std.mem.Allocator) !void {
            const whole = try BlobData.init(allocator, "some bytes of a Blob", "a/b");
            defer whole.deinit();
            const part = try file.algorithms.sliceBlob(allocator, whole, 1, 9, "c/d");
            defer part.deinit();
            const made = try file.algorithms.processBlobPartsToData(allocator, &.{ .{ .blob = part }, .{ .string = "x" } }, .{}, "e/f");
            defer made.deinit();
            try testing.expectEqualStrings("ome bytex", made.memoryBytes().?);
        }
    }.run, .{});
}
