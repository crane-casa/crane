//! What a node keeps of the object of its `style`, `classList`, `dataset`, `attributes`, `relList`, `part`,
//! `childNodes` or `children` attribute alone (dom.node_rare_data's `object_holds`, GitHub #764, #945): the
//! hold, in the node's own word, with no block round it. The first other field takes it into the block that it makes,
//! and another of the eight is one. And when nothing of it is to end (`isSpent`), so that the node goes
//! back to the heap the plain way (dom.plain_teardown). With an object that lives and one that the
//! collector took: tests/html/parse2_plain_words_test.zig, tests/html/bst598_kept_style_test.zig.

const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const dom = @import("dom");

const rare_data = dom.node_rare_data;
const Field = rare_data.Field;
const Holder = rare_data.Holder;

/// Whether `field`'s slot is the hold of an object that the engine alone keeps.
fn isHold(comptime field: Field) bool {
    return comptime std.mem.findScalar(Field, &rare_data.object_holds, field) != null;
}

/// Whether `field` is another whose value is the holder's word while it is alone: a listener list, a list of registered observers or a
/// custom element's definition (evt657_r19_lone_list_test.zig, evt657_r33_lone_observers_test.zig, bind621_lone_definition_test.zig).
fn isAlone(comptime field: Field) bool {
    return comptime field == .event_listeners or field == .registered_observers or field == .custom_element_definition;
}

/// `holder` has `field`: the hold of `object`, or any other field's place.
fn give(context: rare_data.Context, holder: *Holder, comptime field: Field, object: *anyopaque) !void {
    if (comptime isHold(field)) return rare_data.put(context, holder, field, object);
    try rare_data.reserve(context, holder, field);
}

test "a holder with the place of what may be alone in it is spent, and with any other field's it is not" {
    @setEvalBranchQuota(100_000);
    const context: rare_data.Context = .{ .allocator = testing.allocator };
    inline for (comptime std.enums.values(Field)) |field| {
        errdefer std.debug.print("the field is {t}\n", .{field});
        // Those whose value is the holder's own word while it is alone: a place kept for one is nothing.
        const kept = comptime isHold(field) or isAlone(field);
        // Alone.
        var alone: Holder = .{};
        defer rare_data.destroy(context, &alone);
        try testing.expect(rare_data.isSpent(alone));
        try rare_data.reserve(context, &alone, field);
        try testing.expectEqual(kept, rare_data.isSpent(alone));
        try testing.expectEqual(kept, alone.isEmpty());
        // Beside each of them, added before and after.
        inline for (rare_data.object_holds) |hold| {
            errdefer std.debug.print("beside {t}\n", .{hold});
            var before: Holder = .{};
            defer rare_data.destroy(context, &before);
            try rare_data.reserve(context, &before, field);
            try rare_data.reserve(context, &before, hold);
            try testing.expectEqual(kept, rare_data.isSpent(before));
            var after: Holder = .{};
            defer rare_data.destroy(context, &after);
            try rare_data.reserve(context, &after, hold);
            try testing.expect(rare_data.isSpent(after));
            try rare_data.reserve(context, &after, field);
            try testing.expectEqual(kept, rare_data.isSpent(after));
        }
    }
}

test "a hold is the holder's word while it is alone, and the block's from the first other field on" {
    @setEvalBranchQuota(100_000);
    var memory: runtime.gc.ExternalMemory = .{};
    const context: rare_data.Context = .{ .allocator = testing.allocator, .memory = &memory };
    // As a hold's cell is: two words.
    var objects: [3]u128 align(16) = @splat(0);
    const first: *anyopaque = @ptrCast(&objects[0]);
    const second: *anyopaque = @ptrCast(&objects[1]);
    const other: *anyopaque = @ptrCast(&objects[2]);
    inline for (rare_data.object_holds) |hold| inline for (comptime std.enums.values(Field)) |field| if (comptime field != hold) {
        errdefer std.debug.print("the hold is {t}, the field {t}\n", .{ hold, field });
        var holder: Holder = .{};
        // Kept, read, kept again and ended with no memory taken. No other field reads it.
        try rare_data.reserve(context, &holder, hold);
        rare_data.putReserved(&holder, hold, first);
        try testing.expect(rare_data.get(holder, hold).? == first and !holder.isEmpty());
        try testing.expect(holder.block() == null and rare_data.get(holder, field) == null);
        rare_data.clear(&holder, field);
        try testing.expect(rare_data.get(holder, hold).? == first);
        rare_data.clear(&holder, hold);
        try testing.expect(rare_data.get(holder, hold) == null and holder.isEmpty());
        try rare_data.put(context, &holder, hold, second);
        try testing.expectEqual(@as(usize, 0), memory.live);
        // The other field's block has it, and the block's place is its own from there on.
        try give(context, &holder, field, other);
        try testing.expect(rare_data.get(holder, hold).? == second and holder.fieldCount() == 2);
        try testing.expectEqual(rare_data.blockBytesFor(2), memory.live);
        rare_data.putReserved(&holder, hold, first);
        try testing.expect(rare_data.get(holder, hold).? == first);
        rare_data.clear(&holder, hold);
        try testing.expect(rare_data.get(holder, hold) == null and !holder.isEmpty());
        if (comptime isHold(field)) {
            try testing.expect(rare_data.get(holder, field).? == other);
            rare_data.clear(&holder, field);
        }
        rare_data.destroy(context, &holder);
        try testing.expect(holder.isEmpty());
        try testing.expectEqual(@as(usize, 0), memory.live);
        // A block that came first makes the place for it, and a second hold makes one. (A place kept for another that may be alone is none.)
        if (comptime isAlone(field)) continue;
        try give(context, &holder, field, other);
        const alone = memory.live;
        try testing.expectEqual(comptime isHold(field), alone == 0);
        try rare_data.reserve(context, &holder, hold);
        rare_data.putReserved(&holder, hold, first);
        try testing.expect(rare_data.get(holder, hold).? == first and memory.live > alone);
        rare_data.clear(&holder, hold);
        rare_data.clear(&holder, field);
        rare_data.destroy(context, &holder);
        try testing.expectEqual(@as(usize, 0), memory.live);
    };
}
