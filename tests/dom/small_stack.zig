//! A tree deeper than the stack is long, for the tests that ask whether a walk of it calls itself for each level.
//!
//! What such a walk would take is a stack that grows with the tree, so the question is of the two together: a sixteenth of the tree on a
//! sixteenth of the stack asks the same (GitHub #2043; the trees were 260,000 deep, for the 16 MiB that a thread has by default).
const std = @import("std");

/// The stack that `on` gives: enough for everything else that a test of nodes does in a Debug build.
const bytes = 1024 * 1024;

/// How deep the tree is: a walk that calls itself for each level passes the stack with 64 bytes a call. No call takes less.
pub const deep = bytes / 64;

/// Runs `body` on a thread with that stack, and gives its error on.
pub fn on(comptime body: fn () anyerror!void) !void {
    const Run = struct {
        failure: ?anyerror = null,

        fn run(self: *@This()) void {
            body() catch |err| {
                if (@errorReturnTrace()) |trace| std.debug.dumpErrorReturnTrace(trace);
                self.failure = err;
            };
        }
    };
    var run: Run = .{};
    const thread = try std.Thread.spawn(.{ .stack_size = bytes }, Run.run, .{&run});
    thread.join();
    if (run.failure) |err| return err;
}
