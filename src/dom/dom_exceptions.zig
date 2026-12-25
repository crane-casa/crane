//! lint-impls: hook for DOMException
//! Initialize the base slots of a DOMException-derived object.

const runtime = @import("runtime");
const Hook = @import("hook.zig").Hook;

pub const Implementation = struct {
    initialize: *const fn (instance: *runtime.Instance, name: []const u8, message: []const u8) anyerror!void,
    keepTrace: *const fn (instance: *runtime.Instance, trace: *runtime.ScriptTrace) void,
    textsOf: *const fn (instance: *runtime.Instance) ?Texts,
};

/// What the `stack` of an exception is made of: BORROWED, the exception's own.
pub const Texts = struct {
    name: []const u8,
    message: []const u8,
    /// Where a script made it (runtime.ScriptTrace); null for one with no calls
    /// to tell of.
    trace: ?*runtime.ScriptTrace,
};

// process-wide: hook table written once at process start by DOMException.installHooks (B0); comptime in B9
var implementation: Hook(?Implementation) = .init(null);

pub fn install(value: Implementation) void {
    implementation.install(value);
}

pub fn initialize(instance: *runtime.Instance, name: []const u8, message: []const u8) !void {
    const hooks = implementation.get() orelse return error.NotSupportedError;
    return hooks.initialize(instance, name, message);
}

/// `trace`, whose COUNT comes with it, is where a script made `instance`, a
/// DOMException or one of a derived interface.
pub fn keepTrace(instance: *runtime.Instance, trace: *runtime.ScriptTrace) void {
    const hooks = implementation.get() orelse return trace.release();
    hooks.keepTrace(instance, trace);
}

/// What the `stack` of `instance`, such an object, is made of.
pub fn textsOf(instance: *runtime.Instance) ?Texts {
    const hooks = implementation.get() orelse return null;
    return hooks.textsOf(instance);
}
