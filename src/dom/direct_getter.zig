//! The getter of an attribute whose impl says what it reads once, as a direct member (codegen direct_members.zig; lane
//! bind621, GitHub #621): `direct_<attribute>`, a function of the object alone. The binding answers a script's read with it
//! (engines/v8 direct_members.zig); this is the same read for everyone else - another interface's impl, a receiver the direct
//! path does not know. An impl that needs more than its object for some state declares a getter of its own beside it.
const std = @import("std");
const runtime = @import("runtime");
const node_base = @import("node_base.zig");

/// `read`, `instance`'s interface's direct member, as a getter that returns `Value` hands it over: a text copied - the caller
/// frees what a string getter returns - and an object as its Instance.
pub inline fn value(comptime Value: type, instance: *runtime.Instance, comptime read: anytype) error{OutOfMemory}!Value {
    const function = @typeInfo(@TypeOf(read)).@"fn";
    const Of = function.param_types[0].?;
    if (comptime @typeInfo(function.return_type.?) == .error_union) @compileError("a direct member that can ask for the generic steps needs an impl's getter that has them");
    const found = if (comptime Of == *const node_base.NodeBase) read(node_base.ofState(instance.state)) else if (comptime Of == *const runtime.Instance) read(instance) else read(instance.getState(@typeInfo(Of).pointer.child));
    return switch (Value) {
        runtime.DOMString => runtime.DOMString.initDupe(instance.ctx.allocator, found),
        ?runtime.DOMString => if (found) |text| try runtime.DOMString.initDupe(instance.ctx.allocator, text) else null,
        runtime.USVString => copied(instance.ctx.allocator, found),
        ?runtime.USVString => if (found) |text| try copied(instance.ctx.allocator, text) else null,
        ?*runtime.Instance => object(found),
        *runtime.Instance => object(found).?,
        else => found,
    };
}

/// The empty string is no allocation, and nothing the binding frees.
fn copied(allocator: std.mem.Allocator, text: []const u8) error{OutOfMemory}![]const u8 {
    return if (text.len == 0) "" else try allocator.dupe(u8, text);
}

inline fn object(found: anytype) ?*runtime.Instance {
    const one = found orelse return null;
    return if (comptime @TypeOf(one) == *const node_base.NodeBase) one.registeredInstance() else @constCast(one);
}
