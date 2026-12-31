//! A Profile's thread (lane conc1 B5c-1, GH #208; tmp/plans/conc1-design.md
//! section 13, [ruling conc1-35]): where what the Profile keeps runs its
//! timed work, apart from any one Browser - Chrome's browser process, whose
//! storage commit timers and memory-pressure listeners outlive each of a
//! BrowserContext's renderers.
//!
//! Five kinds of work, one at a time, on the one thread:
//! - the profile directory's commit timers (storage.profile.CommitTimer: a
//!   localStorage area's commit, the cookie jar's, the HTTP cache's), armed
//!   from any Browser's thread and run here once due. A callback runs with
//!   no lock of this thread held: one that takes its store's lock never
//!   nests inside this thread's, whose holders (`arm`) may hold a store's.
//!   The same timers serve the workers the Profile hosts (an extended
//!   lifetime's timeout: html.SharedWorkerManager.Home);
//! - the tasks other threads post to its loop's inbox (`sink`; lane conc1
//!   B6a-1, [ruling conc1-43]): the end of a worker the Profile hosts, whose
//!   link's owner sink this is - joined and forgotten here, apart from any
//!   Browser's loop, as Chrome's browser process keeps a
//!   SharedWorkerServiceImpl per StoragePartition, not per renderer;
//! - what any thread frees in the Profile's heap, whose memory goes back to
//!   the system once it has rested (`giveBack`; GitHub #2012, #2197): no
//!   event loop is that heap's own, and those of the Profile's Browsers sleep;
//! - where the Profile's pages are processes of their own, what they left free
//!   in this one, which has no event loop then (`pageWorked`; GitHub #691);
//! - the memory pressure the Profile's Browsers and its heap report
//!   (`relieve`): the Profile's HTTP cache gives memory back. A heap's
//!   pressure hook may call it from inside an allocation, so it only stores
//!   a level and wakes the thread - no lock, no allocation.
//!
//! And who has asked hears that the system's memory runs short (`hearPressure`): pages that are
//! processes of their own have no watch of theirs, and are told (GitHub #691).
//!
//! The thread waits on its sink's wake word (TaskSink.waitForWorkSince):
//! a post, an arm, a relief and the stop all bump it.
//!
//! Made and started by Profile.create, before any Browser; stopped at the
//! Profile's last release, after the workers it hosts were joined and the
//! profile directory's final flush: a timer still armed then is dropped
//! (its `drop`), the flush having written what it would have, and so is a
//! task still queued (the sink closes).

const std = @import("std");
const invariant = @import("invariant");
const platform = @import("platform");
const runtime = @import("runtime");
const storage = @import("storage");
const memory_release = @import("memory_release.zig");

pub const ProfileThread = struct {
    /// A Profile's (runtime.BrowserScope.ScopeOwner): each Browser of the
    /// Profile reaches it through its scope, to report memory pressure.
    pub const scope_owner = .profile;

    allocator: std.mem.Allocator,
    /// Guards `timers`, `next_id` and `state`. Never held across a callback.
    mutex: std.Io.Mutex = .init,
    /// The loop's inbox, made by `start` (one reference, the thread's): what
    /// other threads post to run here, and the word the thread waits on -
    /// every post, arm, relief and stop bumps it. Null before `start`.
    sink: ?*runtime.TaskSink = null,
    /// The pressure level to answer next (a MemoryPressureLevel's value; 0:
    /// none). Atomic: `relieve` takes no lock.
    pressure: std.atomic.Value(u8) = .init(0),
    /// The Profile's heap, where that is its general memory: set before `start`. BORROWED: it ends after this.
    heap: ?*runtime.heap.Engine = null,
    /// Something waits there (`heapHasFree`), and nobody has looked yet. As it starts: what was freed before is not told of.
    has_free: std.atomic.Value(bool) = .init(true),
    /// The Profile's pages that are processes of their own, as far as this one's free memory goes (`pageWorked`).
    pages: memory_release.OthersWatch = .{},
    timers: std.ArrayListUnmanaged(Timer) = .empty,
    next_id: u64 = 1,
    state: State = .idle,
    thread: ?platform.Thread = null,
    /// What the Profile does under pressure (Profile.create sets it before
    /// `start`): its HTTP cache gives memory back.
    on_pressure: ?OnPressure = null,
    /// Who hears the system's level when it changes, and that level. Under `mutex`.
    hearers: std.ArrayListUnmanaged(OnPressure) = .empty,
    system_level: platform.MemoryPressureLevel = .normal,

    const State = enum { idle, running, stopped };

    pub const OnPressure = struct {
        context: *anyopaque,
        call: *const fn (context: *anyopaque, level: platform.MemoryPressureLevel) void,
    };

    const Timer = struct {
        id: u64,
        due_ns: i128,
        run: *const fn (?*anyopaque) void,
        data: ?*anyopaque,
        drop: *const fn (?*anyopaque) void,
    };

    /// A BrowserScope supplement's init: no thread yet (`start`).
    pub fn init(allocator: std.mem.Allocator) ProfileThread {
        return .{ .allocator = allocator };
    }

    /// With the Profile's scope: stopped already at its last release; a
    /// Profile whose start failed stops it here.
    pub fn deinit(self: *ProfileThread) void {
        self.stop();
        if (self.heap) |heap| heap.free_hook = null;
        if (self.sink) |sink| sink.release();
        self.timers.deinit(self.allocator);
        invariant.assert(self.hearers.items.len == 0, @src());
        self.hearers.deinit(self.allocator);
    }

    /// Start the thread (Profile.create), its sink made with
    /// `sink_allocator` - the host's: a counted object a holder (a worker's
    /// link) may release last, as a window loop's is
    /// (browser.EventLoop.initWithClock).
    pub fn start(self: *ProfileThread, sink_allocator: std.mem.Allocator) (platform.Error || std.mem.Allocator.Error)!void {
        const sink = try runtime.TaskSink.create(sink_allocator);
        lock(&self.mutex);
        invariant.assert(self.state == .idle, @src());
        self.state = .running;
        self.sink = sink;
        unlock(&self.mutex);
        if (self.heap) |heap| heap.free_hook = .{ .context = self, .call = heapHasFree };
        self.thread = platform.spawnThread(.{ .name = .from("crane-profile"), .qos = .utility }, threadMain, self) catch |err| {
            if (self.heap) |heap| heap.free_hook = null;
            lock(&self.mutex);
            self.state = .idle;
            self.sink = null;
            unlock(&self.mutex);
            sink.release();
            return err;
        };
    }

    /// Stop: nothing more runs, and the thread is joined; each timer still
    /// armed, and each task still queued, is dropped here, and a post from
    /// now on is dropped by its poster (TaskSink.close). Stopping twice, or
    /// one never started, does nothing more.
    pub fn stop(self: *ProfileThread) void {
        lock(&self.mutex);
        if (self.state == .stopped) {
            unlock(&self.mutex);
            return;
        }
        self.state = .stopped;
        const left = self.timers;
        self.timers = .empty;
        const sink = self.sink;
        unlock(&self.mutex);
        // Closing wakes the thread, which sees the state and returns.
        if (sink) |s| s.close();
        if (self.thread) |thread| platform.joinThread(thread);
        self.thread = null;
        var dropped = left;
        for (dropped.items) |timer| timer.drop(timer.data);
        dropped.deinit(self.allocator);
        // The sink stays until the end: the network's thread, which ends after
        // this one, frees in the heap still, and wakes it.
    }

    /// The loop's inbox: what a thread posts to run on this one (TaskSink
    /// .post; a closed sink drops it). BORROWED: a holder that posts later
    /// retains it. Null before `start` and after `stop`.
    pub fn taskSink(self: *ProfileThread) ?*runtime.TaskSink {
        lock(&self.mutex);
        defer unlock(&self.mutex);
        return if (self.state == .running) self.sink else null;
    }

    /// The profile directory's commit timers, on this thread.
    pub fn commitTimer(self: *ProfileThread) storage.profile.CommitTimer {
        return .{ .context = self, .arm = arm, .cancel = cancel, .post = post };
    }

    /// Memory pressure at `level` (a Browser's platform event, the Profile
    /// heap's hook): answered on this thread. Any thread, inside an
    /// allocation too: an atomic store and a wake.
    pub fn relieve(self: *ProfileThread, level: platform.MemoryPressureLevel) void {
        if (level == .normal) return;
        const value: u8 = @backingInt(level);
        var seen = self.pressure.load(.acquire);
        while (seen < value) seen = self.pressure.cmpxchgWeak(seen, value, .acq_rel, .acquire) orelse break;
        self.wake();
    }

    /// `hearer` hears the system's level from now on, on the thread that watches, and now if
    /// it is not normal. It never blocks, and it hears nothing more once `unhearPressure` returns.
    pub fn hearPressure(self: *ProfileThread, hearer: OnPressure) std.mem.Allocator.Error!void {
        lock(&self.mutex);
        defer unlock(&self.mutex);
        try self.hearers.append(self.allocator, hearer);
        if (self.system_level != .normal) hearer.call(hearer.context, self.system_level);
    }

    pub fn unhearPressure(self: *ProfileThread, hearer: OnPressure) void {
        lock(&self.mutex);
        defer unlock(&self.mutex);
        for (self.hearers.items, 0..) |other, i| if (std.meta.eql(other, hearer)) {
            _ = self.hearers.swapRemove(i);
            return;
        };
    }

    /// The system's memory is at `level`: what the Profile's own platform state saw. Any
    /// thread, until the Profile's platform state ends.
    pub fn systemPressure(self: *ProfileThread, level: platform.MemoryPressureLevel) void {
        lock(&self.mutex);
        defer unlock(&self.mutex);
        self.system_level = level;
        self.tellPressure(level);
    }

    /// `systemPressure` of a level that is only said to be (Memory.simulatePressureNotification):
    /// who comes later does not hear it.
    pub fn simulatePressure(self: *ProfileThread, level: platform.MemoryPressureLevel) void {
        lock(&self.mutex);
        defer unlock(&self.mutex);
        self.tellPressure(level);
    }

    /// `mutex` held: the thread runs or has not begun, and `sink` stays as it is.
    fn tellPressure(self: *ProfileThread, level: platform.MemoryPressureLevel) void {
        if (self.state != .stopped) self.relieve(level);
        for (self.hearers.items) |hearer| hearer.call(hearer.context, level);
    }

    /// The Profile heap's pressure hook (runtime.heap.Engine.pressure_hook):
    /// a partition passed 90% of its address space - answered as critical.
    pub fn heapPressure(context: *anyopaque, partition: runtime.heap.PartitionId) void {
        _ = partition;
        const self: *ProfileThread = @ptrCast(@alignCast(context));
        self.relieve(.critical);
    }

    /// The Profile heap's free hook (runtime.heap.Engine.free_hook): a word and a wake, from inside a free.
    fn heapHasFree(context: *anyopaque) void {
        const self: *ProfileThread = @ptrCast(@alignCast(context));
        self.has_free.store(true, .release);
        self.wake();
    }

    /// What has rested in `heap` goes back, a slice at a time. When there is more to do: at once, when the next of it has rested, or null - then the heap
    /// says when there is something again.
    fn giveBack(heap: *runtime.heap.Engine, now: i128) ?i128 {
        const now_ms = heapTime(now);
        heap.setNow(now_ms);
        heap.askOfFree();
        const result = heap.decommitSharedAged(now_ms, runtime.heap.decommit_age_ms);
        if (result.more) return now;
        const due = result.next_due_ms orelse return null;
        return now + @as(i128, @max(1, due -% now_ms)) * std.time.ns_per_ms;
    }

    /// The heap's clock, which the Browsers' loops tell it too (event_loop.zig `realMonotonicMs`).
    fn heapTime(now: i128) u32 {
        return @truncate(@as(u64, @intCast(now)) / std.time.ns_per_ms);
    }

    /// A page that is a process of its own has said something, and this process has done what followed from it, or a client has read the
    /// last of it: what that left free goes back to the system once there was no more of it for a while. Any thread, for as long as
    /// the Profile is there.
    pub fn pageWorked(context: *anyopaque) void {
        const self = selfOf(context);
        if (self.pages.worked()) self.wake();
    }

    fn selfOf(context: *anyopaque) *ProfileThread {
        return @ptrCast(@alignCast(context));
    }

    /// CommitTimer.arm: any thread. 0 when the thread has stopped (the
    /// caller still owns `data`).
    fn arm(context: *anyopaque, ms: u64, run: *const fn (?*anyopaque) void, data: ?*anyopaque, drop: *const fn (?*anyopaque) void) u64 {
        const self = selfOf(context);
        const due = @as(i128, platform.monotonicNow().ns) + @as(i128, ms) * std.time.ns_per_ms;
        lock(&self.mutex);
        if (self.state != .running) {
            unlock(&self.mutex);
            return 0;
        }
        const id = self.next_id;
        self.timers.append(self.allocator, .{ .id = id, .due_ns = due, .run = run, .data = data, .drop = drop }) catch {
            unlock(&self.mutex);
            return 0;
        };
        self.next_id += 1;
        unlock(&self.mutex);
        self.wake();
        return id;
    }

    /// CommitTimer.cancel: any thread; true only when it will never run.
    fn cancel(context: *anyopaque, id: u64) bool {
        const self = selfOf(context);
        lock(&self.mutex);
        defer unlock(&self.mutex);
        for (self.timers.items, 0..) |timer, i| if (timer.id == id) {
            _ = self.timers.swapRemove(i);
            return true;
        };
        return false;
    }

    /// CommitTimer.post: any thread; takes `data` whatever happens.
    fn post(context: *anyopaque, ms: u64, run: *const fn (?*anyopaque) void, data: ?*anyopaque, drop: *const fn (?*anyopaque) void) void {
        if (arm(context, ms, run, data, drop) == 0) drop(data);
    }

    /// Wake the thread: an arm or a relief. Before `start` there is no
    /// thread to wake. `sink` is written only while no thread runs.
    fn wake(self: *ProfileThread) void {
        if (self.sink) |sink| sink.notify();
    }

    fn threadMain(context: ?*anyopaque) callconv(.c) void {
        const self: *ProfileThread = @ptrCast(@alignCast(context.?));
        const sink = self.sink.?;
        var posted: std.ArrayListUnmanaged(runtime.CrossThreadTask) = .empty;
        defer posted.deinit(self.allocator);
        // When what waits in the heap has rested; null while nothing is known to wait.
        var rested: ?i128 = null;
        while (true) {
            // The word first: work posted after the look below has bumped
            // it, and the wait returns at once.
            const seen = sink.wakeWord();
            const level = self.pressure.swap(0, .acq_rel);
            if (level != 0) if (self.on_pressure) |hook| hook.call(hook.context, @fromBackingInt(@intCast(level)));
            // The tasks posted so far, in order. Without memory to take
            // them they stay queued for the next turn.
            sink.takeAll(&posted, self.allocator) catch {};
            if (posted.items.len != 0) {
                for (posted.items) |task| task.run(task.data);
                posted.clearRetainingCapacity();
                continue;
            }
            const now = @as(i128, platform.monotonicNow().ns);
            if (self.heap) |heap| {
                if (self.has_free.swap(false, .acq_rel) and rested == null) {
                    // (No loop may have told the heap the time for long: what is freed from now on is as old as this.)
                    heap.setNow(heapTime(now));
                    rested = now + runtime.heap.decommit_age_ms * std.time.ns_per_ms;
                }
                if (rested) |at| if (now >= at) {
                    rested = giveBack(heap, now);
                    // What came meanwhile goes before the next slice.
                    continue;
                };
            }
            const looks_at = self.pages.look(memory_release.processGate(), @intCast(now));
            var due: ?Timer = null;
            var next_due: ?i128 = rested;
            if (looks_at) |at| next_due = if (next_due) |n| @min(n, at) else at;
            lock(&self.mutex);
            if (self.state == .stopped) {
                unlock(&self.mutex);
                return;
            }
            for (self.timers.items, 0..) |timer, i| {
                if (timer.due_ns <= now) {
                    due = self.timers.swapRemove(i);
                    break;
                }
                next_due = if (next_due) |n| @min(n, timer.due_ns) else timer.due_ns;
            }
            unlock(&self.mutex);
            if (due) |timer| {
                timer.run(timer.data);
                continue;
            }
            sink.waitForWorkSince(seen, if (next_due) |n| @intCast(@max(n - now, 0)) else null);
        }
    }
};

fn lock(mutex: *std.Io.Mutex) void {
    std.Io.Threaded.mutexLockUncancelable(mutex);
}

fn unlock(mutex: *std.Io.Mutex) void {
    std.Io.Threaded.mutexUnlock(mutex);
}

test "a Profile's thread runs a timer once due, on its own thread, and a cancelled one never; stop drops what is left" {
    var thread = ProfileThread.init(std.testing.allocator);
    defer thread.deinit();
    try thread.start(std.testing.allocator);
    const Seen = struct {
        ran: std.atomic.Value(u32) = .init(0),
        dropped: std.atomic.Value(u32) = .init(0),
        fn run(data: ?*anyopaque) void {
            const self: *@This() = @ptrCast(@alignCast(data.?));
            _ = self.ran.fetchAdd(1, .acq_rel);
        }
        fn drop(data: ?*anyopaque) void {
            const self: *@This() = @ptrCast(@alignCast(data.?));
            _ = self.dropped.fetchAdd(1, .acq_rel);
        }
    };
    var soon: Seen = .{};
    var cancelled: Seen = .{};
    var never: Seen = .{};
    const timers = thread.commitTimer();
    try std.testing.expect(timers.arm(timers.context, 10, Seen.run, &soon, Seen.drop) != 0);
    const id = timers.arm(timers.context, 10, Seen.run, &cancelled, Seen.drop);
    try std.testing.expect(timers.cancel(timers.context, id));
    timers.post(timers.context, 60_000, Seen.run, &never, Seen.drop);
    // A hang is the launcher's to end.
    while (soon.ran.load(.acquire) == 0) std.Io.sleep(std.testing.io, .fromMilliseconds(5), .awake) catch {};
    try std.testing.expectEqual(@as(u32, 1), soon.ran.load(.acquire));
    thread.stop();
    try std.testing.expectEqual(@as(u32, 0), cancelled.ran.load(.acquire));
    try std.testing.expectEqual(@as(u32, 0), never.ran.load(.acquire));
    try std.testing.expectEqual(@as(u32, 1), never.dropped.load(.acquire));
    // Stopped: nothing is armed any more.
    try std.testing.expectEqual(@as(u64, 0), timers.arm(timers.context, 0, Seen.run, &never, Seen.drop));
}

test "who asked hears the system's level when it changes, one that comes later hears where it stands, and nobody after it has let go" {
    var thread: ProfileThread = .init(std.testing.allocator);
    defer thread.deinit();
    const Heard = struct {
        levels: [8]platform.MemoryPressureLevel = undefined,
        count: usize = 0,

        fn call(context: *anyopaque, level: platform.MemoryPressureLevel) void {
            const self: *@This() = @ptrCast(@alignCast(context));
            self.levels[self.count] = level;
            self.count += 1;
        }

        fn hearer(self: *@This()) ProfileThread.OnPressure {
            return .{ .context = self, .call = call };
        }

        fn expect(self: *const @This(), levels: []const platform.MemoryPressureLevel) !void {
            try std.testing.expectEqualSlices(platform.MemoryPressureLevel, levels, self.levels[0..self.count]);
        }
    };
    var first: Heard = .{};
    var second: Heard = .{};
    try thread.hearPressure(first.hearer());
    try first.expect(&.{});
    thread.systemPressure(.warning);
    try thread.hearPressure(second.hearer());
    // Only said to be: it is not where the system stands.
    thread.simulatePressure(.critical);
    thread.unhearPressure(first.hearer());
    thread.systemPressure(.normal);
    try first.expect(&.{ .warning, .critical });
    try second.expect(&.{ .warning, .critical, .normal });
    thread.unhearPressure(second.hearer());
}

test "a Profile's thread answers memory pressure on its own thread, the highest level asked" {
    var thread = ProfileThread.init(std.testing.allocator);
    defer thread.deinit();
    const Heard = struct {
        level: std.atomic.Value(u8) = .init(0),
        fn call(context: *anyopaque, level: platform.MemoryPressureLevel) void {
            const self: *@This() = @ptrCast(@alignCast(context));
            self.level.store(@backingInt(level), .release);
        }
    };
    var heard: Heard = .{};
    thread.on_pressure = .{ .context = &heard, .call = Heard.call };
    try thread.start(std.testing.allocator);
    thread.relieve(.critical);
    // A hang is the launcher's to end.
    while (heard.level.load(.acquire) == 0) std.Io.sleep(std.testing.io, .fromMilliseconds(5), .awake) catch {};
    try std.testing.expectEqual(@as(u8, @backingInt(platform.MemoryPressureLevel.critical)), heard.level.load(.acquire));
}

test "a Profile's thread runs the tasks posted to its sink, in order; stop drops what is queued and refuses later posts" {
    var thread = ProfileThread.init(std.testing.allocator);
    defer thread.deinit();
    try thread.start(std.testing.allocator);
    const Seen = struct {
        order: std.atomic.Value(u32) = .init(0),
        ran_at: u32 = 0,
        dropped: std.atomic.Value(u32) = .init(0),
        clock: *std.atomic.Value(u32),
        fn run(data: ?*anyopaque) void {
            const self: *@This() = @ptrCast(@alignCast(data.?));
            self.ran_at = self.clock.fetchAdd(1, .acq_rel) + 1;
            _ = self.order.fetchAdd(1, .acq_rel);
        }
        fn drop(data: ?*anyopaque) void {
            const self: *@This() = @ptrCast(@alignCast(data.?));
            _ = self.dropped.fetchAdd(1, .acq_rel);
        }
    };
    var clock: std.atomic.Value(u32) = .init(0);
    var first: Seen = .{ .clock = &clock };
    var second: Seen = .{ .clock = &clock };
    const sink = thread.taskSink().?;
    try std.testing.expect(sink.post(.{ .run = Seen.run, .drop = Seen.drop, .data = &first, .source = .internal }));
    try std.testing.expect(sink.post(.{ .run = Seen.run, .drop = Seen.drop, .data = &second, .source = .internal }));
    // A hang is the launcher's to end.
    while (second.order.load(.acquire) == 0) std.Io.sleep(std.testing.io, .fromMilliseconds(5), .awake) catch {};
    try std.testing.expectEqual(@as(u32, 1), first.ran_at);
    try std.testing.expectEqual(@as(u32, 2), second.ran_at);
    // A holder keeps the sink past the stop, as a worker's link does.
    const held = sink.retain();
    defer held.release();
    thread.stop();
    var late: Seen = .{ .clock = &clock };
    try std.testing.expect(!held.post(.{ .run = Seen.run, .drop = Seen.drop, .data = &late, .source = .internal }));
    try std.testing.expectEqual(@as(u32, 0), late.order.load(.acquire));
    try std.testing.expectEqual(@as(u32, 1), late.dropped.load(.acquire));
    try std.testing.expect(thread.taskSink() == null);
}
