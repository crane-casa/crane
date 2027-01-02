//! GH #220, a script that never yields: the browser's own navigations of a
//! tab - the address bar (BrowserHost.navigate), its reload button
//! (BrowserHost.reload) and its back button (BrowserHost.
//! traverseHistoryAndWait), as WebDriver and the C API drive them - stop the
//! tab's script once it has held the Browser's thread for
//! BrowserConfig.busy_ms, and the navigation goes on, as CDP's
//! Page.navigate does since GH #130 (hung_tab_test.zig, hung tab 2). Firefox
//! cancels the content script of a tab the user navigates away from
//! (dom.ipc.cancel_content_js_when_navigating), and Chrome's cross-site
//! navigation leaves the busy renderer behind
//! (tmp/probes/hungtab/result-chrome-2.txt); every tab of a Crane Browser
//! shares its thread, so the script is stopped - its tab's, never another's
//! ([ruling busynav1-1]). Before the fix the command waited behind the
//! script for good. The pages are busynav1_site.zig's.
//!
//! What the tests assert, never in time (GH #453, [rulings flk453-2,
//! tests-1]): the command ends before the give-up (before the fix it never
//! did) - the host's calls give up on a Browser that stopped, and one whose
//! thread runs a script that never returns is working, so it is the whole
//! limit that names a stop that never comes (busynav1_stream.zig
//! `giveUpWhenStopped`, GH #616) - the tab shows the page it should, and - read in the
//! order the Browser's thread made it, one DevTools session's stream
//! (busynav1_stream.zig) - the stopped script's task is the old page's last
//! before the commit: once the test has seen it start, no task of the old
//! page starts before the new document commits, nor after. The hang watch's
//! time (a tenth of a second here, `BrowserConfig.busy_ms`) is a product deadline on the commanding thread's real clock
//! (BrowserHost.watchHang's waitSignal, the devtools thread's
//! Server.watchNavigate): no Browser clock a test can stand still reaches it - the
//! testing platform's virtual clock drives the event loop's timers and idle
//! periods only (EventLoop step 3a) - so the tests let it run, and assert
//! only what it leads to.
//!
//! Every wait of the tests' own reads the Browser's thread the same way (GH
//! #645): the wait for the command (`Command.waitEnd`), the DevTools
//! stream's and its page-session commands' (busynav1_stream.zig
//! `Stream.watching`) - a starved host makes them longer, never failing -
//! and a wait that gives up names itself, from the thread that waited, and
//! ends the Browser's pages (BrowserHost.endPages) so the script stops and
//! the test ends before the launcher's per-test limit. The hang pages loop
//! 50 ms after their load, so the navigation to them must answer without
//! waiting for the Browser's thread again: on a starved host a command for
//! the tab's URL, posted once the load was seen, waited behind the loop for
//! good (lane flk645's census; BrowserHost `startNavigation`).

const std = @import("std");
const testing = std.testing;
const browser_mod = @import("browser");
const cdp = @import("cdp_client.zig");
const fixture = @import("f3_worker_fixture.zig");
const site_mod = @import("busynav1_site.zig");
const stream_mod = @import("busynav1_stream.zig");

const BrowserHost = browser_mod.BrowserHost;
const Browser = browser_mod.Browser;
const Site = site_mod.Site;
const LeakChecked = fixture.LeakChecked;
const Stream = stream_mod.Stream;
const guard_ms = stream_mod.guard_ms;
const sleepMs = stream_mod.sleepMs;
const give_up = @import("give_up");

/// What a command thread does to the tab, and what came of it.
const Command = struct {
    host: *BrowserHost,
    allocator: std.mem.Allocator,
    tab: Browser.TabId,
    kind: enum { navigate, reload, back },
    url: []const u8,
    done: std.atomic.Value(bool) = .init(false),
    result: anyerror!void = {},
    /// The tab's URL after the command, OWNED: read on this thread, so the
    /// main thread's wait for the command covers it.
    landed: ?[]u8 = null,

    fn run(self: *Command) void {
        defer self.done.store(true, .release);
        const options: BrowserHost.NavigateOptions = .{ .wait = .complete, .timeout_ms = give_up.hostCall(guard_ms) };
        self.result = switch (self.kind) {
            .navigate => if (self.host.navigate(self.allocator, self.tab, self.url, options)) |u| self.keep(u) else |err| err,
            .reload => if (self.host.reload(self.allocator, self.tab, options)) |u| self.keep(u) else |err| err,
            .back => if (self.host.traverseHistoryAndWait(self.tab, -1, options)) |moved| (if (!moved) error.NoEntry else if (self.host.tabUrl(self.allocator, self.tab)) |u| self.keep(u) else |err| err) else |err| err,
        };
    }

    fn keep(self: *Command, url: []u8) void {
        self.landed = url;
    }

    /// Wait for the command to end, from the thread that started it: the
    /// wait goes on while the Browser's thread works (a host call's give-up,
    /// `stream_mod.host_give_up`, GH #616, #645) - a starved host only makes
    /// it longer - and fails, naming itself, once the thread has stopped, or
    /// at the whole limit: a script never stopped keeps the thread working
    /// for good. On a give-up the Browser's pages are ended (BrowserHost.
    /// endPages: the script with them, every command still queued dropped),
    /// so the command returns and its thread is joined before the test ends.
    fn waitEnd(self: *Command, thread: std.Thread) !void {
        var watch: BrowserHost.TestWorkWatch = .start(self.host, stream_mod.host_give_up);
        while (!self.done.load(.acquire)) {
            sleepMs(command_look_ms);
            if (self.done.load(.acquire)) break;
            const verdict = watch.look(false);
            switch (verdict) {
                .working, .quiet => continue,
                .stopped, .limit => {},
            }
            if (verdict == .stopped) {
                std.debug.print("{s}: gave up after {d} ms waiting for the command to end: over the last {d} ms the Browser's thread used at most 1% CPU and was runnable in at most 1 look in 10 (it stopped); ending its pages\n", .{ @tagName(self.kind), watch.waitedMs(), watch.windowMs() });
            } else {
                std.debug.print("{s}: gave up after {d} ms waiting for the command to end, the whole limit: the Browser's thread worked all along (a script never stopped?); ending its pages\n", .{ @tagName(self.kind), watch.waitedMs() });
            }
            self.host.endPages();
            thread.join();
            return if (verdict == .stopped) error.CommandStopped else error.CommandHung;
        }
        thread.join();
    }
};

/// How often the wait for a command looks at the Browser's thread.
const command_look_ms: u64 = 100;

/// After a command that ended on a document at `to` (a path): how many of
/// the old page's tasks started before the main frame committed it, and
/// after. A Runtime.evaluate on the page's session is the fence: its answer
/// comes after everything the Browser's thread sent the session before it
/// ran (one link, first in first out), and the old page has none left to
/// run then. error.NoCommit when the stream holds no commit to `to`.
fn tasksAroundCommit(stream: *Stream, session: []const u8, to: []const u8) !struct { before: u32, after: u32 } {
    const fence = try stream.call("Runtime.evaluate", "{\"expression\":\"0\"}", session);
    fence.value.deinit();
    var before: u32 = 0;
    var after: u32 = 0;
    var committed = false;
    for (stream.client.queued.items[0..fence.before]) |text| {
        const message = try std.json.parseFromSlice(std.json.Value, stream.allocator, text, .{});
        defer message.deinit();
        const v = message.value;
        if (stream_mod.taskOf(v) != null) {
            if (committed) after += 1 else before += 1;
            continue;
        }
        if (stream_mod.isEvent(v, "Page.frameNavigated") and stream_mod.endsWithAt(v, "params.frame.url", to) and cdp.at(v, "params.frame.parentId") == null) committed = true;
    }
    stream.dropInHand();
    if (!committed) return error.NoCommit;
    return .{ .before = before, .after = after };
}

/// A tab on `hang_path` (after /other.html when `kind` is back), its script
/// looping; then `kind` from another thread, as WebDriver's thread does: it
/// ends, the tab shows `expect_path`, and the looping task was the old
/// page's last.
fn browserCommandEnds(kind: @FieldType(Command, "kind"), hang_path: []const u8, expect_path: []const u8) !void {
    var gpa: LeakChecked = .init;
    defer testing.expect(gpa.deinit() == .ok) catch @panic("leak");
    const allocator = gpa.allocator();
    const site = try Site.start(allocator);
    defer site.stop();
    var fx = try fixture.Fixture.open(allocator, .{ .give_up = stream_mod.host_give_up });
    defer fx.close();
    const host = (try fx.browserHost());
    host.config.busy_ms = 100;
    const tab = fx.tab;
    // Once the page's script loops, only an abort or the Browser's end stops
    // it: a wait that gives up ends the Browser's pages, so the fixture's
    // close never waits behind the script.
    errdefer host.endPages();
    var stream: Stream = .watching(fx.client.?, allocator, host);
    try stream.observe(fx.page_session);

    var url_buffer: [128]u8 = undefined;
    if (kind == .back) allocator.free(try host.navigate(allocator, tab, try site.url(&url_buffer, "/other.html"), .{ .wait = .complete, .timeout_ms = give_up.hostCall(guard_ms) }));
    allocator.free(try host.navigate(allocator, tab, try site.url(&url_buffer, hang_path), .{ .wait = .complete, .timeout_ms = give_up.hostCall(guard_ms) }));
    // The script loops from 50 ms after the load: its task has started.
    try stream.untilChainZero(1);

    var other_buffer: [128]u8 = undefined;
    var command: Command = .{ .host = host, .allocator = allocator, .tab = tab, .kind = kind, .url = try site.url(&other_buffer, "/other.html") };
    defer if (command.landed) |u| allocator.free(u);
    try command.waitEnd(try std.Thread.spawn(.{}, Command.run, .{&command}));
    try command.result;
    const shown = command.landed orelse return error.NoUrl;
    if (!std.mem.endsWith(u8, shown, expect_path)) std.debug.print("{s}: the tab shows {s}\n", .{ @tagName(kind), shown });
    try testing.expect(std.mem.endsWith(u8, shown, expect_path));
    // The stopped task was the old page's last: none of its tasks started
    // after it, before the commit or after.
    const tasks = try tasksAroundCommit(&stream, fx.page_session, expect_path);
    if (tasks.before != 0 or tasks.after != 0) std.debug.print("{s}: the old page's tasks after its stopped one: {d} before the commit, {d} after it\n", .{ @tagName(kind), tasks.before, tasks.after });
    try testing.expectEqual(@as(u32, 0), tasks.before);
    try testing.expectEqual(@as(u32, 0), tasks.after);
}

test "hung page 1: the address bar navigates away from a tab whose script never yields - the script is stopped and the new page loads" {
    try browserCommandEnds(.navigate, "/hang.html", "/other.html");
}

test "hung page 2: the reload button reloads a tab whose script never yields - the script is stopped and the page loads again (and loops no more)" {
    try browserCommandEnds(.reload, "/hang-once.html", "/hang-once.html");
}

test "hung page 3: the back button leaves a tab whose script never yields - the script is stopped and the previous page shows" {
    try browserCommandEnds(.back, "/hang.html", "/other.html");
}

test "hung page 4: the address bar of one tab never stops another tab's script that holds the thread only briefly" {
    var gpa: LeakChecked = .init;
    defer testing.expect(gpa.deinit() == .ok) catch @panic("leak");
    const allocator = gpa.allocator();
    const site = try Site.start(allocator);
    defer site.stop();
    var fx = try fixture.Fixture.open(allocator, .{ .give_up = stream_mod.host_give_up });
    defer fx.close();
    const host = (try fx.browserHost());
    host.config.busy_ms = 100;
    var stream: Stream = .watching(fx.client.?, allocator, host);
    try stream.observe(fx.page_session);
    // The observed tab is the busy one; the navigated one is another.
    const busy = fx.tab;
    const tab = try host.createTab(.{});
    var url_buffer: [128]u8 = undefined;
    allocator.free(try host.navigate(allocator, busy, try site.url(&url_buffer, "/other.html"), .{ .wait = .complete, .timeout_ms = give_up.hostCall(guard_ms) }));
    allocator.free(try host.navigate(allocator, tab, try site.url(&url_buffer, "/other.html"), .{ .wait = .complete, .timeout_ms = give_up.hostCall(guard_ms) }));
    stream.dropInHand();
    // The busy tab's task runs 400 ms, then says it finished: past the watch's
    // 100, but it is not the navigated tab's script. Its start is logged,
    // so the navigation starts while it runs.
    const source = std.fmt.comptimePrint("setTimeout(() => {{ console.log('{s}', 0); const end = performance.now() + 400; while (performance.now() < end) {{}} window.finished = true; }}, 0), 'armed'", .{site_mod.task_log});
    const started = try host.evaluate(allocator, busy, source, .{}, give_up.hostCall(guard_ms));
    started.deinit(allocator);
    try stream.untilChainZero(1);
    allocator.free(try host.navigate(allocator, tab, try site.url(&url_buffer, "/other.html?again"), .{ .wait = .complete, .timeout_ms = give_up.hostCall(guard_ms) }));
    const finished = try host.evaluate(allocator, busy, "String(window.finished)", .{}, give_up.hostCall(guard_ms));
    defer finished.deinit(allocator);
    try testing.expectEqualStrings("{\"type\":\"string\",\"value\":\"true\"}", finished.json);
}
