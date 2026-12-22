//! GH #683: a test's host call - BrowserHost.call and the host API built on
//! it (createTab, listTabs, tabUrl, closeTab, ...), and a navigation's start
//! (callNavigation: navigate, reload, traverseHistory) - gives up on a
//! Browser that STOPPED, as evaluate and the readiness waits do since GH
//! #616, and names itself.
//!
//! Each of these waited for its command with no limit: a command queued
//! behind a task that never ends, or on a Browser whose thread blocked, held
//! the test to the launcher's 300 s with nothing naming the wait. In a test
//! build whose test set `BrowserHost.test_give_up`, the command is shared
//! with its runner, reference-counted (as `evaluate`'s waiter is): a give-up
//! while it is still queued abandons it - the caller returns error.Timeout,
//! naming the call (`test_gave_up_call`) and the thread's state
//! (`test_gave_up`), and the runner skips it when it comes; the last holder
//! frees it, once. The Browser's thread is held here by a task of the test's
//! own (BrowserHost.post): blocked in a futex wait, a thread that stopped;
//! spinning, a thread that works without answering. A production build's
//! call keeps its command on the caller's stack and shares nothing
//! (`BrowserHost.callSharesCommand`).

const std = @import("std");
const testing = std.testing;
const browser_mod = @import("browser");
const Browser = browser_mod.Browser;
const BrowserHost = browser_mod.BrowserHost;
const give_up = @import("give_up");

/// A poisoning leak-checker (tests/AGENTS.md: never a bare std.heap.DebugAllocator).
/// It fails a command freed twice, or never.
const LeakChecked = @import("root").poisoning.DebugAllocator(.{ .thread_safe = true, .stack_trace_frames = 0 });

fn readThread(tid: u64) ?BrowserHost.TestThreadState {
    const state = give_up.threadState(tid) orelse return null;
    return .{ .cpu_ns = state.cpu_ns, .runnable = state.runnable };
}

fn currentTid() u64 {
    return @intCast(std.Thread.getCurrentId());
}

fn sleepMs(ms: u64) void {
    std.Io.sleep(testing.io, .fromMilliseconds(@intCast(ms)), .awake) catch {};
}

/// Holds the Browser's thread until the test lets it go: spinning (`spin`:
/// runnable, using CPU) or blocked in a futex wait (neither).
const Hold = struct {
    spin: bool,
    entered: std.atomic.Value(u32) = .init(0),
    go: std.atomic.Value(u32) = .init(0),

    /// Post it, and wait until it holds the thread.
    fn hold(self: *Hold, host: *BrowserHost) !void {
        if (!host.post(self, run, drop)) return error.BrowserGone;
        const deadline: give_up.Deadline = .default();
        while (self.entered.load(.acquire) == 0) {
            deadline.check("the holding task to start") catch return error.HoldNeverRan;
            sleepMs(1);
        }
    }

    fn release(self: *Hold) void {
        self.go.store(1, .release);
        testing.io.futexWake(u32, &self.go.raw, 1);
    }

    fn run(context: ?*anyopaque, b: *Browser) void {
        _ = b;
        const self: *Hold = @ptrCast(@alignCast(context.?));
        self.entered.store(1, .release);
        if (self.spin) {
            while (self.go.load(.acquire) == 0) std.atomic.spinLoopHint();
        } else {
            while (self.go.load(.acquire) == 0) testing.io.futexWaitUncancelable(u32, &self.go.raw, 0);
        }
    }

    fn drop(context: ?*anyopaque) void {
        _ = context;
    }
};

/// A `call` whose run notes that it ran: an abandoned one must never.
const Probe = struct {
    ran: std.atomic.Value(bool) = .init(false),

    fn run(context: ?*anyopaque, b: *Browser) void {
        _ = b;
        const self: *Probe = @ptrCast(@alignCast(context.?));
        self.ran.store(true, .release);
    }
};

/// One host call on a thread of its own, as WebDriver's thread makes one.
const Caller = struct {
    host: *BrowserHost,
    allocator: std.mem.Allocator,
    tab: Browser.TabId,
    kind: enum { call, list_tabs, create_tab, navigate },
    probe: *Probe,
    done: std.atomic.Value(bool) = .init(false),
    result: anyerror!void = {},

    fn run(self: *Caller) void {
        defer self.done.store(true, .release);
        self.result = switch (self.kind) {
            .call => self.host.call(self.probe, Probe.run),
            .list_tabs => if (self.host.listTabs(self.allocator)) |tabs| Browser.freeTabs(self.allocator, tabs) else |err| err,
            .create_tab => if (self.host.createTab(.{})) |_| {} else |err| err,
            .navigate => if (self.host.navigate(self.allocator, self.tab, "data:text/html,navigated", .{})) |url| self.allocator.free(url) else |err| err,
        };
    }

    /// Wait for the call to return while `hold` holds the Browser's thread,
    /// then let the thread go and join the caller. error.NeverGaveUp when it
    /// had not returned by the give-up: the call waited with no limit.
    fn waitReturned(self: *Caller, thread: std.Thread, hold: *Hold) !void {
        const deadline: give_up.Deadline = .start(give_up.floor_ms);
        while (!self.done.load(.acquire)) {
            if (deadline.expired()) {
                std.debug.print("{s}: the host call never gave up while the Browser's thread was held ({d} ms, the give-up); letting the thread go\n", .{ @tagName(self.kind), give_up.floor_ms });
                hold.release();
                thread.join();
                return error.NeverGaveUp;
            }
            sleepMs(10);
        }
        hold.release();
        thread.join();
    }
};

/// What the host recorded of the call that gave up.
fn expectGaveUp(host: *BrowserHost, why: BrowserHost.TestGaveUp, name: []const u8) !void {
    try testing.expectEqual(why, host.test_gave_up.load(.acquire));
    const named = host.test_gave_up_call.load(.acquire) orelse return error.NoCallNamed;
    try testing.expectEqualStrings(name, std.mem.span(named));
}

/// A fence: a `call` posted after the abandoned command, so it has come to
/// the runner - and been skipped - once this returns (the loop runs its
/// posted commands first in, first out).
fn fence(host: *BrowserHost) !void {
    var probe: Probe = .{};
    try host.call(&probe, Probe.run);
    try testing.expect(probe.ran.load(.acquire));
}

/// Hold the thread (`spin` or blocked), make call `kind` from another
/// thread, and see it return.
fn heldCall(host: *BrowserHost, allocator: std.mem.Allocator, tab: Browser.TabId, kind: @FieldType(Caller, "kind"), spin: bool, probe: *Probe) !anyerror!void {
    var hold: Hold = .{ .spin = spin };
    try hold.hold(host);
    var caller: Caller = .{ .host = host, .allocator = allocator, .tab = tab, .kind = kind, .probe = probe };
    const thread = std.Thread.spawn(.{}, Caller.run, .{&caller}) catch |err| {
        hold.release();
        return err;
    };
    try caller.waitReturned(thread, &hold);
    return caller.result;
}

test "BrowserHost.call queued behind a Browser thread that stopped gives up by name, and its abandoned command never runs and is freed once (GH #683)" {
    if (readThread(currentTid()) == null) return error.SkipZigTest;
    var gpa: LeakChecked = .init;
    defer testing.expect(gpa.deinit() == .ok) catch @panic("leak");
    const allocator = gpa.allocator();
    const host = try BrowserHost.start(allocator, .{});
    defer host.stop();
    const tab = try host.createTab(.{});
    host.test_give_up = .{ .read = readThread, .quiet_ms = 100, .limit_ms = give_up.host_call_limit_ms };

    var probe: Probe = .{};
    try testing.expectError(error.Timeout, try heldCall(host, allocator, tab, .call, false, &probe));
    try expectGaveUp(host, .stopped, "call");
    try fence(host);
    try testing.expect(!probe.ran.load(.acquire));
}

test "BrowserHost.listTabs queued behind a Browser thread that stopped gives up by name (GH #683)" {
    if (readThread(currentTid()) == null) return error.SkipZigTest;
    var gpa: LeakChecked = .init;
    defer testing.expect(gpa.deinit() == .ok) catch @panic("leak");
    const allocator = gpa.allocator();
    const host = try BrowserHost.start(allocator, .{});
    defer host.stop();
    const tab = try host.createTab(.{});
    host.test_give_up = .{ .read = readThread, .quiet_ms = 100, .limit_ms = give_up.host_call_limit_ms };

    var probe: Probe = .{};
    try testing.expectError(error.Timeout, try heldCall(host, allocator, tab, .list_tabs, false, &probe));
    try expectGaveUp(host, .stopped, "listTabs");
    try fence(host);
}

test "a navigation's start queued behind a Browser thread that stopped gives up by name, and never runs (GH #683)" {
    if (readThread(currentTid()) == null) return error.SkipZigTest;
    var gpa: LeakChecked = .init;
    defer testing.expect(gpa.deinit() == .ok) catch @panic("leak");
    const allocator = gpa.allocator();
    const host = try BrowserHost.start(allocator, .{});
    defer host.stop();
    const tab = try host.createTab(.{});
    const before = try host.tabUrl(allocator, tab);
    defer allocator.free(before);
    host.test_give_up = .{ .read = readThread, .quiet_ms = 100, .limit_ms = give_up.host_call_limit_ms };

    var probe: Probe = .{};
    try testing.expectError(error.Timeout, try heldCall(host, allocator, tab, .navigate, false, &probe));
    try expectGaveUp(host, .stopped, "navigate");
    try fence(host);
    // The abandoned start never ran: the tab did not navigate.
    host.test_give_up = null;
    const after = try host.tabUrl(allocator, tab);
    defer allocator.free(after);
    try testing.expectEqualStrings(before, after);
}

test "BrowserHost.createTab behind a Browser thread that works without answering gives up at the whole limit, by name (GH #683)" {
    if (readThread(currentTid()) == null) return error.SkipZigTest;
    var gpa: LeakChecked = .init;
    defer testing.expect(gpa.deinit() == .ok) catch @panic("leak");
    const allocator = gpa.allocator();
    const host = try BrowserHost.start(allocator, .{});
    defer host.stop();
    const tab = try host.createTab(.{});
    const tabs_before = try host.listTabs(allocator);
    const count_before = tabs_before.len;
    Browser.freeTabs(allocator, tabs_before);
    host.test_give_up = .{ .read = readThread, .quiet_ms = give_up.floor_ms, .limit_ms = 300 };

    var probe: Probe = .{};
    try testing.expectError(error.Timeout, try heldCall(host, allocator, tab, .create_tab, true, &probe));
    try expectGaveUp(host, .limit, "createTab");
    try fence(host);
    // The abandoned createTab made no tab.
    const tabs = try host.listTabs(allocator);
    defer Browser.freeTabs(allocator, tabs);
    try testing.expectEqual(count_before, tabs.len);
}

test "a released hold's frame may be another call's at once: the Browser's thread goes on (GH #699)" {
    if (readThread(currentTid()) == null) return error.SkipZigTest;
    var gpa: LeakChecked = .init;
    defer testing.expect(gpa.deinit() == .ok) catch @panic("leak");
    const host = try BrowserHost.start(gpa.allocator(), .{});
    defer host.stop();
    host.test_give_up = .{ .read = readThread, .quiet_ms = 100, .limit_ms = give_up.host_call_limit_ms };
    for (0..20) |_| {
        var hold: Hold = .{ .spin = false };
        try hold.hold(host);
        hold.release();
        // What a call after `heldCall` does to the frame its hold was in:
        // the thread, still on its way out of its wait, reads a zero there
        // and waits again, for good.
        @memset(std.mem.asBytes(&hold), 0);
        const answered = fence(host);
        hold.release();
        try answered;
    }
}

test "a test's stop on a Browser whose thread stopped says so, by name, and waits for one that ends (GH #699)" {
    if (readThread(currentTid()) == null) return error.SkipZigTest;
    var gpa: LeakChecked = .init;
    defer testing.expect(gpa.deinit() == .ok) catch @panic("leak");
    const host = try BrowserHost.start(gpa.allocator(), .{});
    defer host.stop();
    const limits: BrowserHost.TestGiveUp = .{ .read = readThread, .quiet_ms = 100, .limit_ms = give_up.host_call_limit_ms };
    var hold: Hold = .{ .spin = false };
    try hold.hold(host);
    const held = host.testWaitEnded(limits);
    hold.release();
    try testing.expectEqual(@as(?BrowserHost.TestGaveUp, .stopped), held);
    try expectGaveUp(host, .stopped, "stop");
    host.end();
    try testing.expectEqual(@as(?BrowserHost.TestGaveUp, null), host.testWaitEnded(limits));
}

test "a production build's host call shares nothing with its runner: the command stays on the caller's stack (GH #683)" {
    try testing.expect(!BrowserHost.callSharesCommand(false));
    try testing.expect(BrowserHost.callSharesCommand(true));
}
