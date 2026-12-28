//! A block with many custom properties is read in as many steps as it has declarations. A page's theme has them by the hundred, 1,520 in one block of a
//! real page's, and each was compared with all that stood before it, twice.
//!
//! Counted: ten times as many take ten times the instructions, by each way that a block is read. Said: which declaration of a name stays, and where.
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
    defer seen.deinit(testing.allocator);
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

test "of the declarations of a custom property the last one stays, at its place, unless one before it is important" {
    var prng: std.Random.DefaultPrng = .init(testing.random_seed);
    const r = prng.random();
    const names = [_][]const u8{ "color", "Color", "margin", "top" };
    const values = [_][]const u8{ "1px", "red", "var(--n3)", "inherit", "calc(1px + 2px)", "" };
    var text: std.ArrayList(u8) = .empty;
    defer text.deinit(testing.allocator);
    var seen: DeclarationBlock.Seen = .empty;
    defer seen.deinit(testing.allocator);
    for (0..400) |_| {
        text.clearRetainingCapacity();
        const different = 1 + r.uintLessThan(usize, 90);
        for (0..r.uintLessThan(usize, 120)) |_| {
            if (r.uintLessThan(u8, 6) == 0) try text.appendSlice(testing.allocator, names[r.uintLessThan(usize, names.len)]) else try text.print(testing.allocator, "--n{d}", .{r.uintLessThan(usize, different)});
            try text.print(testing.allocator, ":{s}{s};", .{ values[r.uintLessThan(usize, values.len)], if (r.uintLessThan(u8, 5) == 0) " !important" else "" });
        }
        try text.append(testing.allocator, '}');
        errdefer std.debug.print("{s}\n", .{text.items});

        // One `Seen` for one block after another, as a sheet's reader has.
        seen.clear();
        var together = try read(text.items, &seen);
        defer together.deinit();
        var again: DeclarationBlock.Seen = .empty;
        defer again.deinit(testing.allocator);
        again.readAgain(&together);
        try testing.expectEqual(again.longhands, seen.longhands);

        // Each with no word of what is there.
        var single: DeclarationBlock = .init(testing.allocator);
        defer single.deinit();
        var beside: BlockText = .{ .text = text.items };
        while (true) switch (beside.next()) {
            .declaration => |written| try single.addWritten(options, written, null),
            .end => break,
            else => return error.NotPlain,
        };
        try testing.expect(together.interchangeable(&single));
        try testing.expectEqual(single.custom_count, together.custom_count);

        var parsed = try DeclarationBlock.parse(options, text.items[0 .. text.items.len - 1]);
        defer parsed.deinit();
        try testing.expect(together.interchangeable(&parsed));
    }
}
