//! Where a script and a thread that does something to it meet (GitHub #2055).
//!
//! Such tests went by the clock: the thread waited 50 milliseconds and then ended the script, which
//! had not begun by then on a machine that had more to do than it has processors. The script says it
//! itself here. It calls `begun()` where the other thread may go on.

const std = @import("std");
const runtime = @import("runtime");
const engine = @import("engine");

pub const Begun = struct {
    said: std.atomic.Value(bool) = .init(false),
    function: engine.BuiltinFunction = undefined,

    /// Gives `realm` the function `begun`. It stays where it is for as long as script may call it.
    pub fn define(self: *Begun, realm: runtime.Context) !void {
        self.function = .{ .steps = steps, .data = self };
        try engine.defineBuiltinFunction(realm, "begun", 0, &self.function);
    }

    fn steps(data: ?*anyopaque, _: []const runtime.JSValue) runtime.EngineError!runtime.JSValue {
        const self: *Begun = @ptrCast(@alignCast(data.?));
        self.said.store(true, .release);
        return .undefined;
    }

    /// Waits for the script's call, from another thread. The next one waits for the next call.
    pub fn wait(self: *Begun) void {
        while (!self.said.swap(false, .acq_rel)) std.Thread.yield() catch {};
    }
};
