//! Form callbacks capture owning values, including restoration state.
const std = @import("std");
const testing = std.testing;
const fixture = @import("ce_reaction_fixture.zig");
const Counts = fixture.Counts;
const Reaction = fixture.Reaction;
const Instance = fixture.Runtime.Instance;
const JSValue = fixture.Runtime.JSValue;

test "CE2 form reactions: associated form survives native retirement and null owns nothing" {
    var counts = Counts{};
    const definition = try fixture.definition(&counts);
    defer definition.deinit();
    const form = try testing.allocator.create(Instance);
    form.* = .{ .id = 41 };
    var reaction = try Reaction.initCallback(testing.allocator, &counts, definition, .form_associated, .{ .form_associated = form });
    testing.allocator.destroy(form);
    try testing.expectEqual(@as(u32, 41), reaction.formValue().integer);
    reaction.deinit();
    var null_reaction = try Reaction.initCallback(testing.allocator, &counts, definition, .form_associated, .{ .form_associated = null });
    try testing.expectEqual(JSValue.null, null_reaction.formValue());
    null_reaction.deinit();
    try testing.expectEqual(@as(usize, 1), counts.retained);
    try testing.expectEqual(counts.retained, counts.released);
}

test "CE2 form reactions: each restoration mode retains its state exactly once" {
    var counts = Counts{};
    const definition = try fixture.definition(&counts);
    defer definition.deinit();
    inline for (.{ .restore, .autocomplete }) |mode| {
        var state = Instance{ .id = 9 };
        var reaction = try Reaction.initCallback(testing.allocator, &counts, definition, .form_state_restore, .{
            .form_state_restore = .{ .state = .{ .instance = &state }, .mode = mode },
        });
        state.id = 0;
        try testing.expectEqual(@as(u32, 9), reaction.formValue().integer);
        try testing.expectEqual(mode, reaction.restoreMode());
        reaction.deinit();
    }
    try testing.expectEqual(@as(usize, 2), counts.retained);
    try testing.expectEqual(counts.retained, counts.released);
}
