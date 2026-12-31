//! Every wait that an event loop is about to make while a timer is armed, held
//! against that timer (EventLoop.before_wait): for a test that says that no wait
//! sleeps past the next timer.
//!
//! The loop reads the clock, takes the time to its next timer and asks for a wait
//! of that length. This looks at it later, and a busy machine may take the
//! processor away from the thread in between: at a reading of its own a right wait
//! looks too long by as much (GitHub #2350: 19 ms, for a timer of 20 ms, "past" it).
//! So a wait is held against a reading that was made BEFORE the loop's: that of the
//! look before. At the loop's own reading the timer was no farther away than then,
//! and a wait that is longer than that is past the timer on any machine. What is
//! let through is a wait too long by less than the time between two looks; one that
//! ends at the caller's bound, or at none, is seconds longer.

const std = @import("std");
const browser_mod = @import("browser");

const Loop = @typeInfo(@FieldType(browser_mod.Browser, "event_loop")).optional.child;

pub const TimerWaits = struct {
    loop: ?Loop = null,
    /// The loop's timers' clock at the look before.
    seen_ns: i128 = 0,
    /// The waits with a timer armed, those past it, and the longest of these.
    waits: std.atomic.Value(u32) = .init(0),
    past_timer: std.atomic.Value(u32) = .init(0),
    worst_ns: std.atomic.Value(u64) = .init(0),
    /// Has the thread stand still at the first wait of 10 ms or more, before it is
    /// looked at, as a busy machine may have it.
    stands_still_ms: u32 = 0,

    /// On the loop's thread, as `uninstall`.
    pub fn install(self: *TimerWaits, browser: *browser_mod.Browser) void {
        const loop = browser.event_loop orelse return;
        const timers = loop.timer_manager orelse return;
        self.loop = loop;
        self.seen_ns = timers.nowNs();
        loop.before_wait = .{ .context = self, .run = look };
    }

    pub fn uninstall(browser: *browser_mod.Browser) void {
        if (browser.event_loop) |loop| loop.before_wait = null;
    }

    fn look(context: *anyopaque, wait_ns: u64) void {
        const self: *TimerWaits = @ptrCast(@alignCast(context));
        const timers = self.loop.?.timer_manager orelse return;
        if (self.stands_still_ms > 0 and wait_ns >= 10 * std.time.ns_per_ms) {
            std.testing.io.sleep(.fromMilliseconds(self.stands_still_ms), .awake) catch {};
            self.stands_still_ms = 0;
        }
        defer self.seen_ns = timers.nowNs();
        const due_ns = timers.nextDeadlineNs() orelse return;
        _ = self.waits.fetchAdd(1, .monotonic);
        if (wait_ns <= due_ns - self.seen_ns) return;
        _ = self.past_timer.fetchAdd(1, .monotonic);
        _ = self.worst_ns.fetchMax(wait_ns, .monotonic);
    }
};
