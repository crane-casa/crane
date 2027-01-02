//! A frame clock that fails to arm under out of memory arms again once
//! memory is back (GitHub #574).
//!
//! The window event loop's frame clock (src/browser/rendering.zig) arms one
//! timer for the next rendering opportunity when something asks for one, and
//! when that timer fires it queues the rendering task. Either allocation can
//! fail. Before #574 the clock was then left unarmed: an animation frame
//! callback already waiting (or an observation waiting for a rendering
//! update) waited for some other request for a frame, the loop reported no
//! pending work and went idle, and a page whose only work was a
//! requestAnimationFrame loop stopped for good.
//!
//! The loop owns the retry ([ruling clk574-1]): a clock with work that may
//! render and nothing coming for it - no timer, no rendering task, no turn
//! in progress - is pending work, and the next turn arms it. While memory
//! stays out, the loop tries once per refresh interval, never in a spin.
//!
//! Each sweep fails the Browser's allocations on the agent's thread at one
//! index - from that index on, and at that index alone (lesson
//! testing-an-allocation-failure-sweep-must-also-fail-one-allocation-alone) -
//! over the step that arms the clock: requestAnimationFrame's (the timer) and
//! the turns that fire the timer (the rendering task). After each round,
//! with memory back: a callback left waiting on an unarmed clock is pending
//! work (never idle), and runs on the next frame with no other request.
//!
//! tests/html is one executable: the engine may already be started.
const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const engine = @import("engine");
const html = @import("html");
const platform = @import("platform");
const browser_mod = @import("browser");
const give_up = @import("give_up");
const loop_settle = @import("loop_settle.zig");
const LoopbackListener = @import("loopback_listener").LoopbackListener;
const AgentThreadOnly = @import("agent_thread_failures.zig").AgentThreadOnly;

const Browser = browser_mod.Browser;
/// The window event loop (Browser.event_loop's type).
const EventLoop = std.meta.Child(std.meta.Child(@FieldType(Browser, "event_loop")));
/// The tab's frame clock (src/browser/rendering.zig Frames), borrowed.
const FramesPtr = std.meta.Child(@FieldType(@FieldType(EventLoop, "frame_clocks"), "items"));

const is_testing = std.mem.eql(u8, platform.name, "testing");

const page_url = "https://clk574-frame-clock.test/page.html";

/// The most rounds a sweep runs before it calls itself endless.
const max_rounds = 4000;

/// The agent thread's allocations, failing on demand: at one index alone
/// (`once`), or from it on (`from`).
const Injector = struct {
    child: std.mem.Allocator,
    mode: Mode = .off,
    fail_at: usize = 0,
    index: usize = 0,
    induced: bool = false,

    const Mode = enum { off, once, from };

    fn allocator(self: *Injector) std.mem.Allocator {
        return .{ .ptr = self, .vtable = &.{ .alloc = alloc, .resize = resize, .remap = remap, .free = free } };
    }

    /// Allocation `n` from now fails (and, `from`, every one after it).
    fn arm(self: *Injector, mode: Mode, n: usize) void {
        self.mode = mode;
        self.fail_at = self.index + n;
        self.induced = false;
    }

    /// Memory again. Whether an allocation failed since `arm`.
    fn disarm(self: *Injector) bool {
        self.mode = .off;
        return self.induced;
    }

    fn fails(self: *Injector) bool {
        return switch (self.mode) {
            .off => false,
            .once => self.index == self.fail_at,
            .from => self.index >= self.fail_at,
        };
    }

    fn alloc(ctx: *anyopaque, len: usize, alignment: std.mem.Alignment, ret_addr: usize) ?[*]u8 {
        const self: *Injector = @ptrCast(@alignCast(ctx));
        defer self.index += 1;
        if (self.fails()) {
            self.induced = true;
            return null;
        }
        return self.child.rawAlloc(len, alignment, ret_addr);
    }

    fn resize(ctx: *anyopaque, memory: []u8, alignment: std.mem.Alignment, new_len: usize, ret_addr: usize) bool {
        const self: *Injector = @ptrCast(@alignCast(ctx));
        // A growth in place is an allocation too: it fails as one.
        if (new_len > memory.len and self.mode != .off) {
            defer self.index += 1;
            if (self.fails()) {
                self.induced = true;
                return false;
            }
        }
        return self.child.rawResize(memory, alignment, new_len, ret_addr);
    }

    fn remap(ctx: *anyopaque, memory: []u8, alignment: std.mem.Alignment, new_len: usize, ret_addr: usize) ?[*]u8 {
        const self: *Injector = @ptrCast(@alignCast(ctx));
        if (new_len > memory.len and self.mode != .off) {
            defer self.index += 1;
            if (self.fails()) {
                self.induced = true;
                return null;
            }
        }
        return self.child.rawRemap(memory, alignment, new_len, ret_addr);
    }

    fn free(ctx: *anyopaque, memory: []u8, alignment: std.mem.Alignment, ret_addr: usize) void {
        const self: *Injector = @ptrCast(@alignCast(ctx));
        self.child.rawFree(memory, alignment, ret_addr);
    }
};

/// A Browser on the virtual clock whose agent-thread memory is `injector`'s,
/// its page loaded and settled, one frame run (the clock made, its lists
/// grown), `ran` counting the page's animation frame callbacks.
const Fixture = struct {
    injector: Injector,
    routing: AgentThreadOnly,
    browser: *Browser,

    fn init(self: *Fixture) !void {
        self.injector = .{ .child = testing.allocator };
        self.routing = .init(self.injector.allocator(), testing.allocator);
        // The Browser's general memory is the given allocator (.host); the
        // agent's thread allocates through the injector, every other thread
        // straight from testing.allocator (agent_thread_failures.zig).
        self.browser = try Browser.init(self.routing.allocator(), .{
            .snapshot_path = "",
            .general_memory = .host,
            .platform = .{ .virtual_clock = true },
        });
        errdefer self.browser.deinit();
        try self.browser.navigateWithOptions(page_url, .window, .{ .skip_load = true });
        const context = self.browser.current_context orelse return error.NoPage;
        try context.loadHTML("<!doctype html><body><script>globalThis.ran = 0;</script>", .{ .base_url = page_url });
        try loop_settle.settle(self.browser);
        try self.settleDetachedRealms();
        const text = try self.evaluate("requestAnimationFrame(() => { ran++; }); 'ok'");
        testing.allocator.free(text);
        try loop_settle.settle(self.browser);
        if (try self.ran() != 1) return error.FirstFrameNeverRan;
    }

    fn deinit(self: *Fixture) void {
        self.browser.deinit();
    }

    fn loop(self: *Fixture) !*EventLoop {
        return self.browser.event_loop orelse error.NoEventLoop;
    }

    fn frames(self: *Fixture) !FramesPtr {
        const event_loop = try self.loop();
        if (event_loop.frame_clocks.items.len != 1) return error.NoFrameClock;
        return event_loop.frame_clocks.items[0];
    }

    fn ignoreReport(_: ?*anyopaque, _: *const engine.ErrorInfo) void {}

    /// `source`'s completion as a string - or the error, out of memory.
    fn evaluate(self: *Fixture, source: []const u8) ![]u8 {
        const realm = self.browser.getRealm() orelse return error.NoRealm;
        return engine.evaluateClassicScriptToString(realm, .{ .utf8 = source }, "", null, testing.allocator, .{ .report = ignoreReport });
    }

    fn ran(self: *Fixture) !usize {
        const text = try self.evaluate("String(ran)");
        defer testing.allocator.free(text);
        return std.fmt.parseInt(usize, text, 10);
    }

    /// The realm of the initial about:blank document the load replaced
    /// ends only once the collector takes it; a sweep that starts before
    /// then has one of its rounds refuse that document's teardown push
    /// (bindfix2_observer_delivery_oom_test.zig, GH #201).
    fn settleDetachedRealms(self: *Fixture) !void {
        const agent = self.browser.getAgent() orelse return error.NoAgent;
        const deadline: give_up.Deadline = .default();
        while (engine.heapStatistics(agent).detached_realm_count != 0) {
            if (deadline.expired()) return error.DetachedRealmNeverCollected;
            engine.requestGarbageCollection(agent);
            try loop_settle.settle(self.browser);
        }
    }

    /// One turn at a time until the round's failure was induced (the turn
    /// in which it was ends the round) or the loop has nothing left to do.
    fn turnUntilFailedOrIdle(self: *Fixture) !void {
        const event_loop = try self.loop();
        const waiting: give_up.Deadline = .default();
        while (waiting.on("the loop to settle")) {
            _ = event_loop.runOnceBlocking(1);
            if (self.injector.induced) return;
            if (!event_loop.hasPendingWork()) return;
        }
        return error.LoopNeverSettled;
    }
};

/// What a round left, read right after its failure with memory back.
const Left = struct {
    /// An animation frame callback waits in the clock's map.
    waiting: bool,
    /// ... and the clock has no timer and no rendering task for it.
    unarmed: bool,
    /// The clock's frames begun so far.
    frame_number: u64,
};

fn readLeft(fixture: *Fixture) !Left {
    const frames = try fixture.frames();
    const waiting = frames.waitingCallbacks() != 0;
    return .{ .waiting = waiting, .unarmed = waiting and frames.timer_id == null and frames.rendering_task == null, .frame_number = frames.frame_number };
}

/// The round's end, memory back: a callback waiting on an unarmed clock
/// keeps the loop from idling, and runs in the next frame - one frame, no
/// other request - after which nothing waits.
fn expectRecovers(fixture: *Fixture, round: usize, left: Left, ran_before: usize) !void {
    const event_loop = try fixture.loop();
    if (left.unarmed and !event_loop.hasPendingWork()) {
        std.debug.print("round {d}: a callback waits on an unarmed frame clock and the loop reports no pending work\n", .{round});
        return error.IdleWhileACallbackWaits;
    }
    try loop_settle.settle(fixture.browser);
    const frames = try fixture.frames();
    if (frames.waitingCallbacks() != 0) {
        std.debug.print("round {d}: {d} animation frame callback(s) still waiting once the loop settled with memory\n", .{ round, frames.waitingCallbacks() });
        return error.CallbackLeftWaiting;
    }
    if (left.waiting) {
        const ran_now = try fixture.ran();
        if (ran_now != ran_before + 1) {
            std.debug.print("round {d}: the waiting callback ran {d} time(s)\n", .{ round, ran_now - ran_before });
            return error.CallbackNeverRan;
        }
        if (frames.frame_number != left.frame_number + 1) {
            std.debug.print("round {d}: the waiting callback ran in frame {d} after the round, not the next\n", .{ round, frames.frame_number - left.frame_number });
            return error.NotTheNextFrame;
        }
    }
    if (event_loop.hasPendingWork()) return error.LoopNeverIdle;
}

/// requestAnimationFrame's own arming, its allocations failing at each index
/// in turn. Returns how many rounds left a callback on an unarmed clock.
fn sweepRequest(mode: Injector.Mode) !usize {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    const event_loop = try fixture.loop();
    var unarmed: usize = 0;
    var round: usize = 0;
    while (round < max_rounds) : (round += 1) {
        if (event_loop.hasPendingWork()) return error.RoundLeftWork;
        const ran_before = try fixture.ran();
        fixture.injector.arm(mode, round);
        // Out of memory, the call may throw: what it left is the round's.
        if (fixture.evaluate("requestAnimationFrame(() => { ran++; }); 'ok'")) |text| testing.allocator.free(text) else |_| {}
        const induced = fixture.injector.disarm();
        const left = try readLeft(&fixture);
        if (left.unarmed) unarmed += 1;
        try expectRecovers(&fixture, round, left, ran_before);
        if (!induced) {
            // A round that failed nothing ran its callback.
            if (!left.waiting) return error.RoundRanNothing;
            return unarmed;
        }
    }
    return error.SweepDidNotEnd;
}

/// The turns that fire an armed clock's timer and queue its rendering task,
/// their allocations failing at each index in turn. Returns how many rounds
/// left a callback on an unarmed clock.
fn sweepFire(mode: Injector.Mode) !usize {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    const event_loop = try fixture.loop();
    var unarmed: usize = 0;
    var round: usize = 0;
    while (round < max_rounds) : (round += 1) {
        if (event_loop.hasPendingWork()) return error.RoundLeftWork;
        const ran_before = try fixture.ran();
        // With memory: the clock is armed.
        const text = try fixture.evaluate("requestAnimationFrame(() => { ran++; }); 'ok'");
        testing.allocator.free(text);
        if ((try fixture.frames()).timer_id == null) return error.NotArmed;
        fixture.injector.arm(mode, round);
        try fixture.turnUntilFailedOrIdle();
        const induced = fixture.injector.disarm();
        const left = try readLeft(&fixture);
        if (left.unarmed) unarmed += 1;
        try expectRecovers(&fixture, round, left, ran_before);
        if (!induced) {
            if (try fixture.ran() != ran_before + 1) return error.RoundRanNothing;
            return unarmed;
        }
    }
    return error.SweepDidNotEnd;
}

test "clk574: a frame clock whose timer could not be made arms again once memory is back, and its callback runs on the next frame" {
    if (comptime !is_testing) return error.SkipZigTest;
    for ([_]Injector.Mode{ .from, .once }) |mode| {
        const unarmed = try sweepRequest(mode);
        // The sweep reached the clock's arm: some round failed it alone.
        if (unarmed == 0) {
            std.debug.print("({s}) no round left a callback on an unarmed clock\n", .{@tagName(mode)});
            return error.SweepMissedTheArm;
        }
    }
}

test "clk574: a frame clock whose rendering task could not be queued arms again once memory is back, and its callback runs on the next frame" {
    if (comptime !is_testing) return error.SkipZigTest;
    for ([_]Injector.Mode{ .from, .once }) |mode| {
        const unarmed = try sweepFire(mode);
        if (unarmed == 0) {
            std.debug.print("({s}) no round left a callback on an unarmed clock\n", .{@tagName(mode)});
            return error.SweepMissedTheArm;
        }
    }
}

/// The span the exhausted loop is turned for.
const exhausted_span_ms: u64 = 300;

test "clk574: while memory stays out the loop retries the frame clock once per refresh, never in a spin, and goes idle once the callback ran" {
    if (comptime !is_testing) return error.SkipZigTest;
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    const event_loop = try fixture.loop();
    const text = try fixture.evaluate("requestAnimationFrame(() => { ran++; }); 'ok'");
    testing.allocator.free(text);
    const frames = try fixture.frames();
    if (frames.timer_id == null) return error.NotArmed;
    const interval_ms: u64 = @intCast(@divFloor(frames.interval_ns, std.time.ns_per_ms));
    // Every allocation of the agent's thread fails from now on.
    fixture.injector.arm(.from, 0);
    // The turns of one span. A loaded machine can take a span from the thread,
    // all but one turn: the next one tells.
    var turns: u64 = 0;
    const waiting: give_up.Deadline = .default();
    while (waiting.on("a span with a second try of the frame clock")) {
        turns = try loop_settle.turnsWithin(fixture.browser, exhausted_span_ms);
        if ((turns >= 2 and fixture.injector.induced) or !event_loop.hasPendingWork()) break;
    }
    const still_waiting = frames.waitingCallbacks() != 0;
    const pending_work = event_loop.hasPendingWork();
    const induced = fixture.injector.disarm();
    if (!induced) return error.NothingFailed;
    // The callback could not have run: its frame's rendering task needed
    // memory.
    if (!still_waiting) return error.CallbackTaken;
    if (!pending_work) {
        std.debug.print("memory out: a callback waits and the loop reports no pending work after {d} turns\n", .{turns});
        return error.IdleWhileACallbackWaits;
    }
    // Once per refresh interval at most (a spin turns thousands of times),
    // with room for the loop's other wake-ups; and more than once: it tried
    // again.
    const most = 2 * (exhausted_span_ms / interval_ms) + 10;
    std.debug.print("memory out for {d} ms: {d} turns (interval {d} ms, bound {d})\n", .{ exhausted_span_ms, turns, interval_ms, most });
    if (turns > most) return error.Spins;
    if (turns < 2) return error.NeverRetried;
    // Memory back: the next frame runs the callback and the loop goes idle.
    try loop_settle.settle(fixture.browser);
    if (try fixture.ran() != 2) return error.CallbackNeverRan;
    if (frames.waitingCallbacks() != 0) return error.CallbackLeftWaiting;
    if (event_loop.hasPendingWork()) return error.LoopNeverIdle;
}

/// One request that the test answers when it likes: its connection is taken on a thread of its own.
const HeldRequest = struct {
    listener: LoopbackListener,
    thread: std.Thread,
    stream: std.Io.net.Stream = undefined,
    taken: std.atomic.Value(bool) = .init(false),

    fn start(self: *HeldRequest) !void {
        self.* = .{ .listener = try LoopbackListener.open(.{}), .thread = undefined };
        errdefer self.listener.close();
        self.thread = try std.Thread.spawn(.{}, take, .{self});
    }

    fn take(self: *HeldRequest) void {
        self.stream = self.listener.accept() orelse return;
        self.taken.store(true, .release);
    }

    fn answer(self: *HeldRequest) !void {
        var output: [128]u8 = undefined;
        var writer = self.stream.writer(testing.io, &output);
        try writer.interface.writeAll("HTTP/1.1 200 OK\r\nContent-Length: 4\r\n\r\nlate");
        try writer.interface.flush();
    }

    fn stop(self: *HeldRequest) void {
        self.listener.stop();
        self.thread.join();
        if (self.taken.load(.acquire)) self.stream.close(testing.io);
        self.listener.close();
    }
};

test "evt657 open request: while memory stays out, a request that is open turns the loop for nothing, and one that ends no more than once a frame" {
    // GitHub #1285: the loop turned 307 times in these 300 ms when the page's icon was still asked for. It turned once a millisecond
    // for any request that is open, with memory or without. What one that ends brings is taken from the network thread with memory of
    // this thread's: that fails here, nothing tells of it again, and the loop asks for it again as often as for a frame.
    if (comptime !is_testing) return error.SkipZigTest;
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    var held: HeldRequest = undefined;
    try held.start();
    defer held.stop();
    var buffer: [256]u8 = undefined;
    const text = try fixture.evaluate(try std.fmt.bufPrint(&buffer, "globalThis.heard = ''; fetch('http://127.0.0.1:{d}/', {{ mode: 'no-cors' }}).then(() => {{ heard = 'answered'; }}, (e) => {{ heard = String(e); }}); 'ok'", .{held.listener.port()}));
    testing.allocator.free(text);
    const waiting: give_up.Deadline = .default();
    while (!held.taken.load(.acquire)) {
        if (!waiting.on("the request to reach the server")) return error.TestUnexpectedResult;
        _ = try fixture.browser.runEventLoopBlocking(20);
    }
    // What the start of the request left to do.
    _ = try fixture.browser.runEventLoopBlocking(300);

    fixture.injector.arm(.from, 0);
    const while_open = try loop_settle.turnsWithin(fixture.browser, exhausted_span_ms);
    // What ends is taken when the network's threads have brought it, which on a loaded machine is not in this span or the next (GitHub #2643): the
    // span counts that begins when taking it has failed once.
    fixture.injector.arm(.from, 0);
    try held.answer();
    const ending: give_up.Deadline = .default();
    var before_it: u64 = 0;
    while (!fixture.injector.induced) {
        if (!ending.on("the end of the request to be taken without memory")) return error.NothingFailed;
        before_it = @max(before_it, try loop_settle.turnsWithin(fixture.browser, exhausted_span_ms));
    }
    const once_ended = @max(before_it, try loop_settle.turnsWithin(fixture.browser, exhausted_span_ms));
    _ = fixture.injector.disarm();
    // A frame's interval is 16 ms; with room for the loop's other wake-ups.
    const most = 2 * (exhausted_span_ms / 16) + 10;
    if (while_open > 20 or once_ended > most) {
        std.debug.print("memory out for {d} ms: {d} turns with a request open, {d} once it had ended (bounds 20 and {d})\n", .{ exhausted_span_ms, while_open, once_ended, most });
        return error.Spins;
    }
    // Memory back: the page hears.
    try loop_settle.settle(fixture.browser);
    const heard = try fixture.evaluate("heard");
    defer testing.allocator.free(heard);
    try testing.expectEqualStrings("answered", heard);
}

/// A page timer this far ahead: the settled loop's only wake-up of its own. No
/// machine takes so much time from the thread that it is due before the loop
/// has chosen how long to wait for it.
const settled_timer_ms: u64 = 60_000;

/// A wait that no cap at the refresh interval made: such a one is 17 ms at most.
const uncapped_ns: u64 = 3 * 17 * std.time.ns_per_ms;

/// Each step-4 wait of the loop's turns (EventLoop.before_wait), ns: how long
/// the loop is about to wait. One that is long enough is over as it begins,
/// because its length is all that is asked.
const Waits = struct {
    loop: *EventLoop,
    list: [64]u64 = undefined,
    len: usize = 0,

    fn record(hook: *anyopaque, wait_ns: u64) void {
        const self: *Waits = @ptrCast(@alignCast(hook));
        if (wait_ns >= uncapped_ns) self.loop.sink.notify();
        if (self.len == self.list.len) return;
        self.list[self.len] = wait_ns;
        self.len += 1;
    }

    fn longest(self: *const Waits) u64 {
        var most: u64 = 0;
        for (self.list[0..self.len]) |wait| most = @max(most, wait);
        return most;
    }
};

test "clk574: a settled loop with no clock waiting to arm still waits for its whole timer: the re-arm cap changes no other wait" {
    // The real clock: a turn's wait is real time, as a page's.
    const browser = try Browser.init(testing.allocator, .{ .snapshot_path = "" });
    defer browser.deinit();
    try browser.navigateWithOptions(page_url, .window, .{ .skip_load = true });
    const page = browser.current_context orelse return error.NoPage;
    try page.loadHTML("<!doctype html><body><script>globalThis.framed = false;</script>", .{ .base_url = page_url });
    try loop_settle.settle(browser);
    const event_loop = browser.event_loop orelse return error.NoEventLoop;
    // A frame first, so the tab has a clock - settled, with nothing to arm.
    const framed = try browser.evaluateScript("requestAnimationFrame(() => { framed = true; }); 'ok'");
    framed.release();
    try loop_settle.settle(browser);
    if (event_loop.frame_clocks.items.len != 1) return error.NoFrameClock;
    const timer = try browser.evaluateScript(std.fmt.comptimePrint("setTimeout(() => {{}}, {d}); 'ok'", .{settled_timer_ms}));
    timer.release();
    var waits: Waits = .{ .loop = event_loop };
    event_loop.before_wait = .{ .context = &waits, .run = Waits.record };
    defer event_loop.before_wait = null;
    // Turns of the loop itself, which wait for its next wake-up: a call that
    // turns it for a time (runEventLoopBlocking) can lose that time first.
    const waiting: give_up.Deadline = .default();
    while (waiting.on("a wait longer than the refresh interval")) {
        if (waits.longest() >= uncapped_ns or waits.len == waits.list.len) break;
        _ = event_loop.runOnceBlocking(settled_timer_ms);
    }
    // main d26cd8f64 waited 55, 1, 143 and 0.56 ms for a timer of 200 ms (the
    // loop's own wake-ups and then the timer's remaining time; 7 turns).
    if (waits.longest() < uncapped_ns) {
        for (waits.list[0..waits.len]) |wait| std.debug.print("wait {d} us\n", .{wait / std.time.ns_per_us});
        std.debug.print("a settled loop's timer of {d} ms: the longest wait {d} ms\n", .{ settled_timer_ms, waits.longest() / std.time.ns_per_ms });
        return error.WaitCapped;
    }
}

/// Whether `event_loop`'s frame clock has callbacks and nothing coming for
/// them - no timer, no rendering task, no turn in progress - read from its
/// fields (rendering.zig waitsToArm, for a visible page).
fn clockStalled(event_loop: *EventLoop) bool {
    for (event_loop.frame_clocks.items) |frames| {
        if (frames.timer_id != null or frames.rendering_task != null or frames.dispatch_token != null) continue;
        if (frames.waitingCallbacks() != 0) return true;
    }
    return false;
}

/// hasPendingWork's split ([ruling clk574-8]) changes no answer: it is
/// hasPendingWorkBesidesArming, or a clock waiting to arm.
fn expectSplitHolds(event_loop: *EventLoop, state: []const u8) !void {
    const whole = event_loop.hasPendingWork();
    const besides = event_loop.hasPendingWorkBesidesArming();
    const stalled = clockStalled(event_loop);
    if (whole != (besides or stalled)) {
        std.debug.print("{s}: hasPendingWork {}, besides arming {}, a clock waiting to arm {}\n", .{ state, whole, besides, stalled });
        return error.SplitChangedAnAnswer;
    }
}

test "clk574: hasPendingWork is the loop's other work or a clock waiting to arm, in every state" {
    if (comptime !is_testing) return error.SkipZigTest;
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    const event_loop = try fixture.loop();
    // Settled: nothing.
    try expectSplitHolds(event_loop, "settled");
    if (event_loop.hasPendingWork()) return error.SettledLoopBusy;
    // A page timer.
    var text = try fixture.evaluate("globalThis.t = setTimeout(() => {}, 10000); 'ok'");
    testing.allocator.free(text);
    try expectSplitHolds(event_loop, "a page timer");
    if (!event_loop.hasPendingWorkBesidesArming()) return error.TimerNotWork;
    text = try fixture.evaluate("clearTimeout(t); 'ok'");
    testing.allocator.free(text);
    // A frame armed: its timer.
    text = try fixture.evaluate("requestAnimationFrame(() => { ran++; }); 'ok'");
    testing.allocator.free(text);
    try expectSplitHolds(event_loop, "a frame armed");
    if (clockStalled(event_loop)) return error.ArmedClockStalled;
    // Memory out until the clock waits to arm: pending work beside nothing
    // else that memory could run.
    fixture.injector.arm(.from, 0);
    const waiting: give_up.Deadline = .default();
    while (!clockStalled(event_loop)) {
        if (!waiting.on("the clock to stall")) return error.ClockNeverStalled;
        _ = event_loop.runOnceBlocking(1);
        try expectSplitHolds(event_loop, "memory out");
    }
    try expectSplitHolds(event_loop, "a clock waiting to arm");
    if (!event_loop.hasPendingWork()) return error.IdleWhileACallbackWaits;
    _ = fixture.injector.disarm();
    try expectSplitHolds(event_loop, "memory back, before a turn");
    // Memory back: the frame runs, and the loop settles.
    try loop_settle.settle(fixture.browser);
    try expectSplitHolds(event_loop, "settled again");
    if (try fixture.ran() != 2) return error.CallbackNeverRan;
}
