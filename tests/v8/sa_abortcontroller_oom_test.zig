//! An AbortController and the signal it makes when script first asks for it give back everything a failed allocation leaves.
const std = @import("std");
const test_process = @import("test_process.zig");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const testing = std.testing;

const Trial = struct {
    fail_after: ?usize,
    allocations: usize = 0,
    result: anyerror!void = {},

    fn run(self: *Trial) void {
        self.result = self.check();
    }

    fn check(self: *Trial) !void {
        interfaces.process_hooks.startHooksForTest();
        // A standalone runtime of this test's own, the process's given back
        // after (test_process.OwnRuntime).
        // Made with the failing allocator, as the realm's objects are: an
        // object is made with the allocator its scope frees with (lane perf2
        // batch 6), so the scope's own allocations can fail too.
        var failing = testing.FailingAllocator.init(testing.allocator, .{});
        const own_runtime = test_process.OwnRuntime.begin(failing.allocator());
        defer own_runtime.end();
        var context = try runtime.ContextData.init(failing.allocator(), .{});
        defer context.deinit();
        const initial = failing.alloc_index;
        if (self.fail_after) |after| failing.fail_index = initial + after;
        const controller = interfaces.AbortController.call_constructor(&context) catch |err| return self.failed(&failing, err);
        defer runtime.Instance.deinit(controller);
        // The signal is made when it is first asked for: one that failed leaves a controller that makes it the next time.
        const signal = interfaces.AbortController.get_signal(controller) catch |err| {
            try self.failed(&failing, err);
            const made = try interfaces.AbortController.get_signal(controller);
            try testing.expect(!try interfaces.AbortSignal.get_aborted(made));
            return;
        };
        self.allocations = failing.alloc_index - initial;
        failing.fail_index = std.math.maxInt(usize);
        try testing.expect(self.fail_after == null);
        try testing.expect(!try interfaces.AbortSignal.get_aborted(signal));
        try testing.expectEqual(signal, try interfaces.AbortController.get_signal(controller));
    }

    fn failed(self: *Trial, failing: *testing.FailingAllocator, err: anyerror) !void {
        failing.fail_index = std.math.maxInt(usize);
        try testing.expect(self.fail_after != null);
        try testing.expectEqual(error.OutOfMemory, err);
        try testing.expect(failing.has_induced_failure);
    }
};

test "AbortController construction cleans up every failed allocation" {
    var success: Trial = .{ .fail_after = null };
    const warm = try std.Thread.spawn(.{}, Trial.run, .{&success});
    warm.join();
    try success.result;
    try testing.expect(success.allocations > 0);
    for (0..success.allocations) |index| {
        var trial: Trial = .{ .fail_after = index };
        const thread = try std.Thread.spawn(.{}, Trial.run, .{&trial});
        thread.join();
        trial.result catch |err| {
            std.debug.print("AbortController allocation failure index {d}/{d}\n", .{ index, success.allocations });
            return err;
        };
    }
}
