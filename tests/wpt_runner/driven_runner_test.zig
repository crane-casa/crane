//! The runner of the web tests that drives a browser outside (driven_adapter.zig, driven_browser.zig; GitHub #2040): what becomes of a page that completes,
//! that runs on, that asks testdriver for something, that crashes, and of a browser that stands still. The browser here is this test's own program
//! (tests/test_runner/runner.zig `beBrowser`); `crane` itself is in every run of the web tests.

const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const LoopbackListener = @import("loopback_listener").LoopbackListener;
const config = @import("config.zig");
const driven_adapter = @import("driven_adapter.zig");
const TestResult = @import("test_harness.zig").TestResult;
const BrowserAdapter = driven_adapter.BrowserAdapter;

const wpt_root = "tests/wpt";

/// What testharness.js and the runner's report do in a page (resources/testharnessreport.js), with one subtest.
const report =
    "<script>__wpt_results = null; __wpt_complete = false;" ++
    // (As there: it is set before it can be called.)
    "add_completion_callback = (callback) => callbacks.push(callback); callbacks = [];" ++
    "function complete(name, status = 0) { callbacks.forEach((callback) => callback());" ++
    " __wpt_results = { status: 0, message: null, tests: [{ name, status, message: null }] }; __wpt_complete = true; }</script>";

const Runner = struct {
    adapter: *BrowserAdapter,

    fn start() !Runner {
        if (comptime platform.capabilities.page_processes == .unsupported) return error.SkipZigTest;
        std.Io.Dir.cwd().access(testing.io, wpt_root ++ "/tools/wptrunner/wptrunner/executors/test-wait.js", .{}) catch return error.SkipZigTest;
        const program = try std.process.executablePathAlloc(testing.io, testing.allocator);
        defer testing.allocator.free(program);
        return .{ .adapter = try .init(testing.allocator, wpt_root, .{ .program = program }) };
    }

    fn stop(self: *const Runner) void {
        self.adapter.deinit();
    }

    fn run(self: *const Runner, comptime page: []const u8, timeout_ms: u64) !TestResult {
        return self.adapter.runFor("data:text/html,<!doctype html>" ++ page, "a/page.html", timeout_ms, .harness);
    }

    /// The page completes, with `name` for its subtest.
    fn expect(self: *const Runner, name: []const u8, comptime page: []const u8) !void {
        var result = try self.run(report ++ page, 30_000);
        defer result.deinit(testing.allocator);
        errdefer std.debug.print("{s}\n", .{result.message orelse ""});
        try testing.expectEqual(.ok, result.status);
        try testing.expectEqual(1, result.subtests.items.len);
        try testing.expectEqualStrings(name, result.subtests.items[0].name);
    }

    fn expectTimeout(self: *const Runner, said: []const u8, comptime page: []const u8, timeout_ms: u64) !void {
        var result = try self.run(page, timeout_ms);
        defer result.deinit(testing.allocator);
        try testing.expectEqual(.timeout, result.status);
        try testing.expect(std.mem.indexOf(u8, result.message orelse "", said) != null);
    }
};

test "a page completes as it loads, or later, and each file has a window of its own" {
    const runner = try Runner.start();
    defer runner.stop();
    try runner.expect("at once", "<script>complete('at once')</script>");
    try runner.expect("800x600", "<script>open('data:text/html,left open'); setTimeout(() => complete(innerWidth + 'x' + innerHeight), 30)</script>");
    try testing.expectEqual(2, runner.adapter.browser.windows.items.len);
    // What nobody answers in a browser with nobody before it.
    try runner.expect("undefined false null", "<script>complete([alert('a'), confirm('b'), prompt('c')].map(String).join(' '))</script>");
    try testing.expectEqual(1, runner.adapter.browser.windows.items.len);
    // In its last task, and from the document that comes after the first.
    try runner.expect("as it closes", "<script>onunload = () => complete('as it closes'); setTimeout(() => close(), 30)</script>");
    try runner.expect("the second", "<script>if (location.hash) setTimeout(() => complete('the second'), 30); else setTimeout(() => { location.hash = 'second'; location.reload() }, 30)</script>");
    // A window that it opens goes on at once.
    try runner.expect("gone on", "<script>const other = open('about:blank'); const at = setInterval(() => { if (other.document.readyState == 'complete') { clearInterval(at); complete('gone on') } }, 5)</script>");
}

test "a file finds what earlier ones fetched and stored, and none of their windows, cookies, cookie controls and permissions" {
    const runner = try Runner.start();
    defer runner.stop();
    const browser = runner.adapter.browser;
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    try runner.expect("first", "<script>open('data:text/html,<body onunload=\"open(`data:text/html,as it goes`)\">left open'); setTimeout(() => complete('first'), 30)</script>");
    const context = try arena.dupe(u8, browser.context);
    const its_context = try std.fmt.allocPrint(arena, "{{\"browserContextId\":\"{s}\"}}", .{context});
    _ = try browser.ask(arena, null, "Storage.setCookies", try std.fmt.allocPrint(arena, "{{\"browserContextId\":\"{s}\",\"cookies\":[{{\"name\":\"a\",\"value\":\"b\",\"url\":\"https://web-platform.test/\"}}]}}", .{context}), 30_000) orelse return error.Refused;
    try testing.expectEqual(1, try cookiesOf(browser, arena, its_context));
    try runner.expect("second", "<script>complete('second')</script>");
    try testing.expectEqualStrings(context, browser.context);
    try testing.expectEqual(1, browser.windows.items.len);
    try testing.expectEqual(0, try cookiesOf(browser, arena, its_context));
}

fn cookiesOf(browser: anytype, arena: std.mem.Allocator, context: []const u8) !usize {
    const answer = try browser.ask(arena, null, "Storage.getCookies", context, 30_000) orelse return error.Refused;
    return answer.object.get("cookies").?.array.items.len;
}

/// Pages that have a script of their own, as every file of the harness has testharness.js: one that registers a service worker, one that has it go, and
/// one that closes itself as it has loaded.
const Site = struct {
    listener: LoopbackListener,

    fn serve(self: *Site) void {
        while (self.listener.accept()) |stream| {
            defer stream.close(testing.io);
            self.answer(stream) catch {};
        }
    }

    fn answer(_: *Site, stream: std.Io.net.Stream) !void {
        var input: [4096]u8 = undefined;
        var reader = stream.reader(testing.io, &input);
        const line = try reader.interface.takeDelimiterExclusive('\n');
        while (std.mem.trim(u8, try reader.interface.takeDelimiter('\n') orelse "", "\r").len != 0) {}
        const script = std.mem.startsWith(u8, line, "GET /worker.js ");
        const start = "<!doctype html><script src=/worker.js></script>" ++ report;
        const body = if (script) "onfetch = () => {}" else if (std.mem.startsWith(u8, line, "GET /leaves "))
            start ++ "<script>navigator.serviceWorker.register('/worker.js').then(() => complete('registered'), complete)</script>"
        else if (std.mem.startsWith(u8, line, "GET /closes "))
            start ++ "<script>onunload = () => complete('as it loads'); onload = () => close()</script>"
        else
            start ++ "<script>navigator.serviceWorker.getRegistration().then((one) => one.unregister()).then(String).then(complete, complete)</script>";
        var output: [256]u8 = undefined;
        var writer = stream.writer(testing.io, &output);
        try writer.interface.print("HTTP/1.1 200 OK\r\nContent-Type: {s}\r\nContent-Length: {d}\r\nConnection: close\r\n\r\n{s}", .{ if (script) "text/javascript" else "text/html", body.len, body });
        try writer.interface.flush();
    }
};

test "a page that closes itself as it loads has completed, and a service worker that a file leaves registered is known, by which its browser ends" {
    const runner = try Runner.start();
    defer runner.stop();
    var site: Site = .{ .listener = try .open(.{}) };
    const serving: std.Thread = try .spawn(.{}, Site.serve, .{&site});
    defer {
        site.listener.stop();
        serving.join();
        site.listener.close();
    }
    for ([_]struct { []const u8, []const u8, usize }{ .{ "leaves", "registered", 1 }, .{ "tidies", "true", 0 } }) |file| {
        const url = try std.fmt.allocPrint(testing.allocator, "http://127.0.0.1:{d}/{s}", .{ site.listener.port(), file[0] });
        defer testing.allocator.free(url);
        var result = try runner.adapter.runFor(url, "a/page.html", 30_000, .harness);
        defer result.deinit(testing.allocator);
        try testing.expectEqualStrings(file[1], result.subtests.items[0].name);
        try testing.expectEqual(file[2], runner.adapter.leftovers().service_worker_registrations);
    }
}

test "a page whose time is over says what has run, and one that never lets go of its thread is ended" {
    const runner = try Runner.start();
    defer runner.stop();
    try runner.expectTimeout("timed out", report, 300);
    // `timeout()` is testharness.js's: it completes.
    var result = try runner.run(report ++ "<script>timeout = () => complete('ran', 3)</script>", 300);
    defer result.deinit(testing.allocator);
    try testing.expectEqualStrings("ran", result.subtests.items[0].name);
    try runner.expectTimeout("aborted", report ++ "<script>timeout = () => complete('ran', 3); setTimeout(() => { while (true); })</script>", 1_000);
    try runner.expect("the next", "<script>complete('the next')</script>");
}

test "testdriver's actions are done by the browser, and BiDi's, and its events come to the page" {
    const runner = try Runner.start();
    defer runner.stop();
    // The queue of wptrunner's, as far as its resume script uses it (executors/message-queue.js, testharness_webdriver_resume.js).
    const queue =
        "<script>__wptrunner_testdriver_callback = null; waiting = []; asked = {}; events = []; last = 0;" ++
        "__wptrunner_process_next_event = () => { if (!__wptrunner_testdriver_callback || !waiting.length) return;" ++
        "  const callback = __wptrunner_testdriver_callback; __wptrunner_testdriver_callback = null; callback([__wptrunner_url, 'action', waiting.shift()]); };" ++
        "ask = (action, params) => new Promise((done, failed) => { const id = ++last; asked[id] = [done, failed]; waiting.push({ type: 'action', id, action, params }); __wptrunner_process_next_event(); });" ++
        "addEventListener('message', ({ data }) => { if (data.type == 'testdriver-event') return events.push(JSON.parse(data.message));" ++
        "  asked[data.cmd_id][data.status == 'success' ? 0 : 1](data.message); });</script>";
    try runner.expect("{\"result\":\"button\"}", queue ++ "<button id=b>b</button><script>ask('get_computed_role', { selectors: ['%23b'] }).then(complete, complete)</script>");
    try runner.expect("clicked", queue ++ "<button id=b onclick=\"complete('clicked')\">b</button><script>ask('click', { selectors: ['%23b'] }).catch(complete)</script>");
    try runner.expect("Action click failed: Selector array '['none']' matches no elements", queue ++ "<script>ask('click', { selectors: ['none'] }).then(complete, complete)</script>");
    try runner.expect("log.entryAdded said", queue ++ "<script>ask('bidi.session.subscribe', { events: ['log.entryAdded'] }).then(() => { console.log('said');" ++
        " setInterval(() => { if (events.length) complete(events[0].method + ' ' + events[0].params.text) }, 5) }, complete)</script>");
}

test "a crashtest is done when it lets the runner go, and times out where it does not" {
    const runner = try Runner.start();
    defer runner.stop();
    for ([_]struct { []const u8, u64, @FieldType(TestResult, "status") }{
        .{ "data:text/html,<!doctype html><p>a", 30_000, .ok },
        .{ "data:text/html,<!doctype html><html class=test-wait><script>addEventListener('TestRendered', () => document.documentElement.className = '', true)</script>", 30_000, .ok },
        .{ "data:text/html,<!doctype html><html class=test-wait>", 300, .timeout },
    }) |case| {
        var result = try runner.adapter.runFor(case[0], "a/crash.html", case[1], .crashtest);
        defer result.deinit(testing.allocator);
        try testing.expectEqual(case[2], result.status);
        try testing.expect(result.crashtest);
    }
}

test "a page that crashes ends the run of its browser" {
    const runner = try Runner.start();
    defer runner.stop();
    try testing.expectError(error.RendererCrashed, runner.adapter.runFor("chrome://crash", "a/page.html", 30_000, .harness));
}

test "a browser that is gone is no result of a page" {
    const runner = try Runner.start();
    defer runner.stop();
    try runner.expect("there", "<script>complete('there')</script>");
    platform.killPageProcess(@import("webdriver").child.processOf(&runner.adapter.browser.browser));
    try testing.expectError(error.RendererCrashed, runner.run(report, 30_000));
}

test "a browser that stands still is ended, its file's time is over, and the next page has another one" {
    const runner = try Runner.start();
    defer runner.stop();
    // (Nobody waits a minute here.)
    runner.adapter.browser.patience_ms = 200;
    const process = @import("webdriver").child.processOf(&runner.adapter.browser.browser);
    try testing.expectEqual(0, std.c.kill(@intCast(process), .STOP));
    try runner.expectTimeout("ended by the runner", report, 30_000);
    try runner.expect("there", "<script>complete('there')</script>");
    try testing.expect(process != @import("webdriver").child.processOf(&runner.adapter.browser.browser));
}
