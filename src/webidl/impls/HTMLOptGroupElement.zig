//! Implementation for HTMLOptGroupElement interface

const std = @import("std");
const runtime = @import("runtime");
const dom = @import("dom");
const interfaces = @import("interfaces");
const typedefs = @import("typedefs");
const enums = @import("enums");
const dictionaries = @import("dictionaries");
const callbacks = @import("callbacks");
const HTMLOptGroupElement = interfaces.HTMLOptGroupElement;

pub const State = HTMLOptGroupElement.State;

pub const ImplError = error{
    NotImplemented,
};

/// No state: the group's own steps alone, dispatched by kind
/// (dom.node_steps). The option's impl holds them, with the selection model
/// they change.
pub const InternalState = struct {
    pub const node_steps: dom.node_steps.Steps = .{ .attribute_changed = dom.form_controls.optgroup_attribute_steps };

    /// Nothing to end (dom.plain_teardown).
    pub const plain_teardown: @import("dom").plain_teardown.Level = .nothing;
};

/// Constructor implementation
/// This is called when the interface is constructed from JavaScript
pub fn call_constructor(instance: *runtime.Instance) !void {
    _ = instance;
    // TODO: Implement constructor logic with parameters
}
