//! A node's rare block that holds nothing goes with the node and sends it through no destruction
//! chain (dom.plain_teardown, GitHub #764): `isSpent` is the one place that is asked. These ask it
//! of a block with each field in turn, so a field that is added later sends its node through the
//! chain until `isSpent` says what an empty place of it means. With an object that lives and one
//! that the collector took: tests/html/parse2_plain_words_test.zig.

const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const dom = @import("dom");

const rare_data = dom.node_rare_data;
const Field = rare_data.Field;
const Flag = rare_data.Flag;
const Holder = rare_data.Holder;

const context: rare_data.Context = .{ .allocator = testing.allocator };

test "a rare block is spent with the empty place of a style object, and with no other field's place" {
    inline for (comptime std.enums.values(Field)) |field| {
        errdefer std.debug.print("the field is {t}\n", .{field});
        const style = field == .style_object;
        // Alone.
        var alone: Holder = .{};
        defer rare_data.destroy(context, &alone);
        try testing.expect(rare_data.isSpent(alone));
        try rare_data.reserve(context, &alone, field);
        try testing.expectEqual(style, rare_data.isSpent(alone));
        // Beside it, added before and after.
        try rare_data.reserve(context, &alone, .style_object);
        try testing.expectEqual(style, rare_data.isSpent(alone));
        var after: Holder = .{};
        defer rare_data.destroy(context, &after);
        try rare_data.reserve(context, &after, .style_object);
        try testing.expect(rare_data.isSpent(after));
        try rare_data.reserve(context, &after, field);
        try testing.expectEqual(style, rare_data.isSpent(after));
    }
}

test "a rare block with a flag of a field is not spent" {
    inline for (comptime std.enums.values(Flag)) |flag| {
        errdefer std.debug.print("the flag is {t}\n", .{flag});
        var holder: Holder = .{};
        defer rare_data.destroy(context, &holder);
        try rare_data.reserve(context, &holder, .style_object);
        rare_data.setFlag(&holder, flag, true);
        try testing.expect(!rare_data.isSpent(holder));
        rare_data.setFlag(&holder, flag, false);
        try testing.expect(rare_data.isSpent(holder));
    }
}

test "the bytes of a spent rare block go with it" {
    var memory: runtime.gc.ExternalMemory = .{};
    const counted: rare_data.Context = .{ .allocator = testing.allocator, .memory = &memory };
    var holder: Holder = .{};
    // None: nothing to free.
    rare_data.freeSpent(counted, &holder);
    try rare_data.reserve(counted, &holder, .style_object);
    try testing.expectEqual(rare_data.blockBytesFor(1), memory.live);
    rare_data.freeSpent(counted, &holder);
    try testing.expect(holder.block == null);
    try testing.expectEqual(0, memory.live);
}
