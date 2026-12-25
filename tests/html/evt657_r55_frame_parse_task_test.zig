//! Lane evt657, round 55 (GitHub #1212): the task in which a frame's document is made and parsed is the document's.
//!
//! A navigation of a frame ends in a task that names no document, for the one that it is of at its beginning goes in it ([ruling
//! queuetask1-1]). The event loop takes the time of a task for its document, so nobody took the time of this one: a page with a srcdoc
//! frame whose script is long had a long animation frame that names the script and says that nothing was blocked.
//!
//! Long Animation Frames, "record task end time": a task's time is one of the frame's task durations, and `blockingDuration` has what each
//! took over 50 ms. Chrome 160 says 12 for a script of 60 ms in a srcdoc frame of an http page (2026-12-24).
//!
//! On a clock that only the page's script moves (platform `virtual_clock`).

const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const engine = @import("engine");
const browser_mod = @import("browser");
const html = @import("html");
const platform = @import("platform");
const loop_settle = @import("loop_settle.zig");

fn advanceSteps(data: ?*anyopaque, args: []const runtime.JSValue) runtime.EngineError!runtime.JSValue {
    const of: *platform.BrowserPlatform = @ptrCast(@alignCast(data.?));
    platform.adapter.advanceClock(of, @intFromFloat(args[0].number * std.time.ns_per_ms));
    return .undefined;
}

const Case = struct {
    what: []const u8,
    how: enum { load, loadBeforeAFrame },
    /// How the frame has its document: as its `srcdoc`, or at the address of a blob of this type.
    type: []const u8 = "srcdoc",
    /// The frame's document.
    text: []const u8,
    /// What a long animation frame says of what it blocked and of its scripts, then the long tasks.
    heard: []const u8,
};

const cases = [_]Case{
    .{
        .what = "a script of 60 ms blocked for 10, where an animation frame is open already",
        .how = .loadBeforeAFrame,
        .text = "<script>top.advanceClock(60)</script>",
        .heard = "frame blocked 10, scripts 60; task same-origin-descendant 60",
    },
    .{
        .what = "a script of 60 ms blocked for 10, where none is",
        .how = .load,
        .text = "<script>top.advanceClock(60)</script>",
        .heard = "frame blocked 10, scripts 60; task same-origin-descendant 60",
    },
    .{
        .what = "two scripts of one document are one task",
        .how = .loadBeforeAFrame,
        .text = "<script>top.advanceClock(30)</script><p>between</p><script>top.advanceClock(40)</script>",
        .heard = "frame blocked 20, scripts 30 40; task same-origin-descendant 70",
    },
    .{
        .what = "an XML document's are too",
        .how = .loadBeforeAFrame,
        .type = "application/xhtml+xml",
        .text = "<html xmlns='http://www.w3.org/1999/xhtml'><head><title>x</title></head><body><script>top.advanceClock(30)</script><script>top.advanceClock(40)</script></body></html>",
        .heard = "frame blocked 20, scripts 30 40; task same-origin-descendant 70",
    },
};

test "evt657 r55: the task in which a frame's document is parsed counts for the page's long animation frame" {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    var advance: runtime.BuiltinFunction = .{ .steps = advanceSteps, .data = null };
    const browser = try browser_mod.Browser.init(testing.allocator, .{ .snapshot_path = "", .enable_test_utils = true, .platform = .{ .virtual_clock = true } });
    defer browser.deinit();
    const state = browser.scope.existing(html.platform_state.PlatformState) orelse return error.NoPlatformState;
    advance.data = state.browser orelse return error.NoPlatformState;
    try browser.navigateWithOptions("https://evt657-r55.test/page.html", .window, .{ .skip_load = true });
    const page = browser.current_context orelse return error.NoPage;
    try page.loadHTML("<!doctype html><body></body>", .{ .base_url = "https://evt657-r55.test/page.html" });
    try loop_settle.settle(browser);
    try engine.defineBuiltinFunction(browser.getRealm() orelse return error.NoRealm, "advanceClock", 1, &advance);
    try page.runScript(
        \\globalThis.frames_said = []; globalThis.tasks_said = [];
        \\new PerformanceObserver((list) => { for (const e of list.getEntries()) frames_said.push('frame blocked ' + e.blockingDuration + ', scripts ' + e.scripts.map((s) => s.duration).join(' ')); }).observe({ type: 'long-animation-frame' });
        \\new PerformanceObserver((list) => { for (const e of list.getEntries()) tasks_said.push('task ' + e.name + ' ' + e.duration); }).observe({ type: 'longtask' });
        \\globalThis.load = (type, text) => {
        \\  frames_said.length = tasks_said.length = 0;
        \\  document.querySelector('iframe')?.remove();
        \\  document.body.append(Object.assign(document.createElement('iframe'), type === 'srcdoc' ? { srcdoc: text } : { src: URL.createObjectURL(new Blob([text], { type })) }));
        \\};
        \\// With an update of the rendering that is still to come, as when a page has changed something: the animation frame that began with
        \\// this task is open until then, and the frame's document is parsed in the middle of it.
        \\globalThis.loadBeforeAFrame = (type, text) => { setTimeout(() => { requestAnimationFrame(() => {}); load(type, text); }); };
    );
    var failed = false;
    for (cases) |case| {
        const script = try std.fmt.allocPrint(testing.allocator, "{s}('{s}', `{s}`);", .{ @tagName(case.how), case.type, case.text });
        defer testing.allocator.free(script);
        const escaped = try std.mem.replaceOwned(u8, testing.allocator, script, "</script>", "<\\/script>");
        defer testing.allocator.free(escaped);
        try page.runScript(escaped);
        try loop_settle.settle(browser);
        const found = try page.evaluateScriptToString("[...frames_said, ...tasks_said].join('; ')", testing.allocator);
        defer testing.allocator.free(found);
        testing.expectEqualStrings(case.heard, found) catch {
            std.debug.print("{s}\n", .{case.what});
            failed = true;
        };
    }
    try testing.expect(!failed);
}
