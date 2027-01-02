//! What needs nothing of a page is answered while a script of the page runs on and on, or waits in a synchronous request, and what V8 does
//! between two steps of a script is done there (GitHub #1863). The page answered when its script had ended, and so never where that has a
//! mistake in it, which is when a client asks. Chrome 160 answers these (wpt-results/lanes/cmds1/evidence/loopevery1863); Firefox and Safari
//! do not speak the protocol.
//!
//! And a loop that a client begins at a breakpoint is stopped as any other (GitHub #1891).

const std = @import("std");
const testing = std.testing;
const cdp = @import("cdp_client.zig");
const events = @import("page_events.zig");
const PagesIn = @import("page_ways.zig").Way;
const all_ways = @import("page_ways.zig").ways;
const Tab = @import("cmds1_tabs.zig").Tab;

const loop =
    \\var rounds = 0;
    \\function run() {
    \\  console.log('in it');
    \\  for (;;) {
    \\    rounds++;
    \\  }
    \\}
;

const pages = [_]events.Page{
    .{ "/page", "<!doctype html><title>page</title><script src=/loop.js></script>", "" },
    .{ "/other", "<!doctype html><title>other</title>", "" },
    .{ "/loop.js", loop, "Content-Type: text/javascript\r\n" },
    .{ "/hang", "at last", "" },
};

/// `page` has begun to run `script`, whose first word is a console message.
fn begins(page: Tab, script: []const u8) !void {
    const from = page.fx.rec.log.items.len;
    _ = try page.ok("Runtime.enable", .{});
    try page.run(try page.format("setTimeout(() => {{ {s} }})", .{script}));
    _ = try page.hears("Runtime.consoleAPICalled", from, &.{});
}

/// What the browser has, and what the page has only to note. One command by itself, which the page takes between two steps of its script, and behind it all the
/// others at once: a script has fifty milliseconds before such a command, and each of them had waited for that.
fn asksForAll(page: Tab, origin: []const u8) !void {
    _ = try page.ok("Network.setCookie", .{ .url = origin, .name = "a", .value = "1" });
    var asked: Asked = .{ .page = page };
    try asked.tell("Network.deleteCookies", .{ .url = origin, .name = "b" });
    const cookies = try page.tell("Network.getCookies", .{});
    try asked.tell("Emulation.setGeolocationOverride", .{ .latitude = 1, .longitude = 2, .accuracy = 3 });
    try asked.tell("WebAuthn.enable", .{});
    try asked.tell("WebAuthn.addVirtualAuthenticator", .{ .options = .{ .protocol = "ctap2", .transport = "usb" } });
    for ([_][]const u8{ "Browser.getWindowForTarget", "Emulation.clearDeviceMetricsOverride", "Emulation.clearGeolocationOverride", "Fetch.enable", "Inspector.enable", "Inspector.disable", "Network.canEmulateNetworkConditions", "Network.clearBrowserCache", "Network.getAllCookies", "Page.bringToFront", "Page.getNavigationHistory", "Page.resetNavigationHistory", "Page.stopScreencast", "Performance.getMetrics", "Security.enable", "Security.disable", "WebAuthn.disable" }) |method| {
        try asked.tell(method, .{});
    }
    try asked.tell("Page.addScriptToEvaluateOnNewDocument", .{ .source = "0" });
    try asked.tell("Input.setInterceptDrags", .{ .enabled = false });
    try asked.tell("Security.setIgnoreCertificateErrors", .{ .ignore = false });
    try asked.tell("Page.setDownloadBehavior", .{ .behavior = "deny" });
    try asked.tell("Network.emulateNetworkConditionsByRule", .{ .offline = false, .emulateOfflineServiceWorker = false, .matchedNetworkConditions = &[_]bool{} });
    for ([_]bool{ true, false }) |off| try asked.tell("Emulation.setScriptExecutionDisabled", .{ .value = off });
    try asked.allDone();
    try testing.expectEqual(1, cdp.at(page.fx.rec.at(try page.answerAt(cookies)), "result.cookies").?.array.items.len);
    for ([_][]const u8{ "Autofill.enable", "No.such" }) |method| try page.refused(method, .{}, -32601, try page.format("'{s}' wasn't found", .{method}));
}

/// Commands that were sent, each of which is to be done.
const Asked = struct {
    page: Tab,
    sent: [32]struct { method: []const u8, id: i64 } = undefined,
    len: usize = 0,

    fn tell(self: *Asked, method: []const u8, params: anytype) !void {
        self.sent[self.len] = .{ .method = method, .id = try self.page.tell(method, params) };
        self.len += 1;
    }

    fn allDone(self: *const Asked) !void {
        for (self.sent[0..self.len]) |one| {
            errdefer std.debug.print("{s}\n", .{one.method});
            const answer = self.page.fx.rec.at(try self.page.answerAt(one.id));
            if (cdp.at(answer, "result") == null) {
                std.debug.print("{f}\n", .{std.json.fmt(answer, .{})});
                return error.CommandFailed;
            }
        }
    }
};

/// `one` with the pages of the browser on threads of it, and in processes of their own.
fn inEach(one: *const fn (fx: *events.Fixture) anyerror!void) !void {
    for (all_ways) |pages_in| {
        errdefer std.debug.print("the pages have {t}\n", .{pages_in});
        var fx: events.Fixture = .{ .own_processes = pages_in == .processes };
        // (A promise's job that is stopped has had as little time as it needs here.)
        try fx.start(.{ .jobs_wait_ms = 50 }, &pages);
        defer fx.stop();
        try one(&fx);
    }
}

test "a client asks beside a script that runs on and on for all that is the browser's" {
    try inEach(asksBesideALoop);
}

fn asksBesideALoop(fx: *events.Fixture) !void {
    const page: Tab = .first(fx);
    // In a script, in a microtask, and in what a client has sent itself.
    for ([_][]const u8{ "run()", "queueMicrotask(run)" }) |script| {
        errdefer std.debug.print("{s}\n", .{script});
        try page.go("/page");
        try begins(page, script);
        try asksForAll(page, fx.origin);
        _ = try page.ok("Runtime.terminateExecution", .{});
        try page.expect("true", "rounds > 0");
        _ = try page.ok("Fetch.disable", .{});
    }
    try page.go("/page");
    const from = fx.rec.log.items.len;
    const evaluated = try page.tell("Runtime.evaluate", .{ .expression = "run()" });
    _ = try page.hears("Runtime.consoleAPICalled", from, &.{});
    try asksForAll(page, fx.origin);
    try testing.expectEqual(null, fx.rec.responseIndex(evaluated));
    _ = try page.ok("Runtime.terminateExecution", .{});
    _ = try page.answerAt(evaluated);
}

test "a client asks beside a page that waits in a synchronous request for all that is the browser's" {
    try inEach(asksBesideAWait);
}

fn asksBesideAWait(fx: *events.Fixture) !void {
    const page: Tab = .first(fx);
    fx.site.hold("/hang");
    defer fx.site.letGo();
    try page.go("/page");
    try begins(page, "const r = new XMLHttpRequest(); r.open('GET', '/hang', false); console.log('in it'); r.send(); self.got = r.responseText");
    if (!fx.site.awaitAsked("/hang")) return error.NotAsked;
    try asksForAll(page, fx.origin);
    fx.site.letGo();
    try page.expect("at last", "got");
}

test "a client stops a loop that runs at a line of it, and lets it go on to its end" {
    try inEach(breaksInALoop);
}

fn breaksInALoop(fx: *events.Fixture) !void {
    const page: Tab = .first(fx);
    try page.go("/page");
    var from = fx.rec.log.items.len;
    _ = try page.ok("Debugger.enable", .{});
    const script = cdp.stringAt(fx.rec.at(try page.hears("Debugger.scriptParsed", from, &.{.{ .path = "params.url", .equals = try page.format("{s}/loop.js", .{fx.origin}) }})), "params.scriptId").?;
    try begins(page, "run()");
    // What V8 answers between two steps of a script.
    try testing.expect(cdp.stringAt(try page.ok("Debugger.getScriptSource", .{ .scriptId = script }), "scriptSource").?.len > 0);
    try testing.expect(cdp.at(try page.ok("Debugger.getPossibleBreakpoints", .{ .start = .{ .scriptId = script, .lineNumber = 4 } }), "locations").?.array.items.len > 0);
    from = fx.rec.log.items.len;
    const by_url = try page.ok("Debugger.setBreakpointByUrl", .{ .urlRegex = "loop[.]js$", .lineNumber = 4 });
    const paused = fx.rec.at(try page.hears("Debugger.paused", from, &.{}));
    try testing.expectEqualStrings("run", cdp.stringAt(cdp.at(paused, "params.callFrames").?.array.items[0], "functionName").?);
    _ = try page.ok("Debugger.removeBreakpoint", .{ .breakpointId = cdp.stringAt(by_url, "breakpointId").? });
    // It runs again, and stands once more where its client says.
    _ = try page.ok("Debugger.resume", .{});
    from = fx.rec.log.items.len;
    const at_line = try page.ok("Debugger.setBreakpoint", .{ .location = .{ .scriptId = script, .lineNumber = 4 } });
    _ = try page.hears("Debugger.paused", from, &.{});
    _ = try page.ok("Debugger.removeBreakpoint", .{ .breakpointId = cdp.stringAt(at_line, "breakpointId").? });
    _ = try page.ok("Debugger.resume", .{});
    _ = try page.ok("Debugger.setBreakpointsActive", .{ .active = true });
    from = fx.rec.log.items.len;
    _ = try page.ok("Debugger.pause", .{});
    _ = try page.hears("Debugger.paused", from, &.{});
    _ = try page.ok("Debugger.resume", .{});
    _ = try page.ok("Runtime.terminateExecution", .{});
    try page.expect("true", "rounds > 0");
}

/// `page` stands at a breakpoint, where its client has begun a loop; the command that it is.
fn loopsAtABreakpoint(page: Tab, on_the_frame: bool) !i64 {
    _ = try page.ok("Debugger.enable", .{});
    _ = try page.ok("Runtime.enable", .{});
    var from = page.fx.rec.log.items.len;
    _ = try page.tell("Runtime.evaluate", .{ .expression = "self.after = 'not yet'; debugger; self.after = 'it went on'" });
    const paused = page.fx.rec.at(try page.hears("Debugger.paused", from, &.{}));
    from = page.fx.rec.log.items.len;
    const id = if (on_the_frame)
        try page.tell("Debugger.evaluateOnCallFrame", .{ .callFrameId = cdp.stringAt(cdp.at(paused, "params.callFrames").?.array.items[0], "callFrameId").?, .expression = "console.log('in it'); for (;;) (() => 0)();" })
    else
        try page.tell("Runtime.evaluate", .{ .expression = "console.log('in it'); for (;;) (() => 0)();" });
    _ = try page.hears("Runtime.consoleAPICalled", from, &.{});
    return id;
}

test "a loop that a client begins at a breakpoint ends at Runtime.terminateExecution, and the page goes on from there" {
    try inEach(stopsAtABreakpoint);
}

fn stopsAtABreakpoint(fx: *events.Fixture) !void {
    const page: Tab = .first(fx);
    for ([_]bool{ false, true }) |on_the_frame| {
        errdefer std.debug.print("on the frame: {}\n", .{on_the_frame});
        try page.go("/page");
        const id = try loopsAtABreakpoint(page, on_the_frame);
        try asksForAll(page, fx.origin);
        _ = try page.ok("Runtime.terminateExecution", .{});
        _ = try page.answerAt(id);
        // It stands there still.
        try testing.expectEqualStrings("2", cdp.stringAt(try page.ok("Runtime.evaluate", .{ .expression = "String(1 + 1)" }), "result.value").?);
        const from = fx.rec.log.items.len;
        _ = try page.ok("Debugger.resume", .{});
        _ = try page.hears("Debugger.resumed", from, &.{});
        try page.expect("it went on", "after");
        _ = try page.ok("Debugger.disable", .{});
        _ = try page.ok("Fetch.disable", .{});
    }
}

test "a page in whose breakpoint a client has begun a loop is closed, and the pages beside it go on" {
    for ([_][]const u8{ "Target.closeTarget", "Page.close" }) |method| {
        errdefer std.debug.print("{s}\n", .{method});
        // (A loop comes to no end in the time that a page has for its own.)
        var fx: events.Fixture = .{ .close_wait_ms = 1 };
        try fx.start(.{}, &pages);
        defer fx.stop();
        const other: Tab = .first(&fx);
        try other.go("/other");
        const page = try other.beside("/page");
        const from = fx.rec.log.items.len;
        _ = try loopsAtABreakpoint(page, false);
        _ = if (method[0] == 'T') try Tab.browser(&fx).ok(method, .{ .targetId = page.target }) else try page.tell(method, .{});
        _ = try Tab.browser(&fx).hears("Target.detachedFromTarget", from, &.{.{ .path = "params.sessionId", .equals = page.session }});
        try other.expect("other, a timer", "new Promise(done => setTimeout(() => done(document.title + ', a timer')))");
    }
}

test "a page goes where its client takes it from a breakpoint in which a loop runs" {
    try inEach(leavesABreakpoint);
}

fn leavesABreakpoint(fx: *events.Fixture) !void {
    const page: Tab = .first(fx);
    try page.go("/page");
    _ = try loopsAtABreakpoint(page, false);
    @import("page_ways.zig").setLimits(fx.server, .{ .busy_ms = 1 });
    try page.goOn("/other");
    try page.expect("other", "document.title");
}

test "a context whose page has a loop in its breakpoint ends, and so does the browser" {
    try inEach(endsWithALoop);
}

fn endsWithALoop(fx: *events.Fixture) !void {
    const client: Tab = .browser(fx);
    const context = cdp.stringAt(try client.ok("Target.createBrowserContext", .{}), "browserContextId").?;
    const theirs = try Tab.first(fx).opened("/page", context);
    const from = fx.rec.log.items.len;
    _ = try loopsAtABreakpoint(theirs, false);
    _ = try client.ok("Target.disposeBrowserContext", .{ .browserContextId = context });
    _ = try client.hears("Target.detachedFromTarget", from, &.{.{ .path = "params.sessionId", .equals = theirs.session }});
    // The fixture's own page is in one as the browser stops.
    const page: Tab = .first(fx);
    try page.go("/page");
    _ = try loopsAtABreakpoint(page, true);
}
