//! BrowserAdapter (browser_adapter.zig) of the runner whose browser is the finished `crane` beside it (GitHub #2040): it goes to each file in a
//! window of its own, and does with its page what wpt_browser.zig does with one in its own program, by the same steps and the same limits.
//!
//! A page is asked for its results ahead of its scripts, for it may close itself as it loads, and answers when it has completed (harness_page.zig `completed_script`): nothing asks it again and again.

const std = @import("std");
const clock = @import("clock");
const host = @import("host");
const config = @import("config.zig");
const driven_browser = @import("driven_browser.zig");
const harness_page = @import("harness_page.zig");
const journal = @import("journal.zig");
const test_harness = @import("test_harness.zig");
const test_parser = @import("test_parser.zig");

const log = std.log.scoped(.driven_adapter);

const DrivenBrowser = driven_browser.DrivenBrowser;
const Client = @import("testdriver_client.zig").ClientOf(driven_browser.Far);
const TestResult = test_harness.TestResult;
const leftUntil = driven_browser.leftUntil;
const lapMs = harness_page.lapMs;

pub const Make = struct {
    process_per_tab: bool = false,
    /// The browser's program: a path, or a name that lies beside this one.
    program: []const u8 = "crane",
};

/// How long a page that is told that its time is over may take to say so, and how long it may take for a word before the script that runs in it is ended.
const grace_ms = 2_000;
const word_ms = 250;
/// How long after a page that gave no answer, for it went, its window is asked again.
const ask_again_ms = 50;

pub const BrowserAdapter = struct {
    allocator: std.mem.Allocator,
    /// The words that each browser is started with.
    words: std.heap.ArenaAllocator.State,
    options: driven_browser.Options,
    browser: *DrivenBrowser,
    client: *Client,
    resume_js: []const u8,
    test_wait_js: []const u8,
    /// Where the pages' downloads go: with the browser it goes. OWNED.
    downloads: []u8,
    /// What the page that completed last said of its results: "=" and their JSON text, or nothing. OWNED.
    said: ?[]u8 = null,
    /// The question to the page of `loader`, whose answer is its results.
    asked: ?*DrivenBrowser.Waiter = null,
    loader: [32]u8 = @splat(0),

    pub fn init(allocator: std.mem.Allocator, wpt_root: []const u8, make: Make) !*BrowserAdapter {
        const self = try allocator.create(BrowserAdapter);
        errdefer allocator.destroy(self);
        const resume_js = try harness_page.loadScript(allocator, wpt_root, "tools/wptrunner/wptrunner/executors/testharness_webdriver_resume.js");
        errdefer allocator.free(resume_js);
        const test_wait_js = try harness_page.loadTestWait(allocator, wpt_root);
        errdefer allocator.free(test_wait_js);
        const downloads = try std.fmt.allocPrint(allocator, "/tmp/crane-wpt-downloads-{d}", .{std.c.getpid()});
        errdefer allocator.free(downloads);
        try host.cwd().createDirPath(host.io(), downloads);
        errdefer host.cwd().deleteTree(host.io(), downloads) catch {};

        // What the runner that has the browser in it says to Browser.init (wpt_browser.zig `initWith`), by the switches of `crane`.
        var arena_state: std.heap.ArenaAllocator = .init(allocator);
        errdefer arena_state.deinit();
        const arena = arena_state.allocator();
        var arguments: std.ArrayList([]const u8) = .empty;
        try arguments.appendSlice(arena, &.{
            "--enable-test-utils",
            "--no-system-fonts",
            "--ip-address-space-overrides=" ++ harness_page.address_spaces,
            try std.fmt.allocPrint(arena, "--download-path={s}", .{downloads}),
            std.fmt.comptimePrint("--max-downloads={d}", .{std.math.maxInt(u32)}),
        });
        if (try harness_page.certificateAuthority(arena, wpt_root)) |path| try arguments.append(arena, try std.fmt.allocPrint(arena, "--ca-bundle={s}", .{path}));
        if (make.process_per_tab) try arguments.append(arena, "--process-per-tab");

        const options: driven_browser.Options = .{ .program = try arena.dupe(u8, make.program), .arguments = arguments.items, .width = harness_page.window_width, .height = harness_page.window_height };
        const browser = try DrivenBrowser.create(allocator, options);
        errdefer browser.destroy();
        const client = try Client.create(allocator, browser);
        self.* = .{
            .allocator = allocator,
            .words = arena_state.state,
            .options = options,
            .browser = browser,
            .client = client,
            .resume_js = resume_js,
            .test_wait_js = test_wait_js,
            .downloads = downloads,
        };
        return self;
    }

    /// The browser stands still: it is ended, and the next page has another one.
    fn replaceBrowser(self: *BrowserAdapter) !void {
        const browser = try DrivenBrowser.create(self.allocator, self.options);
        errdefer browser.destroy();
        const client = try Client.create(self.allocator, browser);
        self.browser.kill();
        self.endBrowser();
        self.browser = browser;
        self.client = client;
    }

    fn endBrowser(self: *BrowserAdapter) void {
        // (What it waits for is answered as the browser goes, and nobody hears that.)
        self.client.destroy();
        self.browser.destroy();
    }

    pub fn deinit(self: *BrowserAdapter) void {
        self.endBrowser();
        self.words.promote(self.allocator).deinit();
        host.cwd().deleteTree(host.io(), self.downloads) catch {};
        self.allocator.free(self.downloads);
        if (self.said) |text| self.allocator.free(text);
        self.allocator.free(self.resume_js);
        self.allocator.free(self.test_wait_js);
        self.allocator.destroy(self);
    }

    pub fn leftovers(self: *BrowserAdapter) journal.Leftovers {
        return .{ .service_worker_registrations = self.browser.registrations.count() };
    }

    pub fn runTestFromUrl(self: *BrowserAdapter, test_url: []const u8, test_path: []const u8, timeout: config.Timeout, _: test_parser.GlobalType) !TestResult {
        return self.runFor(test_url, test_path, timeout.toMillis(), .harness);
    }

    pub fn runCrashtest(self: *BrowserAdapter, test_url: []const u8, test_path: []const u8, timeout: config.Timeout) !TestResult {
        return self.runFor(test_url, test_path, timeout.toMillis(), .crashtest);
    }

    pub const Kind = enum { harness, crashtest };

    pub fn runFor(self: *BrowserAdapter, test_url: []const u8, test_path: []const u8, timeout_ms: u64, kind: Kind) !TestResult {
        return self.run(test_url, test_path, timeout_ms, kind) catch |err| self.errorResult(test_path, kind, err);
    }

    fn errorResult(self: *BrowserAdapter, test_path: []const u8, kind: Kind, err: anyerror) !TestResult {
        // The browser is gone, or a page of it: this process ends, and the supervisor says CRASH for the file (main.zig).
        if (err == error.BrowserGone or self.browser.hasCrashed()) return error.RendererCrashed;
        return self.ended(test_path, kind, .@"error", "The test was not run: {t}", .{err});
    }

    fn ended(self: *BrowserAdapter, test_path: []const u8, kind: Kind, status: test_harness.HarnessStatus, comptime format: []const u8, args: anytype) !TestResult {
        var result = try TestResult.init(self.allocator, test_path);
        errdefer result.deinit(self.allocator);
        result.status = status;
        result.crashtest = kind == .crashtest;
        result.message = try std.fmt.allocPrint(self.allocator, format, args);
        return result;
    }

    fn run(self: *BrowserAdapter, test_url: []const u8, test_path: []const u8, timeout_ms: u64, kind: Kind) !TestResult {
        // The run's limit counts from its start, as wptrunner's does.
        const deadline = clock.monotonicMillis() + @as(i64, @intCast(timeout_ms));
        var phase: ?clock.Timer = clock.Timer.start();
        self.browser.openFile() catch |err| if (err == error.WindowStays) {
            // An earlier file's page does not go, which is nothing of this one's.
            log.warn("a window of an earlier file did not close: a new browser for {s}", .{test_path});
            try self.replaceBrowser();
            try self.browser.openFile();
        } else {
            if (err != error.Timeout) return err;
            // It has not even said that it has a window. No page is the reason for that which runs now.
            try self.replaceBrowser();
            return self.ended(test_path, kind, .timeout, "The browser stood still before the page was open, and was ended by the runner", .{});
        };
        defer self.client.endTest();
        defer self.forgetAnswer();
        const nav_ms = lapMs(&phase);
        const failure = self.browser.navigate(test_url, deadline, self, if (kind == .harness) askAhead else asksNothing, &self.loader) catch |err| switch (err) {
            // The harness says what has run until now.
            error.Timeout => null,
            else => return err,
        };
        const load_ms = lapMs(&phase);
        if (self.browser.hasCrashed()) return error.BrowserGone;
        var result = if (failure) |why|
            try self.ended(test_path, kind, .@"error", "Page load error: {s}", .{why})
        else
            try self.completed(test_url, test_path, timeout_ms, deadline, kind);
        result.nav_ms = nav_ms;
        result.load_ms = load_ms;
        return result;
    }

    /// The page has loaded, or its time is over: testdriver's client does what it asks for until it has completed.
    fn completed(self: *BrowserAdapter, test_url: []const u8, test_path: []const u8, timeout_ms: u64, deadline: i64, kind: Kind) !TestResult {
        const began = clock.monotonicMillis();
        self.client.beginTest(self.browser.current orelse return error.BrowserGone, harness_page.stripServer(test_url), if (kind == .crashtest) self.test_wait_js else self.resume_js, deadline);
        if (try self.waitUntil(deadline, kind)) return self.results(test_path, began, kind);
        if (kind == .crashtest) {
            if (!self.answers()) self.browser.stopScript();
            return self.ended(test_path, kind, .timeout, "Crashtest did not finish (load, then test-wait) within {d}ms", .{timeout_ms});
        }
        // A file under an explicit timeout has no timer of its own: `timeout()` is how its harness hears that its time is over, and says what has run.
        const was_running = !self.answers();
        if (was_running) self.browser.stopScript();
        self.post("if (typeof timeout === 'function') timeout();");
        if (try self.waitUntil(clock.monotonicMillis() + grace_ms, kind)) {
            var result = try self.results(test_path, began, kind);
            if (was_running) {
                result.status = .timeout;
                if (result.message) |old| self.allocator.free(old);
                result.message = try std.fmt.allocPrint(self.allocator, "Test timed out after {d}ms; script still running at the ceiling was aborted", .{timeout_ms});
            }
            return result;
        }
        self.browser.stopScript();
        return self.ended(test_path, kind, .timeout, "Test timed out after {d}ms", .{timeout_ms});
    }

    /// Whether the page says anything now: a script that runs on leaves it no time to.
    fn answers(self: *BrowserAdapter) bool {
        var arena: std.heap.ArenaAllocator = .init(self.allocator);
        defer arena.deinit();
        _ = self.browser.evaluate(arena.allocator(), "''", word_ms) catch return false;
        return true;
    }

    fn post(self: *BrowserAdapter, script: []const u8) void {
        var arena: std.heap.ArenaAllocator = .init(self.allocator);
        defer arena.deinit();
        self.browser.tell(self.browser.currentWindow(), "Runtime.evaluate", DrivenBrowser.evaluateParams(arena.allocator(), script) catch return) catch {};
    }

    fn asksNothing(_: *anyopaque) driven_browser.Error!void {}

    fn askAhead(context: *anyopaque) driven_browser.Error!void {
        const self: *BrowserAdapter = @ptrCast(@alignCast(context));
        try self.askForResults();
    }

    fn forgetAnswer(self: *BrowserAdapter) void {
        if (self.asked) |waiter| waiter.letGo();
        self.asked = null;
    }

    /// Whether another document is there than the one that was asked, and has begun: that one knows nothing of the question.
    fn hasMoved(self: *const BrowserAdapter) bool {
        const window = self.browser.currentWindow() orelse return false;
        return !std.mem.eql(u8, &window.loader, &self.loader);
    }

    /// Whether the page has completed by then. What it says it has in `said`.
    fn waitUntil(self: *BrowserAdapter, deadline: i64, kind: Kind) !bool {
        var next_ask: i64 = 0;
        while (true) {
            if (kind == .harness) {
                // (An answer that is there is one of the page that was asked.)
                if (self.asked) |waiter| if (!waiter.is_over and self.hasMoved()) {
                    self.forgetAnswer();
                    next_ask = 0;
                };
                if (self.asked == null and clock.monotonicMillis() >= next_ask) {
                    try self.askForResults();
                    // (Its window is closed.)
                    if (self.asked == null) next_ask = clock.monotonicMillis() + ask_again_ms;
                }
            }
            self.client.pump();
            if (kind == .crashtest and self.client.completed) return true;
            if (self.browser.hasCrashed()) return error.BrowserGone;
            if (self.asked) |waiter| if (waiter.is_over) {
                if (waiter.text) |text| if (try self.keep(text)) return true;
                self.forgetAnswer();
                next_ask = clock.monotonicMillis() + ask_again_ms;
            };
            const left = leftUntil(deadline);
            if (left == 0) return false;
            var goal: Goal = .{ .adapter = self };
            var limit = left;
            if (self.asked == null and kind == .harness) limit = @min(limit, leftUntil(next_ask));
            if (self.client.resumesAt()) |at| limit = @min(limit, leftUntil(at));
            self.browser.spinUntil(&goal, Goal.met, limit);
        }
    }

    fn askForResults(self: *BrowserAdapter) error{OutOfMemory}!void {
        const window = self.browser.currentWindow() orelse return;
        self.loader = window.loader;
        var arena: std.heap.ArenaAllocator = .init(self.allocator);
        defer arena.deinit();
        const params = try std.fmt.allocPrint(arena.allocator(), "{{\"returnByValue\":true,\"awaitPromise\":true,\"expression\":{f}}}", .{std.json.fmt(harness_page.completed_script, .{})});
        self.asked = self.browser.begin(window, "Runtime.evaluate", params) catch |err| return if (err == error.OutOfMemory) error.OutOfMemory;
    }

    /// The results in the page's answer `text`, which are `said` from now on. False: there are none, for the page went.
    fn keep(self: *BrowserAdapter, text: []const u8) !bool {
        var arena: std.heap.ArenaAllocator = .init(self.allocator);
        defer arena.deinit();
        const value = try DrivenBrowser.evaluated(arena.allocator(), text) orelse return false;
        if (self.said) |old| self.allocator.free(old);
        self.said = null;
        self.said = try self.allocator.dupe(u8, value);
        return true;
    }

    const Goal = struct {
        adapter: *BrowserAdapter,

        fn met(context: *anyopaque) bool {
            const self: *BrowserAdapter = @as(*Goal, @ptrCast(@alignCast(context))).adapter;
            if (self.client.completed or self.client.hasWorkNow()) return true;
            const waiter = self.asked orelse return false;
            return waiter.is_over or self.hasMoved();
        }
    };

    fn results(self: *BrowserAdapter, test_path: []const u8, began: i64, kind: Kind) !TestResult {
        const duration: u64 = @intCast(clock.monotonicMillis() - began);
        const said = self.said orelse "";
        var result = if (kind == .crashtest)
            try TestResult.init(self.allocator, test_path)
        else if (said.len == 0)
            try self.ended(test_path, kind, .@"error", "No test results available", .{})
        else
            try harness_page.parseResults(self.allocator, said[1..], duration, test_path);
        result.crashtest = kind == .crashtest;
        result.duration_ms = duration;
        return result;
    }
};
