//! A Browser on a thread of its own, driven from other threads: the host
//! API's thread-safe surface (the instances design, 4.8 and 5.1; roadmap
//! `instances`, item "Host API"; lane cdph).
//!
//! A `Browser` is single-threaded: everything of it runs on the thread that
//! made it. `BrowserHost.start` spawns that thread (platform.spawnThread),
//! makes the Browser there and runs its event loop for its whole life - HTML
//! "spin the event loop" with nothing to stop it but the host's `stop` - so
//! timers fire, fetches complete, workers post and navigations proceed with
//! no caller turning the loop. A host on any other thread reaches the
//! Browser through COMMANDS: each is a task posted to the loop's cross-thread
//! inbox (its TaskSink) and run on the Browser's thread between tasks, like
//! any task - `post` without waiting, `call` blocking the caller until the
//! command has run. That is the shape of Chrome's browser process posting to
//! a renderer's main thread, and of every other cross-thread path in Crane
//! (a worker's messages, a port's).
//!
//! Who uses it: CDP (src/devtools: a browser context per BrowserHost, its
//! sessions' commands posted here), the WebDriver server (one per session),
//! and embedders through the C ABI (capi.zig, include/crane.h).
//!
//! The rules a command keeps: it runs as a task, so it never spins the loop
//! (a navigation it starts proceeds as tasks after it; Browser's tab API
//! returns at once); it runs no script outside the engine's own entry points;
//! and it never calls `call` on its own host (error.WrongThread - the thread
//! would wait for itself).

const std = @import("std");
const worker_inspection = @import("html").worker_inspection;
const builtin = @import("builtin");
const invariant = @import("invariant");
const runtime = @import("runtime");
const engine = @import("engine");
const platform = @import("platform");
const browser_mod = @import("Browser.zig");
const Browser = browser_mod.Browser;
const BlockingWait = @import("fetch").internal.BlockingWait;
const BesideScripts = @import("beside_scripts.zig").BesideScripts;
const EngineTrace = @import("engine_trace.zig").EngineTrace;
const BrowserConfig = browser_mod.BrowserConfig;
const Signal = runtime.task_sink.Signal;

const log = std.log.scoped(.browser_host);

/// The Browser's thread's stack: as a worker's (html.worker_thread), V8's
/// stack limit about 1 MiB below where the isolate is entered.
pub const stack_size = 16 * 1024 * 1024;

pub const BrowserHost = struct {
    /// Thread-safe: commands are allocated on the posting thread and freed on
    /// the Browser's (or wherever a dropped one is dropped). The Browser
    /// itself allocates from it on its thread.
    allocator: std.mem.Allocator,
    config: BrowserConfig,
    thread: ?platform.Thread = null,
    /// The Browser's thread, once it runs.
    browser_thread: std.atomic.Value(u64) = .init(0),
    /// The Browser: written on its thread before `started` is set, then read
    /// only there (and by `browser()` for a caller on that thread).
    browser_ptr: ?*Browser = null,
    /// The loop's inbox, held for the host's life: a post after the
    /// Browser's end finds it closed, never freed.
    sink: ?*runtime.TaskSink = null,
    /// The Browser's scope and its pause (runtime.BrowserPause), set before
    /// `started`: what other threads reach of the Browser without its thread
    /// - a paused thread's session messages, an open dialog's answer. Read
    /// by other threads only under `end_lock`, and cleared under it on the
    /// Browser's thread before the Browser - and they with it - ends: a
    /// Browser that crashed ends on its own thread while other threads may
    /// still post to it (GH #418), not only after `stop`.
    scope: ?*runtime.BrowserScope = null,
    pause: ?*runtime.BrowserPause = null,
    /// Guards other threads' use of `scope` and `pause` against the
    /// Browser's end. A leaf, but for the pause's own lock taken under it.
    end_lock: std.Io.Mutex = .init,
    start_error: ?anyerror = null,
    started: Signal = .{},
    /// Set as the Browser's thread's last act, its Browser ended (`waitEnded`).
    ended: Signal = .{},
    /// Whose the Browser is once the host's loop is to end: its thread's, which came out of the loop, or
    /// the thread's that waits for that (`leaveBehindIfStuck`).
    out_of_loop: Signal = .{},
    end_of: std.atomic.Value(EndOf) = .init(.undecided),
    /// The `call`ed command that the Browser's thread is in: exactly one of that thread, once it is done with
    /// the command, and of the one that leaves it behind (`answerCallsUnderWay`) takes it from here and
    /// answers its caller. Set on the Browser's thread only.
    called: std.atomic.Value(?*CalledCommand) = .init(null),
    /// When its pages were first asked to end (`endPages`), in the monotonic clock's nanoseconds; 0, never.
    pages_asked_ns: std.atomic.Value(u64) = .init(0),
    /// Set by the stop command, on the Browser's thread: the loop stops
    /// after the turn that ran it.
    stop_requested: bool = false,
    /// The process ends behind the Browser (`endsWithProcess`).
    leaves: std.atomic.Value(bool) = .init(false),
    /// What is done then, set before `leaves` is (`leavesAnd`).
    last: ?Last = null,
    /// The Browser crashed (Browser.crashed; GH #418): its thread told the
    /// listeners and ended it, and every command since is dropped
    /// (error.BrowserGone). Written once on the Browser's thread before its
    /// end; any thread reads it (`crashReason`). 0: it has not.
    crash: std.atomic.Value(u8) = .init(0),
    /// The readiness waits of `navigate` and `reload` callers, checked
    /// between the loop's turns (the spin's goal). Browser-thread only.
    readiness_waits: std.ArrayListUnmanaged(*ReadinessWait) = .empty,
    /// Called between the loop's turns too, by one that tells another process what a turn has
    /// changed (GitHub #691). Browser-thread only: a posted command sets it.
    turn_hook: ?TurnHook = null,
    /// The `evaluate` calls whose evaluation runs or awaits now. Browser-
    /// thread only.
    evaluations: std.ArrayListUnmanaged(*EvaluationWaiter) = .empty,
    /// How another thread stops a tab's script that will not return (GH
    /// #130). Any thread, under its lock.
    script_abort: ScriptAbort = .{},
    /// What the clients of the Browser's agent ask beside its scripts and at its breakpoints. Set as the host is made.
    beside: BesideScripts = undefined,
    /// What the engine says in a trace that a client records. The Browser's thread.
    engine_trace: EngineTrace = .{},
    /// A test's give-up for this host's calls (GH #616), test builds only:
    /// null, each call's `timeout_ms` is real time, as in every build. Set
    /// before the calls, by the test that made the host.
    test_give_up: if (builtin.is_test) ?TestGiveUp else void = if (builtin.is_test) null else {},
    /// Why the last call that gave up did (test builds only).
    test_gave_up: if (builtin.is_test) std.atomic.Value(TestGaveUp) else void = if (builtin.is_test) .init(.no) else {},
    /// Which call gave up last (`call`'s and the host API's names:
    /// "createTab", "navigate", ...), test builds only (GH #683); null, none.
    test_gave_up_call: if (builtin.is_test) std.atomic.Value(?[*:0]const u8) else void = if (builtin.is_test) .init(null) else {},

    /// What the Browser's thread is doing, read from outside it
    /// (`TestGiveUp.read`): its CPU time so far, in nanoseconds, and
    /// whether it runs or is ready to.
    pub const TestThreadState = struct { cpu_ns: u64, runnable: bool };

    /// A test's give-up on a Browser that STOPPED, not one that is slow (GH
    /// #616): a call fails once the Browser's thread has been neither
    /// runnable nor using CPU for `quiet_ms`, or once `limit_ms` have passed
    /// in all.
    pub const TestGiveUp = struct {
        /// The state of thread `tid` (std.Thread.getCurrentId on it), or
        /// null where it cannot be read.
        read: *const fn (tid: u64) ?TestThreadState,
        quiet_ms: u64,
        limit_ms: u64,
        /// Told of each call that gave up, and of each answered after more
        /// than `quiet_ms` (a starvation census reads them; null: none).
        note: ?*const fn (TestGiveUpNote) void = null,
    };

    /// What `TestGiveUp.note` hears.
    pub const TestGiveUpNote = struct {
        outcome: enum { answered_late, stopped, limit },
        waited_ms: u64,
        /// The longest stretch in which the thread was neither runnable nor
        /// using CPU.
        longest_quiet_ms: u64,
        /// The thread's last reading.
        state: ?TestThreadState,
    };

    pub const TestGaveUp = enum(u8) { no, stopped, limit };

    /// Whether a build's `call` shares its command with its runner (GH
    /// #683): only a test build's, so a test's give-up may abandon a command
    /// still queued. A production build's command stays on its caller's
    /// stack, shared with nothing.
    pub fn callSharesCommand(comptime is_test_build: bool) bool {
        return is_test_build;
    }

    /// A test's watch on the Browser's thread over one wait (GH #616,
    /// #631), test builds only: whether the thread has STOPPED - over the
    /// last `give_up.quiet_ms` of the time it judged, the thread used at
    /// most `quiet_cpu_share` of it in CPU, was seen runnable in at most
    /// `quiet_runnable_share` of its looks, and the caller saw no sign of
    /// work of its own (a page's count that grew) - or has passed
    /// `give_up.limit_ms` in all. A host call's give-up (`waitWhileWorking`)
    /// and a test's own wait on a page's progress share it, so both tell a
    /// Browser that stopped from one a starved host makes slow the same way.
    pub const TestWorkWatch = struct {
        give_up: TestGiveUp,
        tid: u64,
        /// platform.monotonicNow() ns: when the watch began, when it last
        /// looked.
        began: u64,
        looked_at: u64,
        /// The thread's last reading.
        last: ?TestThreadState = null,
        /// The trailing window: `window_buckets` full buckets of
        /// `quiet_ms / window_buckets` of judged time each, and the one
        /// filling (`filling`); the oldest is emptied as a new one begins.
        buckets: [window_buckets + 1]Bucket = @splat(.{}),
        filling: u8 = 0,
        /// For the census's notes: when a look last found the thread
        /// working on its own (runnable, a working share of CPU since the
        /// look before, or progress), and the longest stretch between two
        /// such looks.
        working_at: u64,
        longest_quiet_ns: u64 = 0,

        const Bucket = struct { judged_ns: u64 = 0, cpu_ns: u64 = 0, looks: u32 = 0, runnable_looks: u32 = 0 };

        /// How many parts the window is kept in: 10, each a tenth of the
        /// quiet limit (3 s of the busy-page tests' 30 s), so the window
        /// slides by a tenth and the record is 11 small sums, never a look
        /// each. The window replaced an UNBROKEN quiet stretch: at
        /// background QoS beside busy loops an idle Browser's quiet stretch
        /// broke every 13-20 s (lane flk625's census: the busy-page tests'
        /// wait on an idle page ran to its 180 s whole limit in 4 runs of
        /// 4, its longest quiet stretches 13.2, 13.9, 18.3 and 19.5 s), on a
        /// look that found its loop's rare turn runnable while it waited
        /// for a core. Over a window such a look is a small share (GH #631).
        pub const window_buckets: u8 = 10;

        /// The CPU share of the window at or under which the thread is not
        /// working: 1 in 100. An idle Browser's loop still turns a few
        /// times a second (tabclose1_idle_loop_test: "a handful of loop
        /// turns a second", each waking for its timers and its inbox), and
        /// each turn costs microseconds: well under 1%. Counted as work,
        /// any movement of the CPU time kept an idle Browser from ever
        /// reading stopped - the busy-page tests' wait on an idle page ran
        /// to its 180 s whole limit, not its 30 s quiet one, once in 15 runs
        /// on Linux (CPU time in 10 ms ticks) and in every run where it
        /// moves by nanoseconds (GH #631). A thread at work uses most of
        /// the window.
        pub const quiet_cpu_share: u64 = 100;

        /// The share of looks that may find the thread runnable in a
        /// window that reads stopped: 1 in 10. An idle loop's turn is
        /// runnable only while it waits for a core - on the starved host of
        /// lane flk625's census, rarely enough that an unbroken quiet
        /// stretch still reached 13-20 s - while a busy thread, starved or
        /// not, is runnable in most looks: it always wants a core (GH #631).
        pub const quiet_runnable_share: u64 = 10;

        pub const Verdict = enum { working, quiet, stopped, limit };

        pub fn start(host: *BrowserHost, give_up: TestGiveUp) TestWorkWatch {
            comptime if (!builtin.is_test) @compileError("BrowserHost.TestWorkWatch is a test's (GH #616, #631)");
            const now = platform.monotonicNow().ns;
            return .{ .give_up = give_up, .tid = host.browser_thread.load(.acquire), .began = now, .looked_at = now, .working_at = now };
        }

        /// Look at the thread now. `progressed`: the caller saw work of its
        /// own since the last look.
        pub fn look(self: *TestWorkWatch, progressed: bool) Verdict {
            const now = platform.monotonicNow().ns;
            const state = self.give_up.read(self.tid);
            const judged_ns = now - self.looked_at;
            const used_ns: u64 = if (state) |s| (if (self.last) |l| s.cpu_ns -| l.cpu_ns else 0) else 0;
            if (state) |s| self.last = s;
            self.looked_at = now;
            // A thread whose state cannot be read counts as working: the
            // whole limit still ends the wait.
            const runnable = if (state) |s| s.runnable else true;
            const working = progressed or runnable or used_ns *| quiet_cpu_share > judged_ns;
            if (working) {
                self.longest_quiet_ns = @max(self.longest_quiet_ns, now - self.working_at);
                self.working_at = now;
            }
            if (progressed or state == null) {
                self.buckets = @splat(.{});
                self.filling = 0;
            } else self.add(judged_ns, used_ns, runnable);
            if (self.windowStopped()) return .stopped;
            if (now - self.began >= self.give_up.limit_ms *| std.time.ns_per_ms) return .limit;
            return if (working) .working else .quiet;
        }

        fn add(self: *TestWorkWatch, judged_ns: u64, used_ns: u64, runnable: bool) void {
            const bucket = &self.buckets[self.filling];
            bucket.judged_ns +|= judged_ns;
            bucket.cpu_ns +|= used_ns;
            bucket.looks +|= 1;
            if (runnable) bucket.runnable_looks +|= 1;
            const bucket_ns = @max(1, self.give_up.quiet_ms *| std.time.ns_per_ms / window_buckets);
            if (bucket.judged_ns >= bucket_ns) {
                self.filling = (self.filling + 1) % (window_buckets + 1);
                self.buckets[self.filling] = .{};
            }
        }

        fn window(self: *const TestWorkWatch) Bucket {
            var total: Bucket = .{};
            for (self.buckets) |b| {
                total.judged_ns +|= b.judged_ns;
                total.cpu_ns +|= b.cpu_ns;
                total.looks +|= b.looks;
                total.runnable_looks +|= b.runnable_looks;
            }
            return total;
        }

        fn windowStopped(self: *const TestWorkWatch) bool {
            const total = self.window();
            if (total.judged_ns < self.give_up.quiet_ms *| std.time.ns_per_ms) return false;
            return total.cpu_ns *| quiet_cpu_share <= total.judged_ns and
                @as(u64, total.runnable_looks) *| quiet_runnable_share <= total.looks;
        }

        /// The time since the last look was the caller's own work on the
        /// thread - a probe it posted and waited for - and is judged neither
        /// work nor quiet: the probe's CPU time is not the thread's own
        /// work, and the window does not take it (on a starved host the
        /// probe waits behind a unit of work that can last most of a
        /// minute; GH #631). The thread's CPU time is read anew, so the
        /// next look sees only what it did after the probe.
        pub fn skip(self: *TestWorkWatch) void {
            const now = platform.monotonicNow().ns;
            self.working_at += now - self.looked_at;
            self.looked_at = now;
            if (self.give_up.read(self.tid)) |s| self.last = s;
        }

        /// Milliseconds since the watch began, at the last look.
        pub fn waitedMs(self: *const TestWorkWatch) u64 {
            return (self.looked_at - self.began) / std.time.ns_per_ms;
        }

        /// The window's judged time, in milliseconds.
        pub fn windowMs(self: *const TestWorkWatch) u64 {
            return self.window().judged_ns / std.time.ns_per_ms;
        }

        /// The longest stretch between two looks that found the thread
        /// working on its own, in milliseconds.
        pub fn longestQuietMs(self: *const TestWorkWatch) u64 {
            return @max(self.longest_quiet_ns, self.looked_at - self.working_at) / std.time.ns_per_ms;
        }
    };

    /// The tab-scoped abort (`ScriptAbort`), for a host that drives a
    /// Browser without a BrowserHost, and for tests that read its bounds.
    pub const TabScriptAbort = ScriptAbort;

    /// How long after one look at a tab that is on its way to another page the next one is: a script of the page
    /// that is left may begin to stand behind the navigation's start (`followTab`; DevTools' Server.watchNavigate).
    pub const follow_ms: i64 = 250;
    /// How often an abort the Browser's thread keeps undecided - it found a
    /// microtask checkpoint running (ScriptAbort.Decision.wait) - is asked
    /// again, and for how long at most (`renewTabAbort`).
    pub const abort_renew_ms: i64 = 50;
    pub const abort_renew_for_ms: i64 = 3000;
    /// What an abort may take until it stops a microtask checkpoint that does not end by itself
    /// (`ScriptAbort.microtask_bound_ns`), asked again as often as that.
    pub const abort_takes_ms: i64 = @divExact(ScriptAbort.microtask_bound_ns, std.time.ns_per_ms) + 2 * abort_renew_ms;

    /// Start a Browser on a thread of its own, made with `config` (BORROWED
    /// until this returns: Browser.init runs while the caller waits). The
    /// allocator must be thread-safe. Returns once the Browser is up, or with
    /// Browser.init's error.
    pub fn start(allocator: std.mem.Allocator, given: BrowserConfig) !*BrowserHost {
        const self = try allocator.create(BrowserHost);
        errdefer allocator.destroy(self);
        // Named here, where a DevTools server finds it (`config`).
        var config = given;
        const own_profile = try @import("Profile.zig").Profile.ofItsOwn(allocator, &config);
        defer if (own_profile) |profile| profile.release();
        self.* = .{ .allocator = allocator, .config = config, .script_abort = .{ .microtasks_have_ns = @min(@as(i64, config.jobs_wait_ms) * std.time.ns_per_ms, ScriptAbort.microtask_bound_ns) } };
        self.beside = .{ .abort = &self.script_abort, .blocking = &self.script_abort.blocking };
        self.thread = try platform.spawnThread(.{ .name = .from("crane-browser"), .stack_size = stack_size, .qos = .user_interactive }, threadMain, self);
        self.started.wait();
        if (self.start_error) |err| {
            platform.joinThread(self.thread.?);
            return err;
        }
        return self;
    }

    /// A host with no Browser, as one is whose Browser has ended: every command is dropped
    /// (error.BrowserGone). It stands where a renderer is a process of its own
    /// (GitHub #691): what is posted to it finds the Browser gone, never memory of
    /// another process's. OWNED until `stop`.
    pub fn withNoBrowser(allocator: std.mem.Allocator) std.mem.Allocator.Error!*BrowserHost {
        const self = try allocator.create(BrowserHost);
        self.* = .{ .allocator = allocator, .config = .{} };
        self.beside = .{ .abort = &self.script_abort, .blocking = &self.script_abort.blocking };
        self.started.set();
        self.ended.set();
        return self;
    }

    /// End the Browser - every tab closed without prompting, as
    /// Browser.deinit closes them (BiDi browser.removeUserContext, CDP
    /// Target.disposeBrowserContext) - on its thread, join the thread, free
    /// the host. Commands still queued are dropped: a `call` waiting on one
    /// returns error.BrowserGone. Not from the Browser's own thread.
    pub fn stop(self: *BrowserHost) void {
        invariant.assert(!self.isBrowserThread(), @src());
        // Its thread runs in the page's script for good, and the host with it: the process ends.
        if (self.leaveBehindIfStuck()) return;
        // A CPU throttle's debt being paid ends now (EventLoop.throttleAfterWork).
        {
            self.lockEnd();
            defer self.unlockEnd();
            if (self.pause) |p| p.interruptThrottle();
        }
        // A script that never returns would hold the stop command forever:
        // whatever runs now is stopped (GH #130).
        self.abortAnyScript();
        if (self.sink) |sink| {
            _ = sink.post(.{ .run = stopTask, .drop = ignoreDrop, .data = self, .source = .internal });
        }
        if (comptime builtin.is_test) if (self.test_give_up) |give_up| if (self.testWaitEnded(.{
            .read = give_up.read,
            .quiet_ms = @max(give_up.quiet_ms, test_stop_quiet_ms),
            .limit_ms = @max(give_up.limit_ms, test_stop_limit_ms),
            .note = give_up.note,
        })) |why| std.debug.panic("BrowserHost.stop gave up ({s}): the Browser's thread, which holds this host, never ended, so the test cannot go on (GH #699)", .{@tagName(why)});
        if (self.thread) |thread| platform.joinThread(thread);
        if (self.sink) |sink| sink.release();
        self.allocator.destroy(self);
    }

    /// How long a test's `stop` waits for the thread at least, whatever the
    /// test's own calls wait: the thread is quiet while it waits for its
    /// Browser's workers to end, for a while on a busy host. Still under the
    /// launcher's 300 s, whose kill names no wait.
    const test_stop_quiet_ms: u64 = 120_000;
    const test_stop_limit_ms: u64 = 240_000;

    /// Test builds (GH #699): wait until the Browser's thread has ended, as
    /// `stop` does before it joins it. Null once it has; else why the wait
    /// gave up, recorded under "stop" (`noteGaveUp`) - a thread that stopped,
    /// or never got to its end. `stop` joined such a thread for ever, until
    /// the launcher killed the test with nothing naming the wait.
    pub fn testWaitEnded(self: *BrowserHost, give_up: TestGiveUp) ?TestGaveUp {
        comptime if (!builtin.is_test) @compileError("BrowserHost.testWaitEnded is a test build's (GH #699)");
        const gave_up = self.waitWhileWorking("stop", &self.ended, give_up) orelse return null;
        self.noteGaveUp("stop", give_up, gave_up);
        return gave_up.why;
    }

    /// End the Browser on its thread - every tab closed, as `stop` ends it -
    /// and wait until it has ended, keeping the host: from then on every
    /// command is dropped (error.BrowserGone), as after a crash, until `stop`
    /// joins the thread and frees the host. For a host whose Browser goes
    /// before another takes its place: DevTools' renderer of a context whose
    /// last tab closed, as each browser ends a content process with its last
    /// page (Blink's RenderProcessHostImpl::Cleanup, Gecko's
    /// ContentParent::MaybeBeginShutDown, WebKit's
    /// WebProcessProxy::maybeShutDown; Server.retireIfUnused compares them;
    /// GH #196). Not from the Browser's own
    /// thread; at once when the Browser has ended already.
    pub fn end(self: *BrowserHost) void {
        invariant.assert(!self.isBrowserThread(), @src());
        {
            self.lockEnd();
            defer self.unlockEnd();
            if (self.pause) |p| p.interruptThrottle();
        }
        self.abortAnyScript();
        if (self.sink) |sink| {
            _ = sink.post(.{ .run = stopTask, .drop = ignoreDrop, .data = self, .source = .internal });
        }
        self.ended.wait();
    }

    /// DevTools' door for the workers that start in the Browser from now on
    /// (html.worker_inspection.Slot), ahead of its listener, whose install is a
    /// command: the first worker of a site's process for them may be asked for
    /// before the Browser's thread has run that (GitHub #691). Any thread.
    pub fn openWorkerDoor(self: *BrowserHost, door: worker_inspection.Door) std.mem.Allocator.Error!void {
        self.lockEnd();
        defer self.unlockEnd();
        const scope = self.scope orelse return;
        (try scope.of(worker_inspection.Slot)).install(door);
    }

    /// Browser.setGlobalPrivacyControl, on the calling thread and at once: a shared worker or a service
    /// worker, whose thread is another one, hears it as soon as whoever asked for it is answered. False: the
    /// Browser has ended. Any thread.
    pub fn setGlobalPrivacyControl(self: *BrowserHost, asked: bool) bool {
        self.lockEnd();
        defer self.unlockEnd();
        const network = (self.scope orelse return false).existing(@import("fetch").network.NetworkContext) orelse return false;
        network.setPrivacyControl(asked);
        return true;
    }

    /// Browser.setGamepads, on the calling thread and at once. error.BrowserGone: the Browser has ended. Any thread.
    pub fn setGamepads(self: *BrowserHost, pads: []const platform.GamepadState) (@import("html").gamepads.SupplyError || error{BrowserGone})!void {
        self.lockEnd();
        defer self.unlockEnd();
        return @import("html").gamepads.supply(self.scope orelse return error.BrowserGone, pads);
    }

    /// What its pages do is written down by `recorder` (dom.trace) from here on; null: by nobody. BORROWED: the one who
    /// gave it takes it back on the Browser's thread before it goes. Any thread; nothing where the Browser has ended.
    pub fn setTrace(self: *BrowserHost, recorder: ?*@import("dom").trace.Recorder) void {
        self.lockEnd();
        defer self.unlockEnd();
        (self.scope orelse return).trace.store(recorder, .release);
    }

    /// End the Browser's pages for good, as a browser ends its content
    /// processes at shutdown, none of the three waiting for a page's script:
    /// - Blink: headless Chrome's SIGINT handler destroys its browser
    ///   contexts on the UI thread (headless/lib/browser/
    ///   headless_browser_main_parts_posix.cc BrowserShutdownHandler ->
    ///   HeadlessBrowserImpl::Shutdown), and each renderer process is
    ///   terminated, its script with it (content/browser/
    ///   child_process_launcher.cc ~ChildProcessLauncher ->
    ///   ForceNormalProcessTerminationSync: process.Terminate(
    ///   RESULT_CODE_NORMAL_EXIT), never counted a crash; chromium
    ///   354778f756b8).
    /// - Gecko: the parent first cancels the content script from another
    ///   thread - the child's hang-monitor thread calls
    ///   JS_RequestInterruptCallback and HangMonitorChild::InterruptCallback
    ///   returns false for content script (dom/ipc/ContentParent.cpp
    ///   SignalImpendingShutdownToContentJS; dom.abort_script_on_child_
    ///   shutdown, true by default) - then sends Shutdown, and kills the
    ///   process only after dom.ipc.tabs.shutdownTimeoutSecs, 20 s
    ///   (ForceKillTimerCallback -> KillHard("ShutDownKill"); firefox
    ///   4be2d223d1d8).
    /// - WebKit: a WebContent process exits from its IPC connection's queue
    ///   once the UI process's connection closes, "in case the main thread
    ///   is unresponsive" (Source/WebKit/WebProcess/WebProcess.cpp
    ///   initializeConnection, callExit; GTK and WPE let the main thread
    ///   exit under a 10 s watchdog; WebKit 3da0d77f2e06).
    /// Crane's pages run on a Browser's thread, not in a process of their
    /// own, and a thread cannot be ended from outside without skipping its
    /// teardown (its heap, its agent, its trees), so Crane takes Gecko's
    /// design: the script is ended from another thread, for good, and the
    /// Browser's thread then runs its ordinary end - with no kill timer,
    /// since killed script never runs again and the end runs none.
    /// The Browser's agent is killed (engine.killAgent): the
    /// script running now ends - a microtask checkpoint with it - and no
    /// task, timer, microtask or engine task of the pages runs again; a
    /// dialog or debugger pause ends unanswered. The Browser's thread then
    /// leaves its loop at once and ends the Browser, as after a crash (GH
    /// #418) but announcing none: every command still queued, or posted
    /// later, is dropped (error.BrowserGone), so the stop commands of a
    /// shutdown - a DevTools session's uninstall, a listener's removal,
    /// `stop` - return at once, however busy the page was (GH #161: the
    /// daemon took 16-42 s to exit on SIGINT under a page that saturated
    /// its thread). `stop` still follows, to join the thread and free the
    /// host. Any thread; returns at once; a no-op once the Browser has
    /// ended. On an engine without agent_kill, the running script is
    /// aborted and the loop stops at its next task boundary.
    pub fn endPages(self: *BrowserHost) void {
        invariant.assert(!self.isBrowserThread(), @src());
        _ = self.pages_asked_ns.cmpxchgStrong(0, @max(platform.monotonicNow().ns, 1), .release, .monotonic);
        self.killPages(null);
    }

    /// The Browser's pages crash, for a client asks for it (`reason`; CDP's Page.crash, GitHub #1308):
    /// as `endPages`, wherever their script stands, but the listeners hear of a crash (`crashed`), as of
    /// one at the memory limit. Any thread but the Browser's; returns at once.
    pub fn crashPages(self: *BrowserHost, reason: Browser.CrashReason) void {
        invariant.assert(!self.isBrowserThread(), @src());
        self.killPages(reason);
    }

    /// Null: no crash.
    fn killPages(self: *BrowserHost, crash_of: ?Browser.CrashReason) void {
        if (!self.script_abort.kill(crash_of)) return;
        // A pause the Browser's thread waits in - a dialog, the debugger, a
        // CPU throttle's debt - ends now: it reads the agent killed.
        {
            self.lockEnd();
            defer self.unlockEnd();
            if (self.pause) |p| {
                p.interruptThrottle();
                p.notify();
            }
        }
        // And a loop that sleeps wakes to see it.
        if (self.sink) |sink| sink.notify();
    }

    /// Wait until the Browser has ended on its thread - a Browser that
    /// crashed ends there by itself (GH #418) - and with it everything it
    /// held: its tabs, its sessions, its profile directory's lock. For a
    /// host on another thread that takes the Browser's place before the
    /// host is stopped (DevTools' reload of a crashed tab, GH #420). Not
    /// from the Browser's own thread; returns at once after a start that
    /// failed.
    pub fn waitEnded(self: *BrowserHost) void {
        invariant.assert(!self.isBrowserThread(), @src());
        self.ended.wait();
    }

    /// Whether the calling thread is the Browser's.
    pub fn isBrowserThread(self: *const BrowserHost) bool {
        const id = self.browser_thread.load(.acquire);
        return id != 0 and id == currentThreadId();
    }

    /// The Browser, for a caller on its own thread (a command, an event
    /// listener). Null anywhere else, and after its end.
    pub fn browser(self: *BrowserHost) ?*Browser {
        if (!self.isBrowserThread()) return null;
        return self.browser_ptr;
    }

    /// Post `run(ctx, browser)` to run on the Browser's thread as a task, and
    /// return at once. False when the Browser has ended (or is ending): then
    /// `drop(ctx)` has already run - here, or on whichever thread found the
    /// command unrun - and must free what `ctx` carries without touching the
    /// Browser. Exactly one of `run` and `drop` runs.
    pub fn post(self: *BrowserHost, ctx: ?*anyopaque, run: *const fn (ctx: ?*anyopaque, b: *Browser) void, drop: *const fn (ctx: ?*anyopaque) void) bool {
        const sink = self.sink orelse {
            drop(ctx);
            return false;
        };
        const command = self.allocator.create(PostedCommand) catch {
            drop(ctx);
            return false;
        };
        command.* = .{ .host = self, .ctx = ctx, .run = run, .drop = drop };
        return sink.post(.{ .run = PostedCommand.runTask, .drop = PostedCommand.dropTask, .data = command, .source = .internal });
    }

    /// Post a page session's message (lane cdpt's devtools thread sends
    /// every one through this): an ordinary FIFO command, as `post`, while
    /// the Browser's thread runs its loop; while the debugger has it paused
    /// (runtime.BrowserPause, policy .debugger: Blink's ClientMessageLoop),
    /// the nested loop runs it, in order, so Debugger.resume and the
    /// inspector's other methods are answered there. During a dialog's pause
    /// it waits, as Chrome's page messages wait for a renderer blocked on a
    /// dialog (`postSessionMessageBesideDialogs` does not). Exactly one of
    /// `run` and `drop` runs; false when the Browser has ended (`drop` already
    /// ran).
    pub fn postSessionMessage(self: *BrowserHost, ctx: ?*anyopaque, run: *const fn (ctx: ?*anyopaque, b: *Browser) void, drop: *const fn (ctx: ?*anyopaque) void) bool {
        return self.postMessage(ctx, run, drop, .in_order);
    }

    /// `postSessionMessage` for one that asks nothing of the page, which
    /// Chrome's browser process answers by itself: an open dialog does not
    /// hold it up (runtime.BrowserPause), nor a synchronous request, nor a
    /// script that runs on and on (`beside`). `run` runs no script and
    /// changes nothing of the page. `ready(ctx)`, on the Browser's thread:
    /// whether what it needs that waits before it has been done.
    pub fn postSessionMessageBesideDialogs(self: *BrowserHost, ctx: ?*anyopaque, run: *const fn (ctx: ?*anyopaque, b: *Browser) void, drop: *const fn (ctx: ?*anyopaque) void, ready: runtime.BrowserPause.Ready) bool {
        return self.postMessage(ctx, run, drop, .{ .beside_dialogs = ready });
    }

    /// `postSessionMessage` for a client's input: it does not wait for what the page's own scheduler has raised (`EventLoop.scheduled`),
    /// which input goes in front of. A page whose user-blocking tasks each schedule the next kept it out for good (GitHub #1538). On any
    /// other page it has its place among the page's tasks, as before.
    pub fn postSessionMessageOfInput(self: *BrowserHost, ctx: ?*anyopaque, run: *const fn (ctx: ?*anyopaque, b: *Browser) void, drop: *const fn (ctx: ?*anyopaque) void) bool {
        return self.postMessage(ctx, run, drop, .input);
    }

    /// `postSessionMessage` for a message the browser answers itself and
    /// that starts a navigation - CDP's Page.navigate, Page.reload,
    /// Page.navigateToHistoryEntry, and the hang watch's marker ahead of
    /// them: its turn is urgent (TaskSink.postUrgent), so it runs at the
    /// loop's next task boundary, not behind the page's queued tasks (GH
    /// #220). Chrome's browser process answers these (PageHandler::Navigate,
    /// Reload, NavigateToHistoryEntry) without the renderer. Session
    /// messages keep their order: the urgent turn runs the session's
    /// messages queued before this one first, as Chrome's urgent message
    /// raises its IPC queue "while maintaining ordering guarantees"
    /// (navigation_client.mojom). Exactly one of `run` and `drop` runs;
    /// false when the Browser has ended (`drop` already ran).
    pub fn postSessionMessageUrgent(self: *BrowserHost, ctx: ?*anyopaque, run: *const fn (ctx: ?*anyopaque, b: *Browser) void, drop: *const fn (ctx: ?*anyopaque) void) bool {
        return self.postMessage(ctx, run, drop, .urgent);
    }

    /// How a session message comes to its turn in the loop.
    const Way = union(enum) {
        in_order,
        /// Beside a dialog or a script, once it is ready.
        beside_dialogs: runtime.BrowserPause.Ready,
        input,
        urgent,
    };

    fn postMessage(self: *BrowserHost, ctx: ?*anyopaque, run: *const fn (ctx: ?*anyopaque, b: *Browser) void, drop: *const fn (ctx: ?*anyopaque) void, way: Way) bool {
        // (`pause` stays what it is.)
        const own = self.isBrowserThread();
        if (!own) self.lockEnd();
        defer if (!own) self.unlockEnd();
        const pause = self.pause orelse return if (way == .urgent) self.postUrgent(ctx, run, drop) else self.post(ctx, run, drop);
        const sink = self.sink orelse {
            drop(ctx);
            return false;
        };
        const command = self.allocator.create(PostedCommand) catch {
            drop(ctx);
            return false;
        };
        // (The message may be over before its turns are said.)
        command.* = .{ .host = self, .ctx = ctx, .run = run, .drop = drop, .holders = .init(2) };
        defer command.letGo();
        const message: runtime.task_sink.CrossThreadTask = .{ .run = PostedCommand.runTask, .drop = PostedCommand.dropTask, .data = command, .source = .internal };
        const is_queued = if (way == .beside_dialogs) beside: {
            command.ready = way.beside_dialogs;
            break :beside pause.postMessageBesideDialogs(message, PostedCommand.isReady);
        } else pause.postMessage(message);
        if (!is_queued) return false;
        _ = switch (way) {
            .in_order, .beside_dialogs, .input => sink.post(command.turn(PostedCommand.runTurn)),
            .urgent => sink.postUrgent(command.turn(PostedCommand.runTurn)),
        };
        if (way == .input) _ = sink.postUrgent(command.turn(PostedCommand.runTurnBeforeRaised));
        if (way == .beside_dialogs) self.beside.posted();
        return true;
    }

    /// `post`, urgent: the command runs at the loop's next task boundary -
    /// after the task running now and its microtask checkpoint, between two
    /// timer callbacks too - ahead of every task the pages have queued
    /// (TaskSink.postUrgent). For the browser's own commands that end a
    /// tab's work: DevTools' Target.closeTarget closes the tab there, so
    /// none of its queued tasks or due timers runs first, as Chrome's close
    /// ends a tab's frame work at once (GH #417). A command that must follow
    /// an ordinary one (a close behind the making of its tab) uses `post`.
    /// Exactly one of `run` and `drop` runs; false when the Browser has
    /// ended (`drop` already ran).
    pub fn postUrgent(self: *BrowserHost, ctx: ?*anyopaque, run: *const fn (ctx: ?*anyopaque, b: *Browser) void, drop: *const fn (ctx: ?*anyopaque) void) bool {
        const sink = self.sink orelse {
            drop(ctx);
            return false;
        };
        const command = self.allocator.create(PostedCommand) catch {
            drop(ctx);
            return false;
        };
        command.* = .{ .host = self, .ctx = ctx, .run = run, .drop = drop };
        return sink.postUrgent(.{ .run = PostedCommand.runTask, .drop = PostedCommand.dropTask, .data = command, .source = .internal });
    }

    /// Answer the simple dialog open on tab `tab` (html.simple_dialogs:
    /// accept or dismiss, a prompt's text), from any thread - while the
    /// Browser's thread is paused on it, which is the only time one is open.
    /// False when no dialog of that tab is open, or it was answered already.
    /// The same call as the DialogAnswer of host_events' dialog_opening
    /// (WebDriver's Accept and Dismiss Alert, CDP's
    /// Page.handleJavaScriptDialog).
    pub fn answerUserPrompt(self: *BrowserHost, tab: Browser.TabId, accept: bool, prompt_text: []const u8) bool {
        self.lockEnd();
        defer self.unlockEnd();
        const scope = self.scope orelse return false;
        const pending = @import("html").simple_dialogs.pendingOf(scope) orelse return false;
        return pending.answerForTab(tab, accept, prompt_text);
    }

    /// Tab `tab` is left as `how` says, and a dialog that it stands in, and that is in the way of
    /// that, is answered no. Any thread.
    pub fn leaveUserPrompt(self: *BrowserHost, tab: Browser.TabId, how: @import("html").navigation.user_prompts.Leave) bool {
        self.lockEnd();
        defer self.unlockEnd();
        const scope = self.scope orelse return false;
        const pending = @import("html").simple_dialogs.pendingOf(scope) orelse return false;
        return pending.leave(tab, how);
    }

    /// Its tab is another process's from now on, and its page goes on where nobody sees it (runtime.BrowserScope.unseen): a dialog that it
    /// stands in is answered no. Any thread: a script runs.
    pub fn goUnseen(self: *BrowserHost) void {
        self.lockEnd();
        defer self.unlockEnd();
        const scope = self.scope orelse return;
        scope.unseen.store(true, .release);
        const pending = @import("html").simple_dialogs.pendingOf(scope) orelse return;
        _ = pending.dialogAnswer().call(false, "");
    }

    /// The simple dialog open now, copied into `allocator` (WebDriver's Get
    /// Alert Text, its unhandled prompt behaviour), or null. Any thread.
    pub fn userPromptOf(self: *BrowserHost, allocator: std.mem.Allocator) !?@import("html").simple_dialogs.Info {
        self.lockEnd();
        defer self.unlockEnd();
        const scope = self.scope orelse return null;
        const pending = @import("html").simple_dialogs.pendingOf(scope) orelse return null;
        return pending.snapshot(allocator);
    }

    /// What `call` fails with: error.BrowserGone when the Browser ended
    /// before the command ran; error.WrongThread on the Browser's own thread
    /// (it would wait for itself). In a test build whose test set
    /// `test_give_up`, also error.Timeout - the test's give-up came while
    /// the command was still queued, and it never runs (GH #683) - and
    /// error.OutOfMemory for the command shared with its runner.
    pub const CallError = error{ BrowserGone, WrongThread } || (if (callSharesCommand(builtin.is_test)) error{ Timeout, OutOfMemory } else error{});

    /// Run `run(ctx, browser)` on the Browser's thread as a task and wait
    /// until it has returned: what it computed is in `ctx` when this
    /// returns (`CallError`).
    pub fn call(self: *BrowserHost, ctx: ?*anyopaque, run: *const fn (ctx: ?*anyopaque, b: *Browser) void) CallError!void {
        return self.callCommand("call", .none, ctx, run);
    }

    /// `call`, named for a test's give-up (`test_gave_up_call`, the log): the
    /// host API's own calls.
    fn callNamed(self: *BrowserHost, name: [:0]const u8, ctx: ?*anyopaque, run: *const fn (ctx: ?*anyopaque, b: *Browser) void) CallError!void {
        return self.callCommand(name, .none, ctx, run);
    }

    /// `call` for a navigation the browser starts on tab `tab`: posted
    /// urgent (TaskSink.postUrgent), so it runs at the loop's next task
    /// boundary, as a browser's own navigation command never waits behind
    /// the page's queued tasks (GH #220); and watched - a script that holds
    /// the thread past `BrowserConfig.busy_ms` is stopped, if it is `tab`'s
    /// (`abortTabScript`), and asked again while the Browser's thread keeps
    /// the abort undecided, as DevTools' Page.navigate does (Server.
    /// watchNavigate).
    fn callNavigation(self: *BrowserHost, name: [:0]const u8, tab: Browser.TabId, ctx: ?*anyopaque, run: *const fn (ctx: ?*anyopaque, b: *Browser) void) CallError!void {
        return self.callCommand(name, .{ .navigation = tab }, ctx, run);
    }

    /// What a command's caller does while it waits.
    const Watch = union(enum) {
        none,
        /// The command begins a navigation of this tab (`callNavigation`).
        navigation: Browser.TabId,
        /// The command closes this tab (`closeTab`).
        close: Browser.TabId,
    };

    /// `call`, `callNavigation` or `closeTab`, by `watch`. The command
    /// lives on this caller's stack, and the caller waits for it with no
    /// limit - in every build but a test's whose test set `test_give_up`
    /// (`callShared`).
    fn callCommand(self: *BrowserHost, name: [:0]const u8, watch: Watch, ctx: ?*anyopaque, run: *const fn (ctx: ?*anyopaque, b: *Browser) void) CallError!void {
        if (self.isBrowserThread()) return error.WrongThread;
        const sink = self.sink orelse return error.BrowserGone;
        if (comptime callSharesCommand(builtin.is_test)) if (self.test_give_up) |give_up| return self.callShared(name, give_up, sink, watch, ctx, run);
        var command: CalledCommand = .{ .host = self, .ctx = ctx, .run = run };
        const task: runtime.task_sink.CrossThreadTask = .{ .run = CalledCommand.runTask, .drop = CalledCommand.dropTask, .data = &command, .source = .internal };
        self.postWatched(sink, task, &command.done, watch, null);
        command.done.wait();
        if (command.gone) return error.BrowserGone;
    }

    /// Test builds (GH #683): `callCommand` with the test's give-up. The
    /// command is shared with its runner, reference-counted as `evaluate`'s
    /// waiter is (`SharedCommand`), so a give-up while it is still queued -
    /// behind a page's task that never ends, or on a Browser whose thread
    /// blocked - abandons it: this returns error.Timeout, naming the call
    /// (`noteGaveUp`), and the runner skips it when it comes, so `run` never
    /// writes into a `ctx` its caller has left. A give-up while the command
    /// RUNS cannot return - `run` is writing into `ctx`, on this caller's
    /// stack - so it ends the process, naming the call and the Browser
    /// thread's state: that command itself blocked the Browser's thread, or
    /// worked the whole limit, which no test can recover from.
    fn callShared(self: *BrowserHost, name: [:0]const u8, give_up: TestGiveUp, sink: *runtime.TaskSink, watch: Watch, ctx: ?*anyopaque, run: *const fn (ctx: ?*anyopaque, b: *Browser) void) CallError!void {
        comptime if (!callSharesCommand(builtin.is_test)) @compileError("BrowserHost.callShared is a test build's (GH #683)");
        const command = try self.allocator.create(SharedCommand);
        command.* = .{ .host = self, .ctx = ctx, .run = run };
        // Two holders: this caller, and the task (released when it ran, was
        // skipped, or was dropped unrun).
        command.refs.store(2, .monotonic);
        defer command.release();
        const task: runtime.task_sink.CrossThreadTask = .{ .run = SharedCommand.runTask, .drop = SharedCommand.dropTask, .data = command, .source = .internal };
        self.postWatched(sink, task, &command.done, watch, give_up.quiet_ms);
        if (self.waitWhileWorking(name, &command.done, give_up)) |gave_up| {
            if (command.state.cmpxchgStrong(.queued, .abandoned, .acq_rel, .acquire) == null) {
                self.noteGaveUp(name, give_up, gave_up);
                return error.Timeout;
            }
            // It ran, or runs now. One that has just ended is answered.
            if (!command.done.isSet()) {
                const state = gave_up.state;
                std.debug.panic("BrowserHost.{s} gave up ({s}, after {d} ms) while its command ran on the Browser's thread (its last reading: runnable {?}, CPU time {?d} ns): the command writes into its caller's stack, so the caller cannot return; the command itself blocked the Browser's thread or never ended (GH #683)", .{ name, @tagName(gave_up.why), gave_up.waited_ms, if (state) |s| s.runnable else null, if (state) |s| s.cpu_ns else null });
            }
            command.done.wait();
        }
        if (command.gone) return error.BrowserGone;
    }

    /// Post `task`, and until `done` is set do what `watch` says, for at most `limit_ms` (null: as long as that takes).
    fn postWatched(self: *BrowserHost, sink: *runtime.TaskSink, task: runtime.task_sink.CrossThreadTask, done: *Signal, watch: Watch, limit_ms: ?u64) void {
        switch (watch) {
            .none => _ = sink.post(task),
            .navigation => |tab| {
                _ = sink.postUrgent(task);
                self.watchHang(done, tab);
            },
            .close => |tab| {
                const since_ns = platform.monotonicNow().ns;
                _ = sink.post(task);
                self.watchClose(done, tab, since_ns, limit_ms);
            },
        }
    }

    /// Wait for `done`, the end of the command that closes `tab`, for at most `limit_ms`: from `BrowserConfig.close_wait_ms` on, what keeps the tab from
    /// it is stopped, and its page when it has had as long for what it does about it (`abortTabEnd`) - asked every `abort_renew_ms`, for one waits
    /// for the other. `since_ns`: when it was asked for.
    fn watchClose(self: *BrowserHost, done: *Signal, tab: Browser.TabId, since_ns: u64, limit_ms: ?u64) void {
        const page_has_ms = self.config.close_wait_ms;
        var waited_ms: u64 = page_has_ms;
        if (waitSignal(done, waited_ms)) return;
        while (true) {
            self.abortTabEnd(tab, page_has_ms, since_ns);
            if (waitSignal(done, abort_renew_ms)) return;
            waited_ms += abort_renew_ms;
            if (limit_ms) |limit| if (waited_ms > limit) return;
        }
    }

    /// Wait for `done` up to `BrowserConfig.busy_ms`; past it, stop tab `tab`'s
    /// running script, and ask again every `abort_renew_ms` while the
    /// abort stays undecided, for at most `abort_renew_for_ms`. Returns once
    /// `done` is set or the renewals are over.
    fn watchHang(self: *BrowserHost, done: *Signal, tab: Browser.TabId) void {
        if (waitSignal(done, self.config.busy_ms)) return;
        self.abortTabScript(tab);
        var renewed_ms: i64 = 0;
        while (renewed_ms < abort_renew_for_ms) : (renewed_ms += abort_renew_ms) {
            if (waitSignal(done, abort_renew_ms)) return;
            if (!self.renewTabAbort(tab)) return;
        }
    }

    // ========================================================================
    // The host API, thread-safe: each a `call` of Browser's tab API.
    // ========================================================================

    /// Browser.createTab on the Browser's thread.
    pub fn createTab(self: *BrowserHost, options: Browser.CreateTabOptions) !Browser.TabId {
        const Call = struct {
            options: Browser.CreateTabOptions,
            result: anyerror!Browser.TabId = error.BrowserGone,
            fn run(ctx: ?*anyopaque, b: *Browser) void {
                const c: *@This() = @ptrCast(@alignCast(ctx.?));
                c.result = b.createTab(c.options);
            }
        };
        var c: Call = .{ .options = options };
        try self.callNamed("createTab", &c, Call.run);
        return c.result;
    }

    /// Browser.closeTab on the Browser's thread. The page has a time for what it does about it (BrowserConfig.close_wait_ms), and so has a script of the
    /// tab's that keeps it from being closed: the caller has its answer soon after, whatever the page does (GitHub #2191).
    pub fn closeTab(self: *BrowserHost, tab: Browser.TabId, options: Browser.CloseTabOptions) !void {
        const Call = struct {
            host: *BrowserHost,
            tab: Browser.TabId,
            options: Browser.CloseTabOptions,
            result: anyerror!void = error.BrowserGone,
            fn run(ctx: ?*anyopaque, b: *Browser) void {
                const c: *@This() = @ptrCast(@alignCast(ctx.?));
                // What was asked to stop was a script before this.
                c.host.forgetTabAbort(c.tab);
                c.result = b.closeTab(c.tab, c.options);
            }
        };
        var c: Call = .{ .host = self, .tab = tab, .options = options };
        try self.callCommand("closeTab", .{ .close = tab }, &c, Call.run);
        return c.result;
    }

    /// Browser.activateTab on the Browser's thread.
    pub fn activateTab(self: *BrowserHost, tab: Browser.TabId) !void {
        const Call = struct {
            tab: Browser.TabId,
            result: anyerror!void = error.BrowserGone,
            fn run(ctx: ?*anyopaque, b: *Browser) void {
                const c: *@This() = @ptrCast(@alignCast(ctx.?));
                c.result = b.activateTab(c.tab);
            }
        };
        var c: Call = .{ .tab = tab };
        try self.callNamed("activateTab", &c, Call.run);
        return c.result;
    }

    /// Browser.releaseTab on the Browser's thread.
    pub fn releaseTab(self: *BrowserHost, tab: Browser.TabId) !void {
        const Call = struct {
            tab: Browser.TabId,
            fn run(ctx: ?*anyopaque, b: *Browser) void {
                const c: *@This() = @ptrCast(@alignCast(ctx.?));
                b.releaseTab(c.tab);
            }
        };
        var c: Call = .{ .tab = tab };
        try self.callNamed("releaseTab", &c, Call.run);
    }

    /// Browser.listTabs on the Browser's thread, copied into `allocator`
    /// (which must be thread-safe): `Browser.freeTabs`.
    pub fn listTabs(self: *BrowserHost, allocator: std.mem.Allocator) ![]Browser.TabInfo {
        const Call = struct {
            allocator: std.mem.Allocator,
            result: anyerror![]Browser.TabInfo = error.BrowserGone,
            fn run(ctx: ?*anyopaque, b: *Browser) void {
                const c: *@This() = @ptrCast(@alignCast(ctx.?));
                c.result = b.listTabs(c.allocator);
            }
        };
        var c: Call = .{ .allocator = allocator };
        try self.callNamed("listTabs", &c, Call.run);
        return c.result;
    }

    /// The navigables' tree (Browser.navigableTree) on the Browser's thread,
    /// in `allocator` (thread-safe): `Browser.freeNavigableTree`.
    pub fn navigableTree(self: *BrowserHost, allocator: std.mem.Allocator, root: ?u64, max_depth: ?u32) ![]Browser.NavigableInfo {
        const Call = struct {
            allocator: std.mem.Allocator,
            root: ?u64,
            max_depth: ?u32,
            result: anyerror![]Browser.NavigableInfo = error.BrowserGone,
            fn run(ctx: ?*anyopaque, b: *Browser) void {
                const c: *@This() = @ptrCast(@alignCast(ctx.?));
                c.result = b.navigableTree(c.allocator, c.root, c.max_depth);
            }
        };
        var c: Call = .{ .allocator = allocator, .root = root, .max_depth = max_depth };
        try self.callNamed("navigableTree", &c, Call.run);
        return c.result;
    }

    /// When `navigate` and `reload` return (BiDi browsingContext.ReadinessState).
    pub const Readiness = enum {
        /// Once the navigation has started (its tasks run on).
        none,
        /// Once the new document's readiness is "interactive" or later
        /// (DOMContentLoaded).
        interactive,
        /// Once the new document has loaded (its load event ran).
        complete,
    };

    pub const NavigateOptions = struct {
        wait: Readiness = .none,
        /// How long a wait lasts at most, in ms (real time).
        timeout_ms: u64 = 300_000,
    };

    /// HTML "navigate" tab (or traversable) `tab` to `url` as the browser's
    /// UI does (Browser.navigateTraversable: user involvement "browser UI"),
    /// waiting as `options.wait` asks: error.Timeout when that does not come
    /// in time. What it returns: the active document's URL then, OWNED by
    /// `allocator` - read on the Browser's thread in the step that met the
    /// wait (`NavigationStart`, `waitForReadiness`).
    pub fn navigate(self: *BrowserHost, allocator: std.mem.Allocator, tab: Browser.TabId, url: []const u8, options: NavigateOptions) ![]u8 {
        return self.startNavigation(allocator, tab, url, options);
    }

    /// HTML "reload" tab `tab` as the browser's reload button does
    /// (Browser.reloadTraversable), waiting as `options.wait` asks; its
    /// answer as `navigate`'s.
    pub fn reload(self: *BrowserHost, allocator: std.mem.Allocator, tab: Browser.TabId, options: NavigateOptions) ![]u8 {
        return self.startNavigation(allocator, tab, null, options);
    }

    /// The start of `navigate` (`url`) or `reload` (null), on the Browser's
    /// thread (`callNavigation`): the caller's wait for it is listed in this same
    /// step, or - when the caller waits for nothing more - the active document's
    /// URL is read.
    const NavigationStart = struct {
        tab: Browser.TabId,
        url: ?[]const u8,
        waiter: ?*ReadinessWait,
        allocator: std.mem.Allocator,
        result: anyerror!void = error.BrowserGone,
        /// With no `waiter`: the answer, OWNED by `allocator`.
        landed: ?[]u8 = null,

        fn run(ctx: ?*anyopaque, b: *Browser) void {
            const c: *NavigationStart = @ptrCast(@alignCast(ctx.?));
            c.result = c.start(b);
        }

        fn start(c: *NavigationStart, b: *Browser) !void {
            const before = b.traversableState(c.tab);
            if (c.url) |url| try b.navigateTraversable(c.tab, url) else try b.reloadTraversable(c.tab);
            if (c.waiter) |waiter| return waiter.list(before);
            c.landed = try b.traversableUrl(c.allocator, c.tab);
        }
    };

    /// `navigate` or `reload`: start it, and wait as `options.wait` asks. The wait is
    /// listed by the command that starts it: one that the caller's thread posted
    /// once the start had returned came behind the page's load on a busy host, and
    /// behind a script of its that never yields (GitHub #1037).
    /// The answer is read in the Browser-thread step that met the wait, never
    /// by a command posted after it: that command would be queued behind the
    /// page's next task, and a page whose load queues a script that never
    /// yields would hold the answer for good - past `options.timeout_ms`,
    /// which bounds the readiness wait only - though the navigation completed
    /// (GH #645: WebDriver's Navigate To never returned).
    fn startNavigation(self: *BrowserHost, allocator: std.mem.Allocator, tab: Browser.TabId, url: ?[]const u8, options: NavigateOptions) ![]u8 {
        const name: [:0]const u8 = if (url == null) "reload" else "navigate";
        const waiter: ?*ReadinessWait = if (options.wait == .none) null else try .create(self, tab, options.wait, allocator);
        defer if (waiter) |w| w.release();
        var start_call: NavigationStart = .{ .tab = tab, .url = url, .waiter = waiter, .allocator = allocator };
        try self.callNavigation(name, tab, &start_call, NavigationStart.run);
        try start_call.result;
        const landed = if (waiter) |w| try self.waitForReadiness(name, w, options.timeout_ms) else start_call.landed;
        return landed orelse invariant.fail(@src(), "a navigation that has an allocator answers with the URL");
    }

    /// HTML "traverse the history by a delta" for tab `tab`
    /// (Browser.traverseHistoryByDelta): false when there is no entry
    /// `delta` steps away.
    pub fn traverseHistory(self: *BrowserHost, tab: Browser.TabId, delta: i32) !bool {
        const Call = struct {
            tab: Browser.TabId,
            delta: i32,
            result: anyerror!bool = error.BrowserGone,
            fn run(ctx: ?*anyopaque, b: *Browser) void {
                const c: *@This() = @ptrCast(@alignCast(ctx.?));
                c.result = b.traverseHistoryByDelta(c.tab, c.delta);
            }
        };
        var c: Call = .{ .tab = tab, .delta = delta };
        try self.callNavigation("traverseHistory", tab, &c, Call.run);
        return c.result;
    }

    /// `traverseHistory`, then wait as `options.wait` asks for the document
    /// the traversal shows (WebDriver's Back and Forward: "traverse the
    /// history by a delta", then wait for the navigation to complete). False
    /// - with no wait - when there was no entry `delta` steps away.
    pub fn traverseHistoryAndWait(self: *BrowserHost, tab: Browser.TabId, delta: i32, options: NavigateOptions) !bool {
        const Start = struct {
            tab: Browser.TabId,
            delta: i32,
            waiter: ?*ReadinessWait,
            result: anyerror!bool = error.BrowserGone,
            fn run(ctx: ?*anyopaque, b: *Browser) void {
                const c: *@This() = @ptrCast(@alignCast(ctx.?));
                const before = b.traversableState(c.tab);
                c.result = b.traverseHistoryByDelta(c.tab, c.delta);
                if (!(c.result catch return)) return;
                if (c.waiter) |waiter| waiter.list(before) catch |err| {
                    c.result = err;
                };
            }
        };
        const waiter: ?*ReadinessWait = if (options.wait == .none) null else try .create(self, tab, options.wait, null);
        defer if (waiter) |w| w.release();
        var start_call: Start = .{ .tab = tab, .delta = delta, .waiter = waiter };
        try self.callNavigation("traverseHistoryAndWait", tab, &start_call, Start.run);
        if (!try start_call.result) return false;
        if (waiter) |w| _ = try self.waitForReadiness("traverseHistoryAndWait", w, options.timeout_ms);
        return true;
    }

    /// Tab `tab`'s active document's URL, OWNED by `allocator`.
    pub fn tabUrl(self: *BrowserHost, allocator: std.mem.Allocator, tab: Browser.TabId) ![]u8 {
        const Call = struct {
            allocator: std.mem.Allocator,
            tab: Browser.TabId,
            result: anyerror![]u8 = error.BrowserGone,
            fn run(ctx: ?*anyopaque, b: *Browser) void {
                const c: *@This() = @ptrCast(@alignCast(ctx.?));
                c.result = b.traversableUrl(c.allocator, c.tab);
            }
        };
        var c: Call = .{ .allocator = allocator, .tab = tab };
        try self.callNamed("tabUrl", &c, Call.run);
        return c.result;
    }

    /// What `evaluate` answers: `json` OWNED by the allocator it was given.
    pub const EvaluateResult = struct {
        kind: @FieldType(Browser.EvaluateResult, "kind"),
        json: []u8,

        pub fn deinit(self: EvaluateResult, allocator: std.mem.Allocator) void {
            allocator.free(self.json);
        }
    };

    /// Browser.evaluateInTab on the Browser's thread, waiting for its answer
    /// - with `await_promise`, until its promise settles (as long as
    /// `timeout_ms`: error.Timeout; the evaluation's answer, when it comes,
    /// is then dropped). error.WrongThread on the Browser's own thread (a
    /// listener), as `call`: it would wait for itself.
    pub fn evaluate(self: *BrowserHost, allocator: std.mem.Allocator, tab: Browser.TabId, source: []const u8, options: Browser.EvaluateOptions, timeout_ms: u64) !EvaluateResult {
        // Posted to the thread that would wait for it, the evaluation never
        // ran before `timeout_ms` passed - 30 s of the Browser's thread
        // blocked in an event callback, then error.Timeout (GitHub #540).
        if (self.isBrowserThread()) return error.WrongThread;
        const waiter = try self.allocator.create(EvaluationWaiter);
        const copy = self.allocator.dupe(u8, source) catch |err| {
            self.allocator.destroy(waiter);
            return err;
        };
        waiter.* = .{ .host = self, .result_allocator = allocator, .tab = tab, .source = copy, .options = options };
        // Two holders: this caller, and the evaluation (released when its
        // callback ran, or when it was dropped unrun).
        waiter.refs.store(2, .monotonic);
        defer waiter.release();
        if (!self.post(waiter, EvaluationWaiter.start, EvaluationWaiter.dropUnrun)) return error.BrowserGone;
        if (!self.waitAnswer("evaluate", &waiter.done, timeout_ms)) {
            waiter.abandoned.store(true, .release);
            return error.Timeout;
        }
        return waiter.result;
    }

    // ========================================================================
    // Internals
    // ========================================================================

    /// Wait until `waiter`'s tab shows a document other than the one before with the
    /// readiness that it asks for, or it stops navigating without one (a 204,
    /// a download; a navigation that failed to an error page made a
    /// document). Checked on the Browser's thread between the loop's turns
    /// (`goalMet`), so no check waits for a poll interval; error.Timeout
    /// after `timeout_ms`. With `answer`, the tab's active document's URL
    /// once it is met, read in that same step (`checkReadinessWaits`) and
    /// OWNED by `answer`; null without.
    fn waitForReadiness(self: *BrowserHost, name: [:0]const u8, waiter: *ReadinessWait, timeout_ms: u64) !?[]u8 {
        if (!self.waitAnswer(name, &waiter.done, self.followTab(waiter, timeout_ms))) {
            waiter.abandoned.store(true, .release);
            return error.Timeout;
        }
        try waiter.result;
        // The caller's now: `release` frees it only for a caller that gave up.
        defer waiter.landed = null;
        return waiter.landed;
    }

    /// Wait for `waiter` as long as its tab is on its way, for `timeout_ms` at most, and look after the page that is left:
    /// one of its scripts may begin to run without end once the navigation has started, where `watchHang` looks no more, and
    /// the next page then comes to a thread that never takes it. A look goes ahead of what the page has
    /// queued; where it has not got there in `BrowserConfig.busy_ms`, that page's script is stopped, and none of the
    /// page that has come, nor of one that stays. (A dialog that opens there has answered `waiter`.) What is left of `timeout_ms`.
    fn followTab(self: *BrowserHost, waiter: *ReadinessWait, timeout_ms: u64) u64 {
        const document = (waiter.before orelse return timeout_ms).document_generation;
        const started = platform.monotonicNow().ns;
        var wait_ms: u64 = follow_ms;
        while (true) {
            var left = timeLeft(started, timeout_ms);
            if (left == 0 or waitSignal(&waiter.done, @min(left, wait_ms))) return left;
            const look = Look.create(self, waiter.tab) catch return left;
            defer look.release();
            if (!self.postUrgent(look, Look.run, Look.drop)) return left;
            wait_ms = 0;
            while (true) {
                left = timeLeft(started, timeout_ms);
                if (left == 0 or waitSignal(&waiter.done, @min(left, @as(u64, self.config.busy_ms)))) return left;
                if (look.done.isSet()) break;
                self.abortDocumentScript(waiter.tab, document);
                var renewed_ms: i64 = 0;
                while (renewed_ms < abort_renew_for_ms and !look.done.isSet()) : (renewed_ms += abort_renew_ms) {
                    if (waitSignal(&waiter.done, abort_renew_ms)) return timeLeft(started, timeout_ms);
                    if (!self.renewTabAbort(waiter.tab)) break;
                }
            }
            if (!look.navigating or look.document != document) return timeLeft(started, timeout_ms);
        }
    }

    fn timeLeft(started_ns: u64, timeout_ms: u64) u64 {
        return timeout_ms -| (platform.monotonicNow().ns -| started_ns) / std.time.ns_per_ms;
    }

    /// What tab `tab` shows, and whether it is on its way to another page: the caller's, and the Browser's thread's
    /// until it has looked.
    const Look = struct {
        host: *BrowserHost,
        tab: Browser.TabId,
        /// Written before `done`. A Browser that has gone has no tab on its way.
        document: u64 = 0,
        navigating: bool = false,
        done: Signal = .{},
        refs: std.atomic.Value(u32) = .init(2),

        fn create(host: *BrowserHost, tab: Browser.TabId) std.mem.Allocator.Error!*Look {
            const self = try host.allocator.create(Look);
            self.* = .{ .host = host, .tab = tab };
            return self;
        }

        fn release(self: *Look) void {
            if (self.refs.fetchSub(1, .acq_rel) == 1) self.host.allocator.destroy(self);
        }

        fn run(ctx: ?*anyopaque, b: *Browser) void {
            const self: *Look = @ptrCast(@alignCast(ctx.?));
            if (b.traversableState(self.tab)) |state| {
                self.document = state.document_generation;
                self.navigating = state.navigating;
            }
            drop(ctx);
        }

        fn drop(ctx: ?*anyopaque) void {
            const self: *Look = @ptrCast(@alignCast(ctx.?));
            self.done.set();
            self.release();
        }
    };

    fn readinessMet(b: *Browser, tab: Browser.TabId, before: ?Browser.TraversableState, wait: Readiness) !bool {
        const state = b.traversableState(tab) orelse return error.NoSuchTab;
        if (state.navigating) return false;
        const changed = if (before) |old| old.document != state.document or old.document_generation != state.document_generation else true;
        // No navigation under way and the same document: it ended without
        // a new one.
        if (!changed) return true;
        return switch (wait) {
            .none => true,
            .complete => state.loaded,
            .interactive => blk: {
                const window = b.traversableWindow(tab) orelse break :blk true;
                const document = @import("interfaces").Window.get_document(window) catch break :blk true;
                const ready = @import("interfaces").Document.get_readyState(document) catch break :blk true;
                break :blk ready != ._loading_;
            },
        };
    }

    /// The Browser's events, on its thread: a dialog opening on a tab ends
    /// the readiness waits and evaluations its callers wait on, with
    /// error.UserPromptOpen - the thread is paused on the dialog until a host
    /// answers it, and a caller that waited on would wait for itself (W3C
    /// WebDriver: a command whose script or navigation opened a prompt
    /// returns, and the prompt is handled by the next).
    fn hostEvent(context: *anyopaque, event: *const @import("host_events.zig").Event) void {
        const self: *BrowserHost = @ptrCast(@alignCast(context));
        switch (event.*) {
            .dialog_opening => |opening| self.promptOpened(opening.tab),
            else => {},
        }
    }

    fn promptOpened(self: *BrowserHost, tab: Browser.TabId) void {
        var i: usize = 0;
        while (i < self.readiness_waits.items.len) {
            const waiter = self.readiness_waits.items[i];
            if (waiter.tab != tab) {
                i += 1;
                continue;
            }
            _ = self.readiness_waits.swapRemove(i);
            waiter.result = error.UserPromptOpen;
            waiter.done.set();
            waiter.release();
        }
        for (self.evaluations.items) |waiter| {
            if (waiter.tab != tab or waiter.abandoned.load(.acquire)) continue;
            // Its answer, when the script ends after the dialog, is dropped.
            waiter.result = error.UserPromptOpen;
            waiter.abandoned.store(true, .release);
            waiter.done.set();
        }
    }

    /// Whether this is the Browser's thread.
    pub fn isOnThread(self: *const BrowserHost) bool {
        return self.browser_thread.load(.acquire) == currentThreadId();
    }

    pub const TurnHook = struct {
        context: *anyopaque,
        run: *const fn (context: *anyopaque, b: *Browser) void,
    };

    /// The spin's goal, asked between the loop's turns: the readiness waits
    /// checked, then whether the host asked the loop to stop.
    fn goalMet(context: *anyopaque) bool {
        const self: *BrowserHost = @ptrCast(@alignCast(context));
        if (self.readiness_waits.items.len > 0) self.checkReadinessWaits();
        // A crashed Browser's loop runs nothing more: its end is next.
        if (self.browser_ptr) |b| {
            if (b.crashed() != null) return true;
            if (self.turn_hook) |hook| hook.run(hook.context, b);
        }
        return self.stop_requested;
    }

    /// Why the Browser crashed (Browser.crashed), once its thread has seen
    /// it - from then on its tabs are gone and every command fails with
    /// error.BrowserGone - or null. Any thread.
    pub fn crashReason(self: *const BrowserHost) ?Browser.CrashReason {
        const raw = self.crash.load(.acquire);
        if (raw == 0) return null;
        return @fromBackingInt(@intCast(raw - 1));
    }

    fn checkReadinessWaits(self: *BrowserHost) void {
        const b = self.browser_ptr orelse return;
        var i: usize = 0;
        while (i < self.readiness_waits.items.len) {
            const waiter = self.readiness_waits.items[i];
            const finished: bool = if (waiter.abandoned.load(.acquire)) true else if (readinessMet(b, waiter.tab, waiter.before, waiter.wait)) |met| met else |err| blk: {
                waiter.result = err;
                break :blk true;
            };
            if (!finished) {
                i += 1;
                continue;
            }
            _ = self.readiness_waits.swapRemove(i);
            // The answer, read in the step that met the wait: a command
            // posted for it later would wait behind the page's next task
            // (GH #645).
            if (waiter.answer) |allocator| answer: {
                if (waiter.abandoned.load(.acquire)) break :answer;
                waiter.result catch break :answer;
                waiter.landed = b.traversableUrl(allocator, waiter.tab) catch |err| {
                    waiter.result = err;
                    break :answer;
                };
            }
            waiter.done.set();
            waiter.release();
        }
    }

    /// The Browser ends: every readiness wait still listed is told so.
    fn endReadinessWaits(self: *BrowserHost) void {
        while (self.readiness_waits.pop()) |waiter| {
            waiter.result = error.BrowserGone;
            waiter.done.set();
            waiter.release();
        }
        self.readiness_waits.deinit(self.allocator);
    }

    /// A caller's wait for a call's answer (`evaluate`, `waitForReadiness`):
    /// `timeout_ms` of real time - or, in a test build whose test set
    /// `test_give_up`, the test's give-up (`waitWhileWorking`), recorded
    /// under `name` (`noteGaveUp`).
    fn waitAnswer(self: *BrowserHost, name: [:0]const u8, signal: *Signal, timeout_ms: u64) bool {
        if (comptime builtin.is_test) if (self.test_give_up) |give_up| {
            const gave_up = self.waitWhileWorking(name, signal, give_up) orelse return true;
            self.noteGaveUp(name, give_up, gave_up);
            return false;
        };
        return waitSignal(signal, timeout_ms);
    }

    /// Why a test's wait gave up (`waitWhileWorking`), test builds only.
    const TestGaveUpAt = struct {
        why: TestGaveUp,
        waited_ms: u64,
        /// The longest stretch the thread was neither runnable nor using CPU.
        longest_quiet_ms: u64,
        /// The judged window, in ms (the stopped verdict's).
        window_ms: u64,
        /// The thread's last reading.
        state: ?TestThreadState,
    };

    /// Record that call `name` gave up (`gave_up`), test builds only: the
    /// test reads which (`test_gave_up_call`) and why (`test_gave_up`), the
    /// census its note, and the log names the call and the Browser thread's
    /// state (GH #683).
    fn noteGaveUp(self: *BrowserHost, name: [:0]const u8, give_up: TestGiveUp, gave_up: TestGaveUpAt) void {
        comptime if (!builtin.is_test) @compileError("BrowserHost.noteGaveUp is a test build's (GH #616, #683)");
        self.test_gave_up_call.store(name.ptr, .release);
        self.test_gave_up.store(gave_up.why, .release);
        const last = gave_up.state;
        switch (gave_up.why) {
            .no => {},
            .stopped => {
                if (give_up.note) |note| note(.{ .outcome = .stopped, .waited_ms = gave_up.waited_ms, .longest_quiet_ms = gave_up.longest_quiet_ms, .state = last });
                log.warn("BrowserHost.{s} gave up after {d} ms: over the last {d} ms the Browser's thread used at most 1% CPU and was runnable in at most 1 look in 10 - it stopped (its last reading: runnable {?}, CPU time {?d} ns)", .{ name, gave_up.waited_ms, gave_up.window_ms, if (last) |l| l.runnable else null, if (last) |l| l.cpu_ns else null });
            },
            .limit => {
                if (give_up.note) |note| note(.{ .outcome = .limit, .waited_ms = gave_up.waited_ms, .longest_quiet_ms = gave_up.longest_quiet_ms, .state = last });
                log.warn("BrowserHost.{s} gave up after {d} ms, the whole limit: the Browser's thread worked without answering (its last reading: runnable {?}, CPU time {?d} ns)", .{ name, gave_up.waited_ms, if (last) |l| l.runnable else null, if (last) |l| l.cpu_ns else null });
            },
        }
    }

    /// Test builds (GH #616): wait for `signal` while the Browser's thread
    /// works - it is runnable, or it uses more than a quiet thread's share
    /// of CPU (`TestWorkWatch`, which a test's wait on a page's progress
    /// shares) - and give up once it has done neither for `give_up.quiet_ms` (it
    /// stopped: blocked, or waiting for what will not come), or once
    /// `give_up.limit_ms` have passed in all (it works and never answers).
    /// Null once `signal` is set; else why it gave up (`TestGaveUpAt`),
    /// which the caller records (`noteGaveUp`) once it has let the call go.
    /// A starved host makes one unit of the
    /// Browser's work last most of a minute (lane flk613's census: 'busy
    /// page 2' at background QoS, the loop inside one rendering update for
    /// the whole 30 s of the two calls that gave up), so neither the wall
    /// clock nor a count of the loop's tasks tells slow from stopped; the
    /// thread's own state does. Chromium's GPU watchdog grants more time
    /// while its watched thread has used less CPU time than a timeout
    /// (gpu/ipc/service/gpu_watchdog_thread.cc, GpuWatchdogThread::
    /// WatchedThreadNeedsMoreThreadTime) and caps the grants
    /// (kMaxCountOfMoreGpuThreadTimeAllowed); Gecko's hang monitor counts a
    /// hang from the thread's last activity, ignores one whose own timer
    /// fired late - "the machine is not scheduling tasks correctly" - and
    /// ends at a permahang limit (toolkit/components/backgroundhangmonitor/
    /// BackgroundHangMonitor.cpp, BackgroundHangThread::Notify). A thread
    /// whose state cannot be read counts as working: the whole limit still
    /// ends the wait.
    fn waitWhileWorking(self: *BrowserHost, name: [:0]const u8, signal: *Signal, give_up: TestGiveUp) ?TestGaveUpAt {
        const slice_ns: u64 = 100 * std.time.ns_per_ms;
        var watch: TestWorkWatch = .start(self, give_up);
        while (true) {
            if (signal.waitTimeout(slice_ns)) break;
            const verdict = watch.look(false);
            const why: TestGaveUp = switch (verdict) {
                .working, .quiet => continue,
                .stopped => .stopped,
                .limit => .limit,
            };
            if (signal.isSet()) break;
            return .{ .why = why, .waited_ms = watch.waitedMs(), .longest_quiet_ms = watch.longestQuietMs(), .window_ms = watch.windowMs(), .state = watch.last };
        }
        // An answer that came after more than one quiet limit: what the
        // thread's state kept going (the census that proves the give-up
        // reads these). The answer's moment is the last look.
        watch.looked_at = platform.monotonicNow().ns;
        if (watch.waitedMs() >= give_up.quiet_ms) {
            const last = watch.last;
            if (give_up.note) |note| note(.{ .outcome = .answered_late, .waited_ms = watch.waitedMs(), .longest_quiet_ms = watch.longestQuietMs(), .state = last });
            log.warn("BrowserHost.{s} was answered after {d} ms, past its quiet limit of {d} ms: the Browser's thread kept working (its longest quiet stretch {d} ms, runnable {?}, its CPU time {?d} ns)", .{ name, watch.waitedMs(), give_up.quiet_ms, watch.longestQuietMs(), if (last) |l| l.runnable else null, if (last) |l| l.cpu_ns else null });
        }
        return null;
    }

    /// Block until `signal` is set, at most `timeout_ms` (real time):
    /// whether it was.
    fn waitSignal(signal: *Signal, timeout_ms: u64) bool {
        const deadline = platform.monotonicNow().ns +| timeout_ms *| std.time.ns_per_ms;
        while (true) {
            const now = platform.monotonicNow().ns;
            if (now >= deadline) return signal.isSet();
            if (signal.waitTimeout(deadline - now)) return true;
        }
    }

    fn threadMain(context: ?*anyopaque) callconv(.c) void {
        const self: *BrowserHost = @ptrCast(@alignCast(context.?));
        self.browser_thread.store(currentThreadId(), .release);
        // The thread's last act, whatever path it ends by: `waitEnded`.
        defer self.ended.set();
        const b = Browser.init(self.allocator, self.config) catch |err| {
            self.start_error = err;
            self.started.set();
            return;
        };
        self.browser_ptr = b;
        const loop = b.event_loop orelse {
            b.deinit();
            self.browser_ptr = null;
            self.start_error = error.NotInitialized;
            self.started.set();
            return;
        };
        self.sink = loop.taskSink().retain();
        loop.owner = .{ .context = self, .ask = askWhoEnds };
        // This thread's goal (`goalMet`: readiness waits, the stop command)
        // moves only with the loop's tasks and posts: an idle turn sleeps to
        // the loop's next wake-up, as every loop's does (GH #138, #201).
        // Aborts may reach the agent from now on, until it is retired below,
        // and so may the host's kill (`endPages`).
        if (b.agent) |agent| {
            self.script_abort.publish(agent, loop.browser_clock, &loop.tasks_ended);
            self.script_abort.publishKill(&b.agent_host.killed, &b.agent_host.crash_asked);
            // What the thread waits in with a script of its own on the stack
            // ends with the script.
            self.script_abort.blocking.aborted = .{ .context = &self.script_abort, .ask = ScriptAbort.abortsWaiting };
            b.agent_host.fetches.blocking = &self.script_abort.blocking;
        }
        self.scope = b.scope;
        self.pause = b.scope.of(runtime.BrowserPause) catch null;
        if (self.pause) |pause| self.beside.begin(pause);
        // A dialog that opens ends the waits of its tab's callers (WebDriver:
        // a navigation or a script that opened a prompt returns while it is
        // open).
        b.addListener(.{ .context = self, .on_event = hostEvent }) catch {};
        self.started.set();
        // HTML "spin the event loop" for the Browser's life: its turns run -
        // tasks, timers, the network, posted commands, microtask checkpoints
        // - until the stop command. A turn blocks in the loop's own wait
        // (TaskSink.waitForWork), which a posted command wakes.
        while (!self.stop_requested and b.crashed() == null) {
            _ = b.spinEventLoopUntil(.{ .context = self, .met = goalMet }, std.math.maxInt(u32)) catch |err| {
                if (err == error.RendererCrashed) break;
                log.err("the Browser's loop stopped: {}", .{err});
                break;
            };
        }
        // The Browser is this thread's to end, unless the program's end has gone on without it: then nothing of
        // it is touched any more, for others may be at it.
        askWhoEnds(self);
        if (self.end_of.load(.acquire) == .left_behind) return;
        // A crash (GH #418): the Browser's window agent was killed at its
        // memory limit, and every tab of it is gone with it - as a Chrome
        // renderer process's crash takes the tabs it ran. Its listeners hear
        // it while its tabs are still listed (CDP: Inspector.targetCrashed,
        // Target.targetCrashed); then the Browser ends below, as at a stop:
        // no script of it runs, everything it held is freed, and the
        // commands still queued or posted later are dropped (BrowserGone).
        // The host's kill (`endPages`: a shutdown, GH #161) ends it the same
        // way and announces nothing: a renderer terminated at shutdown is
        // no crash (Chrome's RESULT_CODE_NORMAL_EXIT).
        if (b.crashed()) |reason| {
            self.crash.store(@as(u8, @backingInt(reason)) + 1, .release);
            _ = b.announceCrash();
        } else _ = b.announceEndedByHost();
        // The Browser's end: the readiness waits told, every tab closed, its
        // loop's inbox closed - commands still queued dropped (their callers
        // told) - on this thread.
        self.endReadinessWaits();
        b.removeListener(.{ .context = self, .on_event = hostEvent });
        // Other threads reach the scope and the pause no more: they end with
        // the Browser below (`end_lock`).
        {
            self.lockEnd();
            defer self.unlockEnd();
            self.scope = null;
            self.pause = null;
        }
        self.beside.end();
        self.engine_trace.drop(b);
        self.browser_ptr = null;
        // No abort reaches the agent from now on: it goes with the Browser.
        self.script_abort.retire();
        // The Browser's end answers the evaluations still pending
        // (failPendingEvaluations -> EvaluationWaiter.answered), which take
        // themselves off `evaluations`: the list outlives it.
        const has_left = self.leaves.load(.acquire);
        if (has_left) b.leave() else b.deinit();
        self.evaluations.deinit(self.allocator);
        if (has_left) if (self.last) |last| last.run(last.context);
    }

    const EndOf = enum(u8) { undecided, its_thread, left_behind };

    /// EventLoop.Owner.ask, on the Browser's thread, which is out of the page's script for good: the Browser is
    /// this thread's to end from here on, by one exchange with `leaveBehindIfStuck`. Where that was first, it is
    /// at the loop's queues now, and this thread stands until it is through. (It goes home then, for a test that
    /// joins it. In a program it hardly gets there: the process ends.)
    fn askWhoEnds(context: *anyopaque) void {
        const self: *BrowserHost = @ptrCast(@alignCast(context));
        const decided = self.end_of.cmpxchgStrong(.undecided, .its_thread, .acq_rel, .acquire) orelse return self.out_of_loop.set();
        if (decided == .left_behind) self.ended.wait();
    }

    /// How long the Browser's thread has, from `endPages` on, for coming out of a script that was stopped:
    /// nothing in a page takes time then. Far shorter than who asked the program to end waits, however many
    /// such pages there are, for all of them are asked at once.
    pub const stuck_after_ms: u64 = 2000;

    /// After `endPages`, for a host whose process ends behind it (`endsWithProcess`): whether its
    /// Browser's thread is one that nothing brings out of its script. V8 takes every check for a request
    /// to stop out of some loops (GitHub #1613), and such a loop ends with the process alone. The end
    /// goes on without that thread: whoever waits for what it was asked hears that the Browser is gone,
    /// and what the pages have kept is written, from here, by the Profile's own threads. (What the loop's
    /// own task wrote to localStorage before the loop is not among it: that is handed over when a task
    /// ends or waits.) Chrome, Firefox and Safari end the page's process there. Any thread but the
    /// Browser's; it waits, up to `stuck_after_ms`, and answers the same afterwards.
    pub fn leaveBehindIfStuck(self: *BrowserHost) bool {
        if (!self.leaves.load(.acquire) or self.start_error != null) return false;
        self.endPages();
        const until_ns = self.pages_asked_ns.load(.acquire) + stuck_after_ms * std.time.ns_per_ms;
        if (!waitSignal(&self.out_of_loop, (until_ns -| platform.monotonicNow().ns) / std.time.ns_per_ms)) {
            if (self.end_of.cmpxchgStrong(.undecided, .left_behind, .acq_rel, .acquire) == null) {
                log.warn("a page's script cannot be stopped: the browser ends without it", .{});
                // What is kept comes first: nothing below may be in its way.
                if (self.config.profile) |profile| profile.writeBesideStuckPage();
                const b = self.browser_ptr.?;
                if (b.event_loop) |loop| loop.leave();
                self.answerCallsUnderWay();
                {
                    self.lockEnd();
                    defer self.unlockEnd();
                    if (self.pause) |messages| messages.close();
                }
                self.ended.set();
            }
        }
        return self.end_of.load(.acquire) == .left_behind;
    }

    /// For the Browser's thread, which stands in a command for good: whoever waits for it is told that the
    /// Browser is gone. Should the command's script end after all before the process does, the command may still
    /// write to its caller's `ctx`: who lets the thread go on, as a test does, keeps that.
    fn answerCallsUnderWay(self: *BrowserHost) void {
        var under_way = self.called.swap(null, .acq_rel);
        while (under_way) |command| {
            under_way = command.outer;
            command.gone = true;
            // The caller goes on, and the command with its stack.
            command.done.set();
        }
    }

    /// The process ends right behind this host's: its thread leaves the
    /// Browser (Browser.leave), and takes nothing apart. Any thread, right
    /// before `endPages` or `stop`, and not sooner: a Browser that crashed
    /// ends on its thread too, and the process goes on.
    pub fn endsWithProcess(self: *BrowserHost) void {
        self.leaves.store(true, .release);
    }

    /// `endsWithProcess` and `endPages` for a process that nobody but the Browser's thread ends: `last` is
    /// the last that it does, once it has left. (Not where the Browser is stuck, whose process others end.)
    pub fn leavesAnd(self: *BrowserHost, last: Last) void {
        self.last = last;
        self.endsWithProcess();
        self.endPages();
    }

    pub const Last = struct {
        context: *anyopaque,
        run: *const fn (context: *anyopaque) void,
    };

    /// Stop the script tab `tab` is running, if it is running one now -
    /// never another tab's (HTML 8.1.4.5 "abort a running script"; CDP's
    /// Target.closeTarget, Page.navigate and Runtime.terminateExecution on a
    /// tab whose script never returns: GH #130). Any thread; returns at once.
    /// A tab that runs nothing now is left alone: the request is dropped by
    /// the interrupt that finds another tab's script, or by the settle task
    /// once the thread is between tasks. A no-op once the Browser has ended.
    pub fn abortTabScript(self: *BrowserHost, tab: Browser.TabId) void {
        self.requestAbort(tab, null);
    }

    /// `abortTabScript` while `tab` is on its way from `document` (`Browser.TraversableState.document_generation`): a script of
    /// the page that has come meanwhile goes on, and one of a page that stays. Any thread; returns at once.
    pub fn abortDocumentScript(self: *BrowserHost, tab: Browser.TabId, document: u64) void {
        self.requestAbort(tab, document);
    }

    /// `abortTabScript` for one who closes the tab, and whose patience with it is over: with the script that keeps its page from being asked whether
    /// it may go, or from its end, and with the page as soon as it has had `page_has_ms` for the one or the other (runtime.BrowserScope.Leaving). Then the
    /// listener that runs is stopped, and none begins behind it. Asked again (`abort_renew_ms`) until the tab has gone (GitHub #2191).
    /// `since_ns`: when the tab's end was asked for (the monotonic clock, which the processes of a machine share). Who asks hears later than the page's
    /// scripts go on that its user has let it stay, and what is asked in between is for none of them (GitHub #2240).
    pub fn abortTabEnd(self: *BrowserHost, tab: Browser.TabId, page_has_ms: i64, since_ns: u64) void {
        const sink = self.sink orelse return;
        self.script_abort.requestEnd(tab, page_has_ms, since_ns, sink);
    }

    /// What `abortTabScript` was asked for `tab` until now is over: the scripts that run from here on are others. Any thread; the
    /// Browser's, as the tab's page is asked whether it may go, or begins to end (GitHub #1549).
    pub fn forgetTabAbort(self: *BrowserHost, tab: Browser.TabId) void {
        self.script_abort.forget(tab);
    }

    /// Stop whatever script runs now, whichever tab's: the Browser is about
    /// to go (CDP's disposeBrowserContext, the server's stop).
    pub fn abortAnyScript(self: *BrowserHost) void {
        self.requestAbort(ScriptAbort.any_tab, null);
    }

    /// Interrupt the running script again for `tab`'s abort, while that
    /// abort is still undecided - one the interrupt found waiting for a
    /// microtask checkpoint (`ScriptAbort.Decision.wait`). False, asking
    /// nothing, once it is decided or settled: a renewal never asks anew.
    /// Any thread; the requester renews it until then (DevTools'
    /// Server.watchAbort).
    pub fn renewTabAbort(self: *BrowserHost, tab: Browser.TabId) bool {
        return self.script_abort.renewTab(tab);
    }

    fn requestAbort(self: *BrowserHost, tab: Browser.TabId, document: ?u64) void {
        const sink = self.sink orelse return;
        self.script_abort.requestTab(tab, document, sink);
    }

    fn lockEnd(self: *BrowserHost) void {
        std.Io.Threaded.mutexLockUncancelable(&self.end_lock);
    }

    fn unlockEnd(self: *BrowserHost) void {
        std.Io.Threaded.mutexUnlock(&self.end_lock);
    }

    fn stopTask(data: ?*anyopaque) void {
        const self: *BrowserHost = @ptrCast(@alignCast(data.?));
        self.stop_requested = true;
    }

    fn ignoreDrop(data: ?*anyopaque) void {
        _ = data;
    }

    fn currentThreadId() u64 {
        return @intCast(std.Thread.getCurrentId());
    }

    /// A `post`ed command, or a session message.
    const PostedCommand = struct {
        host: *BrowserHost,
        ctx: ?*anyopaque,
        run: *const fn (ctx: ?*anyopaque, b: *Browser) void,
        drop: *const fn (ctx: ?*anyopaque) void,
        /// Of one that goes beside dialogs: whether it may (runtime.BrowserPause.Ready).
        ready: runtime.BrowserPause.Ready = runtime.BrowserPause.always,
        /// Whoever runs it or drops it, and each turn that it has.
        holders: std.atomic.Value(u32) = .init(1),

        fn isReady(data: ?*anyopaque) bool {
            const self: *const PostedCommand = @ptrCast(@alignCast(data.?));
            return self.ready(self.ctx);
        }
        fn letGo(self: *PostedCommand) void {
            if (self.holders.fetchSub(1, .acq_rel) == 1) self.host.allocator.destroy(self);
        }

        fn runTask(data: ?*anyopaque) void {
            const self: *PostedCommand = @ptrCast(@alignCast(data.?));
            defer self.letGo();
            if (self.host.browser_ptr) |b| self.run(self.ctx, b) else self.drop(self.ctx);
        }

        fn dropTask(data: ?*anyopaque) void {
            const self: *PostedCommand = @ptrCast(@alignCast(data.?));
            defer self.letGo();
            self.drop(self.ctx);
        }

        /// A turn of this session message in the loop.
        fn turn(self: *PostedCommand, comptime takes: fn (data: ?*anyopaque) void) runtime.task_sink.CrossThreadTask {
            _ = self.holders.fetchAdd(1, .monotonic);
            return .{ .run = takes, .drop = dropTurn, .data = self, .source = .internal };
        }

        /// The session messages queued up to this one run, in order. Where it has run by then - in a pause, or with a navigation's, which
        /// goes ahead of the thread's tasks - its turn is nobody's: one that came later waits for its own, behind the tasks that came
        /// before it (GitHub #2204).
        fn runTurn(data: ?*anyopaque) void {
            const self: *PostedCommand = @ptrCast(@alignCast(data.?));
            defer self.letGo();
            const pause = self.host.pause orelse return;
            while (pause.takeMessageUpTo(self)) |message| message.run(message.data);
        }

        /// The turn that a client's input has beside its own, in front of what the page's scheduler has raised.
        fn runTurnBeforeRaised(data: ?*anyopaque) void {
            const self: *PostedCommand = @ptrCast(@alignCast(data.?));
            const loop = if (self.host.browser_ptr) |b| b.event_loop else null;
            if (loop != null and loop.?.hasRaised()) runTurn(data) else self.letGo();
        }

        fn dropTurn(data: ?*anyopaque) void {
            const self: *PostedCommand = @ptrCast(@alignCast(data.?));
            self.letGo();
        }
    };

    /// A `call`ed command, on its caller's stack until `done`.
    const CalledCommand = struct {
        host: *BrowserHost,
        ctx: ?*anyopaque,
        run: *const fn (ctx: ?*anyopaque, b: *Browser) void,
        /// The command that this one runs in, if any (`called`).
        outer: ?*CalledCommand = null,
        done: Signal = .{},
        gone: bool = false,

        fn runTask(data: ?*anyopaque) void {
            const self: *CalledCommand = @ptrCast(@alignCast(data.?));
            const host = self.host;
            const b = host.browser_ptr orelse return dropTask(data);
            const outer = host.called.load(.monotonic);
            self.outer = outer;
            host.called.store(self, .release);
            self.run(self.ctx, b);
            // Taken: the program ends without this thread, its caller has its answer, and the command is no more.
            if (host.called.cmpxchgStrong(self, outer, .acq_rel, .monotonic) != null) return;
            self.done.set();
        }

        fn dropTask(data: ?*anyopaque) void {
            const self: *CalledCommand = @ptrCast(@alignCast(data.?));
            self.gone = true;
            self.done.set();
        }
    };

    /// A test build's `call`ed command (GH #683; `callShared`): shared by
    /// its caller, who may abandon it while it is still queued, and its
    /// task, reference-counted as `EvaluationWaiter` is. The last holder
    /// frees it. `ctx` is on the caller's stack: the task runs `run` only
    /// once it has taken the command from `queued` to `running`, which an
    /// abandoned command never is.
    const SharedCommand = struct {
        host: *BrowserHost,
        ctx: ?*anyopaque,
        run: *const fn (ctx: ?*anyopaque, b: *Browser) void,
        done: Signal = .{},
        gone: bool = false,
        refs: std.atomic.Value(u32) = .init(0),
        state: std.atomic.Value(State) = .init(.queued),

        const State = enum(u8) { queued, running, abandoned };

        fn release(self: *SharedCommand) void {
            comptime if (!callSharesCommand(builtin.is_test)) @compileError("BrowserHost.SharedCommand is a test build's (GH #683)");
            if (self.refs.fetchSub(1, .acq_rel) != 1) return;
            self.host.allocator.destroy(self);
        }

        /// Whether the task may touch the caller's `ctx`: false once the
        /// caller abandoned the command.
        fn take(self: *SharedCommand) bool {
            return self.state.cmpxchgStrong(.queued, .running, .acq_rel, .acquire) == null;
        }

        fn runTask(data: ?*anyopaque) void {
            const self: *SharedCommand = @ptrCast(@alignCast(data.?));
            defer self.release();
            if (!self.take()) return;
            if (self.host.browser_ptr) |b| self.run(self.ctx, b) else self.gone = true;
            self.done.set();
        }

        fn dropTask(data: ?*anyopaque) void {
            const self: *SharedCommand = @ptrCast(@alignCast(data.?));
            defer self.release();
            if (!self.take()) return;
            self.gone = true;
            self.done.set();
        }
    };

    /// One `evaluate`: shared by its caller, who may stop waiting
    /// (`abandoned`), and the evaluation on the Browser's thread, whose
    /// answer may come from a promise reaction much later.
    const EvaluationWaiter = struct {
        host: *BrowserHost,
        result_allocator: std.mem.Allocator,
        tab: Browser.TabId,
        /// OWNED (the host's allocator): the caller may stop waiting before
        /// the evaluation starts.
        source: []u8,
        options: Browser.EvaluateOptions,
        refs: std.atomic.Value(u32) = .init(0),
        abandoned: std.atomic.Value(bool) = .init(false),
        done: Signal = .{},
        result: anyerror!EvaluateResult = error.BrowserGone,

        fn release(self: *EvaluationWaiter) void {
            if (self.refs.fetchSub(1, .acq_rel) != 1) return;
            if (self.result) |r| {
                if (self.abandoned.load(.acquire)) r.deinit(self.result_allocator);
            } else |_| {}
            self.host.allocator.free(self.source);
            self.host.allocator.destroy(self);
        }

        fn start(ctx: ?*anyopaque, b: *Browser) void {
            const self: *EvaluationWaiter = @ptrCast(@alignCast(ctx.?));
            self.host.evaluations.append(self.host.allocator, self) catch {};
            b.evaluateInTab(self.tab, self.source, self.options, .{ .context = self, .done = answered });
        }

        fn answered(context: *anyopaque, result: anyerror!Browser.EvaluateResult) void {
            const self: *EvaluationWaiter = @ptrCast(@alignCast(context));
            defer self.release();
            for (self.host.evaluations.items, 0..) |item, i| {
                if (item != self) continue;
                _ = self.host.evaluations.swapRemove(i);
                break;
            }
            if (!self.abandoned.load(.acquire)) {
                self.result = if (result) |r|
                    if (self.result_allocator.dupe(u8, r.json)) |json| .{ .kind = r.kind, .json = json } else |err| err
                else |err|
                    err;
            }
            self.done.set();
        }

        fn dropUnrun(ctx: ?*anyopaque) void {
            const self: *EvaluationWaiter = @ptrCast(@alignCast(ctx.?));
            self.result = error.BrowserGone;
            self.done.set();
            self.release();
        }
    };

    /// One `navigate`/`reload` caller's wait for a readiness: shared by the
    /// caller, who may stop waiting (`abandoned`), and the Browser's list.
    const ReadinessWait = struct {
        host: *BrowserHost,
        tab: Browser.TabId,
        /// The tab's state before what is waited for began (`list`).
        before: ?Browser.TraversableState = null,
        wait: Readiness,
        /// The caller, and the Browser's list once it is there.
        refs: std.atomic.Value(u32) = .init(1),
        abandoned: std.atomic.Value(bool) = .init(false),
        done: Signal = .{},
        result: anyerror!void = {},
        /// Whose the answer is: the caller asked for the URL once the wait
        /// is met (`navigate`, `reload`); null, none.
        answer: ?std.mem.Allocator = null,
        /// The answer, OWNED by `answer`: the caller takes it, and the last
        /// holder frees one left behind by a caller that gave up.
        landed: ?[]u8 = null,

        fn release(self: *ReadinessWait) void {
            if (self.refs.fetchSub(1, .acq_rel) != 1) return;
            if (self.landed) |url| if (self.answer) |allocator| allocator.free(url);
            self.host.allocator.destroy(self);
        }

        /// The caller's, for `tab`.
        fn create(host: *BrowserHost, tab: Browser.TabId, wait: Readiness, answer: ?std.mem.Allocator) std.mem.Allocator.Error!*ReadinessWait {
            const self = try host.allocator.create(ReadinessWait);
            self.* = .{ .host = host, .tab = tab, .wait = wait, .answer = answer };
            return self;
        }

        /// On the Browser's thread, in the step that has started what is waited for,
        /// so that nothing of the page can run before it is there.
        fn list(self: *ReadinessWait, before: ?Browser.TraversableState) std.mem.Allocator.Error!void {
            self.before = before;
            try self.host.readiness_waits.append(self.host.allocator, self);
            _ = self.refs.fetchAdd(1, .monotonic);
        }
    };
};

/// Another thread stopping a tab's script that will not return (GH #130,
/// lane cdpworker1): CDP's Target.closeTarget, Page.navigate and
/// Runtime.terminateExecution on a looping tab, a context's end - HTML
/// 8.1.4.5 "abort a running script", aimed at one tab.
///
/// Every tab of a Browser runs on its thread and its agent, so an abort must
/// reach the script of the tab it is for and no other. A request names the
/// tab and interrupts the running script (engine.requestInterrupt, as
/// Blink's InspectorTaskRunner reaches a busy main thread with
/// v8::Isolate::RequestInterrupt: third_party/blink/renderer/core/
/// inspector/inspector_task_runner.cc; Chromium, BSD-3: the design, not the
/// code). On the Browser's thread, inside that script, the abort's own
/// interrupt (`interrupted`) reads its entry realm's tab and aborts it only when that tab
/// was asked for (engine.abortInterruptedScript: the abort lasts only as
/// long as the call it interrupted, so one that lands at the script's last
/// interrupt check never ends the next script - another tab's). A request
/// the interrupt does not find running is dropped there, or by the settle
/// task posted behind it, which runs once the thread is between tasks: an
/// abort asked for an idle tab ends nothing later (Chrome 157: an idle
/// Runtime.terminateExecution leaves the next evaluate alone,
/// tmp/probes/hungtab/result-chrome-2.txt).
///
/// The microtasks that a script leaves are a part of it: the checkpoint that
/// follows a script the abort ended - or was to end, and which returned before
/// its next interrupt check - runs in the same task, and a loop that one of
/// them comes to holds the thread as the script would have. So a request that
/// has met its script stays for the checkpoints of that task (`served`), and
/// for nothing after it (GitHub #903: the stop was asked for as a function came
/// to its `await`, a loop came after that, and nothing stopped it).
///
/// Inside a microtask checkpoint the interrupt waits instead (`decide`:
/// `.wait`), and the requester asks again while the request is undecided
/// (`renewTabAbort`; DevTools' Server.watchAbort). Aborting a microtask
/// ends the checkpoint and V8 discards the rest of the agent's queue - every
/// tab's promise jobs with it (MicrotaskQueue::RunMicrotasks) - where
/// Chrome's tabs on other sites have queues of their own in other
/// renderers. So a request waits for the checkpoint while it runs, and only
/// a checkpoint still running `microtask_bound_ns` after the request - a
/// microtask chain that never ends, which holds every tab of the agent
/// anyway - is aborted where it stands ([ruling cdpworker1-27]; a queue per
/// tab, which would confine even that, is queue 229). The bound is measured
/// on the Browser's own clock (platform.BrowserClock: the platform's, or a
/// test's virtual one), published with the agent, as Chromium measures its
/// renderer scheduler's deadlines on the TickClock the scheduler was given
/// (base/time/tick_clock.h; third_party/blink/renderer/platform/scheduler/
/// main_thread/main_thread_scheduler_impl.cc, `tick_clock()`; BSD-3, the
/// design, not the code): a test drives it, never the host's speed (lane
/// count1). The requesters' renewals (`abort_renew_ms` for
/// `abort_renew_for_ms`) pace themselves on the host's time: under a virtual
/// clock a test that moves the clock past the bound asks again, and that
/// request's interrupt decides (tests/devtools/hung_tab_test.zig, hung tab
/// 11).
///
/// Lock order: `lock` is a leaf. Under it, nothing is taken but the
/// engine's own lock inside engine.requestInterrupt (V8's interrupt queue,
/// for a push) and `blocking`'s own in the kill, a leaf too. The Browser's thread takes it inside the interrupt, where
/// the engine holds none of its own (Isolate::InvokeApiInterruptCallbacks
/// pops a request, then calls it unlocked), after reading the entry realm.
/// No one waits for another thread while holding it.
pub const ScriptAbort = struct {
    lock: std.Io.Mutex = .init,
    /// The Browser's agent: published once it exists, retired before it
    /// goes (as WorkerLink.agent_lock keeps a worker's). Under `lock`.
    agent: ?*engine.Agent = null,
    /// The Browser's clock, published with the agent: what `since` and the
    /// bound are measured on. Read only under `lock` while `agent` is set -
    /// a virtual clock is the Browser's platform's, which ends after the
    /// agent (Browser.deinit). Under `lock`.
    clock: platform.BrowserClock = .real,
    /// The tabs asked for and not yet decided (`any_tab`: whatever runs).
    /// Under `lock`.
    tabs: [max_requests]u64 = undefined,
    /// When each of `tabs` was first asked for (`clock`'s monotonic ns).
    /// Under `lock`.
    since: [max_requests]i64 = undefined,
    /// The task in which each of `tabs` met its script, as `tasks` counts
    /// them: what is left of the request is the script's microtasks, which run
    /// in that task. Null: it has met none. Under `lock`.
    served: [max_requests]?u64 = undefined,
    /// Which script of each of `tabs` is asked for. Under `lock`.
    scripts: [max_requests]Script = undefined,
    /// The `turn` in which each of `tabs` was asked for. Under `lock`.
    asked_in: [max_requests]u64 = undefined,
    count: usize = 0,
    /// The settle task is on its way (`post`). Under `lock`.
    settles: bool = false,
    /// The message of a client's that the debugger's pause runs now, by its number; 0: none (`beginTurn`). A request is for what runs as
    /// it comes: one from before the message is for the script that stands at the breakpoint, and waits for that one (GitHub #1891). Under
    /// `lock`.
    turn: u64 = 0,
    turns: u64 = 0,
    /// How many tasks of the Browser's loop are over (EventLoop.tasks_ended),
    /// published with the agent and read on the Browser's thread.
    tasks: ?*const u64 = null,
    /// The agent's host's killed flag (AgentHost.killed), which `kill` sets
    /// before it asks the engine's kill: the Browser's loop reads it at
    /// every task boundary. Published with the agent by a host that may kill
    /// it (BrowserHost); retired with it. Under `lock`.
    killed: ?*std.atomic.Value(bool) = null,
    /// Its AgentHost.crash_asked, which `kill` sets before that for a crash.
    crash_asked: ?*std.atomic.Value(u8) = null,
    /// What a script of the agent waits in while nothing else of it runs: a
    /// synchronous XMLHttpRequest's answer. No interrupt reaches the thread
    /// there, so each request and the kill wake it (GitHub #1820).
    blocking: BlockingWait = .{},
    /// Whether the agent's scripts are pages'. A worker's is asked for as `any_tab`: it is of no page, and its microtasks are nobody else's, so that
    /// none of them is waited for.
    of_pages: bool = true,
    /// How long a request waits for the microtask checkpoint it found
    /// running before it aborts the asked tab's microtask regardless
    /// (`BrowserConfig.jobs_wait_ms`).
    microtasks_have_ns: i64 = microtask_bound_ns,

    /// Whichever tab's script runs.
    pub const any_tab: u64 = 0;
    const max_requests = 16;
    /// What `microtasks_have_ns` is where nobody says otherwise, and at most.
    pub const microtask_bound_ns: i64 = @as(i64, (BrowserConfig{}).jobs_wait_ms) * std.time.ns_per_ms;

    /// Which script of its tab a request is for.
    const Script = union(enum) {
        /// Whichever runs, but for a listener of the page's end: who asks for the script that keeps a page from its end may not have heard yet that it
        /// has begun to (GitHub #1549).
        any,
        /// One of this document, for as long as the tab is on its way from it (`Browser.TraversableState.document_generation`).
        of_document: u64,
        /// What keeps the tab from being closed: all that its page runs for the question whether it may go, or for its end, when it has had `page_has_ms` for
        /// that, and before the one and the other any - unless it has been asked since `since_ns`, and has stayed (`BrowserHost.abortTabEnd`).
        that_keeps_it: struct { page_has_ms: i64, since_ns: u64 },

        /// What two who ask for the same tab ask for.
        fn with(self: Script, other: Script) Script {
            return if (self == .of_document or other == .that_keeps_it) other else self;
        }
    };

    /// What runs on the Browser's thread, where an interrupt, or a wait, finds a script.
    const Running = struct {
        /// The tab whose script it is, and the document that the tab is on its way from: null for a script that is no tab's.
        page: @typeInfo(@TypeOf(Browser.pageOfRealm)).@"fn".return_type.?,
        /// The Browser's scope, which has the page that is on its way out there: what runs now runs for that, whosever function it is.
        scope: ?*runtime.BrowserScope,
        in_microtask: bool,
        now_ms: i64,

        /// `of_pages`: `ScriptAbort.of_pages`. (A worker's realm has the Browser's scope too, which is another thread's.)
        fn find(agent: *engine.Agent, of_pages: bool) Running {
            const entry = if (of_pages) engine.entryRealm() else null;
            return .{
                .page = if (entry) |realm| Browser.pageOfRealm(realm) else null,
                .scope = if (entry) |realm| realm.browserScope() else null,
                .in_microtask = engine.interruptedInMicrotask(agent),
                .now_ms = platform.monotonicMillis(),
            };
        }

        /// The page of `tab` that is on its way out, if that is what runs.
        fn leaving(self: Running, tab: u64) ?runtime.BrowserScope.Leaving {
            const its = if (self.scope) |scope| scope.leaving else return null;
            return if (its.step != .no and its.tab == tab) its else null;
        }
    };

    /// What the interrupt does with the script it found (`decide`).
    pub const Decision = enum {
        /// Abort it: its tab was asked for.
        abort,
        /// Keep the requests for the requester to renew: a checkpoint runs,
        /// which the asked tab's microtask is in or may yet be.
        wait,
        /// Nothing: none of the asked tabs runs script now.
        none,
    };

    fn microtaskWaitNs(self: *const ScriptAbort) i64 {
        return if (self.of_pages) self.microtasks_have_ns else 0;
    }

    fn acquire(self: *ScriptAbort) void {
        std.Io.Threaded.mutexLockUncancelable(&self.lock);
    }

    /// `clock` now, ns. Under `lock`.
    fn nowNs(self: *const ScriptAbort) i64 {
        return @intCast(self.clock.monotonicNow().ns);
    }

    fn release(self: *ScriptAbort) void {
        std.Io.Threaded.mutexUnlock(&self.lock);
    }

    /// The Browser's thread, once its agent exists: the agent, the Browser's
    /// clock the bound is measured on, and its loop's count of ended tasks.
    pub fn publish(self: *ScriptAbort, agent: *engine.Agent, clock: platform.BrowserClock, tasks: *const u64) void {
        self.acquire();
        defer self.release();
        self.agent = agent;
        self.clock = clock;
        self.tasks = tasks;
    }

    /// The Browser's thread, after `publish`: the agent's host's killed
    /// flag and its `crash_asked`, for `kill`.
    pub fn publishKill(self: *ScriptAbort, killed: *std.atomic.Value(bool), crash_asked: *std.atomic.Value(u8)) void {
        self.acquire();
        defer self.release();
        self.killed = killed;
        self.crash_asked = crash_asked;
    }

    /// The Browser's thread, before its agent goes: no request reaches it
    /// once this returns, and none still pending is honoured.
    pub fn retire(self: *ScriptAbort) void {
        self.acquire();
        defer self.release();
        self.agent = null;
        self.killed = null;
        self.crash_asked = null;
        self.clock = .real;
        self.tasks = null;
        self.count = 0;
    }

    /// Any thread: end the agent for good (BrowserHost.endPages) - its
    /// host's killed flag first, which the agent's loop and pauses read,
    /// then the engine's kill (engine.killAgent), which ends the script
    /// running now and every later one. On an engine without agent_kill,
    /// the running script is aborted (abortRunningScript) and the loop stops
    /// at its next task boundary. `crash_of`: it is a crash, for that reason.
    /// False when there is no agent (not yet, or no more): nothing was done.
    pub fn kill(self: *ScriptAbort, crash_of: ?Browser.CrashReason) bool {
        self.acquire();
        defer self.release();
        const agent = self.agent orelse return false;
        if (crash_of) |reason| if (self.crash_asked) |asked| asked.store(@as(u8, @backingInt(reason)) + 1, .release);
        if (self.killed) |flag| flag.store(true, .release);
        self.count = 0;
        if (comptime engine.capabilities.agent_kill != .unsupported) {
            engine.killAgent(agent);
        } else if (comptime engine.capabilities.script_abort != .unsupported) {
            engine.abortRunningScript(agent);
        }
        self.blocking.end();
        return true;
    }

    /// Any thread: ask for `script` of `tab` and interrupt the agent's running script
    /// with `callback(agent, data)`. False when there is no agent (not yet,
    /// or no more): nothing was asked.
    fn request(self: *ScriptAbort, tab: u64, script: Script, callback: engine.InterruptCallback, data: ?*anyopaque) bool {
        if (comptime engine.capabilities.script_interrupt == .unsupported or engine.capabilities.script_abort == .unsupported) return false;
        self.acquire();
        defer self.release();
        const agent = self.agent orelse return false;
        // One still undecided is asked for since then; one that has met its
        // script is asked for anew.
        const undecided = for (0..self.count) |i| {
            if (self.tabs[i] != tab) continue;
            if (self.served[i] == null) {
                self.scripts[i] = self.scripts[i].with(script);
                self.asked_in[i] = self.turn;
                break true;
            }
            self.remove(i);
            break false;
        } else false;
        if (!undecided) {
            // Full (16 tabs asked for at once): the oldest goes.
            if (self.count == max_requests) self.remove(0);
            self.tabs[self.count] = tab;
            self.since[self.count] = self.nowNs();
            self.served[self.count] = null;
            self.scripts[self.count] = script;
            self.asked_in[self.count] = self.turn;
            self.count += 1;
        }
        engine.requestInterrupt(agent, callback, data);
        return true;
    }

    /// Any thread: nothing is asked for `tab` any more.
    pub fn forget(self: *ScriptAbort, tab: u64) void {
        self.acquire();
        defer self.release();
        for (0..self.count) |i| if (self.tabs[i] == tab) return self.remove(i);
    }

    /// Request `index` goes, the others in their order. Under `lock`.
    fn remove(self: *ScriptAbort, index: usize) void {
        inline for (.{ &self.tabs, &self.since, &self.served, &self.scripts, &self.asked_in }) |list| {
            std.mem.copyForwards(@TypeOf(list[0]), list[index .. self.count - 1], list[index + 1 .. self.count]);
        }
        self.count -= 1;
    }

    /// The Browser's thread, inside `running`: what to do with it, at
    /// the Browser's clock's now. An abort leaves of its own request what the
    /// script's microtasks may need (`served`). A request for another tab's
    /// script stays until the settle task: that script may come in this very
    /// task. The end of a popup runs what the page that opened it listens for
    /// there, and then the popup's own handlers, one of which may never return
    /// (GitHub #1264).
    fn decide(self: *ScriptAbort, agent: *engine.Agent, running: Running) Decision {
        self.acquire();
        defer self.release();
        if (self.agent != agent) return .none;
        const task = if (self.tasks) |ended| ended.* else 0;
        const now_ns = self.nowNs();
        var asked_since: ?i64 = null;
        var i: usize = 0;
        while (i < self.count) {
            const met = self.served[i];
            if (met != null and met.? != task) {
                self.remove(i);
                continue;
            }
            if (self.isFor(i, running) and (met == null or running.in_microtask)) asked_since = @min(asked_since orelse self.since[i], self.since[i]);
            i += 1;
        }
        if (self.count == 0) return .none;
        // In a checkpoint, another tab's microtask too: the asked tab's may
        // follow in it, before the thread is between tasks again.
        if (running.in_microtask and (asked_since == null or now_ns - asked_since.? < self.microtaskWaitNs())) return .wait;
        if (asked_since == null) return .none;
        for (0..self.count) |asked| if (self.isFor(asked, running)) {
            self.served[asked] = task;
        };
        return .abort;
    }

    /// Whether request `index` is for `running`. Under `lock`.
    fn isFor(self: *const ScriptAbort, index: usize, running: Running) bool {
        if (self.turn != 0 and self.asked_in[index] != self.turn) return false;
        const asked = self.tabs[index];
        if (asked == any_tab) return true;
        if (running.leaving(asked)) |leaving| return switch (self.scripts[index]) {
            .any => leaving.step == .asked,
            .of_document => false,
            .that_keeps_it => |end| running.now_ms - leaving.since_ms >= end.page_has_ms,
        };
        const its = running.page orelse return false;
        return asked == its.tab and switch (self.scripts[index]) {
            .any => true,
            .of_document => |document| document == its.leaves,
            .that_keeps_it => |end| end.since_ns > its.stayed_ns,
        };
    }

    /// Whether who closes the tab whose page is on its way out says that this has had its time.
    fn isTimeOver(self: *ScriptAbort, running: Running) bool {
        self.acquire();
        defer self.release();
        return for (0..self.count) |i| {
            if (self.scripts[i] == .that_keeps_it and running.leaving(self.tabs[i]) != null and self.isFor(i, running)) break true;
        } else false;
    }

    /// Any thread: `callback(agent, data)` where the agent's script stands, if one still runs in `after_ms`.
    pub fn between(self: *ScriptAbort, callback: engine.InterruptCallback, data: ?*anyopaque, after_ms: u32) void {
        if (comptime engine.capabilities.script_interrupt == .unsupported) return;
        self.acquire();
        defer self.release();
        const agent = self.agent orelse return;
        engine.requestInterruptLater(agent, callback, data, after_ms);
    }

    /// The agent's own thread, which alone writes it (`publish`, `retire`).
    pub fn agentHere(self: *const ScriptAbort) ?*engine.Agent {
        return self.agent;
    }

    /// The Browser's thread: the debugger's pause runs a message, and what is asked for from here on is for a script of that. The turn before it,
    /// for `endTurn`.
    pub fn beginTurn(self: *ScriptAbort) u64 {
        self.acquire();
        defer self.release();
        const outer = self.turn;
        self.turns += 1;
        self.turn = self.turns;
        return outer;
    }

    /// The message is over, and a request that met its script with it. One that did not is for the script at the breakpoint from now on, as those
    /// from before are, whose interrupt the message may have taken: it is asked for again, and comes once that one goes on.
    pub fn endTurn(self: *ScriptAbort, outer: u64) void {
        self.acquire();
        defer self.release();
        var i: usize = 0;
        while (i < self.count) {
            if (self.asked_in[i] == self.turn) {
                if (self.served[i] != null) {
                    self.remove(i);
                    continue;
                }
                self.asked_in[i] = outer;
            }
            i += 1;
        }
        self.turn = outer;
        if (comptime engine.capabilities.script_interrupt == .unsupported or engine.capabilities.script_abort == .unsupported) return;
        if (self.count != 0) if (self.agent) |agent| engine.requestInterrupt(agent, interrupted, self);
    }

    /// Any thread: interrupt the agent's script again for `tab`'s request,
    /// if it is still pending - false, asking nothing, once it was settled
    /// (`BrowserHost.renewTabAbort`).
    pub fn renew(self: *ScriptAbort, tab: u64, callback: engine.InterruptCallback, data: ?*anyopaque) bool {
        if (comptime engine.capabilities.script_interrupt == .unsupported or engine.capabilities.script_abort == .unsupported) return false;
        self.acquire();
        defer self.release();
        const agent = self.agent orelse return false;
        for (self.tabs[0..self.count]) |t| {
            if (t != tab) continue;
            engine.requestInterrupt(agent, callback, data);
            return true;
        }
        return false;
    }

    /// The Browser's thread, between tasks: every request still pending goes
    /// undecided - none of their tabs runs script now.
    pub fn clear(self: *ScriptAbort) void {
        self.acquire();
        defer self.release();
        self.count = 0;
        self.settles = false;
    }

    /// Any thread: stop the script tab `tab` (`any_tab`: whichever) is
    /// running, if it runs one now and is on its way from `document` (null: in any case) (`request` with this abort's own
    /// interrupt), and post the settle task behind it to `sink`, the
    /// Browser loop's: it decides the request once the thread is between
    /// tasks, with no script running. Nothing once the agent is retired.
    pub fn requestTab(self: *ScriptAbort, tab: u64, document: ?u64, sink: *runtime.TaskSink) void {
        self.post(tab, if (document) |number| .{ .of_document = number } else .any, sink);
    }

    /// `requestTab`, by one who closes the tab (`BrowserHost.abortTabEnd`).
    pub fn requestEnd(self: *ScriptAbort, tab: u64, page_has_ms: i64, since_ns: u64, sink: *runtime.TaskSink) void {
        self.post(tab, .{ .that_keeps_it = .{ .page_has_ms = page_has_ms, .since_ns = since_ns } }, sink);
    }

    fn post(self: *ScriptAbort, tab: u64, script: Script, sink: *runtime.TaskSink) void {
        if (!self.request(tab, script, interrupted, self)) return;
        self.blocking.wake();
        // One for all that is asked until it runs: a thread that somebody else's script holds is asked again and again.
        const settles = settles: {
            self.acquire();
            defer self.release();
            defer self.settles = true;
            break :settles self.settles;
        };
        if (!settles) _ = sink.post(.{ .run = settleTask, .drop = ignoreSettle, .data = self, .source = .internal });
    }

    /// Any thread: interrupt the running script again for `tab`'s request
    /// while it is pending (`renew` with this abort's own interrupt). False,
    /// asking nothing, once it was settled.
    pub fn renewTab(self: *ScriptAbort, tab: u64) bool {
        const pending = self.renew(tab, interrupted, self);
        if (pending) self.blocking.wake();
        return pending;
    }

    /// The Browser's thread, whose script waits in `blocking`: whether the
    /// interrupt that waits for that script will abort it (`interrupted`,
    /// which reads the same), so that the wait is to end. It leaves the
    /// requests as they are: the interrupt decides.
    fn abortsWaiting(context: *anyopaque) bool {
        const self: *ScriptAbort = @ptrCast(@alignCast(context));
        const agent = asked: {
            self.acquire();
            defer self.release();
            if (self.count == 0) return false;
            break :asked self.agent orelse return false;
        };
        if (!engine.hasRunningScript(agent)) return false;
        const running: Running = .find(agent, self.of_pages);
        self.acquire();
        defer self.release();
        if (self.agent != agent) return false;
        const task = if (self.tasks) |ended| ended.* else 0;
        const now_ns = self.nowNs();
        for (0..self.count) |i| {
            if (!self.isFor(i, running)) continue;
            if (self.served[i]) |met| if (met != task or !running.in_microtask) continue;
            if (!running.in_microtask or now_ns - self.since[i] >= self.microtaskWaitNs()) return true;
        }
        return false;
    }

    /// The Browser's thread, inside the script running there (engine
    /// requestInterrupt): abort it if its tab was asked for. `data` is the
    /// ScriptAbort.
    fn interrupted(agent: *engine.Agent, data: ?*anyopaque) callconv(.c) void {
        const self: *ScriptAbort = @ptrCast(@alignCast(data.?));
        // The engine takes an interrupt in the host's own calls too: the end
        // of a closed tab's realm puts the wrappers that somebody keeps into a
        // Set, in that realm. No script of the tab runs there, and an abort
        // would find none to end but the next, another tab's (a popup that a
        // client closed ended the next script of the page that had opened it:
        // GitHub #1264, tests/devtools/evt657_close_popup_test.zig). The
        // request stays, as for another tab's script (`decide`).
        if (!engine.hasRunningScript(agent)) return;
        // Whose script this is - read before the lock (the order above).
        const running: Running = .find(agent, self.of_pages);
        // No listener of a page that has had its time begins behind this one, nor behind jobs that may still run on (`.wait`).
        if (running.scope) |scope| if (!scope.leaving.out_of_time and self.isTimeOver(running)) {
            scope.leaving.out_of_time = true;
            scope.activityChanged();
        };
        switch (self.decide(agent, running)) {
            .abort => engine.abortInterruptedScript(agent),
            // Kept for the requester's renewal (`renewTab`), never asked for
            // again from here: V8 runs the interrupts queued while it runs
            // them (Isolate::InvokeApiInterruptCallbacks pops until its queue
            // is empty), so one asked for inside the callback would run
            // again at once, and the script never move on.
            .wait, .none => {},
        }
    }

    /// The Browser's thread, between tasks: nothing runs, so no request still
    /// pending is for a running script.
    fn settleTask(data: ?*anyopaque) void {
        const self: *ScriptAbort = @ptrCast(@alignCast(data.?));
        self.clear();
    }

    fn ignoreSettle(data: ?*anyopaque) void {
        _ = data;
    }
};
