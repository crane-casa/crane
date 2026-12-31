//! Returning the allocator's free memory to the OS when a page goes idle:
//! the rule for WHEN, and for how much it may cost.
//!
//! The OS allocators keep what a page frees (glibc inside its heaps, macOS
//! in its reclaim ring), and no setting of theirs returns it without
//! slowing the allocation path (lane mem2: every fixed glibc threshold pair
//! cost perf_bench's fetch.loopback-stream x1.10 to x1.47). So the memory
//! is returned away from that path, as the browsers return theirs:
//!
//! - Chrome runs PartitionAlloc's MemoryReclaimer::ReclaimFast as a task in
//!   idle time, every 4 seconds, and ReclaimAll once 10 seconds after the
//!   renderer goes to the background (base/allocator/
//!   partition_alloc_support.cc, MemoryReclaimerSupport and
//!   PartitionAllocSupport::OnBackgrounded; partition_alloc/
//!   memory_reclaimer.cc).
//! - Firefox purges mozjemalloc's dirty pages when the main thread has no
//!   task left, once 500 ms have passed since that memory was last reused,
//!   in a task a ready task interrupts (xpcom/threads/TaskController.cpp,
//!   MayScheduleMemoryCleanup and InterruptiblePurgeTask;
//!   memory.lazypurge.reuse_grace_period).
//! - WebKit calls malloc_trim(0) / malloc_zone_pressure_relief(NULL, 0) 10
//!   seconds after its process has no visible page (Source/WebKit/WebProcess/
//!   WebProcess.cpp, nonVisibleProcessEarlyMemoryCleanupTimerFired) and on
//!   memory pressure, and then refuses the next pressure event for 20 times
//!   the time the release took, at least 5 seconds, and 30 seconds when it
//!   returned under 1 MB (Source/WTF/wtf/unix/MemoryPressureHandlerUnix.cpp,
//!   respondToMemoryPressure). Crane keeps the first two numbers and not
//!   the third (rule 3).
//!
//! Crane's rule (lane idle1, the integrator's approval 2026-11-16):
//!
//! 1. WHEN. A window event loop asks (`Gate.release(.idle)`) on a turn that
//!    finds nothing to run, once it has had nothing to run for
//!    `idle_delay_ns` of real time - counted from the first such turn after
//!    it last did work - and once per idle stretch: it asks again only
//!    after it has worked again (event_loop.zig, the turn's last step). The
//!    delay is longer than any idle period HTML gives a page (50 ms), so a
//!    loop between two bursts of one workload is not idle: memory about to
//!    be used again is not returned first.
//!    The browser's process, whose pages are processes of their own (GitHub
//!    #691), has no window event loop: what those pages say to it is its work,
//!    and the Profile's thread asks once none has said a word for as long
//!    (`OthersWatch`).
//! 2. WHERE. Not on the loop's thread. glibc's trim can be neither
//!    interrupted nor given a time limit (about 8 ms for 275 MB returned),
//!    and a page idle for 200 ms must not have its next wake - a worker's
//!    reply - wait for one: Chrome keeps its foreground reclaim to about a
//!    millisecond, Firefox's purge yields to a ready task, WebKit hands the
//!    darwin call to a background queue (cocoa/WebProcessCocoa.mm,
//!    releaseSystemMallocMemory: dispatch_async, no thread of its own). As
//!    WebKit: the loop starts a thread for the one release and detaches it
//!    (platform.spawnThread, detachThread); that thread makes the call
//!    (platform.releaseFreeMemory) and writes the hold-off when it has
//!    ended. No thread is kept between releases, and none is joined. What a
//!    release can still delay is an allocation from the arena being trimmed
//!    at that moment. In a process that waits to be copied for a page, which
//!    may have no thread that who copies it does not know of, the loop makes
//!    the call itself (`holdThreads`): it has no page that would wait for it.
//! 3. HOW MUCH. For the whole process - the allocator is the process's,
//!    whichever Browser's loop asks - no release is asked for while one runs,
//!    nor until `holdOff` has passed since the last one ended: 20 times the
//!    release's duration, at least 5 seconds, whatever it returned. Releases
//!    therefore take at most a twentieth of one thread's time, and no more
//!    than one starts in 5 seconds. WebKit's third number - 30 seconds after
//!    a release that returned under 1 MB - is not kept (the user's decision,
//!    2026-11-16): WebKit's rule spaces answers to memory-pressure events,
//!    where a release that found nothing says the next will find nothing;
//!    most of Crane's releases follow idle stretches, and the process's
//!    first one - a page's first idle stretch, with little freed yet - found
//!    little and then kept what the page freed next for half a minute. The
//!    process's hold-off is in the process's own record (process.start
//!    MemoryHoldOff); `Gate` is the rule over it.
//! 4. AT PRESSURE. A release a critical memory-pressure notice asks for is
//!    held off only by the last one a critical notice asked for, by rule 3's
//!    numbers - never by an idle loop's (GH #781: a page that went idle and
//!    then dropped what it held got nothing back at a notice for 5 seconds).
//!    One that comes while an idle release runs is answered by the same
//!    thread when that one ends: it may have passed the arena already that
//!    the notice's collection freed into. So however often a host repeats
//!    the notice, releases at pressure take at most a twentieth of a thread's
//!    time, and one starts at most every 5 seconds. As WebKit, whose critical
//!    event ends a hold-off a lesser event began and waits out a critical
//!    one's (MemoryPressureHandlerUnix.cpp, triggerMemoryPressureEvent,
//!    m_holdOffDueToCritical). Chrome tells its listeners of a change of
//!    level and not of the same level again, whatever its idle reclaim did
//!    (partition_alloc_support.cc, MaybeNotifyMemoryPressureOnMainThread);
//!    Firefox hands out one pending notice per turn of the main thread, also
//!    apart from its idle purge (nsThread.cpp, DoMainThreadSpecificProcessing).
//!    Crane's notice may come from a host as often as the host likes, so it
//!    needs a limit in time, which is WebKit's.
//!
//! The OS's memory-pressure notification asks through the same gate: a
//! critical one is two tasks of the window's loop, the first calling
//! engine.notifyMemoryPressure, the second relieving the Browser heap and
//! then calling `Gate.release(.pressure)` (platform_events.zig). Not here
//! yet: a host that stops turning an idle loop (it gets no idle turn to ask
//! on).

const std = @import("std");
const platform = @import("platform");
const engine = @import("engine");
const process_start = @import("dom").process_start;

/// How long a loop has had nothing to run before it asks: 200 ms.
pub const idle_delay_ns: i64 = 200 * std.time.ns_per_ms;

/// How long nobody has to have asked where something in a page is before the boxes
/// of its layout go (html.platform_state.releaseLayouts; GitHub #1529): 30 seconds.
/// The next question lays the page out again, so the rest is longer than what a
/// person or an agent takes between two steps. No browser does so: each draws what
/// it laid out, and has it for as long as the page is there.
pub const layout_rest_ns: u64 = 30 * std.time.ns_per_s;

/// WebKit's s_holdOffMultiplier: no release sooner than this many times the
/// last one's duration - a twentieth of the time at most.
pub const hold_off_multiplier: i64 = 20;

/// WebKit's s_minimumHoldOffTime.
pub const min_hold_off_ns: i64 = 5 * std.time.ns_per_s;

/// How long no release starts after one that took `duration_ns`: 20 times
/// that, at least 5 seconds. What the release returned (`returned_bytes`)
/// changes nothing - WebKit's s_maximumHoldOffTime, 30 seconds after a
/// release that returned under 1 MB, is not kept (the header's rule 3).
pub fn holdOff(duration_ns: i64, returned_bytes: usize) i64 {
    _ = returned_bytes;
    return @max(@max(0, duration_ns) *| hold_off_multiplier, min_hold_off_ns);
}

/// One event loop's side of the rule: how long it has had nothing to run,
/// and whether it has worked since it last had memory released. The loop's
/// own, read and written on its thread.
pub const IdleWatch = struct {
    /// When the current idle stretch began - the first turn that found
    /// nothing to run since the loop last worked, real monotonic ns; null
    /// while there has been none.
    idle_since_ns: ?i64 = null,

    /// Whether the loop has worked since its last release. True from the
    /// start: what made the page was work.
    armed: bool = true,

    /// The loop did work this turn: the idle stretch, if any, is over.
    pub fn worked(self: *IdleWatch) void {
        self.idle_since_ns = null;
        self.armed = true;
    }

    /// A turn found nothing to run, at `now_ns`. Whether it should ask for
    /// a release: the loop has worked since its last one, and has had
    /// nothing to run for `idle_delay_ns`.
    pub fn idleTurn(self: *IdleWatch, now_ns: i64) bool {
        if (!self.armed) return false;
        const since = self.idle_since_ns orelse {
            self.idle_since_ns = now_ns;
            return false;
        };
        return now_ns - since >= idle_delay_ns;
    }

    /// The release ran: nothing more to ask for until the loop works again.
    pub fn released(self: *IdleWatch) void {
        self.armed = false;
    }
};

/// How soon an idle loop, or who looks for others, asks the process's gate again while another release runs, whose end nothing announces.
pub const running_recheck_ns: i64 = 100 * std.time.ns_per_ms;

/// Rule 1 for a thread that has no work of its own to go by. In the browser's process, whose pages are processes of their own (GitHub
/// #691), no event loop is there that finds nothing to run. What those pages say is that process's work: the messages, a client's
/// answers until it has read them, the network's. Once nobody has done any of it for `idle_delay_ns` the Profile's thread asks the gate,
/// once for each such stretch (profile_thread.zig).
pub const OthersWatch = struct {
    state: std.atomic.Value(State) = .init(.at_rest),
    /// How often they came to rest: a count that only rises.
    rests: std.atomic.Value(u64) = .init(0),
    /// The looking thread's own: when it looks again. Null: once it is woken.
    due_ns: ?i64 = null,
    /// The looking thread's own: this rest has been counted, and the gate was not open yet.
    is_counted: bool = false,

    const State = enum(u8) {
        /// Who looks sleeps until it is woken.
        at_rest,
        /// It will look again by itself, and nobody has worked since it last did.
        watched,
        /// Somebody has.
        worked,
    };

    /// Any thread: some work was done. True: who looks is to be woken, which one of them says for all that follows.
    pub fn worked(self: *OthersWatch) bool {
        if (self.state.load(.monotonic) == .worked) return false;
        return self.state.swap(.worked, .acq_rel) == .at_rest;
    }

    /// The looking thread, at `now_ns`: asks `gate` where they have rested for long enough. When to look again; null: once it is woken.
    pub fn look(self: *OthersWatch, gate: Gate, now_ns: i64) ?i64 {
        if (self.due_ns) |due| if (now_ns < due) return due;
        if (self.state.cmpxchgStrong(.worked, .watched, .acq_rel, .acquire) == null) {
            self.is_counted = false;
            self.due_ns = now_ns +| idle_delay_ns;
            return self.due_ns;
        }
        // (At rest already, and woken for something else.)
        if (self.due_ns == null) return null;
        if (!self.is_counted) _ = self.rests.fetchAdd(1, .monotonic);
        self.is_counted = true;
        if (!gate.release(.idle)) {
            const opens = gate.hold.not_before_ns.load(.acquire);
            self.due_ns = if (HoldOff.isRunning(opens)) now_ns +| running_recheck_ns else @max(opens, now_ns +| 1);
            return self.due_ns;
        }
        self.due_ns = null;
        if (self.state.cmpxchgStrong(.watched, .at_rest, .acq_rel, .acquire) == null) return null;
        // Somebody has worked meanwhile, and woke nobody.
        return self.look(gate, now_ns);
    }
};

/// The record a gate reads and writes: the time before which no release is
/// asked for, whether one runs, how many have ended. The process has one, in
/// its own record (process.start); a test makes its own.
pub const HoldOff = process_start.MemoryHoldOff;

/// The clock a gate reads and the way its releases are started: the
/// platform's (`Source.platform_source`), or a test's.
pub const Source = struct {
    context: ?*anyopaque = null,
    /// Real monotonic time, ns.
    now: *const fn (context: ?*anyopaque) i64,
    /// Start the release `hold` was just claimed for (its level is
    /// `hold.level`), off the calling thread, and return at once. True: it
    /// was started, and `ended(hold, ...)` will be called exactly once when
    /// it is over. False: it could not be started; `ended` is not called.
    start: *const fn (context: ?*anyopaque, hold: *HoldOff) bool,

    pub const platform_source: Source = .{ .now = platformNow, .start = platformStart };

    fn platformNow(_: ?*anyopaque) i64 {
        return @intCast(platform.monotonicNow().ns);
    }

    /// A thread for this one release, detached: it ends by itself, and
    /// nobody joins it (WebKit hands the same call to a background queue).
    fn platformStart(_: ?*anyopaque, hold: *HoldOff) bool {
        if (hold.is_held.load(.monotonic)) {
            runRelease(hold);
            return true;
        }
        const thread = platform.spawnThread(.{ .name = .from("crane-memory") }, runRelease, hold) catch return false;
        platform.detachThread(thread);
        return true;
    }

    /// The release itself: the allocator's call, then the hold-off - and
    /// once more when a critical notice came meanwhile (`ended`). It touches
    /// the hold-off's atomics, the platform's clock and the engine's allocator
    /// of buffers, nothing else - no loop, no realm, no Browser.
    fn runRelease(context: ?*anyopaque) callconv(.c) void {
        const hold: *HoldOff = @ptrCast(@alignCast(context.?));
        while (true) {
            const level: platform.MemoryRelease = @fromBackingInt(@intCast(hold.level.load(.acquire)));
            const start = platformNow(null);
            // What the engine keeps of its freed buffers first: a page that rests holds none of it (GitHub #2429).
            engine.releaseFreedBuffers();
            const returned = platform.releaseFreeMemory(level);
            const end = platformNow(null);
            if (!ended(hold, end, returned, end - start)) return;
        }
    }
};

/// A release started for `hold` is over: at `end_ns` (real monotonic), after
/// `duration_ns` of the allocator's work, with `returned_bytes` returned.
/// Counts it and opens the record again after the hold-off - that store
/// comes last: after it, a record that is not the process's may go. Atomics
/// only; called on the release's thread.
///
/// True: the record stays claimed, now at pressure, and the caller makes one
/// more release and calls this again - a critical notice came while an idle
/// loop's release ran (`Gate.release`).
pub fn ended(hold: *HoldOff, end_ns: i64, returned_bytes: usize, duration_ns: i64) bool {
    _ = hold.releases.fetchAdd(1, .monotonic);
    const next = end_ns +| holdOff(duration_ns, returned_bytes);
    const at_pressure = hold.not_before_ns.load(.acquire) == HoldOff.releasing_at_pressure;
    if (at_pressure) {
        // Before the record opens: whoever reads it open reads this too.
        hold.pressure_not_before_ns.store(next, .release);
        hold.not_before_ns.store(next, .release);
        return false;
    }
    if (hold.not_before_ns.cmpxchgStrong(HoldOff.releasing, next, .acq_rel, .acquire) == null) return false;
    hold.level.store(@backingInt(platform.MemoryRelease.pressure), .release);
    hold.not_before_ns.store(HoldOff.releasing_at_pressure, .release);
    return true;
}

/// The rule between releases, over one hold-off record: everything that
/// shares an allocator shares the record. A value - the record it points to
/// is what must outlive a release (the process's does; a test's waits,
/// `settle`). Any thread.
pub const Gate = struct {
    /// BORROWED: the process's (`processGate`), or a test's own.
    hold: *HoldOff,
    source: Source = .platform_source,

    /// Start a release of the allocator's free memory on a thread of its
    /// own, unless the hold-off after the last release - or a release still
    /// running - refuses. Whether one was started; it never waits for the
    /// release, whose thread writes the hold-off when it is over. When no
    /// thread could be started the gate asks again after `min_hold_off_ns`.
    ///
    /// At `.pressure` only the last release at pressure holds it off, and
    /// one that finds an idle loop's release running leaves its wish with
    /// that release's thread: true, one more is made when it ends.
    pub fn release(self: Gate, level: platform.MemoryRelease) bool {
        const now = self.source.now(self.source.context);
        const claim = switch (level) {
            .idle => HoldOff.releasing,
            .pressure => HoldOff.releasing_at_pressure,
        };
        while (true) {
            const not_before = self.hold.not_before_ns.load(.acquire);
            switch (level) {
                .idle => if (now < not_before) return false,
                .pressure => {
                    // Read after `not_before_ns`: a record a release at
                    // pressure has opened says when the next may start.
                    if (now < self.hold.pressure_not_before_ns.load(.acquire)) return false;
                    switch (not_before) {
                        HoldOff.releasing_at_pressure => return false,
                        HoldOff.releasing_again => return true,
                        HoldOff.releasing => {
                            if (self.hold.not_before_ns.cmpxchgStrong(not_before, HoldOff.releasing_again, .acq_rel, .acquire) == null) return true;
                            continue;
                        },
                        else => {},
                    }
                },
            }
            if (self.hold.not_before_ns.cmpxchgStrong(not_before, claim, .acq_rel, .acquire) == null) break;
            // Another loop claimed it: an idle one has nothing more to ask.
            if (level == .idle) return false;
        }
        self.hold.level.store(@backingInt(level), .release);
        if (!self.source.start(self.source.context, self.hold)) {
            const next = now +| min_hold_off_ns;
            if (level == .pressure) self.hold.pressure_not_before_ns.store(next, .release);
            self.hold.not_before_ns.store(next, .release);
            return false;
        }
        return true;
    }

    /// Whether an idle loop's release would start now: what goes for its
    /// sake goes then alone (EventLoop.releaseMemoryWhenIdle). Another loop
    /// may still claim the record first; what went meanwhile is part of that
    /// one's release or of the next.
    pub fn idleReleaseMayStart(self: Gate) bool {
        return self.source.now(self.source.context) >= self.hold.not_before_ns.load(.acquire);
    }

    /// How many releases started through this gate's record have ended.
    pub fn count(self: Gate) u64 {
        return self.hold.releases.load(.monotonic);
    }

    /// Whether a release is running.
    pub fn isReleasing(self: Gate) bool {
        return HoldOff.isRunning(self.hold.not_before_ns.load(.acquire));
    }

    /// Wait until no release is running: the process's end
    /// (crane.Process.deinit, after its last Browser), and a test before its
    /// own record goes out of scope. Nothing asks any more by then - the
    /// loops have ended, or have another gate.
    pub fn settle(self: Gate) void {
        while (self.isReleasing()) platform.sleepThread(100 * std.time.ns_per_us);
    }
};

/// The process's gate, over the process's record: every event loop's,
/// unless a test gives a loop its own (EventLoop.memory_gate).
pub fn processGate() Gate {
    return .{ .hold = process_start.memoryHoldOff() };
}

/// While `held`, no release of the process has a thread of its own: a process
/// that waits to be copied for a page has none that who copies it does not know
/// of, or it gives no copy (platform.copyThisProcess; GitHub #2216). As
/// engine.holdThreads for the engine's; a copy holds its own no more.
pub fn holdThreads(held: bool) void {
    process_start.memoryHoldOff().is_held.store(held, .monotonic);
}

// ============================================================================
// Tests
// ============================================================================

const testing = std.testing;

/// A clock a test moves and releases that take and return what the test
/// says. Each release ends inside the start (`hold_open` false) or when the
/// test says so (`finish`).
const Fake = struct {
    now_ns: i64 = 1_000 * std.time.ns_per_s,
    /// How long each release takes, and what it returns.
    release_takes_ns: i64 = 0,
    release_returns: usize = 0,
    /// Whether a release can be started.
    starts: bool = true,
    /// Keep a release running until `finish`.
    hold_open: bool = false,
    running: ?*HoldOff = null,
    asked: u32 = 0,
    last_level: ?platform.MemoryRelease = null,
    hold: HoldOff = .{},

    fn gate(self: *Fake) Gate {
        return .{ .hold = &self.hold, .source = .{ .context = self, .now = now, .start = start } };
    }

    fn now(context: ?*anyopaque) i64 {
        const self: *Fake = @ptrCast(@alignCast(context.?));
        return self.now_ns;
    }

    fn start(context: ?*anyopaque, hold: *HoldOff) bool {
        const self: *Fake = @ptrCast(@alignCast(context.?));
        self.asked += 1;
        const level: platform.MemoryRelease = @fromBackingInt(@intCast(hold.level.load(.acquire)));
        self.last_level = level;
        if (!self.starts) return false;
        if (self.hold_open) {
            self.running = hold;
            return true;
        }
        self.end(hold);
        return true;
    }

    fn end(self: *Fake, hold: *HoldOff) void {
        self.now_ns += self.release_takes_ns;
        while (ended(hold, self.now_ns, self.release_returns, self.release_takes_ns)) {
            self.asked += 1;
            self.last_level = @fromBackingInt(@intCast(hold.level.load(.acquire)));
            self.now_ns += self.release_takes_ns;
        }
    }

    /// End the release that was kept running.
    fn finish(self: *Fake) void {
        const hold = self.running.?;
        self.running = null;
        self.end(hold);
    }
};

test "IdleWatch: a loop asks once it has had nothing to run for 200 ms, not before" {
    const ms = std.time.ns_per_ms;
    var watch: IdleWatch = .{};
    // The stretch begins at the first turn with nothing to run - however
    // long ago the loop was made.
    try testing.expect(!watch.idleTurn(7_000 * ms));
    try testing.expect(!watch.idleTurn(7_001 * ms));
    try testing.expect(!watch.idleTurn(7_199 * ms));
    try testing.expect(watch.idleTurn(7_200 * ms));
    // Work ends the stretch; the next begins at the next idle turn.
    watch.worked();
    try testing.expect(!watch.idleTurn(7_300 * ms));
    try testing.expect(!watch.idleTurn(7_499 * ms));
    try testing.expect(watch.idleTurn(7_500 * ms));
}

test "IdleWatch: work every 150 ms keeps the loop from asking, however long it goes on" {
    const ms = std.time.ns_per_ms;
    var watch: IdleWatch = .{};
    var now: i64 = 0;
    for (0..100) |_| {
        // 149 idle turns a millisecond apart, then a turn that works.
        for (0..149) |_| {
            now += ms;
            try testing.expect(!watch.idleTurn(now));
        }
        now += ms;
        watch.worked();
    }
}

test "IdleWatch: once per idle stretch - again only after the loop has worked again" {
    const ms = std.time.ns_per_ms;
    var watch: IdleWatch = .{};
    try testing.expect(!watch.idleTurn(0));
    try testing.expect(watch.idleTurn(200 * ms));
    watch.released();
    // Idle for a minute more: nothing new was freed, nothing to ask for.
    try testing.expect(!watch.idleTurn(201 * ms));
    try testing.expect(!watch.idleTurn(60_000 * ms));
    // Work, then another idle stretch.
    watch.worked();
    try testing.expect(!watch.idleTurn(60_010 * ms));
    try testing.expect(!watch.idleTurn(60_209 * ms));
    try testing.expect(watch.idleTurn(60_210 * ms));
}

test "IdleWatch: a refused release leaves the loop asking" {
    const ms = std.time.ns_per_ms;
    var watch: IdleWatch = .{};
    try testing.expect(!watch.idleTurn(0));
    // The gate refused (another Browser's release 2 seconds ago): the loop
    // does not call `released`, and is still due on its next idle turns.
    try testing.expect(watch.idleTurn(250 * ms));
    try testing.expect(watch.idleTurn(251 * ms));
    try testing.expect(watch.idleTurn(4_000 * ms));
}

test "holdOff: 20 times the release's duration, at least 5 seconds - whatever the release returned" {
    const ms = std.time.ns_per_ms;
    const s = std.time.ns_per_s;
    const mib = 1024 * 1024;
    // 20 times its duration, from 5 s up.
    try testing.expectEqual(@as(i64, 5 * s), holdOff(8 * ms, 275 * mib));
    try testing.expectEqual(@as(i64, 5 * s), holdOff(250 * ms, mib));
    try testing.expectEqual(@as(i64, 6 * s), holdOff(300 * ms, mib));
    try testing.expectEqual(@as(i64, 40 * s), holdOff(2 * s, 1 << 30));
    // A release that returned little or nothing is held off the same way,
    // not for WebKit's 30 seconds (the user, 2026-11-16: "5 s always"). The
    // process's first release - a page's first idle stretch - is such a
    // one, and 30 seconds kept the memory a page frees after it.
    try testing.expectEqual(@as(i64, 5 * s), holdOff(0, 0));
    try testing.expectEqual(@as(i64, 5 * s), holdOff(8 * ms, mib - 1));
    try testing.expectEqual(@as(i64, 5 * s), holdOff(20 * std.time.ns_per_us, 4096));
    try testing.expectEqual(@as(i64, 8 * s), holdOff(400 * ms, 0));
    // A clock that went backwards is no negative hold-off.
    try testing.expectEqual(@as(i64, 5 * s), holdOff(-1, mib));
    try testing.expectEqual(@as(i64, 5 * s), holdOff(-1, 0));
}

test "OthersWatch: the gate is asked once those who work have rested for 200 ms, once for each such stretch, and one wake is enough for all of it" {
    const ms = std.time.ns_per_ms;
    var fake: Fake = .{};
    const gate = fake.gate();
    var watch: OthersWatch = .{};
    // Nobody has worked: there is nothing to look for.
    try testing.expectEqual(null, watch.look(gate, fake.now_ns));
    // The first word wakes who looks, and none behind it does while that one waits.
    try testing.expect(watch.worked());
    for (0..100) |_| try testing.expect(!watch.worked());
    const began = fake.now_ns;
    try testing.expectEqual(began + 200 * ms, watch.look(gate, began));
    fake.now_ns = began + 150 * ms;
    try testing.expect(!watch.worked());
    try testing.expectEqual(began + 200 * ms, watch.look(gate, fake.now_ns));
    // They have worked since: another 200 ms from here.
    fake.now_ns = began + 200 * ms;
    try testing.expectEqual(began + 400 * ms, watch.look(gate, fake.now_ns));
    try testing.expectEqual(0, fake.asked);
    fake.now_ns = began + 400 * ms;
    try testing.expectEqual(null, watch.look(gate, fake.now_ns));
    try testing.expectEqual(1, fake.asked);
    try testing.expectEqual(platform.MemoryRelease.idle, fake.last_level.?);
    try testing.expectEqual(1, watch.rests.load(.monotonic));
    // Not again before they have worked again.
    fake.now_ns += 60 * std.time.ns_per_s;
    try testing.expectEqual(null, watch.look(gate, fake.now_ns));
    try testing.expect(watch.worked());
    const again = watch.look(gate, fake.now_ns).?;
    fake.now_ns = again;
    try testing.expectEqual(null, watch.look(gate, again));
    try testing.expectEqual(2, fake.asked);
    try testing.expectEqual(2, watch.rests.load(.monotonic));
}

test "OthersWatch: held off by the last release it asks again when that is over, and while another one runs a little later" {
    const ms = std.time.ns_per_ms;
    const s = std.time.ns_per_s;
    var fake: Fake = .{};
    const gate = fake.gate();
    try testing.expect(gate.release(.idle));
    const opens = fake.now_ns + 5 * s;
    var watch: OthersWatch = .{};
    try testing.expect(watch.worked());
    fake.now_ns = watch.look(gate, fake.now_ns).?;
    try testing.expectEqual(opens, watch.look(gate, fake.now_ns));
    // (One rest, however often the gate is asked.)
    try testing.expectEqual(1, watch.rests.load(.monotonic));
    fake.now_ns = opens;
    fake.hold_open = true;
    try testing.expect(gate.release(.idle));
    try testing.expectEqual(opens + running_recheck_ns, watch.look(gate, opens));
    fake.finish();
    fake.hold_open = false;
    fake.now_ns = opens + running_recheck_ns;
    const next = watch.look(gate, fake.now_ns).?;
    try testing.expectEqual(opens + 5 * s, next);
    // They work while it waits for the gate: from there on it is another rest.
    fake.now_ns = next - 1;
    try testing.expect(!watch.worked());
    try testing.expectEqual(next, watch.look(gate, fake.now_ns));
    fake.now_ns = next;
    try testing.expectEqual(next + 200 * ms, watch.look(gate, fake.now_ns));
    fake.now_ns = next + 200 * ms;
    try testing.expectEqual(null, watch.look(gate, fake.now_ns));
    try testing.expectEqual(2, watch.rests.load(.monotonic));
    try testing.expectEqual(3, fake.asked);
}

test "Gate: the first release is started, at the level asked" {
    var fake: Fake = .{ .release_returns = 64 * 1024 * 1024 };
    const gate = fake.gate();
    try testing.expect(gate.release(.idle));
    try testing.expectEqual(@as(u32, 1), fake.asked);
    try testing.expectEqual(platform.MemoryRelease.idle, fake.last_level.?);
    try testing.expectEqual(@as(u64, 1), gate.count());
    try testing.expect(!gate.isReleasing());
}

test "Gate: after a release that returned memory the next is refused for 20 times its duration, at least 5 seconds" {
    const ms = std.time.ns_per_ms;
    var fake: Fake = .{ .release_takes_ns = 8 * ms, .release_returns = 275 * 1024 * 1024 };
    const gate = fake.gate();
    try testing.expect(gate.release(.idle));
    const end = fake.now_ns;

    // 20 x 8 ms is under the floor: 5 seconds from the release's end.
    fake.now_ns = end + 5 * std.time.ns_per_s - 1;
    try testing.expect(!gate.release(.idle));
    try testing.expectEqual(@as(u32, 1), fake.asked);
    fake.now_ns = end + 5 * std.time.ns_per_s;
    fake.release_takes_ns = 400 * ms;
    try testing.expect(gate.release(.pressure));
    try testing.expectEqual(platform.MemoryRelease.pressure, fake.last_level.?);
    const second_end = fake.now_ns;

    // 20 x 400 ms = 8 seconds from the second one's end.
    fake.now_ns = second_end + 8 * std.time.ns_per_s - 1;
    try testing.expect(!gate.release(.idle));
    fake.now_ns = second_end + 8 * std.time.ns_per_s;
    try testing.expect(gate.release(.idle));
    try testing.expectEqual(@as(u32, 3), fake.asked);
    try testing.expectEqual(@as(u64, 3), gate.count());
}

test "Gate: a release that returned under 1 MiB is held off 5 seconds, as any other" {
    var fake: Fake = .{ .release_takes_ns = 20 * std.time.ns_per_us, .release_returns = 4096 };
    const gate = fake.gate();
    try testing.expect(gate.release(.idle));
    const end = fake.now_ns;
    fake.now_ns = end + 5 * std.time.ns_per_s - 1;
    try testing.expect(!gate.release(.idle));
    // The next idle stretch 5 seconds on is let through: the memory a page
    // freed after a first release that found little is returned then, not
    // half a minute later.
    fake.now_ns = end + 5 * std.time.ns_per_s;
    fake.release_returns = 150 * 1024 * 1024;
    try testing.expect(gate.release(.idle));
    try testing.expectEqual(@as(u32, 2), fake.asked);
}

test "Gate: starting does not wait for the release - while it runs none is started, and its end sets the hold-off" {
    const ms = std.time.ns_per_ms;
    var fake: Fake = .{ .hold_open = true, .release_takes_ns = 400 * ms, .release_returns = 300 * 1024 * 1024 };
    const gate = fake.gate();
    // The release is started and the caller goes on: it has not ended, and
    // nothing is counted yet.
    try testing.expect(gate.release(.idle));
    try testing.expect(gate.isReleasing());
    try testing.expectEqual(@as(u64, 0), gate.count());
    // However long it runs, no second one is started - by this gate or by
    // another over the same record (another Browser's loop).
    fake.now_ns += 60 * std.time.ns_per_s;
    try testing.expect(!gate.release(.idle));
    try testing.expect(!fake.gate().release(.idle));
    try testing.expectEqual(@as(u32, 1), fake.asked);

    // It ends (on its own thread, in the engine): 20 x 400 ms from its end.
    fake.finish();
    const end = fake.now_ns;
    try testing.expect(!gate.isReleasing());
    try testing.expectEqual(@as(u64, 1), gate.count());
    fake.now_ns = end + 8 * std.time.ns_per_s - 1;
    try testing.expect(!gate.release(.idle));
    fake.now_ns = end + 8 * std.time.ns_per_s;
    fake.hold_open = false;
    try testing.expect(gate.release(.idle));
    try testing.expectEqual(@as(u32, 2), fake.asked);
}

test "Gate: while a process holds its threads, a release is over as who asked for it goes on, and has a thread again afterwards" {
    var hold: HoldOff = .{ .is_held = .init(true) };
    const gate: Gate = .{ .hold = &hold };
    try testing.expect(gate.release(.idle));
    try testing.expect(!gate.isReleasing());
    try testing.expectEqual(@as(u64, 1), gate.count());
    // (The next one is held off as ever.)
    try testing.expect(!gate.release(.idle));

    hold.is_held.store(false, .monotonic);
    hold.not_before_ns.store(HoldOff.open, .release);
    try testing.expect(gate.release(.idle));
    gate.settle();
    try testing.expectEqual(@as(u64, 2), gate.count());
}

test "Gate: a critical notice right after an idle release starts a release" {
    const s = std.time.ns_per_s;
    var fake: Fake = .{ .release_returns = 64 * 1024 * 1024 };
    const gate = fake.gate();
    try testing.expect(gate.release(.idle));
    // A second later a page has let go of what it held, and the OS is short.
    fake.now_ns += s;
    try testing.expect(!gate.release(.idle));
    try testing.expect(gate.release(.pressure));
    try testing.expectEqual(platform.MemoryRelease.pressure, fake.last_level.?);
    try testing.expectEqual(@as(u64, 2), gate.count());
    // The idle loops wait from that one's end as from any other's.
    fake.now_ns += 5 * s - 1;
    try testing.expect(!gate.release(.idle));
    fake.now_ns += 1;
    try testing.expect(gate.release(.idle));
}

test "Gate: a repeated critical notice is held off by the last one's release, whatever idle loops released since" {
    const ms = std.time.ns_per_ms;
    const s = std.time.ns_per_s;
    var fake: Fake = .{ .release_takes_ns = 300 * ms, .release_returns = 64 * 1024 * 1024 };
    const gate = fake.gate();
    try testing.expect(gate.release(.pressure));
    const end = fake.now_ns;
    // 20 x 300 ms, as after any release.
    for (0..100) |_| try testing.expect(!gate.release(.pressure));
    fake.now_ns = end + 6 * s - 1;
    try testing.expect(!gate.release(.pressure));
    try testing.expectEqual(@as(u32, 1), fake.asked);
    fake.now_ns = end + 6 * s;
    try testing.expect(gate.release(.idle));
    try testing.expect(gate.release(.pressure));
    try testing.expect(!gate.release(.pressure));
    try testing.expectEqual(@as(u32, 3), fake.asked);
}

test "Gate: a critical notice while an idle release runs is answered when it ends; while a release at pressure runs, it is held off" {
    const s = std.time.ns_per_s;
    var fake: Fake = .{ .hold_open = true, .release_returns = 64 * 1024 * 1024 };
    const gate = fake.gate();
    // The idle release may have passed what the notice's collection freed.
    try testing.expect(gate.release(.idle));
    try testing.expect(gate.release(.pressure));
    // However many notices come meanwhile, one release answers them.
    try testing.expect(gate.release(.pressure));
    try testing.expect(!gate.release(.idle));
    try testing.expectEqual(@as(u32, 1), fake.asked);
    fake.finish();
    try testing.expect(!gate.isReleasing());
    try testing.expectEqual(@as(u32, 2), fake.asked);
    try testing.expectEqual(platform.MemoryRelease.pressure, fake.last_level.?);
    try testing.expectEqual(@as(u64, 2), gate.count());
    try testing.expect(!gate.release(.pressure));

    fake.now_ns += 5 * s;
    try testing.expect(gate.release(.pressure));
    try testing.expect(gate.isReleasing());
    try testing.expect(!gate.release(.pressure));
    fake.finish();
    try testing.expect(!gate.isReleasing());
    try testing.expectEqual(@as(u32, 3), fake.asked);
}

test "Gate: when no thread can be started the gate asks again after 5 seconds, and nothing is counted" {
    var fake: Fake = .{ .starts = false };
    const gate = fake.gate();
    const asked_at = fake.now_ns;
    try testing.expect(!gate.release(.idle));
    try testing.expect(!gate.isReleasing());
    try testing.expectEqual(@as(u64, 0), gate.count());
    // Not on every idle turn: after the floor.
    fake.now_ns = asked_at + 5 * std.time.ns_per_s - 1;
    try testing.expect(!gate.release(.idle));
    try testing.expectEqual(@as(u32, 1), fake.asked);
    fake.now_ns = asked_at + 5 * std.time.ns_per_s;
    fake.starts = true;
    try testing.expect(gate.release(.idle));
    try testing.expectEqual(@as(u32, 2), fake.asked);
    try testing.expectEqual(@as(u64, 1), gate.count());
}

test "Gate: of several threads that find the record open at once, exactly one starts a release" {
    const Race = struct {
        level: platform.MemoryRelease,
        hold: HoldOff = .{},
        asked: std.atomic.Value(u32) = .init(0),
        go: std.atomic.Value(bool) = .init(false),

        fn now(_: ?*anyopaque) i64 {
            return 0;
        }

        fn start(context: ?*anyopaque, hold: *HoldOff) bool {
            const self: *@This() = @ptrCast(@alignCast(context.?));
            _ = self.asked.fetchAdd(1, .monotonic);
            return !ended(hold, 0, 0, 0);
        }

        fn thread(self: *@This()) void {
            while (!self.go.load(.acquire)) std.atomic.spinLoopHint();
            const gate: Gate = .{ .hold = &self.hold, .source = .{ .context = self, .now = now, .start = start } };
            _ = gate.release(self.level);
        }
    };
    for ([_]platform.MemoryRelease{ .idle, .pressure }) |level| {
        var race: Race = .{ .level = level };
        var threads: [8]std.Thread = undefined;
        for (&threads) |*t| t.* = try std.Thread.spawn(.{}, Race.thread, .{&race});
        race.go.store(true, .release);
        for (threads) |t| t.join();
        // The clock stands at 0 and the first release's hold-off ends at 5 s:
        // every thread after the first finds the record claimed or held.
        try testing.expectEqual(@as(u32, 1), race.asked.load(.monotonic));
        try testing.expectEqual(@as(u64, 1), race.hold.releases.load(.monotonic));
    }
}

test "Gate: the platform's release runs on a detached thread of its own, and settle waits for its end" {
    // The real clock, thread and allocator: whatever the allocator returns
    // here, the release ran once, off this thread, and the record is open
    // again - held off for at least 5 seconds.
    var hold: HoldOff = .{};
    const gate: Gate = .{ .hold = &hold };
    try testing.expect(gate.release(.idle));
    gate.settle();
    try testing.expectEqual(@as(u64, 1), gate.count());
    try testing.expect(!gate.isReleasing());
    try testing.expect(!gate.release(.idle));
}

test "Gate.settle - what the process's end waits with - returns only once the release in flight has ended" {
    // crane.Process.deinit calls settle on the process's gate after its last
    // Browser. Here, a record of the test's own and a release kept running
    // on a detached thread: settle returns after the thread's last write,
    // and nothing is left behind (the thread is detached; no join, no
    // allocation).
    const Slow = struct {
        hold: HoldOff = .{},
        finished: std.atomic.Value(bool) = .init(false),

        fn now(_: ?*anyopaque) i64 {
            return @intCast(platform.monotonicNow().ns);
        }

        fn start(context: ?*anyopaque, hold: *HoldOff) bool {
            _ = hold;
            const thread = platform.spawnThread(.{ .name = .from("slow-release") }, run, context) catch return false;
            platform.detachThread(thread);
            return true;
        }

        fn run(context: ?*anyopaque) callconv(.c) void {
            const self: *@This() = @ptrCast(@alignCast(context.?));
            platform.sleepThread(50 * std.time.ns_per_ms);
            self.finished.store(true, .release);
            _ = ended(&self.hold, now(null), 2 * 1024 * 1024, 50 * std.time.ns_per_ms);
        }
    };
    var slow: Slow = .{};
    const gate: Gate = .{ .hold = &slow.hold, .source = .{ .context = &slow, .now = Slow.now, .start = Slow.start } };
    try testing.expect(gate.release(.idle));
    // Started, not waited for.
    try testing.expect(gate.isReleasing() or slow.finished.load(.acquire));
    gate.settle();
    try testing.expect(slow.finished.load(.acquire));
    try testing.expect(!gate.isReleasing());
    try testing.expectEqual(@as(u64, 1), gate.count());
    // Settled twice is settled.
    gate.settle();
}

test "the process has one gate, over the process's record, on the platform's clock and threads" {
    try testing.expect(processGate().hold == processGate().hold);
    try testing.expect(processGate().hold == process_start.memoryHoldOff());
    try testing.expect(processGate().source.start == Source.platform_source.start);
}
