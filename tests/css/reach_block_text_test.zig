//! The text of a declaration block (CSSOM 6.7.2, "serialize a CSS declaration block") takes work that grows with its declarations, and not with their cube
//! (GitHub #2630).
//!
//! Each longhand asks for the shorthands that have it, and `all` has every one. `all: unset; opacity: .5` cannot be written by `all`, which each of several
//! hundred longhands found out again, and each time for the place of each of them from the first declaration on: 7 ms for one `cssText`. A shorthand that
//! cannot be written once is not asked for again, and a block of many says where each longhand is once.
//!
//! - Counted: `all` and another property cost no more than some times what their text is long.
const std = @import("std");
const css = @import("css");
const instruction_count = @import("instruction_count");

const a = std.testing.allocator;
const DeclarationBlock = css.declarations.DeclarationBlock;

fn read(block: *const DeclarationBlock, out: *std.ArrayList(u8)) !void {
    out.clearRetainingCapacity();
    try block.serialize(out);
}

test "the text of `all` and one property more takes no more than some work for each letter of it (GitHub #2630)" {
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(a);
    var block = try DeclarationBlock.parse(.{ .allocator = a }, "all: unset; opacity: .5");
    defer block.deinit();
    const cost = try instruction_count.perCall(1, 3, read, .{ &block, &out });
    try std.testing.expect(std.mem.indexOf(u8, out.items, "opacity: 0.5;") != null);
    errdefer std.debug.print("{d} instructions for a text of {d} letters\n", .{ cost, out.items.len });
    try std.testing.expect(out.items.len > 4000);
    // (A Debug build. It took 800 million, 130,000 for each letter.)
    try std.testing.expect(cost < instruction_count.budget(2000 * out.items.len));
}
