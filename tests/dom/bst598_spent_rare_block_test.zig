//! What an element keeps of the object of its `style` attribute alone (dom.node_rare_data, GitHub
//! #764): the hold, in the element's own word, with no block round it. The first other field takes it
//! into the block that it makes. And when nothing of it is to end (`isSpent`), so that the element goes
//! back to the heap the plain way (dom.plain_teardown). With an object that lives and one that the
//! collector took: tests/html/parse2_plain_words_test.zig, tests/html/bst598_kept_style_test.zig.

const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const dom = @import("dom");

const rare_data = dom.node_rare_data;
const Field = rare_data.Field;
const Holder = rare_data.Holder;

test "a holder with a style object's place, or a listener list's, is spent, and with any other field's it is not" {
    @setEvalBranchQuota(10_000);
    const context: rare_data.Context = .{ .allocator = testing.allocator };
    inline for (comptime std.enums.values(Field)) |field| {
        errdefer std.debug.print("the field is {t}\n", .{field});
        // The two whose value is the holder's own word while it is alone: a place kept for one is nothing.
        const word = field == .style_object or field == .event_listeners;
        // Alone.
        var alone: Holder = .{};
        defer rare_data.destroy(context, &alone);
        try testing.expect(rare_data.isSpent(alone));
        try rare_data.reserve(context, &alone, field);
        try testing.expectEqual(word, rare_data.isSpent(alone));
        try testing.expectEqual(word, alone.isEmpty());
        // Beside it, added before and after.
        try rare_data.reserve(context, &alone, .style_object);
        try testing.expectEqual(word, rare_data.isSpent(alone));
        var after: Holder = .{};
        defer rare_data.destroy(context, &after);
        try rare_data.reserve(context, &after, .style_object);
        try testing.expect(rare_data.isSpent(after));
        try rare_data.reserve(context, &after, field);
        try testing.expectEqual(word, rare_data.isSpent(after));
    }
}

test "a style object's hold is the holder's word while it is alone, and the block's from the first other field on" {
    @setEvalBranchQuota(10_000);
    var memory: runtime.gc.ExternalMemory = .{};
    const context: rare_data.Context = .{ .allocator = testing.allocator, .memory = &memory };
    var objects: [2]u64 align(16) = @splat(0);
    const first: *anyopaque = @ptrCast(&objects[0]);
    const second: *anyopaque = @ptrCast(&objects[1]);
    inline for (comptime std.enums.values(Field)) |field| if (comptime field != .style_object) {
        errdefer std.debug.print("the field is {t}\n", .{field});
        var holder: Holder = .{};
        // Kept, read, kept again and ended with no memory taken.
        try rare_data.reserve(context, &holder, .style_object);
        rare_data.putReserved(&holder, .style_object, first);
        try testing.expect(rare_data.get(holder, .style_object).? == first and !holder.isEmpty());
        try testing.expect(holder.block() == null and rare_data.get(holder, field) == null);
        rare_data.clear(&holder, .style_object);
        try testing.expect(rare_data.get(holder, .style_object) == null and holder.isEmpty());
        try rare_data.put(context, &holder, .style_object, second);
        try testing.expectEqual(@as(usize, 0), memory.live);
        // The other field's block has it, and the block's place is its own from there on.
        try rare_data.reserve(context, &holder, field);
        try testing.expect(rare_data.get(holder, .style_object).? == second and rare_data.has(holder, field));
        try testing.expectEqual(rare_data.blockBytesFor(2), memory.live);
        rare_data.putReserved(&holder, .style_object, first);
        try testing.expect(rare_data.get(holder, .style_object).? == first);
        rare_data.clear(&holder, .style_object);
        try testing.expect(rare_data.get(holder, .style_object) == null and !holder.isEmpty());
        rare_data.destroy(context, &holder);
        try testing.expect(holder.isEmpty());
        try testing.expectEqual(@as(usize, 0), memory.live);
        // A block that came first makes the place for it. (A listener list alone has none.)
        if (comptime field == .event_listeners) continue;
        try rare_data.reserve(context, &holder, field);
        const alone = memory.live;
        try rare_data.reserve(context, &holder, .style_object);
        rare_data.putReserved(&holder, .style_object, first);
        try testing.expect(rare_data.get(holder, .style_object).? == first and memory.live > alone);
        rare_data.clear(&holder, .style_object);
        rare_data.destroy(context, &holder);
        try testing.expectEqual(@as(usize, 0), memory.live);
    };
}
