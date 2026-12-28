//! A block with many custom properties is read in as many steps as it has declarations. A page's theme has them by the hundred, 1,520 in one block of a
//! real page's, and each was compared with all that stood before it, twice.
//!
//! Counted: ten times as many take ten times the instructions, by each way that a block is read.
const std = @import("std");
const testing = std.testing;
const instruction_count = @import("instruction_count");
const css = @import("css");
const BlockText = css.block_text.BlockText;
const DeclarationBlock = css.declarations.DeclarationBlock;
const options: css.properties.ParseOptions = .{ .allocator = testing.allocator };

/// The block as a sheet's reader reads it.
fn read(text: []const u8, seen: *DeclarationBlock.Seen) !DeclarationBlock {
    var block: DeclarationBlock = .init(testing.allocator);
    errdefer block.deinit();
    var inside: BlockText = .{ .text = text };
    if (try block.addTexts(options, &inside, seen) != .end) return error.NotPlain;
    return block;
}

fn readOnce(text: []const u8) !void {
    var seen: DeclarationBlock.Seen = .empty;
    var block = try read(text, &seen);
    block.deinit();
}

fn parseOnce(text: []const u8) !void {
    var block = try DeclarationBlock.parse(options, text);
    block.deinit();
}

fn theme(count: usize) ![]u8 {
    var text: std.ArrayList(u8) = .empty;
    errdefer text.deinit(testing.allocator);
    for (0..count) |i| try text.print(testing.allocator, "--theme-colour-{d}: #0{d:0>5};", .{ i, i });
    try text.append(testing.allocator, '}');
    return text.toOwnedSlice(testing.allocator);
}

fn grows(comptime once: fn ([]const u8) anyerror!void, end: usize) !void {
    const few = try theme(150);
    defer testing.allocator.free(few);
    const many = try theme(1500);
    defer testing.allocator.free(many);
    const a = try instruction_count.perCall(1, 3, once, .{few[0 .. few.len - end]});
    const b = try instruction_count.perCall(1, 3, once, .{many[0 .. many.len - end]});
    errdefer std.debug.print("150 declarations: {d} instructions, 1,500: {d}\n", .{ a, b });
    try testing.expect(b < a * 13);
}

test "a block of a sheet with ten times the custom properties takes ten times the steps" {
    try grows(readOnce, 0);
}

test "a style attribute with ten times the custom properties takes ten times the steps" {
    try grows(parseOnce, 1);
}
