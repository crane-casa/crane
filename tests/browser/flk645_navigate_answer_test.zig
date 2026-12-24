//! GH #645: a navigation's answer does not wait behind the page it loaded.
//!
//! BrowserHost.navigate and reload return the active document's URL once the
//! readiness the caller asked for is met (WebDriver's Navigate To and
//! Refresh, the C API's crane_tab_navigate and crane_tab_reload); both take
//! it in one place (BrowserHost `startNavigation`). A reload's readiness
//! itself was met only after the page's next task until GH #684 - the
//! session history traversal queue held the reload's last steps behind that
//! task - so it is tested here too, with a task that never yields and one
//! that ends. The
//! readiness is checked on the Browser's thread between the loop's turns;
//! the page's next task may run right after. When the URL was a second
//! command, posted once the caller saw the readiness, it was queued behind
//! that task: a page whose load queued a script that never yields held the
//! answer for good - past the caller's own limit, which bounds only the
//! readiness - though the navigation had completed. Lane flk645's census
//! caught busynav1 'hung page 1' in that wait (its /hang.html loops 50 ms
//! after its load; the URL's command came later on a starved host).
//!
//! The pages here queue their loop from the load event itself
//! (window.postMessage, HTML 9.3.3: a task on the posted message task
//! source), so it is in the page's task queue before the turn that met the
//! readiness ends, ahead of anything the caller posts after it. What the
//! tests assert is the order - the answer came, and named the loaded page,
//! while the page's script still held the thread - never a time. A call that
//! never answers fails here by name at the whole limit
//! (give_up.host_call_limit_ms), the Browser's thread working all along,
//! before the launcher's per-test limit.

const std = @import("std");
const testing = std.testing;
const browser_mod = @import("browser");
const Browser = browser_mod.Browser;
const BrowserHost = browser_mod.BrowserHost;
const give_up = @import("give_up");

/// A poisoning leak-checker (tests/AGENTS.md: never a bare std.heap.DebugAllocator).
const LeakChecked = @import("root").poisoning.DebugAllocator(.{ .thread_safe = true, .stack_trace_frames = 0 });

/// Its load event queues a task that never returns.
const loops_after_load = "data:text/html,<p>loops<script>onload = () => { onmessage = () => { for (;;) {} }; postMessage('loop', '*'); };</script>";

/// The same, only after a reload (Navigation Timing's type): its first load
/// leaves the thread free.
const loops_after_reload = "data:text/html,<p>loops on reload<script>onload = () => { if (performance.getEntriesByType('navigation')[0].type !== 'reload') return; onmessage = () => { for (;;) {} }; postMessage('loop', '*'); };</script>";

/// After a reload, its load event queues a task that works a while - a
/// counted loop, no clock read - and then marks the URL (its "#" written
/// %23, which would otherwise end the data: URL's body). The URL a reload
/// answers says whether that task ran first.
const marks_after_reload = "data:text/html,<p>marks on reload<script>onload = () => { if (performance.getEntriesByType('navigation')[0].type !== 'reload') return; onmessage = () => { let sum = 0; for (let i = 0; i < 3e8; i++) sum += i; globalThis.sum = sum; history.replaceState(null, '', '%23ran'); }; postMessage('work', '*'); };</script>";

/// The same, only when Back loads it again.
const loops_after_back = "data:text/html,<p>loops on back<script>onload = () => { if (performance.getEntriesByType('navigation')[0].type !== 'back_forward') return; onmessage = () => { for (;;) {} }; postMessage('loop', '*'); };</script>";

fn readThread(tid: u64) ?BrowserHost.TestThreadState {
    const state = give_up.threadState(tid) orelse return null;
    return .{ .cpu_ns = state.cpu_ns, .runnable = state.runnable };
}

fn sleepMs(ms: u64) void {
    std.Io.sleep(testing.io, .fromMilliseconds(@intCast(ms)), .awake) catch {};
}

/// The host's calls give up on a Browser that stopped, not on one a starved
/// host makes slow (GH #616); so does this test's wait for its command.
const host_give_up: BrowserHost.TestGiveUp = .{ .read = readThread, .quiet_ms = give_up.floor_ms, .limit_ms = give_up.host_call_limit_ms };

/// A navigation command on a thread of its own, as WebDriver's thread runs
/// one.
const Command = struct {
    host: *BrowserHost,
    allocator: std.mem.Allocator,
    tab: Browser.TabId,
    kind: enum { navigate, reload, back },
    url: []const u8 = "",
    /// What makes this command's thread late, if anything does.
    late: ?*Late = null,
    done: std.atomic.Value(bool) = .init(false),
    /// The URL the command answered, OWNED; a step back answers "back".
    result: anyerror![]u8 = error.NotRun,

    fn run(self: *Command) void {
        defer self.done.store(true, .release);
        if (self.late) |late| late.thread.store(@intCast(std.Thread.getCurrentId()), .release);
        const options: BrowserHost.NavigateOptions = .{ .wait = .complete, .timeout_ms = give_up.hostCall(give_up.default_ms) };
        self.result = switch (self.kind) {
            .navigate => self.host.navigate(self.allocator, self.tab, self.url, options),
            .reload => self.host.reload(self.allocator, self.tab, options),
            .back => if (self.host.traverseHistoryAndWait(self.tab, -1, options)) |went| self.allocator.dupe(u8, if (went) "back" else "nowhere") else |err| err,
        };
    }

    /// Run it and wait for its answer while the Browser's thread works -
    /// the page's script holds it, so it always does - up to the whole
    /// limit. On a give-up the Browser's pages are ended (BrowserHost.
    /// endPages: the script with them, and every command still queued
    /// dropped), so the command returns and its thread is joined.
    fn answer(self: *Command) ![]u8 {
        const thread = try std.Thread.spawn(.{}, run, .{self});
        var watch: BrowserHost.TestWorkWatch = .start(self.host, host_give_up);
        while (!self.done.load(.acquire)) {
            sleepMs(100);
            if (self.done.load(.acquire)) break;
            const verdict = watch.look(false);
            switch (verdict) {
                .working, .quiet => {},
                .stopped, .limit => {
                    std.debug.print("{s}: no answer after {d} ms - the Browser's thread {s} (the page's script holds it; the answer waits behind it)\n", .{
                        @tagName(self.kind),
                        watch.waitedMs(),
                        if (verdict == .limit) "worked the whole limit" else "stopped",
                    });
                    self.host.endPages();
                    thread.join();
                    if (self.result) |u| self.allocator.free(u) else |_| {}
                    return error.NavigationNeverAnswered;
                },
            }
        }
        thread.join();
        return self.result;
    }
};

test "navigate answers once the page has loaded, though its load queued a script that never yields (GH #645)" {
    if (readThread(@intCast(std.Thread.getCurrentId())) == null) return error.SkipZigTest;
    var gpa: LeakChecked = .init;
    defer testing.expect(gpa.deinit() == .ok) catch @panic("leak");
    const allocator = gpa.allocator();
    const host = try BrowserHost.start(allocator, .{});
    defer host.stop();
    host.test_give_up = host_give_up;
    const tab = try host.createTab(.{});

    var command: Command = .{ .host = host, .allocator = allocator, .tab = tab, .kind = .navigate, .url = loops_after_load };
    const landed = try command.answer();
    defer allocator.free(landed);
    try testing.expectEqualStrings(loops_after_load, landed);
    // The script still loops: the Browser's end stops it.
    host.endPages();
}

test "reload answers once the page has loaded again, though its load queued a script that never yields (GH #645, GH #684)" {
    if (readThread(@intCast(std.Thread.getCurrentId())) == null) return error.SkipZigTest;
    var gpa: LeakChecked = .init;
    defer testing.expect(gpa.deinit() == .ok) catch @panic("leak");
    const allocator = gpa.allocator();
    const host = try BrowserHost.start(allocator, .{});
    defer host.stop();
    host.test_give_up = host_give_up;
    const tab = try host.createTab(.{});
    // Its first load leaves the thread free.
    allocator.free(try host.navigate(allocator, tab, loops_after_reload, .{ .wait = .complete, .timeout_ms = give_up.hostCall(give_up.default_ms) }));

    var command: Command = .{ .host = host, .allocator = allocator, .tab = tab, .kind = .reload };
    const landed = try command.answer();
    defer allocator.free(landed);
    try testing.expectEqualStrings(loops_after_reload, landed);
    host.endPages();
}

test "reload answers before the task its reloaded page's load event queued, not after it (GH #684)" {
    if (readThread(@intCast(std.Thread.getCurrentId())) == null) return error.SkipZigTest;
    var gpa: LeakChecked = .init;
    defer testing.expect(gpa.deinit() == .ok) catch @panic("leak");
    const allocator = gpa.allocator();
    const host = try BrowserHost.start(allocator, .{});
    defer host.stop();
    host.test_give_up = host_give_up;
    const tab = try host.createTab(.{});
    allocator.free(try host.navigate(allocator, tab, marks_after_reload, .{ .wait = .complete, .timeout_ms = give_up.hostCall(give_up.default_ms) }));

    var command: Command = .{ .host = host, .allocator = allocator, .tab = tab, .kind = .reload };
    const landed = try command.answer();
    defer allocator.free(landed);
    // Read where the reload's readiness was met: before that task.
    try testing.expectEqualStrings(marks_after_reload, landed);
    // A command posted now waits behind the task, which did run.
    const later = try host.tabUrl(allocator, tab);
    defer allocator.free(later);
    try testing.expect(std.mem.endsWith(u8, later, "#ran"));
}

/// An allocator that makes one thread late, as a busy host does: it sleeps before each
/// of its allocations, long enough for a page to load. A command's own thread allocates
/// between its steps, so whatever it did only after the navigation had begun comes after
/// the page's load, and after the script that the load has queued.
const Late = struct {
    child: std.mem.Allocator,
    thread: std.atomic.Value(u64) = .init(0),

    fn allocator(self: *Late) std.mem.Allocator {
        return .{ .ptr = self, .vtable = &.{ .alloc = alloc, .resize = resize, .remap = remap, .free = free } };
    }

    fn of(context: *anyopaque) *Late {
        return @ptrCast(@alignCast(context));
    }

    fn alloc(context: *anyopaque, len: usize, alignment: std.mem.Alignment, ret_addr: usize) ?[*]u8 {
        const self = of(context);
        if (self.thread.load(.acquire) == @as(u64, @intCast(std.Thread.getCurrentId()))) sleepMs(300);
        return self.child.rawAlloc(len, alignment, ret_addr);
    }

    fn resize(context: *anyopaque, memory: []u8, alignment: std.mem.Alignment, new_len: usize, ret_addr: usize) bool {
        return of(context).child.rawResize(memory, alignment, new_len, ret_addr);
    }

    fn remap(context: *anyopaque, memory: []u8, alignment: std.mem.Alignment, new_len: usize, ret_addr: usize) ?[*]u8 {
        return of(context).child.rawRemap(memory, alignment, new_len, ret_addr);
    }

    fn free(context: *anyopaque, memory: []u8, alignment: std.mem.Alignment, ret_addr: usize) void {
        of(context).child.rawFree(memory, alignment, ret_addr);
    }
};

test "navigate, reload and a step back answer once the page has loaded, though their caller's thread comes late (GH #1037)" {
    if (readThread(@intCast(std.Thread.getCurrentId())) == null) return error.SkipZigTest;
    const Case = struct { kind: @FieldType(Command, "kind"), first: ?[]const u8, second: ?[]const u8 = null, url: []const u8 = "", answers: []const u8 };
    for ([_]Case{
        .{ .kind = .navigate, .first = null, .url = loops_after_load, .answers = loops_after_load },
        .{ .kind = .reload, .first = loops_after_reload, .answers = loops_after_reload },
        .{ .kind = .back, .first = loops_after_back, .second = "data:text/html,<p>after it", .answers = "back" },
    }) |case| {
        errdefer std.debug.print("{s}\n", .{@tagName(case.kind)});
        var gpa: LeakChecked = .init;
        defer testing.expect(gpa.deinit() == .ok) catch @panic("leak");
        const allocator = gpa.allocator();
        var late: Late = .{ .child = allocator };
        const host = try BrowserHost.start(late.allocator(), .{});
        defer host.stop();
        // Its page's script holds the Browser's thread from the load on.
        host.test_give_up = .{ .read = readThread, .quiet_ms = give_up.floor_ms, .limit_ms = give_up.floor_ms };
        const tab = try host.createTab(.{});
        for ([_]?[]const u8{ case.first, case.second }) |before| {
            allocator.free(try host.navigate(allocator, tab, before orelse continue, .{ .wait = .complete, .timeout_ms = give_up.hostCall(give_up.default_ms) }));
        }
        var command: Command = .{ .host = host, .allocator = allocator, .tab = tab, .kind = case.kind, .url = case.url, .late = &late };
        const landed = try command.answer();
        defer allocator.free(landed);
        try testing.expectEqualStrings(case.answers, landed);
        host.endPages();
    }
}
