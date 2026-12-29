//! A Browser thread's pause: HTML's "pause" (8.1.7.3 - "While a user agent
//! has a paused task, the corresponding event loop must not run further
//! tasks, and any script in the currently running task must block") and the
//! debugger's nested message loop, with one mechanism and two policies (lane
//! cdph; the integrator's ruling 8:09 PM ET 2026-11-21, agreed with lane
//! cdpt):
//! - `.dialog`: a simple dialog (alert, confirm, prompt, beforeunload's
//!   prompt) or the print dialog waits for its answer alone; the session
//!   messages other threads post meanwhile stay queued (Chrome: a renderer
//!   blocked on a dialog runs no other page message), but for those that ask
//!   nothing of the page (`postMessageBesideDialogs`: what Chrome's browser
//!   process answers by itself), which go beside a script that runs on and on
//!   too, and beside a synchronous request (BrowserHost.besideScripts);
//! - `.debugger`: V8's inspector paused the agent (a `debugger;` statement, a
//!   breakpoint) and asked its client to run a message loop until it says
//!   quit; the loop runs the session messages posted meanwhile, in order, and
//!   nothing else - no task, timer or rendering. Blink's
//!   MainThreadDebugger::runMessageLoopOnPause -> ClientMessageLoop::Run,
//!   which takes only the inspector's interrupting tasks
//!   (third_party/blink/renderer/core/inspector/main_thread_debugger.cc,
//!   inspector_task_runner.cc; BSD-3 - reproduced, not copied).
//!
//! Session messages (browser.BrowserHost.postSessionMessage: every message of
//! a page session, from the devtools thread) are queued here AND announced to
//! the Browser's loop: not paused, the message's own turn there runs it; paused
//! in the debugger, the nested loop does. Each runs once, in posting order.
//!
//! One per Browser: a supplement of its scope. Any thread posts and wakes;
//! only the Browser's thread takes and pauses.

const std = @import("std");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;
const platform = @import("platform");
const BrowserScope = @import("browser_scope.zig").BrowserScope;
const task_sink = @import("task_sink.zig");
const CrossThreadTask = task_sink.CrossThreadTask;

pub const Policy = enum { dialog, debugger };

/// What runs after each session message a throttle's pause runs
/// (`pauseUntilDeadline`): the event loop's end of a task - its microtask
/// checkpoint - which a message gets when it runs as a task of its own
/// (BrowserHost.PostedCommand.runTurn, the loop's `after`).
pub const AfterMessage = struct {
    context: *anyopaque,
    run: *const fn (context: *anyopaque) void,
};

/// What a pause waits for: asked each time the pause wakes, on the Browser's
/// thread. It must not run script.
pub const Goal = struct {
    context: *anyopaque,
    met: *const fn (context: *anyopaque) bool,
};

pub const BrowserPause = struct {
    allocator: Allocator,
    /// Protects `messages` and `closed`; never held across a message's run.
    mutex: std.Io.Mutex = .init,
    /// Session messages not yet run, oldest first.
    messages: std.ArrayListUnmanaged(Message) = .empty,
    closed: bool = false,
    /// Bumped by every post, `notify` and close: the futex word a pause
    /// waits on.
    wake: std.atomic.Value(u32) = .init(0),
    /// How deep the Browser thread is paused now (a dialog inside a debugger
    /// pause, or the reverse): read on the Browser's thread only.
    depth: u32 = 0,
    /// The host is stopping the Browser: a CPU throttle's debt
    /// (`pauseUntilDeadline`) ends now. Any thread sets it.
    throttle_interrupted: std.atomic.Value(bool) = .init(false),
    /// Runs each message that the debugger's pause runs, for whoever has a
    /// script of such a message to interrupt (BrowserHost.runInPause). Null: it
    /// is run as it is.
    around: ?Around = null,
    /// The Browser's window agent was killed - at its memory limit (GH
    /// #418), or by its host at shutdown (GH #161) - its AgentHost's
    /// `killed`, which Browser.init points this at: a pause that runs
    /// session messages - the debugger's, a throttle's - ends after the
    /// message whose script reached the limit, and waits no more, and a
    /// dialog's pause ends unanswered. A debugger pause ends as if quit, so
    /// V8 resumes the paused script into the agent's termination and it
    /// unwinds; the Browser's loop then sees the kill. Null: no such flag.
    agent_killed: ?*const std.atomic.Value(bool) = null,
    /// The Browser's scope, for the page that is on its way out (BrowserScope.Leaving): its time stands still in a pause. Browser.init points this at
    /// it. Null: no such page.
    scope: ?*BrowserScope = null,
    /// A test build's record of the CPU throttle's pauses (`ThrottleRecord`);
    /// void in any other, where nothing names the record's type.
    throttle_record: if (builtin.is_test) ?*ThrottleRecord else void = if (builtin.is_test) null else {},

    pub const Around = struct {
        context: *anyopaque,
        run: *const fn (context: *anyopaque, message: CrossThreadTask) void,
    };

    pub fn init(allocator: Allocator) BrowserPause {
        return .{ .allocator = allocator };
    }

    /// The scope's end: what was never run is dropped.
    pub fn deinit(self: *BrowserPause) void {
        self.close();
        self.messages.deinit(self.allocator);
    }

    /// Queue a session message. False - its `drop` already ran - once the
    /// Browser has ended.
    pub fn postMessage(self: *BrowserPause, task: CrossThreadTask) bool {
        return self.queue(.{ .task = task });
    }

    /// `postMessage` for one that a dialog does not hold up: it runs no
    /// script and changes nothing of the page. While a dialog is open it goes
    /// before the messages that wait, once `ready(task.data)`, asked on the
    /// Browser's thread: a session's command does not go before the attach of
    /// the session, which waits. `ready` takes no lock and posts nothing.
    pub fn postMessageBesideDialogs(self: *BrowserPause, task: CrossThreadTask, ready: Ready) bool {
        return self.queue(.{ .task = task, .beside_dialogs = ready });
    }

    pub const Ready = *const fn (data: ?*anyopaque) bool;

    /// `Ready` of a message that needs nothing.
    pub fn always(_: ?*anyopaque) bool {
        return true;
    }

    const Message = struct {
        task: CrossThreadTask,
        /// Null: it waits for the dialog.
        beside_dialogs: ?Ready = null,

        fn goesBeside(self: Message) bool {
            const ready = self.beside_dialogs orelse return false;
            return ready(self.task.data);
        }
    };

    fn queue(self: *BrowserPause, message: Message) bool {
        const task = message.task;
        std.Io.Threaded.mutexLockUncancelable(&self.mutex);
        const accepted = if (self.closed) false else if (self.messages.append(self.allocator, message)) true else |_| false;
        std.Io.Threaded.mutexUnlock(&self.mutex);
        if (!accepted) {
            task.drop(task.data);
            return false;
        }
        self.notify();
        return true;
    }

    /// The Browser's thread: the oldest session message, taken off the queue.
    pub fn takeMessage(self: *BrowserPause) ?CrossThreadTask {
        std.Io.Threaded.mutexLockUncancelable(&self.mutex);
        defer std.Io.Threaded.mutexUnlock(&self.mutex);
        if (self.messages.items.len == 0) return null;
        return self.messages.orderedRemove(0).task;
    }

    /// `takeMessage` as long as the message whose task has `data` is in the queue: none that came after it.
    pub fn takeMessageUpTo(self: *BrowserPause, data: *const anyopaque) ?CrossThreadTask {
        std.Io.Threaded.mutexLockUncancelable(&self.mutex);
        defer std.Io.Threaded.mutexUnlock(&self.mutex);
        for (self.messages.items) |message| if (message.task.data == data) return self.messages.orderedRemove(0).task;
        return null;
    }

    /// The Browser's thread: the oldest one that a dialog does not hold up.
    pub fn takeMessageBesideDialogs(self: *BrowserPause) ?CrossThreadTask {
        std.Io.Threaded.mutexLockUncancelable(&self.mutex);
        defer std.Io.Threaded.mutexUnlock(&self.mutex);
        for (self.messages.items, 0..) |message, i| if (message.goesBeside()) return self.messages.orderedRemove(i).task;
        return null;
    }

    /// The Browser's thread: whether there is one of those.
    pub fn hasMessageBesideDialogs(self: *BrowserPause) bool {
        std.Io.Threaded.mutexLockUncancelable(&self.mutex);
        defer std.Io.Threaded.mutexUnlock(&self.mutex);
        for (self.messages.items) |message| if (message.goesBeside()) return true;
        return false;
    }

    /// Wake a pause so it asks its goal again (an answer came, quit was
    /// asked). Any thread.
    pub fn notify(self: *BrowserPause) void {
        _ = self.wake.fetchAdd(1, .release);
        futexIo().futexWake(u32, &self.wake.raw, std.math.maxInt(u32));
    }

    /// Whether the Browser's thread is paused now (its own question).
    pub fn isPaused(self: *const BrowserPause) bool {
        return self.depth > 0;
    }

    /// Whether the Browser's agent was killed (`agent_killed`).
    fn agentKilled(self: *const BrowserPause) bool {
        const flag = self.agent_killed orelse return false;
        return flag.load(.acquire);
    }

    /// The Browser's thread: block until `goal` is met. `.debugger` runs each
    /// session message posted meanwhile, in order, as it comes; `.dialog`
    /// leaves them queued, but for those that go beside dialogs. Nothing else
    /// of the thread runs.
    pub fn pauseUntil(self: *BrowserPause, goal: Goal, policy: Policy) void {
        self.depth += 1;
        defer self.depth -= 1;
        // What a user takes to answer, or a client that steps through a script, is not of the time that a page has to go, and what runs meanwhile does
        // not run for that.
        const paused_ms = platform.monotonicMillis();
        const leaving = if (self.scope) |scope| scope.leaving else null;
        if (self.scope) |scope| scope.leaving = .{};
        defer if (self.scope) |scope| {
            scope.leaving = leaving.?;
            scope.leaving.since_ms += platform.monotonicMillis() - paused_ms;
            // No answer that was found meanwhile holds.
            if (scope.leaving.out_of_time) scope.activityChanged();
        };
        while (true) {
            // Read the word before asking: a wake that lands after the
            // question has bumped it, and the wait returns at once.
            const seen = self.wake.load(.acquire);
            if (goal.met(goal.context)) return;
            if (policy == .dialog) {
                if (self.takeMessageBesideDialogs()) |message| {
                    message.run(message.data);
                    continue;
                }
            } else {
                if (self.takeMessage()) |message| {
                    // No microtask checkpoint after it, unlike a throttle's
                    // pause (`pauseUntilDeadline`): this loop runs inside
                    // the paused script - V8's runMessageLoopOnPause, at a
                    // `debugger;` statement or a breakpoint - so the
                    // JavaScript execution context stack is not empty, and
                    // HTML "clean up after running script" step 3 performs
                    // none. The paused script's own clean up, when it ends,
                    // performs the one that finishes what these messages
                    // started (and Long Animation Frames' script entry
                    // points with it).
                    if (self.around) |around| around.run(around.context, message) else message.run(message.data);
                    if (self.agentKilled()) return;
                    continue;
                }
            }
            // The agent was killed - a message's script reached its memory
            // limit: the pause ends rather than waits (`agent_killed`).
            if (self.agentKilled()) return;
            if (self.isClosed()) return;
            futexIo().futexWaitTimeout(u32, &self.wake.raw, seen, .none) catch {};
        }
    }

    /// The Browser's thread: pay a CPU throttle's debt - wait until
    /// `deadline_ns` on the monotonic clock, running each session message
    /// posted meanwhile, in order, and nothing else, as `.debugger` does. It
    /// ends early when the host stops the Browser (`interruptThrottle`) or the
    /// pause closes. Chrome's ThreadCPUThrottler suspends the renderer's main
    /// thread in slices, and V8 still serves the inspector's interrupting
    /// tasks while a throttled task runs
    /// (third_party/blink/renderer/platform/scheduler/common/thread_cpu_throttler.cc,
    /// core/inspector/inspector_task_runner.cc; BSD-3, reproduced, not
    /// copied). What a host posts as an ordinary task - a browser-target
    /// CDP command through BrowserHost.call - waits for the debt's end,
    /// where Chrome's browser process would answer it at once.
    ///
    /// The debt is paid between tasks, with no script on the stack, so each
    /// message is a task of the loop's here as it is when it runs on its own:
    /// `after_message` - the loop's end of a task, its microtask checkpoint
    /// (HTML 8.1.7.3 step 4.3) - follows it. Without it, a Runtime.evaluate
    /// that dispatched an event left its listener's Long Animation Frames
    /// script entry point unfinished, "script" on the frame's style and
    /// layout stack, and the throttled task's end ended a 50 ms frame with it
    /// there (queue 269: "queue a long animation frame entry" step 1 panicked;
    /// tests/devtools/loafcrash_throttle_pause_test.zig).
    pub fn pauseUntilDeadline(self: *BrowserPause, deadline_ns: u64, after_message: AfterMessage) void {
        self.depth += 1;
        defer self.depth -= 1;
        while (true) {
            const seen = self.wake.load(.acquire);
            if (self.throttle_interrupted.load(.acquire)) {
                if (comptime builtin.is_test) self.noteThrottle(.interrupted);
                return;
            }
            const now = platform.monotonicNow().ns;
            if (now >= deadline_ns) {
                if (comptime builtin.is_test) self.noteThrottle(.deadline);
                return;
            }
            if (self.takeMessage()) |message| {
                message.run(message.data);
                if (self.agentKilled()) {
                    if (comptime builtin.is_test) self.noteThrottle(.killed_by_message);
                    return;
                }
                after_message.run(after_message.context);
                continue;
            }
            // The agent was killed: the debt ends with it (`agent_killed`).
            if (self.agentKilled()) {
                if (comptime builtin.is_test) self.noteThrottle(.killed);
                return;
            }
            if (self.isClosed()) {
                if (comptime builtin.is_test) self.noteThrottle(.closed);
                return;
            }
            const left_ms: i64 = @intCast(@max((deadline_ns - now) / std.time.ns_per_ms, 1));
            if (comptime builtin.is_test) self.noteThrottle(.wait);
            futexIo().futexWaitTimeout(u32, &self.wake.raw, seen, .{ .duration = .{ .raw = .fromMilliseconds(left_ms), .clock = .awake } }) catch {};
        }
    }

    /// A test build's note in `throttle_record`, on the Browser's thread.
    /// Called only under `comptime builtin.is_test`, so no other build
    /// analyzes it or names the record's type.
    fn noteThrottle(self: *BrowserPause, what: ThrottleRecord.What) void {
        const record = self.throttle_record orelse return;
        _ = record.counts[@backingInt(what)].fetchAdd(1, .release);
    }

    /// The host stops the Browser: a debt being paid ends at once. Any
    /// thread.
    pub fn interruptThrottle(self: *BrowserPause) void {
        self.throttle_interrupted.store(true, .release);
        self.notify();
    }

    pub fn isClosed(self: *BrowserPause) bool {
        std.Io.Threaded.mutexLockUncancelable(&self.mutex);
        defer std.Io.Threaded.mutexUnlock(&self.mutex);
        return self.closed;
    }

    /// The Browser ends: posts fail from now on, and every queued message
    /// is dropped (outside the lock).
    pub fn close(self: *BrowserPause) void {
        std.Io.Threaded.mutexLockUncancelable(&self.mutex);
        self.closed = true;
        var queued = self.messages;
        self.messages = .empty;
        std.Io.Threaded.mutexUnlock(&self.mutex);
        for (queued.items) |message| message.task.drop(message.task.data);
        queued.deinit(self.allocator);
        self.notify();
    }

    /// A test build's record of the CPU throttle's pauses (`BrowserPause.
    /// pauseUntilDeadline`): how many began to wait, and how each ended - at its
    /// debt's deadline, or by an event (the host's stop, the agent's kill, the
    /// close). Its subject is that a pause ends BY THE KILL when a session message
    /// it runs reaches the agent's memory limit, and a test pins that by these
    /// counts, not by a time: what comes before the kill - the heap filling up to
    /// the limit - is the Browser thread's own work, which a loaded host stretched
    /// past the time bound the test had (GH #454; tests/devtools/
    /// oom418_target_crashed_test.zig). The test owns the record, so it outlives
    /// the Browser whose crash ends the pause, and points the pause at it on the
    /// Browser's thread (BrowserHost.call); the counts are atomics because the
    /// test reads them on its own. Named only in the field's test-build type and
    /// in a function called only under `comptime builtin.is_test`, so a release
    /// build never analyzes it and its loaded bytes stay the same (docs/lessons/
    /// testing-a-test-only-type-in-a-release-build-renumbers-zigs-generic-names.md).
    pub const ThrottleRecord = struct {
        pub const What = enum {
            /// About to wait: no message queued, the agent alive, the deadline
            /// ahead.
            wait,
            /// Ended at its deadline: the debt paid.
            deadline,
            /// Ended by the host's stop (`interruptThrottle`).
            interrupted,
            /// Ended right after a session message it ran killed the agent.
            killed_by_message,
            /// Ended on finding the agent killed when no message of its own had
            /// just killed it (a kill that came before the pause, or outside it).
            killed,
            /// Ended by the pause's close.
            closed,
        };

        counts: [@typeInfo(What).@"enum".field_names.len]std.atomic.Value(u32) = @splat(.init(0)),

        /// How many times `what` happened, read on any thread.
        pub fn count(self: *const ThrottleRecord, what: What) u32 {
            return self.counts[@backingInt(what)].load(.acquire);
        }
    };
};

fn futexIo() std.Io {
    return std.Io.Threaded.global_single_threaded.io();
}

test "a throttle's debt runs the session messages posted meanwhile, each followed by the loop's end of a task, ends at its deadline, and ends at once when interrupted" {
    const testing = std.testing;
    var pause = BrowserPause.init(testing.allocator);
    defer pause.deinit();
    const Ran = struct {
        log: [4]u8 = undefined,
        len: usize = 0,
        fn record(self: *@This(), tag: u8) void {
            if (self.len < self.log.len) self.log[self.len] = tag;
            self.len += 1;
        }
        fn run(data: ?*anyopaque) void {
            const self: *@This() = @ptrCast(@alignCast(data.?));
            self.record('m');
        }
        fn drop(data: ?*anyopaque) void {
            _ = data;
        }
        fn after(context: *anyopaque) void {
            const self: *@This() = @ptrCast(@alignCast(context));
            self.record('a');
        }
    };
    var ran: Ran = .{};
    var record: BrowserPause.ThrottleRecord = .{};
    pause.throttle_record = &record;
    try testing.expect(pause.postMessage(.{ .run = Ran.run, .drop = Ran.drop, .data = &ran, .source = .internal }));
    try testing.expect(pause.postMessage(.{ .run = Ran.run, .drop = Ran.drop, .data = &ran, .source = .internal }));
    const after: AfterMessage = .{ .context = &ran, .run = Ran.after };
    pause.pauseUntilDeadline(platform.monotonicNow().ns + 30 * std.time.ns_per_ms, after);
    // Each message, then its end of a task; then the pause ended at its
    // deadline. The pause's record, not a time: a test checks no elapsed
    // time, which only measures its host (GH #454; [ruling tests-1]).
    try testing.expectEqualStrings("mama", ran.log[0..ran.len]);
    try testing.expectEqual(1, record.count(.deadline));
    // Interrupted: it ends before it waits.
    pause.interruptThrottle();
    const waits = record.count(.wait);
    pause.pauseUntilDeadline(platform.monotonicNow().ns + 10 * std.time.ns_per_s, after);
    try testing.expectEqual(1, record.count(.interrupted));
    try testing.expectEqual(waits, record.count(.wait));
    try testing.expectEqual(1, record.count(.deadline));
}

test "a session message posted while a throttle's pause waits wakes it, and one whose script kills the agent ends the pause by the kill, not at its deadline (GH #454)" {
    const testing = std.testing;
    var pause = BrowserPause.init(testing.allocator);
    defer pause.deinit();
    var killed: std.atomic.Value(bool) = .init(false);
    pause.agent_killed = &killed;
    var record: BrowserPause.ThrottleRecord = .{};
    pause.throttle_record = &record;
    const Poster = struct {
        pause: *BrowserPause,
        record: *const BrowserPause.ThrottleRecord,
        killed: *std.atomic.Value(bool),
        /// The loop's end of a task: never after a message that killed the
        /// agent (the pause returns first).
        afters: u32 = 0,
        /// The message: its script reaches the memory limit, and the engine's
        /// hook marks the agent killed (AgentHost.noteMemoryLimitExceeded).
        fn kill(data: ?*anyopaque) void {
            const flag: *std.atomic.Value(bool) = @ptrCast(@alignCast(data.?));
            flag.store(true, .release);
        }
        fn drop(data: ?*anyopaque) void {
            _ = data;
        }
        fn after(context: *anyopaque) void {
            const self: *@This() = @ptrCast(@alignCast(context));
            self.afters += 1;
        }
        /// Posts once the pause has begun to wait, so the post must wake it;
        /// gives up, posting nothing, if the pause ends first (the asserts
        /// below then say how it ended).
        fn post(self: *@This()) void {
            while (self.record.count(.wait) == 0) {
                if (self.ended()) return;
                platform.sleepThread(std.time.ns_per_ms);
            }
            _ = self.pause.postMessage(.{ .run = kill, .drop = drop, .data = self.killed, .source = .internal });
        }
        fn ended(self: *const @This()) bool {
            inline for (.{ .deadline, .interrupted, .killed_by_message, .killed, .closed }) |how| {
                if (self.record.count(how) > 0) return true;
            }
            return false;
        }
    };
    var poster: Poster = .{ .pause = &pause, .record = &record, .killed = &killed };
    const thread = try std.Thread.spawn(.{}, Poster.post, .{&poster});
    // A debt of 10 s, as a 30 ms task at rate 1000 owes once capped
    // (EventLoop.max_throttle_debt_ns).
    pause.pauseUntilDeadline(platform.monotonicNow().ns + 10 * std.time.ns_per_s, .{ .context = &poster, .run = Poster.after });
    thread.join();
    try testing.expect(record.count(.wait) >= 1);
    try testing.expectEqual(1, record.count(.killed_by_message));
    try testing.expectEqual(0, record.count(.deadline));
    try testing.expectEqual(0, poster.afters);
}

test "a dialog pause leaves session messages queued; a debugger pause runs them in order until its goal" {
    const testing = std.testing;
    var pause = BrowserPause.init(testing.allocator);
    defer pause.deinit();
    const Log = struct {
        const Self = @This();
        ran: std.ArrayListUnmanaged(u8) = .empty,
        quit_after: u8 = 0,
        fn run(data: ?*anyopaque) void {
            const entry: *Entry = @ptrCast(@alignCast(data.?));
            entry.log.ran.append(testing.allocator, entry.tag) catch {};
        }
        fn drop(data: ?*anyopaque) void {
            _ = data;
        }
        fn ready(data: ?*anyopaque) bool {
            const entry: *Entry = @ptrCast(@alignCast(data.?));
            return entry.ready;
        }
        fn quit(context: *anyopaque) bool {
            const self: *@This() = @ptrCast(@alignCast(context));
            return self.ran.items.len >= self.quit_after;
        }
        fn answered(context: *anyopaque) bool {
            const flag: *bool = @ptrCast(@alignCast(context));
            return flag.*;
        }
        // Inside Entry, @This() is Entry: the log is the enclosing Log.
        const Entry = struct { log: *Self, tag: u8, ready: bool = true };
    };
    var log: Log = .{ .quit_after = 2 };
    defer log.ran.deinit(testing.allocator);
    var a: Log.Entry = .{ .log = &log, .tag = 'a' };
    var b: Log.Entry = .{ .log = &log, .tag = 'b' };
    try testing.expect(pause.postMessage(.{ .run = Log.run, .drop = Log.drop, .data = &a, .source = .internal }));
    try testing.expect(pause.postMessage(.{ .run = Log.run, .drop = Log.drop, .data = &b, .source = .internal }));
    // A dialog already answered returns at once and runs nothing.
    var answered = true;
    pause.pauseUntil(.{ .context = &answered, .met = Log.answered }, .dialog);
    try testing.expectEqualStrings("", log.ran.items);
    // The debugger's loop runs both, in order, then its goal is met.
    pause.pauseUntil(.{ .context = &log, .met = Log.quit }, .debugger);
    try testing.expectEqualStrings("ab", log.ran.items);
    try testing.expect(!pause.isPaused());
    // A dialog's runs what asks nothing of the page, and leaves the rest where it is.
    var c: Log.Entry = .{ .log = &log, .tag = 'c' };
    try testing.expect(pause.postMessage(.{ .run = Log.run, .drop = Log.drop, .data = &a, .source = .internal }));
    try testing.expect(pause.postMessageBesideDialogs(.{ .run = Log.run, .drop = Log.drop, .data = &c, .source = .internal }, Log.ready));
    log.quit_after = 3;
    pause.pauseUntil(.{ .context = &log, .met = Log.quit }, .dialog);
    try testing.expectEqualStrings("abc", log.ran.items);
    log.quit_after = 4;
    pause.pauseUntil(.{ .context = &log, .met = Log.quit }, .debugger);
    try testing.expectEqualStrings("abca", log.ran.items);
    // One that is not ready waits in its place, for what it needs is before it.
    c.ready = false;
    try testing.expect(pause.postMessage(.{ .run = Log.run, .drop = Log.drop, .data = &a, .source = .internal }));
    try testing.expect(pause.postMessageBesideDialogs(.{ .run = Log.run, .drop = Log.drop, .data = &c, .source = .internal }, Log.ready));
    try testing.expect(!pause.hasMessageBesideDialogs());
    try testing.expectEqual(null, pause.takeMessageBesideDialogs());
    log.quit_after = 6;
    pause.pauseUntil(.{ .context = &log, .met = Log.quit }, .debugger);
    try testing.expectEqualStrings("abcaac", log.ran.items);
}

test "the time that a page has to go stands still in a pause, and what runs meanwhile does not run for that (GitHub #2191)" {
    const testing = std.testing;
    var scope = BrowserScope.init(testing.allocator);
    defer scope.deinit();
    var pause = BrowserPause.init(testing.allocator);
    defer pause.deinit();
    pause.scope = &scope;
    const Asked = struct {
        scope: *const BrowserScope,
        meanwhile: BrowserScope.Leaving = undefined,
        /// It is met at the first look, two milliseconds after the pause began.
        fn met(context: *anyopaque) bool {
            const self: *@This() = @ptrCast(@alignCast(context));
            self.meanwhile = self.scope.leaving;
            platform.sleepThread(2 * std.time.ns_per_ms);
            return true;
        }
    };
    const before: BrowserScope.Leaving = .{ .step = .asked, .tab = 7, .since_ms = 1000 };
    scope.leaving = before;
    const epoch = scope.activityEpoch();
    var asked: Asked = .{ .scope = &scope };
    pause.pauseUntil(.{ .context = &asked, .met = Asked.met }, .dialog);
    try testing.expectEqual(.no, asked.meanwhile.step);
    try testing.expectEqual(.asked, scope.leaving.step);
    try testing.expectEqual(7, scope.leaving.tab);
    try testing.expect(scope.leaving.since_ms > before.since_ms);
    try testing.expectEqual(epoch, scope.activityEpoch());
    // Its time was over: callbacks that ran in the pause are refused again.
    scope.leaving.out_of_time = true;
    pause.pauseUntil(.{ .context = &asked, .met = Asked.met }, .debugger);
    try testing.expect(!asked.meanwhile.out_of_time and scope.leaving.out_of_time);
    try testing.expect(scope.activityEpoch() != epoch);
}
