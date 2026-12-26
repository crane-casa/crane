//! How a performance entry is kept alive (GitHub #1460).
//!
//! An entry lives as long as a list that has it: a buffer of its window's timeline, the buffer of an observer that has not been called yet,
//! or the list that an observer was given. Each owner names its entries to the collector. It used to have a private property for each,
//! named for the entry's address: the engine keeps such a name for good, and makes a new map of the owner for each.
const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const engine = @import("engine");
const browser_mod = @import("browser");
const html = @import("html");
const platform = @import("platform");
const loop_settle = @import("loop_settle.zig");

/// `advanceClock(ms)`: the testing platform's clock of the Browser whose platform state is `data` moves on, as under a long script.
fn advanceSteps(data: ?*anyopaque, args: []const runtime.JSValue) runtime.EngineError!runtime.JSValue {
    const browser_platform: *platform.BrowserPlatform = @ptrCast(@alignCast(data.?));
    if (args.len == 0 or args[0] != .number) return runtime.EngineError.TypeError;
    platform.adapter.advanceClock(browser_platform, @intFromFloat(args[0].number * std.time.ns_per_ms));
    return .undefined;
}

/// `collect()`: a full collection, in the middle of a script.
fn collectSteps(data: ?*anyopaque, _: []const runtime.JSValue) runtime.EngineError!runtime.JSValue {
    engine.requestGarbageCollection(@ptrCast(@alignCast(data.?)));
    return .undefined;
}

const Page = struct {
    advance: runtime.BuiltinFunction,
    collect: runtime.BuiltinFunction,
    browser: *browser_mod.Browser,

    fn open(self: *Page) !void {
        self.* = .{ .advance = .{ .steps = advanceSteps, .data = null }, .collect = .{ .steps = collectSteps, .data = null }, .browser = undefined };
        self.browser = try browser_mod.Browser.init(testing.allocator, .{ .snapshot_path = "", .platform = .{ .virtual_clock = true } });
        errdefer self.browser.deinit();
        const state = self.browser.scope.existing(html.platform_state.PlatformState) orelse return error.NoPlatformState;
        self.advance.data = state.browser orelse return error.NoPlatformState;
        self.collect.data = self.browser.getAgent() orelse return error.NoAgent;
        try self.browser.navigateWithOptions("https://evt657-k.test/page.html", .window, .{ .skip_load = true });
        const page = self.browser.current_context orelse return error.NoPage;
        try page.loadHTML("<!doctype html><link rel=icon href=data:,><body></body>", .{ .base_url = "https://evt657-k.test/page.html" });
        try loop_settle.settle(self.browser);
        const realm = self.browser.getRealm() orelse return error.NoRealm;
        try engine.defineBuiltinFunction(realm, "advanceClock", 1, &self.advance);
        try engine.defineBuiltinFunction(realm, "collect", 0, &self.collect);
    }

    /// The body `script` of an async function says `answer`.
    fn expect(self: *Page, what: []const u8, script: []const u8, answer: []const u8) !void {
        const page = self.browser.current_context orelse return error.NoPage;
        const source = try std.fmt.allocPrint(testing.allocator, "globalThis.answer = undefined; (async () => {{ {s} }})().then((a) => {{ answer = a; }}, (e) => {{ answer = 'failed: ' + e; }});", .{script});
        defer testing.allocator.free(source);
        try page.runScript(source);
        try loop_settle.settle(self.browser);
        const found = try page.evaluateScriptToString("String(answer)", testing.allocator);
        defer testing.allocator.free(found);
        errdefer std.debug.print("{s}\n", .{what});
        try testing.expectEqualStrings(answer, found);
    }

    /// Everything that nobody reaches is gone.
    fn settled(self: *Page) !void {
        for (0..3) |_| {
            engine.requestGarbageCollection(self.browser.getAgent().?);
            try loop_settle.settle(self.browser);
        }
    }

    /// The platform objects that the Browser has.
    fn objects(self: *Page) !usize {
        try self.settled();
        return self.browser.scope.slab.stats().currently_allocated;
    }
};

test "evt657 kept entries: nothing is left in the script heap of an entry that was let go" {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    var page: Page = undefined;
    try page.open();
    defer page.browser.deinit();
    const marks = "const n = {d}; for (let i = 0; i < n; i++) performance.mark('m'); const had = performance.getEntriesByType('mark').length; performance.clearMarks(); return had === n;";
    try page.expect("a few, which make what the first ones make", std.fmt.comptimePrint(marks, .{100}), "true");
    try page.settled();
    const before = engine.heapStatistics(page.browser.getAgent().?).used;
    try page.expect("many at once, each at an address of its own", std.fmt.comptimePrint(marks, .{5000}), "true");
    try page.settled();
    const after = engine.heapStatistics(page.browser.getAgent().?).used;
    // A name and its symbol are more than 64 bytes.
    errdefer std.debug.print("the heap had {d} bytes before 5,000 entries were made and let go, and {d} after\n", .{ before, after });
    try testing.expect(after < before + 5000 * 16);
}

test "evt657 kept entries: an entry lives as long as a list that has it" {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    var page: Page = undefined;
    try page.open();
    defer page.browser.deinit();
    // The first ones, and what they make once.
    const round =
        \\const lists = [], calls = [];
        \\const observer = new PerformanceObserver((list, _, options) => { calls.push(list.getEntries().map((e) => e.name + e.mine).join(' ')); lists.push(list); });
        \\observer.observe({ entryTypes: ['mark', 'measure'] });
        \\for (const name of ['a', 'b', 'c']) performance.mark(name).mine = 1;
        \\performance.measure('d', 'a', 'c').mine = 2;
        \\// The observer's buffer has them, and the timeline's has not any more.
        \\performance.clearMarks('b'); performance.clearMeasures();
        \\collect(); collect();
        \\await new Promise((done) => setTimeout(done, 5));
        \\collect(); collect();
        \\// The list that the observer was given, and the timeline.
        \\const said = [calls.join(), lists[0].getEntries().map((e) => e.name + e.mine).join(' '), performance.getEntries().filter((e) => e.entryType === 'mark').map((e) => e.name + e.mine).join(' ')];
        \\// What is in the buffer when it is asked for.
        \\performance.mark('e').mine = 3; performance.clearMarks(); collect(); collect();
        \\said.push(observer.takeRecords().map((e) => e.name + e.mine).join(' '), observer.takeRecords().length);
        \\performance.mark('f').mine = 4; observer.disconnect(); performance.clearMarks(); collect();
        \\return said.join(', ');
    ;
    const said = "a1 b1 c1 d2, a1 b1 c1 d2, a1 c1, e3, 0";
    try page.expect("the first round", round, said);
    const before = try page.objects();
    try page.expect("the second", round, said);
    try page.expect("the third", round, said);
    // None of them is left.
    try testing.expectEqual(before, try page.objects());
}

test "evt657 kept entries: a timeline that no script has asked for keeps its entries, and goes with its frame" {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    var page: Page = undefined;
    try page.open();
    defer page.browser.deinit();
    const round =
        \\const frame = document.body.appendChild(document.createElement('iframe')), { PerformanceObserver: Observer } = frame.contentWindow;
        \\const long = () => new Promise((done) => setTimeout(() => { advanceClock(60); setTimeout(done, 40); }));
        \\const heard = [], live = new Observer((list) => { for (const e of list.getEntries()) { e.mine = 'mine'; heard.push(e.name); } });
        \\live.observe({ type: 'longtask' });
        \\await long(); await long();
        \\collect(); collect();
        \\// The frame's `performance` has two entries, and no script has asked for it.
        \\const [buffered] = await new Promise((said) => new Observer((list, observer) => { observer.disconnect(); said([list.getEntries().map((e) => e.name + ' ' + e.mine).join()]); }).observe({ type: 'longtask', buffered: true }));
        \\live.disconnect(); frame.remove();
        \\return heard.join() + '; ' + buffered;
    ;
    const said = "same-origin-ancestor,same-origin-ancestor; same-origin-ancestor mine,same-origin-ancestor mine";
    try page.expect("the first frame", round, said);
    const before = try page.objects();
    try page.expect("the second", round, said);
    try testing.expectEqual(before, try page.objects());
}
