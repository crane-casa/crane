//! Lane bind621 (GitHub #951): what a custom element keeps of its definition while it has nothing else in its rare data (dom.node_rare_data): the
//! definition's address, in the element's own word, with no block round it - as the hold of a style object is kept (GitHub #764,
//! bst598_spent_rare_block_test.zig). The first other field takes it into the block that it makes. It is never nothing to end: the definition
//! counts its elements.

const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const dom = @import("dom");

const rare_data = dom.node_rare_data;
const Definition = dom.custom_elements.Definition;
const Holder = rare_data.Holder;

/// Whether `field` is another whose value is the holder's word while it is alone: a hold, a listener list or a list of registered observers.
fn isWord(comptime field: rare_data.Field) bool {
    return comptime field == .event_listeners or field == .registered_observers or std.mem.findScalar(rare_data.Field, &rare_data.object_holds, field) != null;
}

test "a custom element's definition is the holder's word while it is alone, and the block's from the first other field on" {
    @setEvalBranchQuota(20_000);
    var memory: runtime.gc.ExternalMemory = .{};
    const context: rare_data.Context = .{ .allocator = testing.allocator, .memory = &memory };
    // Two that nobody looks into, and a hold.
    var words: [6]u64 align(16) = @splat(0);
    const first: *Definition = @ptrCast(@alignCast(&words[0]));
    const second: *Definition = @ptrCast(@alignCast(&words[2]));
    const hold: *anyopaque = @ptrCast(&words[4]);
    inline for (comptime std.enums.values(rare_data.Field)) |field| if (comptime field != .custom_element_definition) {
        errdefer std.debug.print("the field is {t}\n", .{field});
        // What a place that nothing was put into reads as.
        const nothing: ?rare_data.Value(field) = if (comptime rare_data.Value(field) == u64) 0 else null;
        var holder: Holder = .{};
        // Kept, read, changed and let go of with no memory taken.
        try rare_data.put(context, &holder, .custom_element_definition, first);
        try testing.expect(rare_data.get(holder, .custom_element_definition).? == first and rare_data.has(holder, .custom_element_definition));
        try testing.expect(holder.loneDefinition().? == first and std.meta.eql(holder, Holder.ofDefinition(first)));
        try testing.expect(holder.block() == null and !holder.isEmpty() and !rare_data.isSpent(holder) and rare_data.hasElementFields(holder));
        try testing.expect(rare_data.get(holder, field) == null);
        rare_data.clear(&holder, field);
        try rare_data.put(context, &holder, .custom_element_definition, second);
        try testing.expect(rare_data.get(holder, .custom_element_definition).? == second);
        rare_data.clear(&holder, .custom_element_definition);
        try testing.expect(rare_data.get(holder, .custom_element_definition) == null and holder.isEmpty() and rare_data.isSpent(holder));
        try rare_data.put(context, &holder, .custom_element_definition, first);
        try testing.expectEqual(@as(usize, 0), memory.live);
        // The other field's block has it, the hold of a style object's among them, for which a word alone has no second place.
        try rare_data.reserve(context, &holder, field);
        try testing.expect(holder.block() != null and holder.loneDefinition() == null);
        try testing.expect(rare_data.get(holder, .custom_element_definition).? == first and std.meta.eql(rare_data.get(holder, field), nothing));
        try testing.expectEqual(rare_data.blockBytesFor(2), memory.live);
        try rare_data.put(context, &holder, .custom_element_definition, second);
        try testing.expect(rare_data.get(holder, .custom_element_definition).? == second);
        rare_data.clear(&holder, .custom_element_definition);
        try testing.expect(rare_data.get(holder, .custom_element_definition) == null and !holder.isEmpty());
        rare_data.destroy(context, &holder);
        try testing.expect(holder.isEmpty());
        try testing.expectEqual(@as(usize, 0), memory.live);
        // A field that came first keeps its place, and the value that was the word itself.
        if (comptime isWord(field)) try rare_data.put(context, &holder, field, @ptrCast(@alignCast(hold))) else try rare_data.reserve(context, &holder, field);
        try rare_data.put(context, &holder, .custom_element_definition, first);
        try testing.expect(rare_data.get(holder, .custom_element_definition).? == first and holder.loneDefinition() == null);
        if (comptime isWord(field)) {
            try testing.expect(@as(*anyopaque, @ptrCast(rare_data.get(holder, field).?)) == hold);
            rare_data.clear(&holder, field);
        }
        // What ends with the element's own part leaves nothing of it.
        rare_data.releaseElementFields(context, &holder);
        try testing.expect(rare_data.get(holder, .custom_element_definition) == null);
        rare_data.destroy(context, &holder);
        try testing.expectEqual(@as(usize, 0), memory.live);
    };
    var alone: Holder = .ofDefinition(first);
    rare_data.releaseElementFields(context, &alone);
    try testing.expect(alone.isEmpty());
    alone = .ofDefinition(second);
    rare_data.destroy(context, &alone);
    try testing.expect(alone.isEmpty());
}

test "a definition alone that finds no memory for a block stays where it is" {
    var words: [2]u64 align(16) = @splat(0);
    const definition: *Definition = @ptrCast(@alignCast(&words[0]));
    const context: rare_data.Context = .{ .allocator = testing.failing_allocator };
    var holder: Holder = .{};
    try rare_data.put(context, &holder, .custom_element_definition, definition);
    try testing.expectError(error.OutOfMemory, rare_data.reserve(context, &holder, .event_listeners));
    try testing.expectError(error.OutOfMemory, rare_data.reserve(context, &holder, .style_object));
    try testing.expect(holder.loneDefinition().? == definition);
}
