//! Implementation for XMLSerializer interface

const std = @import("std");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const typedefs = @import("typedefs");
const enums = @import("enums");
const dictionaries = @import("dictionaries");
const callbacks = @import("callbacks");
const XMLSerializer = interfaces.XMLSerializer;

pub const State = XMLSerializer.State;

pub const ImplError = error{
    NotImplemented,
};

/// It keeps nothing.
pub const InternalState = struct {
    /// Nothing to end (runtime.VTable.ends_plainly).
    pub const endsPlainly = runtime.HoldsNothing(&.{}).endsPlainly;
};

/// HTML 8.5.9: an XMLSerializer has no constructor steps.
pub fn call_constructor(instance: *runtime.Instance) !void {
    _ = instance;
}

/// Operation: serializeToString
pub fn call_serializeToString(instance: *runtime.Instance, root: *runtime.Instance) anyerror!runtime.DOMString {
    return @import("html").serialization.xml(instance.ctx.allocator, root);
}
