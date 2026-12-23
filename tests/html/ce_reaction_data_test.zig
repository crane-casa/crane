//! What a custom element reaction owns, tested without starting an engine:
//! the fixture counts handles, std.testing.allocator sees the blocks.
const std = @import("std");
const testing = std.testing;
const fixture = @import("ce_reaction_fixture.zig");
const Counts = fixture.Counts;
const Reaction = fixture.Reaction;
const Instance = fixture.Runtime.Instance;

test "CE reaction data: a reaction names the callback of its definition, counted once, and makes no handle for it" {
    var counts = Counts{};
    const definition = try fixture.definition(&counts);
    defer definition.deinit();
    // The kinds that have no argument, and formDisabledCallback, whose
    // argument is the reaction's own.
    for (std.enums.values(fixture.CallbackType)) |kind| {
        const args: Reaction.CallbackArgs = switch (kind) {
            .connected, .disconnected, .connected_move, .form_reset => .none,
            .form_disabled => .{ .form_disabled = true },
            .form_associated => .{ .form_associated = null },
            else => continue,
        };
        var reaction = try Reaction.initCallback(testing.failing_allocator, &counts, definition, kind, args);
        try testing.expectEqual(@as(usize, 2), definition.references);
        const function = reaction.callbackFunction().?;
        try testing.expectEqual(fixture.numberOf(kind), function.function.value.integer);
        try testing.expectEqual(@as(?*Counts, &counts), function.context);
        try testing.expectEqual(kind == .form_disabled, reaction.disabled);
        reaction.deinit();
        try testing.expectEqual(@as(usize, 1), definition.references);
    }
    try testing.expectEqual(@as(usize, 0), counts.retained);
}

test "CE reaction data: an upgrade reaction is its definition, and calls no lifecycle callback" {
    var counts = Counts{};
    const definition = try fixture.definition(&counts);
    defer definition.deinit();
    var reaction = Reaction.initUpgrade(definition);
    try testing.expectEqual(@as(usize, 2), definition.references);
    try testing.expectEqual(@as(?fixture.CallbackType, null), reaction.callback);
    try testing.expect(reaction.callbackFunction() == null);
    reaction.deinit();
    try testing.expectEqual(@as(usize, 1), definition.references);
}

test "CE reaction data: a function the collector took with its registry is not called" {
    var counts = Counts{};
    const definition = try fixture.definition(&counts);
    defer definition.deinit();
    var reaction = try Reaction.initCallback(testing.allocator, &counts, definition, .connected, .none);
    defer reaction.deinit();
    try testing.expect(reaction.callbackFunction() != null);
    definition.lifecycle_callbacks.connectedCallback.?.hold.emptied = true;
    try testing.expect(reaction.callbackFunction() == null);
}

test "CE reaction data: attribute strings are snapshots" {
    var counts = Counts{};
    const definition = try fixture.definition(&counts);
    defer definition.deinit();
    var old = "before".*;
    var new = "after".*;
    var reaction = try Reaction.initCallback(testing.allocator, &counts, definition, .attribute_changed, .{ .attribute_changed = .{
        .local_name = "observed",
        .old_value = &old,
        .new_value = &new,
        .namespace = "urn:ce-test",
    } });
    @memset(&old, 'x');
    @memset(&new, 'y');
    const change = reaction.attributeChange().?;
    try testing.expectEqualStrings("before", change.old_value.?);
    try testing.expectEqualStrings("after", change.new_value.?);
    try testing.expectEqualStrings("observed", change.local_name);
    try testing.expectEqualStrings("urn:ce-test", change.namespace.?);
    reaction.deinit();

    // Null is not the empty string.
    var sparse = try Reaction.initCallback(testing.allocator, &counts, definition, .attribute_changed, .{ .attribute_changed = .{
        .local_name = "observed",
        .old_value = null,
        .new_value = "",
        .namespace = null,
    } });
    defer sparse.deinit();
    try testing.expectEqual(@as(?[]const u8, null), sparse.attributeChange().?.old_value);
    try testing.expectEqualStrings("", sparse.attributeChange().?.new_value.?);
    try testing.expectEqual(@as(?[]const u8, null), sparse.attributeChange().?.namespace);
    try testing.expectEqual(@as(usize, 0), counts.retained);
}

test "CE reaction data: adoption holds both document arguments until dropped" {
    var counts = Counts{};
    const definition = try fixture.definition(&counts);
    defer definition.deinit();
    var old = Instance{ .id = 1 };
    var new = Instance{ .id = 2 };
    var reaction = try Reaction.initCallback(testing.allocator, &counts, definition, .adopted, .{ .adopted = .{
        .old_document = &old,
        .new_document = &new,
    } });
    try testing.expectEqual(@as(usize, 2), counts.retained);
    try testing.expectEqual(@as(usize, 0), counts.released);
    reaction.deinit();
    try testing.expectEqual(counts.retained, counts.released);
}

test "CE reaction data: adoption invokes the retained values after document instances retire" {
    var counts = Counts{};
    const definition = try fixture.definition(&counts);
    defer definition.deinit();
    const old = try testing.allocator.create(Instance);
    const new = try testing.allocator.create(Instance);
    old.* = .{ .id = 7 };
    new.* = .{ .id = 8 };
    var reaction = try Reaction.initCallback(testing.allocator, &counts, definition, .adopted, .{ .adopted = .{
        .old_document = old,
        .new_document = new,
    } });
    testing.allocator.destroy(old);
    testing.allocator.destroy(new);
    const values = reaction.adoptedValues().?;
    try testing.expectEqual(@as(u32, 7), values[0].integer);
    try testing.expectEqual(@as(u32, 8), values[1].integer);
    reaction.deinit();
    try testing.expectEqual(counts.retained, counts.released);
}

fn allocationFailures(allocator: std.mem.Allocator) !void {
    var counts = Counts{};
    const definition = try fixture.definition(&counts);
    defer definition.deinit();
    // Whatever failed, nothing is kept: no handle, no block, no count.
    defer std.debug.assert(counts.retained == counts.released);
    defer std.debug.assert(definition.references == 1);
    var old = Instance{ .id = 1 };
    var new = Instance{ .id = 2 };
    for ([_]Reaction.CallbackArgs{
        .{ .attribute_changed = .{ .local_name = "observed", .old_value = "before", .new_value = "after", .namespace = "urn:test" } },
        .{ .adopted = .{ .old_document = &old, .new_document = &new } },
        .{ .form_associated = &old },
        .{ .form_state_restore = .{ .state = .{ .integer = 3 }, .mode = .restore } },
    }) |args| {
        var reaction = try Reaction.initCallback(allocator, &counts, definition, switch (args) {
            .attribute_changed => .attribute_changed,
            .adopted => .adopted,
            .form_associated => .form_associated,
            else => .form_state_restore,
        }, args);
        reaction.deinit();
    }
}

test "CE reaction data: a snapshot that fails for want of memory keeps nothing" {
    try testing.checkAllAllocationFailures(testing.allocator, allocationFailures, .{});
}
