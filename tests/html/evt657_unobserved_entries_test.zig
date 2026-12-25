//! Long tasks and long frames that nobody observes (GitHub #1460).
//!
//! A long task is told to every window of its page (Long Tasks 4.1), and a frame that took long to each of its origins. A news page has
//! hundreds of windows, most of them an advertiser's pixel, and hardly one of them has an observer. An entry object for each cost such
//! a page tens of milliseconds for every long task, which made the next frame a long one too.
//!
//! What is there for nobody is kept as a record, and is an object from the moment on in which somebody asks: observe() with `buffered`,
//! or getEntries() for a type that the timeline gives out. A page cannot tell the two apart.
//!
//! A task is long on the Browser's virtual clock: `busy(ms)` moves it, as real time moves under a long script, and no real time passes.
const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const engine = @import("engine");
const browser_mod = @import("browser");
const html = @import("html");
const platform = @import("platform");
const loop_settle = @import("loop_settle.zig");

/// `advanceClock(ms)`: the testing platform's advanceClock for the Browser whose platform state is `data`, called from inside a script.
fn advanceSteps(data: ?*anyopaque, args: []const runtime.JSValue) runtime.EngineError!runtime.JSValue {
    const browser_platform: *platform.BrowserPlatform = @ptrCast(@alignCast(data.?));
    if (args.len == 0 or args[0] != .number) return runtime.EngineError.TypeError;
    const ms = args[0].number;
    if (!(ms > 0) or ms > 1_000) return runtime.EngineError.TypeError;
    platform.adapter.advanceClock(browser_platform, @intFromFloat(ms * std.time.ns_per_ms));
    return .undefined;
}

const helpers =
    \\globalThis.busy = (ms) => advanceClock(typeof ms === 'number' ? ms : 55);
    \\busy(5);
    \\// A task of `ms`, and then the end of all that it brings.
    \\const task = (ms) => new Promise((done) => setTimeout(() => { busy(ms); setTimeout(done, 40); }));
    \\const frame = (attributes = {}, into = document) => { const f = into.createElement('iframe'); for (const [name, value] of Object.entries(attributes)) f.setAttribute(name, value); return into.body.appendChild(f); };
    \\const buffered = (win, type) => new Promise((said) => { const observer = new win.PerformanceObserver((list, _, { droppedEntriesCount }) => { observer.disconnect(); said([list.getEntries(), droppedEntriesCount]); }); observer.observe({ type, buffered: true }); });
    \\const about = ({ name, duration, attribution: [a] }) => [name, duration, a.containerType, a.containerId, a.containerName, a.containerSrc].join(' ').trim();
;

const Page = struct {
    advance: runtime.BuiltinFunction,
    browser: *browser_mod.Browser,

    fn open(self: *Page) !void {
        self.advance = .{ .steps = advanceSteps, .data = null };
        self.browser = try browser_mod.Browser.init(testing.allocator, .{ .snapshot_path = "", .platform = .{ .virtual_clock = true } });
        errdefer self.browser.deinit();
        const state = self.browser.scope.existing(html.platform_state.PlatformState) orelse return error.NoPlatformState;
        self.advance.data = state.browser orelse return error.NoPlatformState;
        try self.browser.navigateWithOptions("https://evt657-u.test/page.html", .window, .{ .skip_load = true });
        const page = self.browser.current_context orelse return error.NoPage;
        try page.loadHTML("<!doctype html><link rel=icon href=data:,><body></body>", .{ .base_url = "https://evt657-u.test/page.html" });
        try loop_settle.settle(self.browser);
        try engine.defineBuiltinFunction(self.browser.getRealm() orelse return error.NoRealm, "advanceClock", 1, &self.advance);
        try page.runScript("(() => { " ++ helpers ++ " Object.assign(globalThis, { task, frame, buffered, about }); })()");
    }

    /// What the async function with the body `script` answers. OWNED.
    fn ask(self: *Page, script: []const u8) ![]u8 {
        const page = self.browser.current_context orelse return error.NoPage;
        const source = try std.fmt.allocPrint(testing.allocator, "globalThis.answer = undefined; (async () => {{ {s} }})().then((a) => {{ answer = a; }}, (e) => {{ answer = 'failed: ' + e; }});", .{script});
        defer testing.allocator.free(source);
        try page.runScript(source);
        try loop_settle.settle(self.browser);
        return page.evaluateScriptToString("String(answer)", testing.allocator);
    }

    fn expect(self: *Page, what: []const u8, script: []const u8, answer: []const u8) !void {
        const found = try self.ask(script);
        defer testing.allocator.free(found);
        errdefer std.debug.print("{s}\n", .{what});
        try testing.expectEqualStrings(answer, found);
    }

    /// The platform objects that the Browser has now.
    fn objects(self: *Page) usize {
        return self.browser.scope.slab.stats().currently_allocated;
    }
};

test "evt657 unobserved entries: a long task makes no object in a window where nobody observes, nor does a long frame" {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    var page: Page = undefined;
    try page.open();
    defer page.browser.deinit();
    // Nine windows, and what a first task makes once.
    try page.expect("the frames", "for (let i = 0; i < 8; i++) frame(); await task(5); await task(60); return frames.length;", "8");
    const before = page.objects();
    try page.expect("three long tasks", "await task(60); await task(60); await task(60); return 'done';", "done");
    try testing.expectEqual(before, page.objects());
    // Two long frames of the page's.
    try page.expect("two long frames", "for (let i = 0; i < 2; i++) await new Promise((done) => requestAnimationFrame(() => { busy(70); setTimeout(done, 40); })); return 'done';", "done");
    try testing.expectEqual(before, page.objects());
}

test "evt657 unobserved entries: who asks for what came before hears the same as an observer that was there" {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    var page: Page = undefined;
    try page.open();
    defer page.browser.deinit();
    try page.expect("the containers as they were, and the order across two observers",
        \\const child = frame({ id: 'one', name: 'first', src: 'about:blank' });
        \\await task(60);
        \\// A task of the frame's own: its script, on its timer.
        \\child.contentWindow.eval('setTimeout(() => top.busy(70))'); await task(5);
        \\// What the frame is called now is nothing to what it was.
        \\child.id = 'renamed'; child.name = 'later';
        \\const live = [], observer = new PerformanceObserver((list) => { live.push(...list.getEntries()); });
        \\observer.observe({ type: 'longtask' });
        \\await task(80);
        \\const [all] = await buffered(self, 'longtask');
        \\const [again] = await buffered(self, 'longtask');
        \\observer.disconnect();
        \\await task(90);
        \\const [last] = await buffered(self, 'longtask');
        \\const ids = last.map((e) => e.id), starts = last.map((e) => e.startTime);
        \\return [last.map(about).join(', '), live.map(about).join(', '), all.length === again.length && all.every((e, i) => e === again[i]), all.every((e, i) => e === last[i]) && live[0] === last[2],
        \\  ids.every((id, i) => id > 100 && (!i || id > ids[i - 1])), starts.every((t, i) => !i || t > starts[i - 1])].join('; ');
    , "self 60 window, same-origin-descendant 70 iframe one first about:blank, self 80 window, self 90 window; self 80 window; true; true; true; true");
    try page.expect("each window has its own view",
        \\const child = document.querySelector('iframe'), [mine] = await buffered(child.contentWindow, 'longtask');
        \\return mine.map(about).join(', ');
    , "same-origin-ancestor 60 window, self 70 iframe one first about:blank, same-origin-ancestor 80 window, same-origin-ancestor 90 window");
}

test "evt657 unobserved entries: a buffer takes 200, and the rest are counted" {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    var page: Page = undefined;
    try page.open();
    defer page.browser.deinit();
    try page.expect("205 long tasks",
        \\for (let i = 0; i < 205; i++) await task(60);
        \\const [all, dropped] = await buffered(self, 'longtask');
        \\return [all.length, dropped, performance.getEntriesByType('longtask').length].join(' ');
    , "200 5 0");
}

test "evt657 unobserved entries: getEntries() has the long frames that nobody observed, with their scripts" {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    var page: Page = undefined;
    try page.open();
    defer page.browser.deinit();
    try page.expect("two frames",
        \\for (const ms of [70, 90]) await new Promise((done) => requestAnimationFrame(() => { busy(ms); setTimeout(done, 40); }));
        \\const type = 'long-animation-frame', all = performance.getEntriesByType(type), named = performance.getEntriesByName(type), some = performance.getEntries().filter((e) => e.entryType === type);
        \\const same = (list) => list.length === all.length && list.every((e, i) => e === all[i]);
        \\const [heard] = await buffered(self, type);
        \\return [all.length, all.every((e, i) => e.duration >= [70, 90][i] && e.duration < 130), all.map((e) => e.scripts.map((s) => s.invokerType).join('+')).join(' '), all.every((e) => e.id > 100), all.every((e) => e.scripts === e.scripts), same(named), same(some), same(heard)].join('; ');
    , "2; true; user-callback user-callback; true; true; true; true; true");
}
