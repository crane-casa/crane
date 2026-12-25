//! A worker's event loop makes no turn for a request that is open until something of it comes (GitHub #1285, #1356), as a page's
//! (tests/html/evt657_open_request_test.zig). It turned once a millisecond while any was, to look.
//!
//! The open one is a body that another thread writes: a request's, which this worker reads. No engine runs here, and nothing else
//! ends the loop's wait. Counted is how often the loop comes to its wait: once, if nothing wakes it.
const std = @import("std");
const testing = std.testing;
const give_up = @import("give_up");
const runtime = @import("runtime");
const html = @import("html");
const fetch = @import("fetch");
const WorkerLink = html.WorkerLink;
const WorkerEventLoop = html.WorkerEventLoop;
const BodyRelay = fetch.internal.service_worker_fetch.BodyRelay;

fn sleepMs(ms: u64) void {
    std.Io.sleep(std.testing.io, .fromMilliseconds(@intCast(ms)), .awake) catch {};
}

const Waits = struct {
    count: std.atomic.Value(u32) = .init(0),

    fn call(context: *anyopaque) void {
        const self: *Waits = @ptrCast(@alignCast(context));
        _ = self.count.fetchAdd(1, .acq_rel);
    }

    /// Until the loop has come to its wait more than `seen` times.
    fn awaitMore(self: *Waits, seen: u32, what: []const u8) !u32 {
        const waiting: give_up.Deadline = .default();
        while (true) {
            const now = self.count.load(.acquire);
            if (now > seen) return now;
            if (!waiting.on(what)) return error.TestUnexpectedResult;
            sleepMs(1);
        }
    }
};

test "evt657 open request: a worker's loop with a body open makes no turn until a piece of it comes" {
    try fetch.network.globalInit();
    defer fetch.network.globalCleanup();
    var fetches = fetch.algorithms.AgentFetches.init(testing.allocator);
    defer fetches.deinit();
    const relay = try BodyRelay.create(testing.allocator);
    // The writer's reference: it writes on this thread.
    defer relay.release();
    const body = try fetches.readRelay(relay);
    defer body.release();

    const owner_sink = try runtime.TaskSink.create(testing.allocator);
    defer owner_sink.release();
    const link = try WorkerLink.create(testing.allocator, owner_sink);
    defer link.release();
    var loop = try WorkerEventLoop.init(testing.allocator, link);
    defer loop.deinit();
    loop.fetches = &fetches;
    var waits: Waits = .{};
    loop.probe.before_wait = .{ .context = &waits, .call = Waits.call };
    {
        const thread = try std.Thread.spawn(.{}, WorkerEventLoop.run, .{&loop});
        defer {
            _ = link.terminate();
            thread.join();
        }
        const settled = try waits.awaitMore(0, "the loop to come to its wait");
        sleepMs(300);
        const seen = waits.count.load(.acquire);
        // Two or three: a loop that looks once a millisecond comes to it hundreds of times.
        if (seen - settled > 5) {
            std.debug.print("the loop came to its wait {d} times in 300 ms with a body open\n", .{seen - settled});
            return error.LoopLooksForTheBody;
        }
        try testing.expect(relay.write("piece"));
        _ = try waits.awaitMore(seen, "the loop to turn for a piece of the body");
    }
    // The loop's thread has ended: what it read stands in the body.
    const read = try body.take();
    defer testing.allocator.free(read);
    try testing.expectEqualStrings("piece", read);
}
