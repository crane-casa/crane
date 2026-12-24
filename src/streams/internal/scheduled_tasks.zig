//! The tasks of a page's own scheduler (Prioritized Task Scheduling, WICG; GitHub #58) that wait in one event loop: what
//! `scheduler.postTask()` and `scheduler.yield()` queue.
//!
//! WHICH ONE IS NEXT. The specification gives each task an effective priority, by the priority the page asked for and by whether it is a
//! task or the continuation of one that yielded (2.4, "effective priority"), and an enqueue order that all schedulers of the event loop
//! share (4.1.2). The next one is the oldest of the highest effective priority that is runnable (2.4.3 "select the next scheduler
//! task queue from all schedulers"). Here the six priorities have a heap each, by enqueue order: a task that joins is the newest and
//! stays where it is put, the next one is on top, and one that is taken out by its signal's abort, or that moves with its signal's
//! priority, does so in a few steps wherever it is. The specification has a queue for each signal instead and looks through all
//! of them for each task.
//!
//! WHERE THEY GO AMONG THE LOOP'S OTHER TASKS is implementation-defined (4.1.3), and the loops' to do (src/browser/event_loop.zig
//! `nextScheduled`, src/html/worker_event_loop.zig). They ask this for one of three ranks, those of the strategy that 4.1.3 gives:
//!
//! - `raised`, an effective priority of 3 and more: "user-blocking" ones, and the continuations of "user-visible" ones. "Lower than
//!   input, rendering, and other urgent work, but higher than most other task sources": a page uses them to "break up work and remain
//!   responsive to input and rendering, while increasing the likelihood that the work finishes as soon as possible" (2.1).
//! - `visible`, 2: "user-visible" ones, the default. "Like other scheduling-related task sources, e.g. the timer task source": as any
//!   other task of the page, and `place` says how many of those were queued before it.
//! - `behind`, 0 and 1: "background" ones and their continuations. "Only when no other tasks in an event loop's task queues are
//!   runnable."
//!
//! Blink (core/scheduler/dom_task_signal.cc, platform/scheduler/main_thread/frame_scheduler_impl.cc ComputePriority; platform/
//! scheduler/common/task_priority.h): user-blocking and its continuations kHighPriority and one above, user-visible's continuations one
//! above kNormalPriority, user-visible kNormalPriority as a page's timers and messages, background two below; input is
//! kHighestPriority and a frame that input or a starved compositor waits for kVeryHighPriority or more. Gecko (dom/webscheduling/
//! WebTaskScheduler.cpp GetEventQueuePriority): MediumHigh for user-blocking and for the continuations of user-visible, Normal, Low;
//! input and vsync above. WebKit has stubs that reject (dom/Scheduler.cpp, behind PrioritizedTaskSchedulingEnabled). The two that
//! have it agree on every rank, and so does Crane.
//!
//! On the loop's thread alone.

const std = @import("std");
const invariant = @import("invariant");

/// "Effective priority" (2.4), in its numbers.
pub const Priority = enum(u3) {
    background = 0,
    background_continuation = 1,
    user_visible = 2,
    user_visible_continuation = 3,
    user_blocking = 4,
    user_blocking_continuation = 5,

    pub const Rank = enum { behind, visible, raised };

    pub fn rank(self: Priority) Rank {
        return switch (self) {
            .background, .background_continuation => .behind,
            .user_visible => .visible,
            .user_visible_continuation, .user_blocking, .user_blocking_continuation => .raised,
        };
    }
};

/// A task that waits, a field of whatever its owner keeps for it, which stays where it is while it waits.
pub const Entry = struct {
    /// The task's steps. It waits no more when they are called, and what it is a field of is the callee's.
    run: *const fn (self: *Entry) void,
    /// It will never run - its document is gone, or its loop ends - and waits no more: what it is a field of is the callee's.
    drop: *const fn (self: *Entry) void,
    /// The task's document, as `Task.document`: null for a worker's.
    document: ?*anyopaque = null,
    document_generation: u64 = 0,

    /// Its place, while it waits. The rest is `ScheduledTasks`' to write.
    index: u32 = none,
    priority: Priority = .user_visible,
    /// Parked (`ScheduledTasks.park`): `index` is its place there.
    parked: bool = false,
    /// "Enqueue order": one number after another, of all the schedulers of the loop.
    order: u64 = 0,
    /// How many of the loop's other tasks were queued before it.
    place: u64 = 0,

    const none = std.math.maxInt(u32);

    pub fn waits(self: *const Entry) bool {
        return self.index != none;
    }
};

pub const ScheduledTasks = struct {
    const Self = @This();

    allocator: std.mem.Allocator,
    /// By `Priority`: a binary heap each, the smallest `order` on top. BORROWED entries.
    heaps: [6]std.ArrayListUnmanaged(*Entry) = @splat(.empty),
    /// Those whose document is not fully active and may be again: they wait here, and the loop has them looked at again when a turn
    /// begins (`unpark`).
    parked: std.ArrayListUnmanaged(*Entry) = .empty,
    /// "Next enqueue order" of the event loop.
    next_order: u64 = 1,
    /// How many tasks the loop has queued that are none of these: the loop's to count (`Entry.place`).
    others: u64 = 0,
    /// How many wait in `heaps`, by rank: what a loop asks at each task's end, for a page that never made one too.
    counts: std.enums.EnumArray(Priority.Rank, u32) = .initFill(0),

    pub fn init(allocator: std.mem.Allocator) Self {
        return .{ .allocator = allocator };
    }

    /// The loop ends: what waits is dropped.
    pub fn deinit(self: *Self) void {
        self.dropAll();
        for (&self.heaps) |*heap| heap.deinit(self.allocator);
        self.parked.deinit(self.allocator);
        self.* = undefined;
    }

    pub fn dropAll(self: *Self) void {
        for (&self.heaps) |*heap| while (heap.items.len != 0) {
            const entry = heap.items[heap.items.len - 1];
            self.remove(entry);
            entry.drop(entry);
        };
        while (self.parked.items.len != 0) {
            const entry = self.parked.items[self.parked.items.len - 1];
            self.remove(entry);
            entry.drop(entry);
        }
    }

    /// "Queue a scheduler task" (2.4.1) with `priority`: `entry` waits from here, the newest of all.
    pub fn queue(self: *Self, entry: *Entry, priority: Priority) error{OutOfMemory}!void {
        invariant.assert(!entry.waits(), @src());
        entry.order = self.next_order;
        entry.place = self.others;
        try self.put(entry, priority);
        self.next_order += 1;
    }

    /// `entry`, which waits, is `priority` from here (3.3, "signal priority change"): its order stays what it was.
    pub fn move(self: *Self, entry: *Entry, priority: Priority) error{OutOfMemory}!void {
        if (entry.priority == priority) return;
        if (entry.parked) {
            entry.priority = priority;
            return;
        }
        // Room first: without it, it stays what it is.
        try self.heaps[@backingInt(priority)].ensureUnusedCapacity(self.allocator, 1);
        self.remove(entry);
        self.put(entry, priority) catch |err| invariant.unexpected(err, @src());
    }

    /// `entry` waits no more: its signal was aborted, or it is about to run.
    pub fn remove(self: *Self, entry: *Entry) void {
        const at = entry.index;
        entry.index = Entry.none;
        if (entry.parked) {
            entry.parked = false;
            _ = self.parked.swapRemove(at);
            if (at < self.parked.items.len) self.parked.items[at].index = at;
            return;
        }
        const heap = &self.heaps[@backingInt(entry.priority)];
        self.counts.getPtr(entry.priority.rank()).* -= 1;
        const last = heap.pop().?;
        if (last == entry) return;
        heap.items[at] = last;
        last.index = at;
        siftDown(heap.items, siftUp(heap.items, at));
    }

    pub inline fn any(self: *const Self, rank: Priority.Rank) bool {
        return self.counts.get(rank) != 0;
    }

    /// Whether one waits that does not wait for the loop to have nothing else.
    pub inline fn anyInFront(self: *const Self) bool {
        return self.counts.get(.raised) | self.counts.get(.visible) != 0;
    }

    /// How many wait that may run.
    pub fn count(self: *const Self) usize {
        var sum: usize = 0;
        for (self.counts.values) |of_rank| sum += of_rank;
        return sum;
    }

    /// The next one of `rank`, which waits on; null for none.
    pub fn first(self: *const Self, rank: Priority.Rank) ?*Entry {
        if (!self.any(rank)) return null;
        var at: usize = self.heaps.len;
        while (at != 0) {
            at -= 1;
            if (@as(Priority, @fromBackingInt(@intCast(at))).rank() == rank and self.heaps[at].items.len != 0) return self.heaps[at].items[0];
        }
        invariant.fail(@src(), "a rank that has tasks has a heap that has one");
    }

    /// The loop puts another task among those it has queued already, in front of the one that `place` were queued before (and behind an
    /// entry that was): the places from there on are one more.
    pub fn insertedAt(self: *Self, place: u64) void {
        self.others += 1;
        for (self.heaps[@backingInt(Priority.user_visible)].items) |entry| {
            if (entry.place > place) entry.place += 1;
        }
    }

    /// `entry`'s document is not fully active, and may be again: it is not the next one of any rank until `unpark`. Without memory for
    /// that it is dropped.
    pub fn park(self: *Self, entry: *Entry) void {
        self.remove(entry);
        self.parked.append(self.allocator, entry) catch return entry.drop(entry);
        entry.index = @intCast(self.parked.items.len - 1);
        entry.parked = true;
    }

    /// What the loop knows of an entry's document: "runnable" (HTML 8.1.7.1), not now, or never again.
    pub const Answer = enum { runs, waits, gone };

    /// Those that were parked and that `ask` says may run wait with the others again, in their order; one that never will is dropped.
    /// `ask` is asked of each.
    pub fn unpark(self: *Self, context: anytype, comptime ask: fn (@TypeOf(context), *const Entry) Answer) void {
        var at: usize = self.parked.items.len;
        while (at != 0) {
            at -= 1;
            // What a drop does may take others out.
            if (at >= self.parked.items.len) continue;
            const entry = self.parked.items[at];
            switch (ask(context, entry)) {
                .waits => continue,
                .gone => {
                    self.remove(entry);
                    entry.drop(entry);
                    continue;
                },
                .runs => {},
            }
            self.heaps[@backingInt(entry.priority)].ensureUnusedCapacity(self.allocator, 1) catch continue;
            self.remove(entry);
            self.put(entry, entry.priority) catch |err| invariant.unexpected(err, @src());
        }
    }

    /// Those of `document` are dropped: it is being destroyed (HTML "destroy a document" step 5).
    pub fn discard(self: *Self, document: *anyopaque, generation: u64) void {
        const Lists = struct {
            fn of(tasks: *Self, i: usize) *std.ArrayListUnmanaged(*Entry) {
                return if (i < tasks.heaps.len) &tasks.heaps[i] else &tasks.parked;
            }
        };
        for (0..self.heaps.len + 1) |i| {
            // From the start again after each: what dropping one does may take others out.
            again: while (true) {
                for (Lists.of(self, i).items) |entry| {
                    if (entry.document != document or entry.document_generation != generation) continue;
                    self.remove(entry);
                    entry.drop(entry);
                    continue :again;
                }
                break;
            }
        }
    }

    fn put(self: *Self, entry: *Entry, priority: Priority) error{OutOfMemory}!void {
        const heap = &self.heaps[@backingInt(priority)];
        try heap.append(self.allocator, entry);
        entry.priority = priority;
        entry.index = @intCast(heap.items.len - 1);
        self.counts.getPtr(priority.rank()).* += 1;
        _ = siftUp(heap.items, entry.index);
    }

    fn siftUp(items: []*Entry, from: u32) u32 {
        var at = from;
        const entry = items[at];
        while (at != 0) {
            const above = (at - 1) / 2;
            if (items[above].order < entry.order) break;
            items[at] = items[above];
            items[at].index = at;
            at = above;
        }
        items[at] = entry;
        entry.index = at;
        return at;
    }

    fn siftDown(items: []*Entry, from: u32) void {
        var at = from;
        const entry = items[at];
        while (true) {
            var below = 2 * @as(usize, at) + 1;
            if (below >= items.len) break;
            if (below + 1 < items.len and items[below + 1].order < items[below].order) below += 1;
            if (entry.order < items[below].order) break;
            items[at] = items[below];
            items[at].index = at;
            at = @intCast(below);
        }
        items[at] = entry;
        entry.index = at;
    }
};
