//! A page that waits for two frames sees them among its scripts, and not behind them all, however fast those come from the cache (GitHub #1759). HTML 8.1.7.3 leaves the
//! moments to the browser: "rendering opportunities are determined based on hardware constraints such as display refresh rates and other factors such as page
//! performance". A frame that a page waits for comes with the next refresh of the display, or once 8 scripts from files of their own have run since it was asked for,
//! whichever is first (src/browser/rendering.zig `scripts_to_a_frame`, which has what the three browsers do).
//!
//! What is a script of a file of its own: a script element with a `src`, classic or module, each time that one runs; an import() that brought its module. A graph of
//! modules is one, however many files it has: Chrome 160, Firefox 162 and Safari 27.3 run it whole, with no frame between two of its files. One whose text is in the page
//! is none: all three run sixty of them between two frames, where something as short as a message is between them.
//!
//! On the testing platform's virtual clock, which this test moves 40 us at each turn of the loop: all of the scripts are over long before the first refresh.
const std = @import("std");
const testing = std.testing;
const engine = @import("engine");
const browser_mod = @import("browser");
const html = @import("html");
const platform = @import("platform");
const give_up = @import("give_up");
const loop_settle = @import("loop_settle.zig");

const page_url = "http://sites2-frames.test/page.html";

/// `total` scripts, one behind another; the first asks for a frame, that one for another, and that for a timer. `at` has how many had run when each came, and `line`
/// what the document's timeline said in each script and in each frame.
const markup =
    \\<!doctype html><script>
    \\const total = 60, at = [], times = [], line = []; let n = 0, over = false;
    \\const file = (k, more = '') => `data:text/javascript,${encodeURIComponent(`${more}ran(${k})`)}`;
    \\const waits = () => requestAnimationFrame((t) => { at.push(n); times.push(t); requestAnimationFrame((t) => { at.push(n); times.push(t); setTimeout(() => at.push(n), 0); }); });
    \\let begins = waits; const ran = () => { n++; line.push(document.timeline.currentTime); if (n === 1) begins(); };
    \\const element = (more) => new Promise((done) => { const s = Object.assign(document.createElement('script'), more); s.onload = done; document.head.append(s); if (!s.src) done(); });
    \\const message = () => new Promise((next) => { const c = new MessageChannel(); c.port1.onmessage = next; c.port2.postMessage(0); });
    \\const ways = {
    \\  classic: async () => { for (let k = 0; k < total; k++) await element({ src: file(k) }); },
    \\  module: async () => { for (let k = 0; k < total; k++) await element({ type: 'module', src: file(k) }); },
    \\  dynamic: async () => { for (let k = 0; k < total; k++) await import(file(k)); },
    \\  graph: async () => { let all = ''; for (let k = 0; k < total - 1; k++) all += `import ${JSON.stringify(file(k))};`; await element({ type: 'module', src: file(total - 1, all) }); },
    \\  inline: async () => { for (let k = 0; k < total; k++) { await element({ textContent: 'ran()' }); await message(); } },
    \\};
    \\const go = (way) => { ways[way]().then(() => { over = true; }); };
    \\</script>
;

const Page = struct {
    browser: *browser_mod.Browser,

    fn open() !Page {
        const browser = try browser_mod.Browser.init(testing.allocator, .{ .snapshot_path = "", .platform = .{ .virtual_clock = true } });
        errdefer browser.deinit();
        try browser.navigateWithOptions(page_url, .window, .{ .skip_load = true });
        const context = browser.current_context orelse return error.NoPage;
        try context.loadHTML(markup, .{ .base_url = page_url });
        try loop_settle.settle(browser);
        return .{ .browser = browser };
    }

    fn close(self: Page) void {
        self.browser.deinit();
    }

    fn holds(self: Page, source: []const u8) !bool {
        const held = try self.browser.evaluateScript(source);
        defer held.release();
        return engine.toBoolean(self.browser.getRealm() orelse return error.NoRealm, held.borrow());
    }

    fn number(self: Page, source: []const u8) !f64 {
        const text = try (self.browser.current_context orelse return error.NoPage).evaluateScriptToString(source, testing.allocator);
        defer testing.allocator.free(text);
        return std.fmt.parseFloat(f64, text);
    }

    /// The loop turns until `source` holds, and the clock goes 40 us at each turn.
    fn turnsUntil(self: Page, source: []const u8) !void {
        const loop = self.browser.event_loop orelse return error.NoEventLoop;
        const state = self.browser.scope.existing(html.platform_state.PlatformState) orelse return error.NoPlatformState;
        const waiting: give_up.Deadline = .default();
        while (!try self.holds(source)) {
            if (!waiting.on(source)) return error.TimedOut;
            _ = loop.runOnceBlocking(0);
            platform.adapter.advanceClock(state.browser orelse return error.NoPlatformState, 40 * std.time.ns_per_us);
        }
    }

    /// What `source` gives, for a test that has failed.
    fn tell(self: Page, source: []const u8) void {
        const text = (self.browser.current_context orelse return).evaluateScriptToString(source, testing.allocator) catch return;
        defer testing.allocator.free(text);
        std.debug.print("{s}\n", .{text});
    }

    fn framesSoFar(self: Page) !u64 {
        const loop = self.browser.event_loop orelse return error.NoEventLoop;
        return if (loop.frame_clocks.items.len == 0) 0 else loop.frame_clocks.items[0].frame_number;
    }
};

/// How many scripts had run at the first frame, at the second and at the timer behind it.
fn comeAt(comptime way: []const u8) ![3]f64 {
    const page = try Page.open();
    defer page.close();
    _ = try page.holds("(go('" ++ way ++ "'), true)");
    try page.turnsUntil("over");
    if (!try page.holds("n === total")) return error.NotAllRan;
    try page.turnsUntil("at.length === 3");
    try testing.expect(try page.holds("times[1] > times[0]"));
    return .{ try page.number("String(at[0])"), try page.number("String(at[1])"), try page.number("String(at[2])") };
}

fn expectAmong(comptime way: []const u8) !void {
    const at = try comeAt(way);
    errdefer std.debug.print("{s}: at {d}, {d} and {d} of 60\n", .{ way, at[0], at[1], at[2] });
    // Eight behind the one that asked, eight behind the frame that asked, and what was on its way by then.
    try testing.expect(at[0] >= 9 and at[0] <= 11);
    try testing.expect(at[1] >= at[0] + 8 and at[1] <= at[0] + 11);
    try testing.expect(at[2] >= at[1] and at[2] <= at[1] + 4);
}

test "a frame comes among scripts from files of their own: classic ones" {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    try expectAmong("classic");
}

test "a frame comes among scripts from files of their own: modules" {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    try expectAmong("module");
}

test "a frame comes among scripts from files of their own: those of import()" {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    try expectAmong("dynamic");
}

test "a graph of modules is one script, and those with their text in the page are none" {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    inline for (.{ "graph", "inline" }) |way| {
        const at = try comeAt(way);
        errdefer std.debug.print("{s}: at {d}, {d} and {d} of 60\n", .{ way, at[0], at[1], at[2] });
        try testing.expectEqual([3]f64{ 60, 60, 60 }, at);
    }
}

test "a page that waits for no frame has none for its scripts" {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try Page.open();
    defer page.close();
    const before = try page.framesSoFar();
    _ = try page.holds("(begins = () => {}, go('classic'), true)");
    try page.turnsUntil("over");
    try testing.expectEqual(before, try page.framesSoFar());
}

test "an endless loop of frames goes on at the display's pace when the scripts are over, no two of its times are the same, and the timeline goes with it and never back" {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try Page.open();
    defer page.close();
    _ = try page.holds("(globalThis.agree = true, begins = () => { const f = (t) => { times.push(t); at.push(n); line.push(document.timeline.currentTime); agree = agree && t === line.at(-1); if (times.length < 40) requestAnimationFrame(f); }; requestAnimationFrame(f); }, go('classic'), true)");
    try page.turnsUntil("over");
    const among = try page.number("String(times.length)");
    errdefer page.tell("`${at.join()} | ${times.map((t) => t.toFixed(2)).join()}`");
    // Sixty scripts are seven frames, and no more.
    try testing.expect(among >= 6 and among <= 7);
    try page.turnsUntil("times.length === 40");
    try testing.expect(try page.holds("times.every((t, i) => i === 0 || t > times[i - 1])"));
    try testing.expect(try page.holds("agree && line.every((t, i) => i === 0 || t >= line[i - 1])"));
    // The first refresh behind them is half an interval away at least, and from there on each is one interval behind the last.
    try testing.expect(try page.holds("times.slice(1).every((t, i) => at[i + 1] < 60 || i === 0 || t - times[i] > 8.2)"));
    try testing.expect(try page.holds("times.slice(-20).every((t, i, all) => i === 0 || Math.abs(t - all[i - 1] - 16.667) < 0.2)"));
}
