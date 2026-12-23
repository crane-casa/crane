//! A runtime and an engine that only count, for the tests of custom element
//! reactions that start none (html_core's types take both as parameters).
const std = @import("std");
const html_core = @import("html_core");

/// The strong handles made and let go.
pub const Counts = struct { retained: usize = 0, released: usize = 0 };

pub const Runtime = struct {
    pub const Context = *Counts;
    pub const Instance = struct { id: u32 };
    pub const JSValue = union(enum) { null, instance: *Instance, integer: u32 };
};

pub const Engine = struct {
    pub const Owned = struct {
        value: Runtime.JSValue,
        counts: ?*Counts = null,

        pub fn release(self: Owned) void {
            if (self.counts) |counts| counts.released += 1;
        }
    };

    pub const CallbackFunction = struct { function: Owned, context: ?Runtime.Context };

    /// What a definition keeps of a callback: traced, so it is no handle, and
    /// a collection its registry does not survive empties it.
    pub const TracedCallback = struct {
        hold: Hold = .{},
        function: u32 = 0,
        context: ?Runtime.Context = null,

        pub const Hold = struct {
            emptied: bool = false,

            pub fn isEmpty(self: Hold) bool {
                return self.emptied;
            }
        };

        pub fn release(_: TracedCallback) void {}

        pub fn asFunction(self: TracedCallback) CallbackFunction {
            return .{ .function = .{ .value = .{ .integer = self.function } }, .context = self.context };
        }
    };

    pub fn retainValue(context: Runtime.Context, value: Runtime.JSValue) !Owned {
        context.retained += 1;
        // A wrapped platform object remains a JS value after the native
        // Instance ends: the wrapper by an identity of its own.
        return .{ .value = switch (value) {
            .instance => |instance| .{ .integer = instance.id },
            else => value,
        }, .counts = context };
    }
};

pub const Reaction = html_core.custom_element_reaction.Reaction(Runtime, Engine);
pub const CallbackType = html_core.custom_element_reaction.CallbackType;
pub const Definition = html_core.custom_element_definition.Definition(Runtime, Engine);

/// A definition whose class has every lifecycle callback, function n + 1 for
/// `CallbackType`'s nth.
pub fn definition(counts: *Counts) !*Definition {
    const made = try Definition.initTraced(std.testing.allocator, "ce-fixture", "ce-fixture", .{});
    made.lifecycle_callbacks = .{
        .connectedCallback = functionOf(.connected, counts),
        .disconnectedCallback = functionOf(.disconnected, counts),
        .adoptedCallback = functionOf(.adopted, counts),
        .connectedMoveCallback = functionOf(.connected_move, counts),
        .attributeChangedCallback = functionOf(.attribute_changed, counts),
        .formAssociatedCallback = functionOf(.form_associated, counts),
        .formResetCallback = functionOf(.form_reset, counts),
        .formDisabledCallback = functionOf(.form_disabled, counts),
        .formStateRestoreCallback = functionOf(.form_state_restore, counts),
    };
    return made;
}

pub fn numberOf(kind: CallbackType) u32 {
    return @as(u32, @backingInt(kind)) + 1;
}

fn functionOf(kind: CallbackType, counts: *Counts) Engine.TracedCallback {
    return .{ .function = numberOf(kind), .context = counts };
}
