//! A #fragment scrolls the page to the element that it names, and gives it the focus (HTML 7.4.6.4 "scroll to the fragment" steps 3.4 to
//! 3.7; GitHub #1019). The values are Safari 27.3's, which are the text's; Chrome 159's are the same but across, for an element that can
//! have the focus, which it puts in the middle.
const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const engine = @import("engine");
const give_up = @import("give_up");
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");
const http = @import("module1_http_server.zig");
const Browser = @import("browser").Browser;

/// `#t`, of 40 by 20 px at 300, 1000 of the contents of `#o`, which shows 200 by 200 px of them 1,500 px down the page.
const script =
    \\document.head.innerHTML = '<style>body{margin:0;height:3000px}</style>';
    \\const id = name => document.getElementById(name);
    \\globalThis.show = () => { scrollTo(0, 0); document.body.innerHTML = '<div style="height:1500px"></div><div id=o style="width:200px;height:200px;overflow:auto"><div style="height:1000px;width:900px"></div><p id=t style="margin:0 0 0 300px;width:40px;height:20px">x</p><div style="height:1000px"></div></div><a href="#t" id=a>a</a><a name=named style="position:absolute;top:900px">n</a>'; };
    \\globalThis.at = () => [id('o').scrollLeft + ',' + id('o').scrollTop, scrollX + ',' + scrollY, document.activeElement.id || document.activeElement.localName].join(' ');
    \\globalThis.back = () => { scrollTo(0, 0); id('o').scrollTo(0, 0); };
    \\show();
;

fn expect(page: helpers.Page, source: []const u8, expected: []const u8) !void {
    const got = try page.evaluate(source);
    defer testing.allocator.free(got);
    if (!std.mem.eql(u8, expected, got)) std.debug.print("{s}\n  expected {s}\n  got      {s}\n", .{ source, expected, got });
    try testing.expectEqualStrings(expected, got);
}

fn fragments() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(script);
    // At once: the boxes around it, the innermost first; down to its top, and across no further than it takes.
    try expect(page, "location.hash = 't'; at()", "140,1000 0,1500 body");
    // The hash that is there already is no navigation; a link to it is one.
    try expect(page, "back(); location.hash = 't'; at()", "0,0 0,0 body");
    try expect(page, "id('a').click(); at()", "140,1000 0,1500 body");
    // One that names nothing leaves the page where it is; the empty one and `top` are its top.
    try expect(page, "scrollTo(0, 30); location.hash = 'nothing'; at()", "140,1000 0,30 body");
    try expect(page, "location.hash = 'top'; at()", "140,1000 0,0 body");
    try expect(page, "scrollTo(0, 30); location.hash = ''; at()", "140,1000 0,0 body");
    try expect(page, "location.hash = 'named'; at()", "140,1000 0,900 body");
    // pushState() goes nowhere.
    try expect(page, "back(); history.pushState(0, '', '#t'); at()", "0,0 0,0 body");
    // scroll-margin and scroll-padding: a page with a bar at its top says so.
    try expect(page, "document.documentElement.style.scrollPaddingTop = '50px'; id('o').style.scrollPaddingTop = '10px'; id('t').style.scrollMarginTop = '5px'; location.hash = 'named'; back(); location.hash = 't'; const there = at(); document.documentElement.style = ''; there", "140,985 0,1460 body");
}

test "a #fragment scrolls every scrolling box around its element, at once" {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    try helpers.onFreshThread(fragments);
}

fn focused() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(script);
    // It takes the focus where it can have it, with the page scrolled already.
    try expect(page, "id('t').tabIndex = 0; globalThis.heard = []; id('t').onfocus = () => heard.push(at()); location.hash = 't'; at() + ' | ' + heard", "140,1000 0,1500 t | 140,1000 0,1500 t");
    // Else nothing has it: the next Tab goes on from there.
    try expect(page, "back(); location.hash = 'named'; at()", "0,0 0,900 body");
    // An element that a closed details hides is shown first.
    try expect(page, "location.hash = ''; document.body.innerHTML = '<div style=\"height:1500px\"></div><details><summary>s</summary><p style=\"height:300px\"></p><p id=q>x</p></details>'; location.hash = 'q'; [scrollY > 1500, document.querySelector('details').open].join()", "true,true");
}

test "the element that a #fragment names gets the focus where it can have it, and a closed details around it opens" {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    try helpers.onFreshThread(focused);
}

const routes = [_]http.Route{
    .{ .path = "/page.html", .content_type = "text/html", .body = "<!doctype html><style>body{margin:0}</style><link rel=stylesheet href=/late.css><div style='height:1000px' class=above></div><p id=t style=margin:0>x</p><div style='height:3000px'></div>" },
    .{ .path = "/late.css", .content_type = "text/css", .body = ".above{padding-top:500px}", .held = true },
};

/// A page that names `#t` in its URL, whose style sheet the server keeps until `finish`.
const Loading = struct {
    server: *http.Server,
    browser: *Browser,
    tab: u64,
    proxy_buf: [64]u8 = undefined,

    fn start(self: *Loading) !void {
        self.server = try http.Server.start(testing.allocator, &routes);
        errdefer self.server.stop();
        self.browser = try Browser.init(testing.allocator, .{ .snapshot_path = "", .proxy = .{ .manual = .{ .http = try self.server.proxyUrl(&self.proxy_buf), .no_proxy = "" } } });
        errdefer self.browser.deinit();
        try self.browser.navigate("about:blank", .window);
        self.tab = try self.browser.createTab(.{ .url = "http://fragment.test/page.html#t" });
        try self.until("document.getElementById('t') !== null && document.readyState === 'interactive'");
    }

    fn end(self: *Loading) void {
        self.browser.deinit();
        self.server.stop();
    }

    fn finish(self: *Loading) !void {
        self.server.release("/late.css");
        try self.until("document.readyState === 'complete'");
    }

    fn evaluate(self: *Loading, source: []const u8) ![]u8 {
        const realm = self.browser.traversableRealm(self.tab) orelse return error.NoRealm;
        return engine.evaluateClassicScriptToString(realm, .{ .utf8 = source }, "", null, testing.allocator, .{ .report = report });
    }

    fn report(_: ?*anyopaque, _: *const engine.ErrorInfo) void {}

    fn until(self: *Loading, condition: []const u8) !void {
        const deadline = give_up.Deadline.default();
        while (true) {
            const got = try self.evaluate(condition);
            defer testing.allocator.free(got);
            if (std.mem.eql(u8, got, "true")) return;
            if (deadline.expired()) return error.ConditionNeverMet;
            _ = try self.browser.runEventLoopBlocking(10);
        }
    }

    fn expect(self: *Loading, source: []const u8, expected: []const u8) !void {
        const got = try self.evaluate(source);
        defer testing.allocator.free(got);
        try testing.expectEqualStrings(expected, got);
    }
};

fn whileItLoads() !void {
    var page: Loading = undefined;
    try page.start();
    defer page.end();
    try page.expect("[scrollY, document.querySelector(':target').id].join()", "1000,t");
    // What came later moved it: the page goes with it.
    try page.finish();
    try page.expect("String(scrollY)", "1500");
}

test "a page that is opened with a #fragment stands at its element once it has loaded" {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    try helpers.onFreshThread(whileItLoads);
}

fn scrolledMeanwhile() !void {
    var page: Loading = undefined;
    try page.start();
    defer page.end();
    try page.expect("scrollTo(0, 40); String(scrollY)", "40");
    try page.finish();
    try page.expect("String(scrollY)", "40");
}

test "a page that is scrolled while it loads is not taken back to its #fragment" {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    try helpers.onFreshThread(scrolledMeanwhile);
}
