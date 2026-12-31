//! What an element says of `-webkit-line-clamp` and of `line-clamp` that stands in a clamped one, and clamps nothing itself (GitHub #1527): "none", as in Chrome 160,
//! Firefox 162 and Safari 27.3, though it has its parent's `block-ellipsis` (CSS Overflow 4 5.2, "Inherited: yes"), for which neither shorthand has a value.
const std = @import("std");
const h = @import("bx1_helpers.zig");
const testing = std.testing;

/// What the two say of an element with `own` in one with `around`.
fn expectBelow(around: []const u8, own: []const u8, legacy: []const u8, clamp: []const u8) !void {
    const allocator = testing.allocator;
    var outer = try h.Block.parse(.{ .allocator = allocator }, around);
    defer outer.deinit();
    const parent = try h.compute(allocator, &outer, null);
    defer parent.destroy();
    var block = try h.Block.parse(.{ .allocator = allocator }, own);
    defer block.deinit();
    const style = try h.compute(allocator, &block, parent);
    defer style.destroy();
    errdefer std.debug.print("{s} in {s}\n", .{ own, around });
    try h.expect(style, "-webkit-line-clamp", legacy, allocator);
    try h.expect(style, "line-clamp", clamp, allocator);
}

test "an element in a clamped one that clamps nothing has a line clamp of none" {
    try expectBelow("-webkit-line-clamp: 2", "", "none", "none");
    try expectBelow("line-clamp: 2 'more'", "color: red", "none", "none");
    try expectBelow("-webkit-line-clamp: 2", "-webkit-line-clamp: 3", "3", "3 -webkit-legacy");
    // One with something of its own that the shorthand cannot say answers nothing, as before (css/css-overflow/parsing/webkit-line-clamp-computed.html).
    try expectBelow("", "-webkit-line-clamp: 1; max-lines: auto", "", "auto -webkit-legacy");
    try expectBelow("", "-webkit-line-clamp: 1; continue: normal", "", "");
    try expectBelow("-webkit-line-clamp: 2", "-webkit-line-clamp: 1; block-ellipsis: no-ellipsis", "", "1 no-ellipsis -webkit-legacy");
}

test "what a rule declares of a line clamp is said as it was" {
    const allocator = testing.allocator;
    var block = try h.Block.parse(.{ .allocator = allocator }, "max-lines: auto; block-ellipsis: ellipsis; continue: normal");
    defer block.deinit();
    try h.specified(&block, "-webkit-line-clamp", "", allocator);
    try h.specified(&block, "line-clamp", "", allocator);
}
