//! A client records a trace of a page (CDP's Tracing domain; GitHub #415): what is in it, at which moments, how much of it is kept, and what
//! becomes of it as somebody goes in the middle. The server refused every command of the domain.
//!
//! The names, categories and members are those that Chrome 160.0.8195.19 gave for a page like this one (evidence: trace/ in
//! wpt-results/lanes/cmds1/t65-client/evidence/). Firefox and Safari have no such protocol.

const std = @import("std");
const testing = std.testing;
const give_up = @import("give_up");
const platform = @import("platform");
const cdp = @import("cdp_client.zig");
const events = @import("page_events.zig");
const Tab = @import("cmds1_tabs.zig").Tab;

const Value = std.json.Value;

const pages = [_]events.Page{
    .{ "/page", "<!doctype html><title>page</title><style>p { color: red }</style><p id=text>text</p>\n<script src=/script.js></script>\n<iframe name=inner src=/frame></iframe>", "" },
    .{ "/script.js", "function named() { text.textContent = String(getComputedStyle(text).color) + text.offsetWidth; }\n" ++
        "addEventListener('load', named);\nperformance.mark('here'); performance.mark('chosen', { startTime: 5 }); performance.measure('both', 'chosen', 'here');", "Content-Type: text/javascript\r\nX-Own: \"it\"\r\n" },
    .{ "/frame", "<!doctype html><title>frame</title>", "" },
    .{ "/other", "<!doctype html><title>other</title>", "" },
};

/// What Puppeteer asks for unless it is told otherwise.
pub const usual = [_][]const u8{ "devtools.timeline", "v8.execute", "disabled-by-default-devtools.timeline", "disabled-by-default-devtools.timeline.frame", "toplevel", "blink.console", "blink.user_timing", "latencyInfo", "disabled-by-default-devtools.timeline.stack", "disabled-by-default-v8.cpu_profiler" };

pub const Start = struct {
    transferMode: []const u8 = "ReturnAsStream",
    bufferUsageReportingInterval: ?u32 = null,
    screenshotMaxSize: ?u32 = null,
    screenshotMaxCount: ?u32 = null,
    traceConfig: struct {
        recordMode: ?[]const u8 = null,
        traceBufferSizeInKb: ?u32 = null,
        includedCategories: []const []const u8 = &usual,
        excludedCategories: []const []const u8 = &.{"*"},
    } = .{},
};

/// The trace that `client` ends, read from its stream, and what it is told of it.
pub const Trace = struct {
    list: []const Value,
    metadata: Value,
    is_whole: bool,

    pub fn endBy(client: Tab) !Trace {
        const from = client.fx.rec.log.items.len;
        _ = try client.ok("Tracing.end", .{});
        const told = client.fx.rec.at(try client.hears("Tracing.tracingComplete", from, &.{}));
        try testing.expectEqualStrings("json", cdp.stringAt(told, "params.traceFormat").?);
        try testing.expectEqualStrings("none", cdp.stringAt(told, "params.streamCompression").?);
        const handle = cdp.stringAt(told, "params.stream").?;
        const arena = client.fx.arena_state.allocator();
        var text: std.ArrayList(u8) = .empty;
        while (true) {
            const chunk = try client.ok("IO.read", .{ .handle = handle, .size = 100_000 });
            try text.appendSlice(arena, cdp.stringAt(chunk, "data").?);
            if (cdp.at(chunk, "eof").?.bool) break;
        }
        _ = try client.ok("IO.close", .{ .handle = handle });
        const whole = try std.json.parseFromSliceLeaky(Value, arena, text.items, .{});
        return .{ .list = cdp.at(whole, "traceEvents").?.array.items, .metadata = cdp.at(whole, "metadata").?, .is_whole = !cdp.at(told, "params.dataLossOccurred").?.bool };
    }

    pub fn count(self: *const Trace, name: []const u8) usize {
        var found: usize = 0;
        for (self.list) |event| found += @intFromBool(std.mem.eql(u8, cdp.stringAt(event, "name").?, name));
        return found;
    }

    /// The first record called `name` whose member at `path` is `value`.
    pub fn where(self: *const Trace, name: []const u8, path: []const u8, value: []const u8) !Value {
        for (self.list) |event| {
            if (!std.mem.eql(u8, cdp.stringAt(event, "name").?, name)) continue;
            if (std.mem.eql(u8, cdp.stringAt(event, path) orelse continue, value)) return event;
        }
        std.debug.print("no {s} with {s} {s} among:\n", .{ name, path, value });
        for (self.list) |event| if (std.mem.eql(u8, cdp.stringAt(event, "name").?, name)) std.debug.print("  {f}\n", .{std.json.fmt(event, .{})});
        std.debug.print("(whole: {}; the threads and what the pages marked:)\n", .{self.is_whole});
        for (self.list) |event| if (std.mem.eql(u8, cdp.stringAt(event, "ph").?, "M") or std.mem.eql(u8, cdp.stringAt(event, "ph").?, "I") and std.mem.eql(u8, cdp.stringAt(event, "cat").?, "blink.user_timing")) std.debug.print("  {f}\n", .{std.json.fmt(event, .{})});
        return error.NotRecorded;
    }
};

pub fn int(event: Value, name: []const u8) i64 {
    return cdp.at(event, name).?.integer;
}

test "a trace has what a page did, at the page's own moments, with its pages in one process and each in its own" {
    for (events.forms) |in_processes| {
        var fx: events.Fixture = .{ .own_processes = in_processes };
        try fx.start(.{}, &pages);
        defer fx.stop();
        const page: Tab = .first(&fx);
        const browser: Tab = .browser(&fx);
        // Nothing is recorded yet.
        try page.refused("Tracing.end", .{}, -32000, "Tracing is not started");
        _ = try page.ok("Tracing.start", Start{});
        // One at a time, and its own client's to end.
        try browser.refused("Tracing.start", Start{}, -32000, "Tracing has already been started (possibly in another tab).");
        try page.refused("Tracing.start", Start{}, -32000, "Tracing has already been started (possibly in another tab).");
        try browser.refused("Tracing.end", .{}, -32000, "Tracing is not started");
        try page.go("/page");
        const url = try page.format("{s}/page", .{fx.origin});
        const script = try page.format("{s}/script.js", .{fx.origin});
        const frame = page.target;
        const inner = try page.format("{s}/frame", .{fx.origin});
        const marked = try std.fmt.parseFloat(f64, try page.says("performance.getEntriesByName('here')[0].startTime"));
        const painted = try std.fmt.parseFloat(f64, try page.says("new Promise((done) => new PerformanceObserver((list) => list.getEntriesByName('first-contentful-paint').forEach((entry) => done(entry.startTime))).observe({ type: 'paint', buffered: true }))"));
        const trace = try Trace.endBy(page);
        try testing.expect(trace.is_whole);
        try page.refused("Tracing.end", .{}, -32000, "Tracing is not started");

        // Whose it is, and which thread is the page's.
        try testing.expect(std.mem.startsWith(u8, cdp.stringAt(trace.metadata, "product-version").?, "Crane/"));
        try testing.expect(std.mem.indexOf(u8, cdp.stringAt(trace.metadata, "trace-config").?, "blink.user_timing") != null);
        const thread = try trace.where("thread_name", "args.name", "CrRendererMain");
        _ = try trace.where("thread_name", "args.name", "CrBrowserMain");
        const started = try trace.where("TracingStartedInBrowser", "ph", "I");
        const first = cdp.at(started, "args.data.frames").?.array.items[0];
        try testing.expectEqualStrings(frame, cdp.stringAt(first, "frame").?);
        try testing.expectEqual(int(thread, "pid"), int(first, "processId"));

        // The load: from its start on, which is the page's time origin.
        const begins = try trace.where("navigationStart", "args.data.documentLoaderURL", url);
        try testing.expectEqualStrings("R", cdp.stringAt(begins, "ph").?);
        try testing.expectEqualStrings("blink.user_timing", cdp.stringAt(begins, "cat").?);
        try testing.expectEqualStrings(frame, cdp.stringAt(begins, "args.frame").?);
        try testing.expectEqual(int(thread, "tid"), int(begins, "tid"));
        for ([_][]const u8{ "fetchStart", "domLoading", "domInteractive", "domContentLoadedEventStart", "domContentLoadedEventEnd", "domComplete", "loadEventStart", "loadEventEnd" }) |moment| {
            const at = try trace.where(moment, "args.frame", frame);
            try testing.expect(int(at, "ts") >= int(begins, "ts"));
        }
        // When something of it was first seen, in the navigation that brought it (GitHub #2460).
        for ([_][]const u8{ "firstPaint", "firstContentfulPaint" }) |name| {
            const at = try trace.where(name, "args.frame", frame);
            try testing.expectEqualStrings("R", cdp.stringAt(at, "ph").?);
            try testing.expectEqualStrings("loading,rail,devtools.timeline", cdp.stringAt(at, "cat").?);
            try testing.expectEqualStrings(cdp.stringAt(begins, "args.data.navigationId").?, cdp.stringAt(at, "args.data.navigationId").?);
            // (The page's own moment is coarser.)
            try testing.expectApproxEqAbs(painted * 1000, @as(f64, @floatFromInt(int(at, "ts") - int(begins, "ts"))), 200);
        }
        const largest = try trace.where("largestContentfulPaint::Candidate", "args.frame", frame);
        try testing.expectEqualStrings("text P", try page.format("{s} {s}", .{ cdp.stringAt(largest, "args.data.type").?, cdp.stringAt(largest, "args.data.nodeName").? }));
        try testing.expect(int(largest, "args.data.size") > 0 and int(largest, "args.data.candidateIndex") == 1);
        const described = try page.ok("DOM.describeNode", .{ .backendNodeId = int(largest, "args.data.nodeId") });
        try testing.expectEqualStrings("p", cdp.stringAt(described, "node.localName").?);
        const committed = try trace.where("CommitLoad", "args.data.url", url);
        try testing.expect(cdp.at(committed, "args.data.isMainFrame").?.bool);
        try testing.expectEqualStrings("X", cdp.stringAt(committed, "ph").?);
        _ = try trace.where("MarkDOMContent", "args.data.frame", frame);
        _ = try trace.where("MarkLoad", "args.data.frame", frame);
        _ = try trace.where("FrameStartedLoading", "args.frame", frame);
        const shown = try trace.where("FrameCommittedInBrowser", "args.data.url", inner);
        try testing.expectEqualStrings(frame, cdp.stringAt(shown, "args.data.parent").?);
        try testing.expectEqualStrings("inner", cdp.stringAt(shown, "args.data.name").?);
        const inside = try trace.where("MarkLoad", "args.data.frame", cdp.stringAt(shown, "args.data.frame").?);
        try testing.expectEqualStrings(frame, cdp.stringAt(inside, "args.data.page").?);

        // What a page has marked is at the moment that the page has for it, to the microsecond.
        const mark = try trace.where("here", "cat", "blink.user_timing");
        try testing.expectEqualStrings("I", cdp.stringAt(mark, "ph").?);
        try testing.expectApproxEqAbs(marked * 1000, @as(f64, @floatFromInt(int(mark, "ts") - int(begins, "ts"))), 1);
        try testing.expectApproxEqAbs(marked, try number(mark, "args.data.startTime"), 0.0001);
        const both = try trace.where("both", "ph", "b");
        const over = try trace.where("both", "ph", "e");
        try testing.expectEqualStrings(cdp.stringAt(both, "id2.local").?, cdp.stringAt(over, "id2.local").?);
        try testing.expectApproxEqAbs(5000, @as(f64, @floatFromInt(int(both, "ts") - int(begins, "ts"))), 1);
        try testing.expectApproxEqAbs(5, try number(both, "args.startTime"), 0.0001);
        try testing.expectEqual(int(mark, "ts"), int(over, "ts"));

        // What it asked the server for.
        const asked = try trace.where("ResourceSendRequest", "args.data.url", script);
        try testing.expectEqualStrings("Script", cdp.stringAt(asked, "args.data.resourceType").?);
        try testing.expectEqualStrings("GET", cdp.stringAt(asked, "args.data.requestMethod").?);
        const request = cdp.stringAt(asked, "args.data.requestId").?;
        const answered = try trace.where("ResourceReceiveResponse", "args.data.requestId", request);
        try testing.expectEqual(200, int(answered, "args.data.statusCode"));
        try testing.expectEqualStrings("text/javascript", cdp.stringAt(answered, "args.data.mimeType").?);
        try testing.expect(cdp.at(answered, "args.data.timing.requestTime") != null);
        for (cdp.at(answered, "args.data.headers").?.array.items) |header| {
            if (std.mem.eql(u8, cdp.stringAt(header, "name").?, "x-own") or std.mem.eql(u8, cdp.stringAt(header, "name").?, "X-Own")) break try testing.expectEqualStrings("\"it\"", cdp.stringAt(header, "value").?);
        } else return error.NoHeader;
        _ = try trace.where("ResourceReceivedData", "args.data.requestId", request);
        const finished = try trace.where("ResourceFinish", "args.data.requestId", request);
        try testing.expect(!cdp.at(finished, "args.data.didFail").?.bool);
        try testing.expectEqual(@as(i64, pages[1][1].len), int(finished, "args.data.decodedBodyLength"));
        try testing.expect(int(asked, "ts") <= int(answered, "ts") and int(answered, "ts") <= int(finished, "ts"));
        // The document's own request is its navigation.
        const document = try trace.where("ResourceSendRequest", "args.data.url", url);
        try testing.expectEqualStrings(cdp.stringAt(begins, "args.data.navigationId").?, cdp.stringAt(document, "args.data.requestId").?);
        _ = try trace.where("ResourceWillSendRequest", "args.data.requestId", cdp.stringAt(document, "args.data.requestId").?);

        // And what its thread did: each part of it in a task.
        const parsed = try trace.where("ParseHTML", "args.beginData.url", url);
        try testing.expect(int(parsed, "args.endData.endLine") >= int(parsed, "args.beginData.startLine"));
        const evaluated = try trace.where("EvaluateScript", "args.data.url", script);
        const called = try trace.where("FunctionCall", "args.data.functionName", "named");
        try testing.expectEqualStrings(script, cdp.stringAt(called, "args.data.url").?);
        try testing.expectEqual(1, int(called, "args.data.lineNumber"));
        // One that has nothing to say has an object with nothing in it.
        for (trace.list) |event| try testing.expect(cdp.at(event, "args").? == .object);
        try testing.expect(try inATask(&trace, evaluated) and try inATask(&trace, called));
        const styled = try trace.where("UpdateLayoutTree", "args.beginData.frame", frame);
        try testing.expectEqualStrings("blink,devtools.timeline", cdp.stringAt(styled, "cat").?);
        const laid = try trace.where("Layout", "args.beginData.frame", frame);
        try testing.expect(int(laid, "dur") >= 0);

        // Another one, after it: of the whole browser, told in events, with the categories as one text.
        try browserAnswers(browser, page, frame);
    }
}

fn browserAnswers(browser: Tab, page: Tab, frame: []const u8) !void {
    const from = browser.fx.rec.log.items.len;
    _ = try browser.ok("Tracing.start", .{ .categories = "blink.user_timing,-v8" });
    try page.goOn("/other");
    try page.run("performance.mark('later')");
    _ = try browser.ok("Tracing.end", .{});
    const over = try browser.hears("Tracing.tracingComplete", from, &.{});
    try testing.expect(cdp.at(browser.fx.rec.at(over), "params.stream") == null);
    var has_mark = false;
    var has_start = false;
    for (from..over) |i| {
        const told = browser.fx.rec.at(i);
        if (!std.mem.eql(u8, cdp.stringAt(told, "method") orelse continue, "Tracing.dataCollected")) continue;
        for (cdp.at(told, "params.value").?.array.items) |event| {
            const name = cdp.stringAt(event, "name").?;
            has_mark = has_mark or std.mem.eql(u8, name, "later");
            has_start = has_start or (std.mem.eql(u8, name, "navigationStart") and std.mem.eql(u8, cdp.stringAt(event, "args.frame").?, frame));
            // Of a category that nobody has asked for.
            try testing.expect(!std.mem.eql(u8, name, "ParseHTML") and !std.mem.eql(u8, name, "RunTask"));
        }
    }
    try testing.expect(has_mark and has_start);
    const known = try browser.ok("Tracing.getCategories", .{});
    for (cdp.at(known, "categories").?.array.items) |category| {
        if (std.mem.eql(u8, category.string, "devtools.timeline")) break;
    } else return error.NoCategory;
    try browser.refused("Tracing.start", .{ .streamFormat = "proto", .transferMode = "ReturnAsStream" }, -32000, "Crane records traces as JSON, not in the binary format");
    try browser.refused("Tracing.start", .{ .categories = "a", .traceConfig = .{ .recordMode = "recordUntilFull" } }, -32602, "Either trace config (preferred), or categories+options should be specified, but not both.");
}

pub fn number(event: Value, path: []const u8) !f64 {
    return switch (cdp.at(event, path) orelse return error.NoSuchMember) {
        .integer => |n| @floatFromInt(n),
        .float => |n| n,
        // (One with more digits than a whole number of 64 bits has.)
        .number_string => |digits| std.fmt.parseFloat(f64, digits),
        else => error.NoNumber,
    };
}

/// Whether a task of the same thread was at work for as long as `event` went on.
pub fn inATask(trace: *const Trace, event: Value) !bool {
    const from = int(event, "ts");
    const to = from + int(event, "dur");
    for (trace.list) |task| {
        if (!std.mem.eql(u8, cdp.stringAt(task, "name").?, "RunTask") or int(task, "pid") != int(event, "pid") or int(task, "tid") != int(event, "tid")) continue;
        if (int(task, "ts") <= from and int(task, "ts") + int(task, "dur") >= to) return true;
    }
    return false;
}

test "a trace has each mark and each measure of a page, whenever it says that they were" {
    for (events.forms) |in_processes| {
        var fx: events.Fixture = .{ .own_processes = in_processes };
        try fx.start(.{}, &pages);
        defer fx.stop();
        const page: Tab = .first(&fx);
        try page.go("/other");
        _ = try page.ok("Tracing.start", Start{});
        // (Farther than a clock of nanoseconds goes, and a measure that begins as far before it.)
        _ = try page.says("performance.mark('late', { startTime: 1e300 }), performance.measure('long', { end: 5, duration: 1e300 }), performance.measure('back', { start: 1e300, end: 5 }), performance.mark('now')");
        const trace = try Trace.endBy(page);
        try testing.expect(trace.is_whole);
        const now = int(try trace.where("now", "cat", "blink.user_timing"), "ts");
        const late = try trace.where("late", "cat", "blink.user_timing");
        try testing.expect(int(late, "ts") > now);
        try testing.expectEqual(1e300, try number(late, "args.data.startTime"));
        for ([_][]const u8{ "long", "back" }) |name| for ([_][]const u8{ "b", "e" }) |which| {
            _ = try trace.where(name, "ph", which);
        };
        try testing.expect(int(try trace.where("long", "ph", "b"), "ts") < now);
    }
}

test "a trace that is full stops, or lets go of the oldest, as its client has chosen, and says so" {
    for (events.forms) |in_processes| {
        var fx: events.Fixture = .{ .own_processes = in_processes };
        try fx.start(.{}, &pages);
        defer fx.stop();
        const page: Tab = .first(&fx);
        try page.go("/other");
        for ([_]?[]const u8{ null, "recordContinuously" }) |mode| {
            const from = fx.rec.log.items.len;
            _ = try page.ok("Tracing.start", Start{ .bufferUsageReportingInterval = 1, .traceConfig = .{ .recordMode = mode, .traceBufferSizeInKb = 200, .includedCategories = &.{"blink.user_timing"} } });
            // Each mark's name is its own, and one after the other they are more than 200 KB.
            try page.run("for (let i = 0; i < 20000; i++) { performance.mark('a mark, and its number is ' + i); } performance.clearMarks()");
            const usage = fx.rec.at(try page.hears("Tracing.bufferUsage", from, &.{}));
            const full = try number(usage, "params.percentFull");
            try testing.expect(full >= 0 and full <= 1 and full == try number(usage, "params.value"));
            const trace = try Trace.endBy(page);
            try testing.expect(!trace.is_whole);
            try testing.expectEqual(@intFromBool(mode == null), trace.count("a mark, and its number is 0"));
            try testing.expectEqual(@intFromBool(mode != null), trace.count("a mark, and its number is 19999"));
            // What is held is no more than was asked for.
            try testing.expect(trace.list.len > 1000 and trace.list.len < 10_000);
        }
    }
}

test "a trace goes on without the pages that go, and ends with its client" {
    for (events.forms) |in_processes| {
        var fx: events.Fixture = .{ .own_processes = in_processes, .close_wait_ms = 60_000 };
        try fx.start(.{}, &pages);
        defer fx.stop();
        const browser: Tab = .browser(&fx);
        const page: Tab = .first(&fx);
        _ = try browser.ok("Tracing.start", Start{});
        // A tab that closes, one whose context does, and one whose process dies.
        const closes = try page.opened("/other", null);
        try closes.run("performance.mark('of the tab that closes')");
        _ = try browser.ok("Target.closeTarget", .{ .targetId = closes.target });
        const context = cdp.stringAt(try browser.ok("Target.createBrowserContext", .{}), "browserContextId").?;
        const goes = try page.opened("/other", context);
        try goes.run("performance.mark('of the context that goes')");
        _ = try browser.ok("Target.disposeBrowserContext", .{ .browserContextId = context });
        if (in_processes) {
            const dies = try page.opened("/other", null);
            const from = fx.rec.log.items.len;
            _ = try dies.tell("Page.navigate", .{ .url = "chrome://kill" });
            _ = try dies.hears("Inspector.targetCrashed", from, &.{});
        }
        try page.go("/page");
        const trace = try Trace.endBy(browser);
        _ = try trace.where("of the tab that closes", "ph", "I");
        _ = try trace.where("of the context that goes", "ph", "I");
        _ = try trace.where("MarkLoad", "args.data.frame", page.target);

        // The client goes: the next one may record.
        const other = try page.another();
        _ = try other.ok("Tracing.start", Start{});
        try page.run("performance.mark('for nobody')");
        // (Its trace's last piece is on its way as the next trace begins.)
        _ = try browser.tell("Target.detachFromTarget", .{ .sessionId = other.session });
        _ = try page.ok("Tracing.start", Start{});
        try page.run("performance.mark('for the next')");
        const next = try Trace.endBy(page);
        try testing.expect(next.is_whole and next.count("for nobody") == 0 and next.count("for the next") == 1);
        // One that goes with its page, in the middle.
        const last = try page.opened("/other", null);
        _ = try last.ok("Tracing.start", Start{});
        _ = try browser.ok("Target.closeTarget", .{ .targetId = last.target });
        const waiting: give_up.Deadline = .default();
        while (waiting.on("the end of a trace whose client is gone")) {
            const answer = try browser.ask("Tracing.start", Start{});
            if (cdp.at(answer, "error") == null) break;
        }
        // And the server ends in the middle of one.
    }
}

/// The size of the picture that `event`, a "Screenshot", has, and its first pixel.
fn seenIn(event: Value) !struct { [2]u32, [3]u8 } {
    try testing.expectEqualStrings("disabled-by-default-devtools.screenshot", cdp.stringAt(event, "cat").?);
    const text = cdp.stringAt(event, "args.snapshot").?;
    const file = try testing.allocator.alloc(u8, try std.base64.standard.Decoder.calcSizeForSlice(text));
    defer testing.allocator.free(file);
    try std.base64.standard.Decoder.decode(file, text);
    const image = try platform.decodeImage(testing.allocator, .from("image/jpeg"), .from(file), .{ .max_dimension = 1 << 13, .max_pixels = 1 << 24 });
    defer testing.allocator.free(image.pixels.slice());
    return .{ .{ image.width, image.height }, image.pixels.slice()[0..3].* };
}

test "a trace has a picture of its page each time that it looks otherwise, for a client that asks for them" {
    if (comptime platform.capabilities.layout == .unsupported or platform.capabilities.image_encoding == .unsupported) return error.SkipZigTest;
    for (events.forms) |in_processes| {
        var fx: events.Fixture = .{ .own_processes = in_processes };
        try fx.start(.{}, &pages);
        defer fx.stop();
        const page: Tab = .first(&fx);
        const wide = "Emulation.setDeviceMetricsOverride";
        _ = try page.ok(wide, .{ .width = 1000, .height = 600, .deviceScaleFactor = 1, .mobile = false });
        const wanted = [_][]const u8{ "disabled-by-default-devtools.screenshot", "blink.user_timing" };
        var start: Start = .{ .traceConfig = .{ .includedCategories = &wanted }, .screenshotMaxSize = 200, .screenshotMaxCount = 5 };
        _ = try page.ok("Tracing.start", start);
        try page.go("/other");
        const painted = "new Promise(settle => requestAnimationFrame(() => requestAnimationFrame(() => settle(1))))";
        _ = try page.says(painted);
        const other = try page.opened("/other", null);
        try other.run("document.documentElement.style.background = '#0f0'");
        // Two updates of the rendering, each with another colour; and one that looks like the one before.
        for ([_][]const u8{ "#f00", "#00f", "rgb(0, 0, 255)" }) |color| {
            _ = try page.says(try page.format("(document.documentElement.style.background = '{s}', {s})", .{ color, painted }));
        }
        const trace = try Trace.endBy(page);
        try testing.expect(trace.is_whole);
        try testing.expectEqual(3, trace.count("Screenshot"));
        var colors: [3][3]u8 = undefined;
        var at: usize = 0;
        for (trace.list) |event| if (std.mem.eql(u8, cdp.stringAt(event, "name").?, "Screenshot")) {
            const size, colors[at] = try seenIn(event);
            try testing.expectEqual([2]u32{ 200, 120 }, size);
            at += 1;
            try testing.expectEqual(@as(i64, @intCast(at)), int(event, "args.frame_sequence"));
        };
        for ([_][3]u8{ .{ 255, 255, 255 }, .{ 255, 0, 0 }, .{ 0, 0, 255 } }, colors) |expected, got| for (expected, got) |a, b| {
            errdefer std.debug.print("{any}\n", .{colors});
            try testing.expect(@max(a, b) - @min(a, b) < 8);
        };
        // No more than it has asked for, and none for a client that has not.
        start.screenshotMaxCount = 1;
        _ = try page.ok("Tracing.start", start);
        for ([_][]const u8{ "#0ff", "#ff0" }) |color| {
            _ = try page.says(try page.format("(document.documentElement.style.background = '{s}', {s})", .{ color, painted }));
        }
        try testing.expectEqual(1, (try Trace.endBy(page)).count("Screenshot"));
        _ = try page.ok("Tracing.start", Start{});
        try page.run("document.documentElement.style.background = '#fff'");
        try testing.expectEqual(0, (try Trace.endBy(page)).count("Screenshot"));
        try page.refused("Tracing.start", .{ .screenshotMaxSize = 0 }, -32602, "screenshotMaxSize must be in [1, 4096].");
        try page.refused("Tracing.start", .{ .screenshotMaxCount = 100_001 }, -32602, "screenshotMaxCount must be in [1, 100000].");
        try page.refused("Tracing.start", .{ .screenshotMaxSize = 1000 }, -32602, "screenshotMaxSize^2 * 4 * screenshotMaxCount (1800000000) exceeds the per-session screenshot memory budget (450000000).");
    }
}
