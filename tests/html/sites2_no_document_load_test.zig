//! GitHub #460: a page loads whose frame goes somewhere and stays where it is, while a frame in that frame still loads. On apnews.com the frame of an advertiser goes to
//! an address that answers 204, and seven frames in it had still pictures on their way: the page never had its load event, though nothing was on its way any more.
//!
//! The page has a frame A, A has a frame B, and B waits for a picture. A goes to an address that makes no document, or is stopped. As it goes, Crane ends the loads of A
//! and of what is in it, which are to be left: the picture is not waited for, and B's load, asked for then, fires nothing (Document's completeLoading). What comes of it:
//!
//!                                    Chrome 160              Firefox 162             Safari 27.3's WebKit             Crane
//!     204, 205, a download           the page loads          the page loads          the page loads                   the page loads
//!     the same, B a frame deeper     the page loads          the page loads          the page never loads             the page loads
//!     A is stopped                   the page loads          the page loads          the page loads                   the page loads
//!     another page comes to A        A loads, then the page  the page, then A again  A loads, then the page           A loads, then the page
//!
//! When: Chrome once the picture is there, which goes on being fetched; Firefox as A goes; Safari and Crane as the answer comes. The load event of A itself: none in Chrome
//! and Crane, one in Firefox and Safari. B's comes in none of them, but in Firefox with a frame deeper.
const std = @import("std");
const testing = std.testing;
const browser_mod = @import("browser");
const hc1 = @import("hc1_http_server.zig");
const loop_settle = @import("loop_settle.zig");
const give_up = @import("give_up");

const html = "text/html";
const page_of = "<!doctype html><script>said = []; addEventListener('load', () => said.push('the page loads'))</script>";
const frame_of = "<!doctype html><script>addEventListener('load', () => top.said.push(location.pathname + ' loads'))</script>";
const picture = "<svg xmlns='http://www.w3.org/2000/svg' width='5' height='5'/>";

const Case = struct {
    /// What A shows: a frame with the picture, or a frame that has that frame.
    frame: []const u8 = "/b",
    /// What A goes to answers so.
    status: []const u8 = "200 OK",
    headers: []const u8 = "",
    body: []const u8 = "",
    /// A is stopped before there is an answer.
    stop: bool = false,
    said: []const u8 = "the page loads",
};

fn check(case: Case) !void {
    errdefer std.debug.print("{s}, {s}{s}\n", .{ case.frame, if (case.stop) "stopped, " else "", case.status });
    var around: [256]u8 = undefined;
    const routes = [_]hc1.Route{
        .{ .path = "/page", .content_type = html, .body = page_of ++ "<iframe src=/a></iframe>" },
        .{ .path = "/a", .content_type = html, .body = try std.fmt.bufPrint(&around, "{s}<iframe src={s}></iframe>", .{ frame_of, case.frame }) },
        .{ .path = "/deep", .content_type = html, .body = frame_of ++ "<iframe src=/b></iframe>" },
        .{ .path = "/b", .content_type = html, .body = frame_of ++ "<img src=/picture>" },
        .{ .path = "/picture", .content_type = "image/svg+xml", .body = picture, .hold = true },
        .{ .path = "/gone", .content_type = html, .status = case.status, .headers = case.headers, .body = case.body, .hold = true },
    };
    const server = try hc1.Server.start(testing.allocator, &routes);
    defer server.stop();
    var buffer: [64]u8 = undefined;
    const browser = try browser_mod.Browser.init(testing.allocator, .{ .snapshot_path = "", .proxy = .{ .manual = .{ .http = try server.proxyUrl(&buffer), .no_proxy = "" } } });
    defer browser.deinit();
    try browser.navigate("http://page.test/page", .window);
    try asked(browser, server, "/picture");
    // A's own page goes: what the browser's user asks for is another matter.
    try browser.current_context.?.runScript("frames[0].eval(\"location.href = '/gone'\")");
    try asked(browser, server, "/gone");
    // B has nothing to wait for any more. The page has: A is on its way.
    try tasksRun(browser);
    try expect(browser, "");
    if (case.stop) try browser.current_context.?.runScript("frames[0].stop()") else server.release();
    try loop_settle.settle(browser);
    try expect(browser, case.said);
}

fn asked(browser: *browser_mod.Browser, server: *hc1.Server, path: []const u8) !void {
    const waiting: give_up.Deadline = .default();
    while (server.count(path) == 0) {
        if (!waiting.on(path)) return error.NeverAsked;
        _ = try browser.runEventLoopBlocking(5);
    }
}

/// Every task that is queued now has run, and those that they queued.
fn tasksRun(browser: *browser_mod.Browser) !void {
    const page = browser.current_context orelse return error.NoPage;
    try page.runScript("ran = false; setTimeout(() => setTimeout(() => { ran = true; }))");
    try loop_settle.waitForAnswer(browser, browser.getRealm() orelse return error.NoRealm, "String(ran)", "true");
}

fn expect(browser: *browser_mod.Browser, wanted: []const u8) !void {
    const got = try (browser.current_context orelse return error.NoPage).evaluateScriptToString("said.join()", testing.allocator);
    defer testing.allocator.free(got);
    try testing.expectEqualStrings(wanted, got);
}

test "a page loads whose frame has gone to an address that makes no document, while a frame in it was loading" {
    try check(.{ .status = "204 No Content" });
    try check(.{ .status = "205 Reset Content" });
    try check(.{ .headers = "Content-Disposition: attachment; filename=x.zip\r\n", .body = "PK" });
}

test "and one whose frame is deeper" {
    try check(.{ .frame = "/deep", .status = "204 No Content" });
}

test "and one whose frame was stopped on its way" {
    try check(.{ .status = "204 No Content", .stop = true });
    try check(.{ .frame = "/deep", .status = "204 No Content", .stop = true });
}

test "a page waits for the page that its frame goes to, though what the frame had has ended" {
    try check(.{ .body = frame_of, .said = "/gone loads,the page loads" });
}
