//! A Browser's thread that stands until the test lets it go on: what the DevTools thread does meanwhile does not hang on how fast either of them is.

const std = @import("std");
const browser_mod = @import("browser");
const give_up = @import("give_up");

/// A task that holds the Browser's thread until `open` (or the give-up limit
/// passes: the test then fails instead of hanging).
pub const Gate = struct {
    entered: std.atomic.Value(bool) = .init(false),
    open: std.atomic.Value(bool) = .init(false),
    timed_out: std.atomic.Value(bool) = .init(false),

    /// The thread stands when this returns; who posts it in another way posts `run` and `drop`. The gate stays where it is until the thread has gone on.
    pub fn hold(self: *Gate, host: *browser_mod.BrowserHost) !void {
        if (!host.post(self, run, drop)) return error.BrowserGone;
        try waitFor(&self.entered);
    }

    pub fn run(context: ?*anyopaque, _: *browser_mod.Browser) void {
        const self: *Gate = @ptrCast(@alignCast(context.?));
        self.entered.store(true, .release);
        waitFor(&self.open) catch self.timed_out.store(true, .release);
    }

    pub fn drop(context: ?*anyopaque) void {
        const self: *Gate = @ptrCast(@alignCast(context.?));
        self.entered.store(true, .release);
    }
};

/// Wait until `flag` is set, until the give-up limit.
pub fn waitFor(flag: *const std.atomic.Value(bool)) !void {
    const deadline = give_up.Deadline.default();
    while (!flag.load(.acquire)) {
        if (deadline.expired()) return error.NeverSet;
        std.Io.sleep(std.testing.io, .fromMilliseconds(1), .awake) catch {};
    }
}
