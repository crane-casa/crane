//! A program that ends waits for its workers, but for one whose script nothing stops (WorkerRegistry.joinThoseThatEnd; GitHub #2488). What has a limit is the script alone:
//! a worker that is out of it ends, however long that takes on a busy machine, and what it wants sent goes then. It had two seconds for both.
//!
//! The worker's host is a test's that makes no agent: its "script" and its end are two signals that the test gives.
const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const html = @import("html");
const give_up = @import("give_up");
const WorkerLink = html.WorkerLink;
const WorkerThread = html.WorkerThread;
const WorkerRegistry = html.WorkerRegistry;
const TaskSink = runtime.TaskSink;

const Flag = std.atomic.Value(bool);

fn until(flag: *const Flag) void {
    const deadline: give_up.Deadline = .default();
    while (!flag.load(.acquire) and deadline.on("a signal of the test's")) std.Io.sleep(testing.io, .fromMilliseconds(1), .awake) catch {};
}

/// A worker: its script returns when `script` is set, and its end goes on when `end` is.
const One = struct {
    script: Flag = .init(true),
    end: Flag = .init(true),
    is_in_script: Flag = .init(false),
    is_ending: Flag = .init(false),
    link: *WorkerLink = undefined,

    fn start(self: *One, registry: *WorkerRegistry, owner_sink: *TaskSink) !void {
        self.link = try WorkerLink.create(std.heap.page_allocator, owner_sink);
        errdefer self.link.release();
        try registry.register(self.link);
        try WorkerThread.spawn(std.heap.page_allocator, self.link, .{ .data = self, .start = runScript, .end_realm = endRealm, .free = nothing }, .{ .data = null, .ended = ended, .drop = ended }, registry);
    }

    fn runScript(data: ?*anyopaque, _: *WorkerThread) bool {
        const self: *One = @ptrCast(@alignCast(data.?));
        self.is_in_script.store(true, .release);
        until(&self.script);
        return false;
    }

    fn endRealm(data: ?*anyopaque, _: *WorkerThread) void {
        const self: *One = @ptrCast(@alignCast(data.?));
        self.is_ending.store(true, .release);
        until(&self.end);
    }

    fn nothing(_: ?*anyopaque) void {}
    fn ended(_: ?*anyopaque, _: *WorkerLink) void {}
};

/// A page's loop that nobody turns, and the workers of its Browser.
const Workers = struct {
    sink: *TaskSink,
    registry: WorkerRegistry,

    fn open() !Workers {
        var self: Workers = .{ .sink = try TaskSink.create(std.heap.page_allocator), .registry = .init(std.heap.page_allocator) };
        self.registry.stuck_after_ms = 0;
        return self;
    }

    fn close(self: *Workers, all: []const *One) void {
        for (all) |one| {
            one.script.store(true, .release);
            one.end.store(true, .release);
        }
        self.registry.joinAll();
        for (all) |one| one.link.release();
        self.registry.deinit();
        self.sink.close();
        self.sink.release();
    }
};

fn setLater(flag: *Flag) void {
    std.Io.sleep(testing.io, .fromMilliseconds(30), .awake) catch {};
    flag.store(true, .release);
}

test "a program that ends waits for a worker that is out of its script, however long its end takes" {
    var workers = try Workers.open();
    var slow: One = .{ .end = .init(false) };
    try slow.start(&workers.registry, workers.sink);
    defer workers.close(&.{&slow});
    until(&slow.is_ending);
    const thread = try std.Thread.spawn(.{}, setLater, .{&slow.end});
    defer thread.join();
    workers.registry.terminateAll();
    workers.registry.joinThoseThatEnd();
    try testing.expect(slow.link.hasEnded());
}

test "a program that ends goes without a worker that does not come out of its script, and without the one that waits for that, and waits for the others" {
    var workers = try Workers.open();
    var outer: One = .{};
    var stuck: One = .{ .script = .init(false) };
    var slow: One = .{ .end = .init(false) };
    // The outer one is in its script until the one that it owns has begun its own.
    outer.script.store(false, .release);
    try outer.start(&workers.registry, workers.sink);
    try stuck.start(&workers.registry, outer.link.worker_sink);
    try slow.start(&workers.registry, workers.sink);
    defer workers.close(&.{ &outer, &stuck, &slow });
    until(&stuck.is_in_script);
    outer.script.store(true, .release);
    until(&slow.is_ending);
    const thread = try std.Thread.spawn(.{}, setLater, .{&slow.end});
    defer thread.join();
    workers.registry.terminateAll();
    workers.registry.joinThoseThatEnd();
    try testing.expect(slow.link.hasEnded());
    try testing.expect(!stuck.link.hasEnded());
    try testing.expect(!outer.link.hasEnded());
}
