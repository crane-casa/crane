//! The values custom elements are described with: an element's states, the
//! lifecycle callbacks' names and the arguments they are enqueued with. The
//! reaction queues have their own tests (ce_reactions_queue_test.zig), and so
//! have an agent's records (ce_agent_state_test.zig) and a reaction's data
//! (ce_reaction_data_test.zig).

const std = @import("std");
const html = @import("html");
const upgrade = html.upgrade;
const Reaction = html.custom_elements.Reaction;
const CallbackType = html.custom_elements.CallbackType;
const CustomElementState = upgrade.CustomElementState;

test "CustomElementState - enumeration values" {
    // Verify all states exist
    try std.testing.expectEqual(CustomElementState.undefined, CustomElementState.undefined);
    try std.testing.expectEqual(CustomElementState.failed, CustomElementState.failed);
    try std.testing.expectEqual(CustomElementState.uncustomized, CustomElementState.uncustomized);
    try std.testing.expectEqual(CustomElementState.precustomized, CustomElementState.precustomized);
    try std.testing.expectEqual(CustomElementState.custom, CustomElementState.custom);

    // Verify they are distinct
    try std.testing.expect(CustomElementState.undefined != CustomElementState.custom);
    try std.testing.expect(CustomElementState.failed != CustomElementState.custom);
}

test "UpgradeContext - initialization" {
    const allocator = std.testing.allocator;
    var mock_element: u8 = 0;

    const ctx = upgrade.UpgradeContext{
        .element = &mock_element,
        .definition = undefined,
        .allocator = allocator,
        .is_connected = false,
    };

    try std.testing.expect(ctx.state == .undefined);
    try std.testing.expect(!ctx.is_connected);
}

test "CallbackType - all types defined" {
    // Verify all callback types exist per spec
    const types = [_]CallbackType{
        .connected,
        .disconnected,
        .adopted,
        .connected_move,
        .attribute_changed,
        .form_associated,
        .form_reset,
        .form_disabled,
        .form_state_restore,
    };

    for (types, 0..) |cb_type, i| {
        _ = i;
        // Just verify they compile and are accessible
        try std.testing.expect(@backingInt(cb_type) >= 0);
    }
}

test "CallbackArgs - none variant" {
    const args = Reaction.CallbackArgs{ .none = {} };
    try std.testing.expect(args == .none);
}

test "CallbackArgs - attribute_changed variant" {
    const args = Reaction.CallbackArgs{
        .attribute_changed = .{
            .local_name = "data-test",
            .old_value = null,
            .new_value = "value",
            .namespace = "http://www.w3.org/1999/xhtml",
        },
    };

    try std.testing.expect(args == .attribute_changed);
    const attr_args = args.attribute_changed;
    try std.testing.expectEqualStrings("data-test", attr_args.local_name);
    try std.testing.expect(attr_args.old_value == null);
    try std.testing.expectEqualStrings("value", attr_args.new_value.?);
    try std.testing.expectEqualStrings("http://www.w3.org/1999/xhtml", attr_args.namespace.?);
}
