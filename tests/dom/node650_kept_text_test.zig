//! dom.KeptText (GitHub #650): an object's own text, in the object while it is short.
const std = @import("std");
const testing = std.testing;
const KeptText = @import("dom").KeptText;

test "node650: a text of up to twenty-three bytes is kept with no block, and a longer one in its own" {
    try testing.expectEqual(@as(usize, 24), @sizeOf(KeptText));
    // Nothing is asked of it while the texts are short.
    var kept: KeptText = .{};
    for ([_][]const u8{ "", "a", "KeyA", "日本", "deleteSoftLineBackward", "a-type-of-23-bytes-long", "" }) |text| {
        try kept.set(testing.failing_allocator, text);
        try testing.expectEqualStrings(text, kept.slice());
        try testing.expect(kept.isInPlace());
    }
    const long = "a key that is longer than any there is";
    try testing.expectError(error.OutOfMemory, kept.set(testing.failing_allocator, long));
    try testing.expectEqualStrings("", kept.slice());
    for ([_][]const u8{ "a-type-of-24-bytes-long!", long, "short again", long }) |text| {
        try kept.set(testing.allocator, text);
        try testing.expectEqualStrings(text, kept.slice());
        try testing.expectEqual(text.len <= KeptText.most, kept.isInPlace());
    }
    // One that cannot be kept leaves the one there is.
    try testing.expectError(error.OutOfMemory, kept.set(testing.failing_allocator, "another that is longer than the room there is"));
    try testing.expectEqualStrings(long, kept.slice());
    kept.deinit(testing.allocator);
    try testing.expectEqualStrings("", kept.slice());
    try testing.expect(kept.isInPlace());
}

test "node650: a text set to a part of itself is that part" {
    var kept: KeptText = .{};
    defer kept.deinit(testing.allocator);
    try kept.set(testing.allocator, "a text that is longer than the room there is");
    try kept.set(testing.allocator, kept.slice()[2..6]);
    try testing.expectEqualStrings("text", kept.slice());
    try kept.set(testing.allocator, kept.slice()[1..3]);
    try testing.expectEqualStrings("ex", kept.slice());
}

test "node650: the zeroed text is the empty one" {
    const zeroed = std.mem.zeroes(KeptText);
    try testing.expectEqualStrings("", zeroed.slice());
    try testing.expect(zeroed.isInPlace());
}
