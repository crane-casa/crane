//! Implementation for HTMLLegendElement interface

const std = @import("std");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const typedefs = @import("typedefs");
const enums = @import("enums");
const dictionaries = @import("dictionaries");
const callbacks = @import("callbacks");
const HTMLLegendElement = interfaces.HTMLLegendElement;

pub const State = HTMLLegendElement.State;

pub const ImplError = error{
    NotImplemented,
};

/// Internal state for implementation-specific data
/// Implementations can replace this with a real struct containing:
/// - Private data not exposed via WebIDL attributes
/// - Cached computations, buffers, etc.
pub const InternalState = struct {
    /// Nothing to end (dom.plain_teardown).
    pub const plain_teardown: @import("dom").plain_teardown.Level = .nothing;
};

/// Constructor implementation
/// This is called when the interface is constructed from JavaScript
pub fn call_constructor(instance: *runtime.Instance) !void {
    _ = instance;
    // TODO: Implement constructor logic with parameters
}

/// HTML 4.10.16, `form`: "If the legend has a fieldset element as its parent, then the form IDL attribute must return the same value as
/// the form IDL attribute on that fieldset element. Otherwise, it must return null."
pub fn get_form(instance: *runtime.Instance) anyerror!?*runtime.Instance {
    const parent = (try interfaces.Node.get_parentElement(instance)) orelse return null;
    if (parent.stateAs(interfaces.HTMLFieldSetElement.State) == null) return null;
    return interfaces.HTMLFieldSetElement.get_form(parent);
}
