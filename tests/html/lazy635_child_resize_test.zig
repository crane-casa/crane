//! A child navigable's resize event ([rulings lazy635-11, -20, -22]).
//!
//! The child's viewport is its iframe's content box, which only a layout of
//! the parent knows. The resize steps read it only where geometry is in play
//! already - the parent is laid out (a geometry read laid it out), or the
//! child's Window has a resize listener - so a page that reads no geometry
//! pays for no boxes ([ruling geo2-28]), and every read of the child's
//! viewport records the size a later resize is told against.
//!
//! A read of the container that fails for lack of memory is not "no box":
//! the resize steps keep what they saw. At lane lazy635's a9a935453 such a
//! read answered the default size (1024x768), so a frame out of memory saw
//! the viewport jump to it and the next frame saw it jump back: a resize
//! event for a viewport that never changed. And a layout pass whose style
//! read ran out of memory was kept with boxes missing (protocol 6.9
//! passRanOutOfMemory; kit/html_layout lazy635_oom_pass_test.zig).
const std = @import("std");
const testing = std.testing;
const give_up = @import("give_up");
const browser_mod = @import("browser");
const html = @import("html");
const platform = @import("platform");
const loop_settle = @import("loop_settle.zig");
const oom_round = @import("oom_round.zig");
const AgentThreadFailures = @import("agent_thread_failures.zig").AgentThreadFailures;
const Browser = browser_mod.Browser;

fn onFreshThread(comptime body: fn () anyerror!void) !void {
    const Run = struct {
        failure: ?anyerror = null,
        fn thread(self: *@This()) void {
            body() catch |err| {
                if (@errorReturnTrace()) |trace| std.debug.dumpErrorReturnTrace(trace);
                self.failure = err;
            };
        }
    };
    var state: Run = .{};
    const thread = try std.Thread.spawn(.{}, Run.thread, .{&state});
    thread.join();
    if (state.failure) |err| return err;
}

/// An iframe whose content box is 300x150 (the UA's 2px border outside it).
const page_html =
    \\<!doctype html><body style="margin:0">
    \\<iframe id=f width=300 height=150 srcdoc="<!doctype html><p id=m>child</p>"></iframe>
    \\<script>globalThis.f = document.getElementById('f'); globalThis.resizes = 0;</script>
;

fn evaluate(browser: *Browser, source: []const u8) ![]u8 {
    const context = browser.current_context orelse return error.NoPage;
    return context.evaluateScriptToString(source, testing.allocator);
}

fn expectEval(browser: *Browser, source: []const u8, expected: []const u8) !void {
    const got = try evaluate(browser, source);
    defer testing.allocator.free(got);
    if (!std.mem.eql(u8, got, expected)) std.debug.print("{s}\n  expected: {s}\n  got:      {s}\n", .{ source, expected, got });
    try testing.expectEqualStrings(expected, got);
}

fn run(browser: *Browser, source: []const u8) !void {
    const got = try evaluate(browser, source);
    testing.allocator.free(got);
}

/// Turn the loop until `condition` answers "true": the loop settles each
/// turn (no fixed short wait), and the bound is only a net.
fn until(browser: *Browser, condition: []const u8) !void {
    const waiting: give_up.Deadline = .default();
    while (waiting.on(condition)) {
        const got = try evaluate(browser, condition);
        defer testing.allocator.free(got);
        if (std.mem.eql(u8, got, "true")) return;
        try loop_settle.settle(browser);
    }
    std.debug.print("never true: {s}\n", .{condition});
    return error.ConditionNeverMet;
}

/// One rendering update of the page after this point: its resize steps run.
fn nextFrame(browser: *Browser) !void {
    try run(browser, "globalThis.framed = false; requestAnimationFrame(() => { globalThis.framed = true; })");
    try until(browser, "globalThis.framed");
}

fn open(browser: *Browser) !void {
    try browser.navigate("about:blank", .window);
    const context = browser.current_context orelse return error.NoPage;
    try context.loadHTML(page_html, .{ .base_url = "https://lazy635.test/resize.html" });
    try until(browser, "f.contentDocument !== null && f.contentDocument.readyState === 'complete' && f.contentDocument.getElementById('m') !== null");
}

fn browserPlatformOf(browser: *Browser) !*platform.BrowserPlatform {
    const realm = browser.getRealm() orelse return error.NoRealm;
    return html.platform_state.of(realm) orelse error.NoBrowserPlatform;
}

fn noGeometryNoLayout() !void {
    const browser = try Browser.init(testing.allocator, .{ .snapshot_path = "" });
    defer browser.deinit();
    try open(browser);
    const bp = try browserPlatformOf(browser);
    // Rendering updates with DOM work in the page and in the frame, and the
    // frame resized: nothing reads geometry and nothing listens for resize.
    try run(browser,
        \\globalThis.ticks = 0;
        \\const tick = () => {
        \\  document.body.append(document.createElement('p'));
        \\  f.contentDocument.body.append(f.contentDocument.createElement('p'));
        \\  f.style.width = (300 + ticks) + 'px';
        \\  if (++globalThis.ticks < 5) requestAnimationFrame(tick);
        \\};
        \\requestAnimationFrame(tick);
    );
    try until(browser, "globalThis.ticks >= 5");
    try nextFrame(browser);
    try testing.expectEqual(@as(u64, 0), platform.adapter.layoutPasses(bp));
    // A read of the child's viewport is a geometry read: it lays the page out.
    try expectEval(browser, "String(f.contentWindow.innerWidth)", "304");
    try testing.expect(platform.adapter.layoutPasses(bp) > 0);
}

test "a page with an iframe and rendering updates is laid out by nothing while nothing reads geometry or listens for resize" {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    try onFreshThread(noGeometryNoLayout);
}

fn listenerOnly() !void {
    const browser = try Browser.init(testing.allocator, .{ .snapshot_path = "" });
    defer browser.deinit();
    try open(browser);
    // A listener and no geometry read anywhere: the resize steps read the
    // container for it, and a later resize fires.
    try run(browser, "f.contentWindow.addEventListener('resize', () => { resizes++; })");
    try nextFrame(browser);
    try nextFrame(browser);
    try expectEval(browser, "String(resizes)", "0");
    try run(browser, "f.style.width = '400px'");
    try nextFrame(browser);
    try expectEval(browser, "String(resizes)", "1");
    try nextFrame(browser);
    try expectEval(browser, "String(resizes)", "1");
}

test "a child Window with a resize listener gets its resize event when its iframe resizes, with no geometry read on the page" {
    try onFreshThread(listenerOnly);
}

fn observeThenResize() !void {
    const browser = try Browser.init(testing.allocator, .{ .snapshot_path = "" });
    defer browser.deinit();
    try open(browser);
    try nextFrame(browser);
    // Task T reads the child's viewport; task T+1, with no rendering update
    // between, listens and resizes the iframe. The read in T is the size the
    // next rendering update tells the resize against.
    try expectEval(browser, "String(f.contentWindow.innerWidth)", "300");
    try run(browser, "f.contentWindow.addEventListener('resize', () => { resizes++; }); f.style.width = '400px';");
    try nextFrame(browser);
    try expectEval(browser, "String(resizes)", "1");
    try expectEval(browser, "String(f.contentWindow.innerWidth)", "400");
}

test "a child's viewport read in one task and its iframe resized in the next fire a resize at the next rendering update" {
    try onFreshThread(observeThenResize);
}

fn noResizeFromAFailedRead() !void {
    var memory: AgentThreadFailures = .init(std.heap.c_allocator, .{});
    const failing = &memory.failing;
    // The failures are injected through the allocator given to Browser.init:
    // the Browser's general memory is that allocator's (.host).
    const browser = try Browser.init(memory.allocator(), .{ .snapshot_path = "", .general_memory = .host });
    defer browser.deinit();
    // Out-of-memory rounds may leave a tree held (an OOM path elsewhere may
    // leak, which is not this test's).
    @import("dom").refcount_teardown.allowLiveNodesAtAgentEnd(&browser.agent_host.deferred_teardown, "out-of-memory rounds may leave a tree held");
    try open(browser);
    // The control, with memory to spare: the listener's first frame records
    // 300x150, and the iframe's resize to 400 fires one event.
    try run(browser, "f.contentWindow.addEventListener('resize', () => { resizes++; })");
    try nextFrame(browser);
    try run(browser, "f.style.width = '400px'");
    try nextFrame(browser);
    try expectEval(browser, "String(resizes)", "1");

    // Each round: with memory, the page changes (its layout must be made
    // again) and asks for a frame; then the round's i-th allocation fails,
    // and every one after it, while that frame's rendering update runs - its
    // resize steps read the iframe's box, whose layout runs out part way.
    // With memory again, a frame reads the box: still 400x150. No round
    // fires a resize: the viewport never changed. Every allocation of the
    // first 64 fails in turn (at a9a935453 the 8th one already fired a
    // resize), then a stride of an eighth of the index, so the sweep reaches
    // the rendering update's last allocation in about a hundred rounds - each
    // round turns the loop to idle twice, and one per allocation ran past the
    // launcher's 300 s.
    var round: usize = 0;
    var failed_rounds: usize = 0;
    var rounds_run: usize = 0;
    while (rounds_run < 1000) : ({
        rounds_run += 1;
        round += if (round < 64) 1 else round / 8;
    }) {
        try run(browser, "document.body.append(document.createElement('p')); requestAnimationFrame(() => {});");
        oom_round.arm(failing, round);
        oom_round.run(browser, failing);
        const induced = oom_round.disarm(failing);
        if (induced) failed_rounds += 1;
        try nextFrame(browser);
        const got = try evaluate(browser, "String(resizes)");
        defer testing.allocator.free(got);
        if (!std.mem.eql(u8, got, "1")) {
            std.debug.print("failing allocation {d}: {s} resize events, 1 expected - a read that ran out of memory was taken for a resize\n", .{ round, got });
            return error.ResizeFromAFailedRead;
        }
        // A round past the rendering update's last allocation fails nothing.
        if (!induced) break;
    } else return error.SweepDidNotEnd;
    if (failed_rounds == 0) return error.NoRoundFailed;
    try expectEval(browser, "String(f.contentWindow.innerWidth)", "400");
}

test "a rendering update whose read of the iframe's box runs out of memory fires no resize: the resize steps keep what they saw" {
    try onFreshThread(noResizeFromAFailedRead);
}
