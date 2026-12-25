//! An AbortController's signal, for an interface that inherits from it: a TaskController's is a TaskSignal, which its own constructor
//! makes (Prioritized Task Scheduling 3.2), and whose priority it changes. The signal is AbortController's state, so that one
//! installs the steps, once, at process start (process_start.zig).
//!
//! lint-impls: hook for AbortController

const Hook = @import("hook.zig").Hook;
const runtime = @import("runtime");

pub const Implementation = struct {
    /// "Set this's signal to signal", for a controller that has none yet. TAKES `signal`, an object that nothing has wrapped: the
    /// controller's from here, as one it made itself.
    give: *const fn (controller: *runtime.Instance, signal: *runtime.Instance) anyerror!void,
    /// `controller`'s signal, if one was given or made and stands. BORROWED.
    of: *const fn (controller: *runtime.Instance) ?*runtime.Instance,
};

// process-wide: a hook table AbortController's installHooks writes once at process start, the same for every Browser
var implementation: Hook(?Implementation) = .init(null);

pub fn install(impl: Implementation) void {
    implementation.install(impl);
}

pub fn give(controller: *runtime.Instance, signal: *runtime.Instance) !void {
    const impl = implementation.get() orelse return error.NotSupported;
    return impl.give(controller, signal);
}

pub fn of(controller: *runtime.Instance) ?*runtime.Instance {
    const impl = implementation.get() orelse return null;
    return impl.of(controller);
}
