//! A `javascript:` address beside a navigation that is on its way (GitHub #954).
//!
//! HTML's "navigate" sets the ongoing navigation (step 20) before it looks
//! whether the address is a script (step 21), so by its text such an address
//! ends the navigation in flight, whatever its script gives. For a link no
//! browser does: a click on `<a href="javascript:void(0)" onclick="location.href
//! = '/next'">` goes to /next in Chrome 160, Firefox 162 and Safari 27.3
//! (wpt-results/lanes/str652/942-evidence/). A script that gives a text makes a
//! document, which ends the navigation ([ruling str652-63], docs/deviations.md;
//! upstream's two tentative tests, navigating-across-documents/
//! javascript-url-abort/, ask for both halves).
//!
//! Each case is asked in the tab itself and in a frame.

const std = @import("std");
const testing = std.testing;
const browser_mod = @import("browser");
const http = @import("module1_http_server.zig");

const Browser = browser_mod.Browser;

/// The pages' site, reached through the server as the Browser's proxy.
const origin = "http://links954.test";

/// A page whose one control, `#go`, asks for /next.html and then for a
/// `javascript:` address that gives nothing.
const asks = [_]struct { name: []const u8, markup: []const u8 }{
    .{ .name = "location.href", .markup = "<a id=go href=\"javascript:void(0)\" onclick=\"location.href = '/next.html'\">x</a>" },
    .{ .name = "window.location, javascript:;", .markup = "<a id=go href=\"javascript:;\" onclick=\"window.location = '/next.html'\">x</a>" },
    .{ .name = "open(_self)", .markup = "<a id=go href=\"javascript:void(0)\" onclick=\"open('/next.html', '_self')\">x</a>" },
    .{ .name = "location.replace", .markup = "<a id=go href=\"javascript:void(0)\" onclick=\"location.replace('/next.html')\">x</a>" },
    .{ .name = "a form's address", .markup = "<form action=\"javascript:void(0)\" onsubmit=\"location.href = '/next.html'\"><button id=go>x</button></form>" },
    .{ .name = "a form that the click submits", .markup = "<form action=\"/next.html\" method=post></form><a id=go href=\"javascript:void(0)\" onclick=\"document.forms[0].submit()\">x</a>" },
    .{ .name = "script alone", .markup = "<button id=go onclick=\"location.href = '/next.html'; location.href = 'javascript:void(0)'\">x</button>" },
};

const links = "<!doctype html><title>links</title><a id=nothing href=\"javascript:void(ran = true)\">x</a><a id=text href=\"javascript:'a text'\">x</a>";

const routes = blk: {
    var all: [asks.len + 5]http.Route = undefined;
    for (asks, 0..) |ask, i| all[i] = .{ .path = std.fmt.comptimePrint("/ask{d}.html", .{i}), .content_type = "text/html", .body = "<!doctype html><title>ask</title>" ++ ask.markup };
    all[asks.len] = .{ .path = "/next.html", .content_type = "text/html", .body = "<!doctype html><title>next</title>" };
    all[asks.len + 1] = .{ .path = "/links.html", .content_type = "text/html", .body = links };
    all[asks.len + 2] = .{ .path = "/held.html", .content_type = "text/html", .body = "<!doctype html><title>held</title>", .held = true };
    all[asks.len + 3] = .{ .path = "/framed.html", .content_type = "text/html", .body = "<!doctype html><title>framed</title><iframe></iframe>" };
    all[asks.len + 4] = .{ .path = "/delays.html", .content_type = "text/html", .body =
        \\<!doctype html><title>delays</title>
        \\<script>const log = []; addEventListener('load', () => log.push('page'));</script>
        \\<iframe src=/held.html onload="log.push('frame ' + frames[0].location.pathname)"></iframe>
        \\<script>frames[0].location.href = 'javascript:void(parent.ran = true)';</script>
    };
    const kept = all;
    break :blk kept;
};

/// A Browser on the site, and where a case runs: the tab, or a frame of it.
const Place = struct {
    server: *http.Server,
    browser: *Browser,
    /// The window that a case's scripts name `w`, as an expression in the tab.
    window: []const u8,

    fn start(frame: bool) !Place {
        const server = try http.Server.start(testing.allocator, &routes);
        errdefer server.stop();
        var proxy_buf: [64]u8 = undefined;
        const browser = try Browser.init(testing.allocator, .{
            .snapshot_path = "",
            .proxy = .{ .manual = .{ .http = try server.proxyUrl(&proxy_buf), .no_proxy = "" } },
        });
        errdefer browser.deinit();
        const self: Place = .{ .server = server, .browser = browser, .window = if (frame) "frames[0]" else "window" };
        if (frame) {
            try browser.navigate(origin ++ "/framed.html", .window);
            try self.until("document.readyState === 'complete'");
        }
        return self;
    }

    fn stop(self: Place) void {
        self.browser.deinit();
        self.server.stop();
    }

    /// `script`'s value, a string, with `w` the case's window. Caller frees.
    fn ask(self: Place, script: []const u8) ![]u8 {
        const page = self.browser.current_context orelse return error.NoPage;
        const whole = try std.fmt.allocPrint(testing.allocator, "(w => {s})({s})", .{ script, self.window });
        defer testing.allocator.free(whole);
        return page.evaluateScriptToString(whole, testing.allocator);
    }

    fn run(self: Place, script: []const u8) !void {
        const answer = try self.ask(script);
        testing.allocator.free(answer);
    }

    fn holds(self: Place, condition: []const u8) !bool {
        const answer = self.ask(condition) catch return false;
        defer testing.allocator.free(answer);
        return std.mem.eql(u8, answer, "true");
    }

    /// Turn the loop until `condition` holds, or fail.
    fn until(self: Place, condition: []const u8) !void {
        for (0..500) |_| {
            if (try self.holds(condition)) return;
            _ = try self.browser.runEventLoopBlocking(10);
        }
        std.debug.print("never true: {s}\n", .{condition});
        return error.NeverHappened;
    }

    fn turns(self: Place, n: usize) !void {
        for (0..n) |_| _ = try self.browser.runEventLoopBlocking(10);
    }

    /// Show `path` in the case's window.
    fn show(self: Place, path: []const u8) !void {
        if (std.mem.eql(u8, self.window, "window")) {
            const url = try std.fmt.allocPrint(testing.allocator, origin ++ "{s}", .{path});
            defer testing.allocator.free(url);
            try self.browser.navigate(url, .window);
        } else {
            const script = try std.fmt.allocPrint(testing.allocator, "document.querySelector('iframe').src = '{s}'", .{path});
            defer testing.allocator.free(script);
            try self.run(script);
        }
        const shown = try std.fmt.allocPrint(testing.allocator, "w.location.pathname === '{s}' && w.document.readyState === 'complete'", .{path});
        defer testing.allocator.free(shown);
        try self.until(shown);
        // Out of the load event's task.
        try self.turns(1);
    }

    fn expect(self: Place, script: []const u8, expected: []const u8) !void {
        const answer = try self.ask(script);
        defer testing.allocator.free(answer);
        try testing.expectEqualStrings(expected, answer);
    }

    /// /held.html is asked for by a script, and waits for its answer.
    fn askForHeld(self: Place) !void {
        const before = self.server.count("/held.html");
        try self.run("w.eval(\"location.href = '/held.html', ''\")");
        for (0..500) |_| {
            if (self.server.count("/held.html") > before) return;
            _ = try self.browser.runEventLoopBlocking(10);
        }
        return error.NeverAsked;
    }
};

test "a click goes to the page that its handler has asked for, though the link's address is a script that gives nothing" {
    for ([_]bool{ false, true }) |frame| {
        const place = try Place.start(frame);
        defer place.stop();
        var stayed: std.ArrayList(u8) = .empty;
        defer stayed.deinit(testing.allocator);
        for (asks, 0..) |ask, i| {
            var path: [16]u8 = undefined;
            try place.show(try std.fmt.bufPrint(&path, "/ask{d}.html", .{i}));
            try place.run("w.document.getElementById('go').click()");
            for (0..100) |_| {
                if (try place.holds("w.location.pathname === '/next.html'")) break;
                try place.turns(1);
            } else try stayed.print(testing.allocator, "{s}: {s}\n", .{ if (frame) "in a frame" else "in the tab", ask.name });
        }
        try testing.expectEqualStrings("", stayed.items);
    }
}

test "a script address that gives nothing leaves a navigation on its way alone, and one that gives a text ends it" {
    for ([_]bool{ false, true }) |frame| {
        const place = try Place.start(frame);
        defer place.stop();
        try place.show("/links.html");
        try place.askForHeld();
        try place.run("(w.document.getElementById('nothing').click(), '')");
        try place.until("w.ran === true");
        place.server.release("/held.html");
        try place.until("w.location.pathname === '/held.html' && w.document.title === 'held'");
    }
    for ([_]bool{ false, true }) |frame| {
        const place = try Place.start(frame);
        defer place.stop();
        try place.show("/links.html");
        try place.askForHeld();
        try place.run("(w.document.getElementById('text').click(), '')");
        try place.until("w.document.body.textContent === 'a text'");
        place.server.release("/held.html");
        for (0..500) |_| {
            if (place.server.answered("/held.html") > 0) break;
            try place.turns(1);
        }
        try place.turns(10);
        try place.expect("w.location.pathname + ' ' + w.document.body.textContent", "/links.html a text");
    }
}

test "the page hears of no aborted navigation when a script address follows navigation.navigate()" {
    for ([_]bool{ false, true }) |frame| {
        const place = try Place.start(frame);
        defer place.stop();
        try place.show("/links.html");
        try place.run(
            \\w.eval(`globalThis.heard = [];
            \\  navigation.onnavigateerror = e => heard.push('navigateerror ' + e.error.name);
            \\  const asked = navigation.navigate('/held.html');
            \\  asked.committed.catch(e => heard.push('committed ' + e.name));
            \\  asked.finished.catch(e => heard.push('finished ' + e.name));
            \\  location.href = 'javascript:void(ran = true)', ''`)
        );
        try place.until("w.ran === true");
        try place.turns(3);
        try place.expect("w.heard.join()", "");
        place.server.release("/held.html");
        try place.until("w.location.pathname === '/held.html'");
    }
}

test "a script address in a frame that still loads its first page leaves it loading, and the page waits for it" {
    const place = try Place.start(false);
    defer place.stop();
    const browser = place.browser;
    try browser.navigate(origin ++ "/delays.html", .window);
    try place.until("w.ran === true");
    try place.turns(5);
    try place.expect("w.eval('log').join()", "");
    place.server.release("/held.html");
    try place.until("w.document.readyState === 'complete' && w.eval('log').length === 2");
    try place.expect("w.eval('log').join()", "frame /held.html,page");
}
