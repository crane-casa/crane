//! A client closes a popup and goes on at once with the page that opened it:
//! the page's scripts are its own, and none of them ends with the popup. In
//! Chrome 160.0.8195.19 each of 20 scripts sent right behind such a
//! Target.closeTarget gave its answer; in Crane 18 of 20 failed with
//! "Execution was terminated", a second later too. (tests/devtools/
//! hung_tab_test.zig, hung tab 4, has the same for tabs that opened nobody.)
//! The close asks for the abort of the script that the popup runs. The popup
//! ran none, but the end of its realm calls into the engine in that realm (it
//! puts the wrappers that somebody keeps into a Set), the engine takes the
//! interrupt there, and a termination that finds no script waits for the next.

const std = @import("std");
const testing = std.testing;
const cdp = @import("cdp_client.zig");
const give_up = @import("give_up");
const fixture = @import("f3_worker_fixture.zig");

const browser = @import("browser");

const Fixture = fixture.Fixture;
const LeakChecked = fixture.LeakChecked;

/// The answer to command `id`, once it is there. OWNED.
fn answerTo(fx: *Fixture, id: i64) !std.json.Parsed(std.json.Value) {
    var prefix_buffer: [32]u8 = undefined;
    const prefix = try std.fmt.bufPrint(&prefix_buffer, "{{\"id\":{d},", .{id});
    const deadline = give_up.Deadline.default();
    while (true) {
        for (fx.client.?.queued.items, 0..) |text, i| {
            if (!std.mem.startsWith(u8, text, prefix)) continue;
            const parsed = try std.json.parseFromSlice(std.json.Value, fx.allocator, text, .{ .allocate = .alloc_always });
            fx.allocator.free(fx.client.?.queued.orderedRemove(i));
            return parsed;
        }
        if (deadline.expired()) return error.NoAnswer;
        const r = try fx.call("Browser.getVersion", "{}", "");
        r.deinit();
    }
}

/// On the Browser's thread, what Target.closeTarget asks of it, in the order
/// that its race takes nearly always: the abort is there as the tab closes.
const Close = struct {
    host: *browser.BrowserHost,
    tab: browser.Browser.TabId,
    result: anyerror!void = {},
    over: std.atomic.Value(bool) = .init(false),

    /// From a thread of its own: the test's asks for the abort again
    /// meanwhile, as DevTools' watch does (Server.watchAbort).
    fn call(self: *Close) void {
        defer self.over.store(true, .release);
        self.host.call(self, run) catch |err| {
            self.result = err;
        };
    }

    fn run(context: ?*anyopaque, b: *browser.Browser) void {
        const self: *Close = @ptrCast(@alignCast(context.?));
        self.host.abortTabScript(self.tab);
        self.result = b.closeTab(self.tab, .{ .prompt_unload = false });
    }
};

/// What the popup shows as it is closed. The plain ones are those that left the
/// order behind; what else it does as it goes may take the request first.
const popups = [_][]const u8{
    "window.w = open('about:blank'); 0",
    "new Promise((r) => { window.w = open('/other/page.html'); w.onload = () => r(0); })",
    "new Promise((r) => { window.w = open('/other/page.html'); w.onload = () => { w.document.body.innerHTML = '<img src=/hang?image><link rel=stylesheet href=/hang?sheet><p>a</p>'; r(0); }; })",
    "new Promise((r) => { window.w = open('/other/page.html'); w.onload = () => { window.watch = new w.IntersectionObserver(() => {}); watch.observe(w.document.querySelector('p')); r(0); }; })",
};

test "an abort that is asked for a tab as it closes finds no script in the end of its realm, and none after it" {
    var gpa: LeakChecked = .init;
    defer testing.expect(gpa.deinit() == .ok) catch @panic("leak");
    const allocator = gpa.allocator();
    var fx = try Fixture.open(allocator, .{});
    defer fx.close();

    for (popups) |popup| {
        errdefer std.debug.print("closed: {s}\n", .{popup});
        allocator.free(try fx.evaluate(popup));
        var close: Close = .{ .host = (try fx.browserHost()), .tab = try popupOf(&fx) };
        try (try fx.browserHost()).call(&close, Close.run);
        try close.result;
        try expectOpenerAnswers(&fx);
    }
}

test "a script of a tab that starts after the abort was asked for, as the tab closes, still ends: a pagehide handler that never returns" {
    var gpa: LeakChecked = .init;
    defer testing.expect(gpa.deinit() == .ok) catch @panic("leak");
    const allocator = gpa.allocator();
    var fx = try Fixture.open(allocator, .{});
    defer fx.close();
    // (The handler is stopped when its page has had its time, which the DevTools server counts.)
    @import("page_ways.zig").hasLittleTime(fx.server.?);

    // The second time a handler of the page that opened the tab comes first,
    // and takes the interrupt: its script, of another tab, runs on, and the
    // closed tab's behind it is ended.
    for ([_][]const u8{ "", "w.addEventListener('pagehide', () => { let n = 0; for (let i = 0; i < 300000; i++) n += i; window.mine = n; });" }) |first| {
        errdefer std.debug.print("before it: {s}\n", .{first});
        var source_buffer: [512]u8 = undefined;
        allocator.free(try fx.evaluate(try std.fmt.bufPrint(&source_buffer,
            \\new Promise((r) => {{ window.mine = window.began = null; window.w = open('/other/page.html'); w.onload = () => {{
            \\  {s}
            \\  w.eval("addEventListener('pagehide', () => {{ opener.began = true; for (;;) (() => 0)(); }})");
            \\  r(0);
            \\}}; }})
        , .{first})));
        var close: Close = .{ .host = (try fx.browserHost()), .tab = try popupOf(&fx) };
        const thread = try std.Thread.spawn(.{}, Close.call, .{&close});
        const deadline = give_up.Deadline.default();
        var held = false;
        while (!close.over.load(.acquire)) {
            _ = (try fx.browserHost()).renewTabAbort(close.tab);
            // Whatever runs is stopped, so that the test ends and says why.
            if (!held and deadline.expired()) {
                held = true;
                (try fx.browserHost()).abortAnyScript();
            }
            // At DevTools' pace, not faster than the engine serves them.
            std.Io.sleep(testing.io, .fromMilliseconds(5), .awake) catch {};
        }
        thread.join();
        if (held) return error.HandlerHeldTheThread;
        try close.result;
        // It had begun, and the page that opened the tab runs on.
        try fx.expectEvaluate("began && w.closed && mine === null", if (first.len == 0) yes else no);
        try expectOpenerAnswers(&fx);
    }
}

const yes = "{\"type\":\"boolean\",\"value\":true}";
const no = "{\"type\":\"boolean\",\"value\":false}";

/// The tab that the fixture's page opened: the last one that is no other's.
fn popupOf(fx: *Fixture) !browser.Browser.TabId {
    const tabs = try (try fx.browserHost()).listTabs(fx.allocator);
    defer browser.Browser.freeTabs(fx.allocator, tabs);
    for (tabs) |t| if (t.opener == fx.tab) return t.id;
    return error.NoPopup;
}

/// A command to the fixture's page gives its answer.
fn expectOpenerAnswers(fx: *Fixture) !void {
    const answer = try fx.call("Runtime.evaluate", "{\"expression\":\"(() => { let n = 0; for (let i = 0; i < 300000; i++) n += i; return 'done'; })()\",\"returnByValue\":true}", fx.page_session);
    defer answer.deinit();
    errdefer std.debug.print("the opener's script: {s}\n", .{cdp.stringAt(answer.value, "error.message") orelse "?"});
    try testing.expectEqualStrings("done", cdp.stringAt(answer.value, "result.result.value") orelse "");
}

test "a popup that a client closes ends no script of the page that opened it, whether it is sent right behind the close or runs already" {
    var gpa: LeakChecked = .init;
    defer testing.expect(gpa.deinit() == .ok) catch @panic("leak");
    var fx = try Fixture.open(gpa.allocator(), .{});
    defer fx.close();

    for (0..12) |round| {
        fx.allocator.free(try fx.evaluate("new Promise((r) => { window.w = open('/other/page.html'); w.onload = () => r(0); })"));
        const made = try fx.awaitEvent("Target.targetCreated", "", "page");
        defer made.deinit();
        // An odd round has the script running as the popup is closed: it is
        // sent first, and is long enough to be met.
        const source = "{\"expression\":\"(() => { let n = 0; for (let i = 0; i < 300000; i++) n += i; return 'done'; })()\",\"returnByValue\":true}";
        const early = if (round % 2 == 1) try fx.sendOnly("Runtime.evaluate", source, fx.page_session) else null;
        var params_buffer: [128]u8 = undefined;
        _ = try fx.sendOnly("Target.closeTarget", try std.fmt.bufPrint(&params_buffer, "{{\"targetId\":\"{s}\"}}", .{cdp.stringAt(made.value, "params.targetInfo.targetId").?}), "");
        const late = try fx.sendOnly("Runtime.evaluate", source, fx.page_session);
        for ([_]?i64{ early, late }) |sent| if (sent) |id| {
            const answer = try answerTo(&fx, id);
            defer answer.deinit();
            errdefer std.debug.print("round {d}: {s}\n", .{ round, cdp.stringAt(answer.value, "error.message") orelse "?" });
            try testing.expectEqualStrings("done", cdp.stringAt(answer.value, "result.result.value") orelse "");
        };
        const gone = try fx.awaitEvent("Target.targetDestroyed", "", null);
        gone.deinit();
    }
}
