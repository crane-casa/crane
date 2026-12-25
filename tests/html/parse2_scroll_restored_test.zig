//! A page that is gone back to is where its user left it, whether it was kept or has to be loaded again; so is one that is reloaded (HTML
//! 7.4.6.5 "restore persisted state"). Its #fragment scrolls it only the first time ("try to scroll to the fragment": the user is not
//! interested in it any more), and `history.scrollRestoration = 'manual'` leaves it to the page.
const std = @import("std");
const testing = std.testing;
const engine = @import("engine");
const give_up = @import("give_up");
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");
const http = @import("module1_http_server.zig");
const Browser = @import("browser").Browser;

const head = "<!doctype html><link rel=icon href=data:,><style>body { margin: 0 }</style>";
const routes = [_]http.Route{
    .{ .path = "/long.html", .content_type = "text/html", .body = head ++ "<title>long</title><div style='height:1000px'></div><p id=t style=margin:0>x</p><div style='height:3000px'></div>" },
    // Long only when its parser is done, and long in the load event alone; and those that scroll as they load, and after that.
    .{ .path = "/late.html", .content_type = "text/html", .body = head ++ "<title>late</title><script>addEventListener('DOMContentLoaded', () => { document.body.style.height = '3000px' })</script>" },
    .{ .path = "/later.html", .content_type = "text/html", .body = head ++ "<title>later</title><script>addEventListener('load', () => { document.body.style.height = '3000px' })</script>" },
    .{ .path = "/parse.html", .content_type = "text/html", .body = head ++ "<title>parse</title><div style='height:3000px'></div><script>scrollTo(0, 50)</script>" },
    .{ .path = "/dcl.html", .content_type = "text/html", .body = head ++ "<title>dcl</title><div style='height:3000px'></div><script>addEventListener('DOMContentLoaded', () => scrollTo(0, 0))</script>" },
    .{ .path = "/load.html", .content_type = "text/html", .body = head ++ "<title>load</title><div style='height:3000px'></div><script>addEventListener('load', () => scrollTo(0, 50))</script>" },
    .{ .path = "/after.html", .content_type = "text/html", .body = head ++ "<title>after</title><div style='height:3000px'></div><script>addEventListener('load', () => setTimeout(() => { scrollTo(0, 50); document.title = 'after' })); document.title = 'before'</script>" },
    .{ .path = "/other.html", .content_type = "text/html", .body = head ++ "<title>other</title>" },
};

const Site = struct {
    server: *http.Server,
    browser: *Browser,
    tab: u64,
    proxy_buf: [64]u8 = undefined,

    fn start(self: *Site) !void {
        self.server = try http.Server.start(testing.allocator, &routes);
        errdefer self.server.stop();
        self.browser = try Browser.init(testing.allocator, .{ .snapshot_path = "", .back_forward_cache_size = 0, .proxy = .{ .manual = .{ .http = try self.server.proxyUrl(&self.proxy_buf), .no_proxy = "" } } });
        errdefer self.browser.deinit();
        try self.browser.navigate("about:blank", .window);
        self.tab = try self.browser.createTab(.{ .url = "http://long.test/other.html" });
        try self.shows("other");
    }

    fn end(self: *Site) void {
        self.browser.deinit();
        self.server.stop();
    }

    fn evaluate(self: *Site, source: []const u8) ![]u8 {
        const realm = self.browser.traversableRealm(self.tab) orelse return error.NoRealm;
        return engine.evaluateClassicScriptToString(realm, .{ .utf8 = source }, "", null, testing.allocator, .{ .report = report });
    }

    fn report(_: ?*anyopaque, _: *const engine.ErrorInfo) void {}

    /// The page of that title has loaded, and is not the one that `left` was said in.
    fn shows(self: *Site, title: []const u8) !void {
        const condition = try std.fmt.allocPrint(testing.allocator, "document.title === '{s}' && document.readyState === 'complete' && !window.left", .{title});
        defer testing.allocator.free(condition);
        const deadline = give_up.Deadline.default();
        while (true) {
            const got = try self.evaluate(condition);
            defer testing.allocator.free(got);
            if (std.mem.eql(u8, got, "true")) return;
            if (deadline.expired()) return error.ConditionNeverMet;
            _ = try self.browser.runEventLoopBlocking(10);
        }
    }

    /// Runs `source` in the page, and waits for the one of `title` that comes after it.
    fn go(self: *Site, source: []const u8, title: []const u8) !void {
        const whole = try std.fmt.allocPrint(testing.allocator, "left = true; {s}; 0", .{source});
        defer testing.allocator.free(whole);
        testing.allocator.free(try self.evaluate(whole));
        try self.shows(title);
    }

    fn expect(self: *Site, expected: []const u8) !void {
        const got = try self.evaluate("[scrollY, document.querySelector(':target')?.id ?? '', performance.getEntriesByType('navigation')[0].type].join()");
        defer testing.allocator.free(got);
        try testing.expectEqualStrings(expected, got);
    }
};

fn again() !void {
    var site: Site = undefined;
    try site.start();
    defer site.end();
    // Gone back to, and forward.
    try site.go("location.href = '/long.html'", "long");
    try site.expect("0,,navigate");
    try site.go("scrollTo(0, 800); location.href = '/other.html'", "other");
    try site.go("history.back()", "long");
    try site.expect("800,,back_forward");
    // Loaded again.
    try site.go("scrollTo(0, 700); location.reload()", "long");
    try site.expect("700,,reload");
    // With a fragment, which the user has left.
    try site.go("location.href = '/other.html'", "other");
    try site.go("location.href = '/long.html#t'", "long");
    try site.expect("1000,t,navigate");
    try site.go("scrollTo(0, 300); location.href = '/other.html'", "other");
    try site.go("history.back()", "long");
    try site.expect("300,t,back_forward");
    try site.go("location.reload()", "long");
    try site.expect("300,t,reload");
    // The page's own to do.
    try site.go("history.scrollRestoration = 'manual'; location.href = '/other.html'", "other");
    try site.go("history.back()", "long");
    try site.expect("0,t,back_forward");
}

test "a page that is loaded again is where it was scrolled to" {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    try helpers.onFreshThread(again);
}

fn whileItLoads() !void {
    var site: Site = undefined;
    try site.start();
    defer site.end();
    for ([_]struct { []const u8, []const u8 }{ .{ "late", "800" }, .{ "later", "800" }, .{ "parse", "800" }, .{ "dcl", "800" }, .{ "load", "800" }, .{ "after", "50" } }) |page| {
        const there = try std.fmt.allocPrint(testing.allocator, "location.href = '/{s}.html'", .{page[0]});
        defer testing.allocator.free(there);
        try site.go(there, page[0]);
        for ([_][]const u8{ "back_forward", "reload" }) |type_of| {
            if (std.mem.eql(u8, type_of, "reload")) {
                try site.go("scrollTo(0, 800); location.reload()", page[0]);
            } else {
                try site.go("scrollTo(0, 800); location.href = '/other.html'", "other");
                try site.go("history.back()", page[0]);
            }
            const expected = try std.fmt.allocPrint(testing.allocator, "{s},,{s}", .{ page[1], type_of });
            defer testing.allocator.free(expected);
            try site.expect(expected);
        }
    }
}

test "a page is where it was as soon as it is long enough, and whatever its scripts scroll until it has loaded" {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    try helpers.onFreshThread(whileItLoads);
}
