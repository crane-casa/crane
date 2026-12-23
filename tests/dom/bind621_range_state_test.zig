//! GitHub #621 (lane bind621): a live range's state - its two boundary points, what holds their nodes, its place in its document's list -
//! is in the range's own State (runtime.OwnState), as Blink's, WebKit's and Gecko's are members of the Range object. It was a block of the
//! heap of its own, made and freed with every range.
const std = @import("std");
const interfaces = @import("interfaces");

test "a range is one State block, with its boundary points in it" {
    try std.testing.expect(interfaces.Range.State.internal_kind == .embedded);
    // The root of its chain keeps the word that says which levels are made, and nothing else: each kind of range has its own points.
    try std.testing.expectEqual(@sizeOf(u64), @sizeOf(interfaces.AbstractRange.State));
    try std.testing.expectEqual(0, @offsetOf(interfaces.Range.State, "base"));
}
