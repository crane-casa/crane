//! Lane evt657, scheduler (GitHub #58): where a worker's event loop runs the tasks of the worker's own scheduler among its others
//! (runtime.ScheduledTasks). No engine runs here: each test turns a WorkerEventLoop that has no agent. The window's loop is asked the
//! same in src/browser/event_loop.zig ("a page's scheduler: ..."), and which of the scheduler's tasks is next in
//! tests/runtime/evt657_scheduled_tasks_test.zig.

const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const html = @import("html");
const WorkerEventLoop = html.WorkerEventLoop;

/// What ran, a letter each; what was dropped has a dash in front.
const Log = std.ArrayListUnmanaged(u8);

/// A task of the loop's queue.
const Ordinary = struct {
    log: *Log,
    name: u8,
    loop: *WorkerEventLoop,

    fn run(context: ?*anyopaque) void {
        const self: *Ordinary = @ptrCast(@alignCast(context.?));
        self.log.append(testing.allocator, self.name) catch {};
        // (A turn ends with a wait for news, for good where none comes: here is some.)
        self.loop.sink.notify();
    }

    fn task(self: *Ordinary) runtime.EventLoopTask {
        return .{ .callback = &run, .context = self, .source = .networking };
    }
};

/// One of the scheduler's.
const Scheduled = struct {
    entry: runtime.ScheduledTask = .{ .run = ran, .drop = dropped },
    log: *Log,
    name: u8,
    loop: *WorkerEventLoop,
    /// What it schedules when it runs.
    then: ?*Scheduled = null,

    fn ran(entry: *runtime.ScheduledTask) void {
        const self: *Scheduled = @fieldParentPtr("entry", entry);
        self.log.append(testing.allocator, self.name) catch {};
        self.loop.sink.notify();
        if (self.then) |next| next.schedule(.user_blocking) catch {};
    }

    fn dropped(entry: *runtime.ScheduledTask) void {
        const self: *Scheduled = @fieldParentPtr("entry", entry);
        self.log.appendSlice(testing.allocator, &.{ '-', self.name }) catch {};
    }

    fn schedule(self: *Scheduled, priority: runtime.ScheduledPriority) error{OutOfMemory}!void {
        return self.loop.eventLoop().scheduledTasks().?.queue(&self.entry, priority);
    }

    fn timer(data: ?*anyopaque) void {
        const self: *Scheduled = @ptrCast(@alignCast(data.?));
        ran(&self.entry);
    }
};

const Worker = struct {
    owner_sink: *runtime.TaskSink,
    link: *html.WorkerLink,
    loop: WorkerEventLoop,
    log: Log = .empty,

    fn start(self: *Worker) !void {
        const owner_sink = try runtime.TaskSink.create(testing.allocator);
        errdefer owner_sink.release();
        const link = try html.WorkerLink.create(testing.allocator, owner_sink);
        errdefer link.release();
        self.* = .{ .owner_sink = owner_sink, .link = link, .loop = try .init(testing.allocator, link) };
        // No turn of a test's is over for the time that its host took.
        self.loop.turn_longest_ns = std.math.maxInt(u64);
    }

    fn end(self: *Worker) void {
        self.loop.deinit();
        self.link.release();
        self.owner_sink.release();
        self.log.deinit(testing.allocator);
    }
};

test "evt657 s1: a worker's loop runs what its scheduler raised first, a user-visible task in its place, one of the background with nothing else left" {
    var worker: Worker = undefined;
    try worker.start();
    defer worker.end();
    const log = &worker.log;
    const queue = worker.loop.eventLoop();
    var ordinary: [3]Ordinary = undefined;
    for (&ordinary, "abc") |*each, name| each.* = .{ .log = log, .name = name, .loop = &worker.loop };
    var tasks: [8]Scheduled = undefined;
    for (&tasks, "1234567g") |*each, name| each.* = .{ .log = log, .name = name, .loop = &worker.loop };
    var timer: Scheduled = .{ .log = log, .name = 't', .loop = &worker.loop };

    try tasks[0].schedule(.user_visible);
    queue.queueTask(ordinary[0].task());
    try tasks[1].schedule(.user_visible);
    try tasks[2].schedule(.user_blocking);
    try tasks[7].schedule(.background);
    queue.queueTask(ordinary[1].task());
    try tasks[3].schedule(.user_visible_continuation);
    try tasks[4].schedule(.user_blocking);
    try tasks[5].schedule(.user_blocking_continuation);
    queue.queueTask(ordinary[2].task());
    try tasks[6].schedule(.user_visible);
    // A timer that is due: a turn ends with those, and what is of the background waits for it.
    _ = worker.loop.timers.setTimeout(0, &Scheduled.timer, &timer);

    try testing.expect(worker.loop.turn());
    try testing.expectEqualStrings("63541a2bc7t", log.items);
    try testing.expect(worker.loop.turn());
    try testing.expectEqualStrings("63541a2bc7tg", log.items);
    try testing.expectEqual(@as(usize, 0), queue.scheduledTasks().?.count());
}

test "evt657 s1: what a worker's tasks and timers raise goes in front of the others, and a chain without an end leaves the loop its turns" {
    var worker: Worker = undefined;
    try worker.start();
    defer worker.end();
    const log = &worker.log;
    const queue = worker.loop.eventLoop();
    var ordinary: Ordinary = .{ .log = log, .name = 'a', .loop = &worker.loop };
    var chain: [3]Scheduled = undefined;
    for (&chain, "123", 0..) |*each, name, i| each.* = .{ .log = log, .name = name, .loop = &worker.loop, .then = if (i + 1 < chain.len) &chain[i + 1] else null };
    queue.queueTask(ordinary.task());
    try chain[0].schedule(.user_blocking);
    // Two timers that are due: what the first one raises goes in front of the second.
    var raised: Scheduled = .{ .log = log, .name = 'r', .loop = &worker.loop };
    var timers: [2]Scheduled = undefined;
    for (&timers, "tu") |*each, name| each.* = .{ .log = log, .name = name, .loop = &worker.loop };
    timers[0].then = &raised;
    for (&timers) |*each| _ = worker.loop.timers.setTimeout(0, &Scheduled.timer, each);
    try testing.expect(worker.loop.turn());
    try testing.expectEqualStrings("123atru", log.items);

    // Each run schedules the next: the turn ends all the same, with the chain in front of what waits.
    log.clearRetainingCapacity();
    var endless: Scheduled = .{ .log = log, .name = 'e', .loop = &worker.loop };
    endless.then = &endless;
    try endless.schedule(.user_blocking);
    queue.queueTask(ordinary.task());
    for (0..3) |_| {
        const before = log.items.len;
        try testing.expect(worker.loop.turn());
        try testing.expect(log.items.len > before and log.items.len - before <= 1_001);
    }
    try testing.expect(std.mem.allEqual(u8, log.items, 'e'));
    // It ends: what waited has its turn, and what is there when the worker ends is dropped.
    endless.then = null;
    try testing.expect(worker.loop.turn());
    try testing.expectEqualStrings("ea", log.items[log.items.len - 2 ..]);
    try chain[2].schedule(.user_visible);
    try raised.schedule(.background);
    log.clearRetainingCapacity();
    worker.loop.dropTasks();
    std.mem.sort(u8, log.items, {}, std.sort.asc(u8));
    try testing.expectEqualStrings("--3r", log.items);
}
