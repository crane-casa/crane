//! Lane evt657 round 19 (GitHub #947): a node's event listener list alone is the word of its rare data (dom.node_rare_data
//! Holder), with no block round it, as the hold of a style object is (bst598_spent_rare_block_test.zig). The first other field
//! takes it into the block that it makes. What a page has of it: tests/html/evt657_r19_first_listener_test.zig.

const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const dom = @import("dom");

const rare_data = dom.node_rare_data;
const Field = rare_data.Field;
const Holder = rare_data.Holder;
const Header = dom.event_listener_list.Header;

test "evt657 r19: a listener list is the holder's word while it is alone, and the block's from the first other field on" {
    @setEvalBranchQuota(10_000);
    var memory: runtime.gc.ExternalMemory = .{};
    const context: rare_data.Context = .{ .allocator = testing.allocator, .memory = &memory };
    var lists: [2]Header = @splat(.{ .len = 0, .capacity = 0, .in_target = false, .watched = false });
    const first = &lists[0];
    const second = &lists[1];
    @setEvalBranchQuota(100_000);
    inline for (comptime std.enums.values(Field)) |field| if (comptime field != .event_listeners) {
        errdefer std.debug.print("the field is {t}\n", .{field});
        var holder: Holder = .{};
        // Kept, read, kept again and gone with no memory taken.
        try rare_data.reserve(context, &holder, .event_listeners);
        try testing.expect(holder.isEmpty() and !rare_data.has(holder, .event_listeners));
        rare_data.putReserved(&holder, .event_listeners, first);
        try testing.expect(rare_data.get(holder, .event_listeners).? == first and rare_data.has(holder, .event_listeners));
        try testing.expect(holder.block() == null and !holder.isEmpty() and rare_data.get(holder, field) == null);
        // Nothing of the element's own, and no more than a node's plain end releases.
        try testing.expect(rare_data.hasListenersAlone(holder) and rare_data.endsPlainly(holder));
        try testing.expect(!rare_data.isSpent(holder) and !rare_data.hasElementFields(holder));
        rare_data.clear(&holder, .event_listeners);
        try testing.expect(rare_data.get(holder, .event_listeners) == null and holder.isEmpty());
        try rare_data.put(context, &holder, .event_listeners, second);
        try testing.expectEqual(@as(usize, 0), memory.live);
        // The other field's block has it, and there is its place from there on.
        try rare_data.reserve(context, &holder, field);
        try testing.expect(rare_data.get(holder, .event_listeners).? == second and rare_data.has(holder, .event_listeners));
        if (comptime std.mem.findScalar(Field, &rare_data.object_holds, field) == null) try testing.expect(rare_data.has(holder, field));
        try testing.expect(!rare_data.hasListenersAlone(holder) and !rare_data.endsPlainly(holder));
        try testing.expectEqual(rare_data.blockBytesFor(2), memory.live);
        rare_data.putReserved(&holder, .event_listeners, first);
        try testing.expect(rare_data.get(holder, .event_listeners).? == first);
        rare_data.clear(&holder, .event_listeners);
        try testing.expect(rare_data.get(holder, .event_listeners) == null and !holder.isEmpty());
        rare_data.destroy(context, &holder);
        try testing.expect(holder.isEmpty());
        try testing.expectEqual(@as(usize, 0), memory.live);
    };
}
