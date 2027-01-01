//! Which frames of its page a frame may navigate (GitHub #2527). (upstream: html/browsers/browsing-the-web/navigating-across-documents/
//! child-navigates-parent-cross-origin.window.js)
const std = @import("std");
const browser_mod = @import("browser");
const helpers = @import("edges_node_holders_helpers.zig");
const http = @import("hc1_http_server.zig");
const loop_settle = @import("loop_settle.zig");
const testing = std.testing;

/// Does what it is asked and answers what came of it.
const asks =
    \\<!doctype html><script>onmessage = (e) => {
    \\  if (!e.data.code) return;
    \\  let came = 'goes';
    \\  try { (0, eval)(e.data.code); } catch (x) { came = x.name; }
    \\  e.source.postMessage({ came }, '*');
    \\}</script>
;
const html = "text/html";
fn page(comptime path: []const u8, comptime body: []const u8) http.Route {
    return .{ .path = path, .content_type = html, .body = body };
}
const routes = [_]http.Route{
    page("/own.html", "<!doctype html>own"),
    page("/third.html", "<!doctype html>third"),
    page("/asks.html", asks),
    page("/nest.html", asks ++ "<iframe src='http://third.test/third.html'></iframe>"),
    page("/middle.html", "<!doctype html><iframe src='http://two.test/asks.html'></iframe>"),
    page("/domain.html", "<!doctype html><script>document.domain = 'site.test'</script>" ++ asks),
    page("/other.html", "<!doctype html>other"),
    page("/first.html", "<!doctype html>first"),
    page("/second.html", "<!doctype html>second"),
};

/// The page http://site.test/page.html and its frames: 0 its own, 1 and 2 of http://two.test with one of http://third.test in each, 3 of
/// http://middle.test with one of http://two.test, 4 of http://two.test in a sandbox, 5 of http://a.site.test.
const begin =
    \\const made = ['/own.html', 'http://two.test/nest.html', 'http://two.test/nest.html', 'http://middle.test/middle.html', 'http://two.test/asks.html', 'http://a.site.test/domain.html']
    \\  .map((src, n) => { const f = document.createElement('iframe'); if (n == 0) f.name = 'own'; if (n == 4) f.sandbox = 'allow-scripts allow-same-origin'; f.src = src; return f; });
    \\document.body.append(...made);
    \\globalThis.said = [];
    \\onmessage = (e) => { if (e.data && e.data.came) said.push(e.data.came); };
    \\const where = (w) => { try { return w.location.pathname; } catch (x) { return x.name; } };
;

const Case = struct { by: []const u8, code: []const u8, came: []const u8, after: []const u8 = "where(frames[0])", is: []const u8 = "/own.html" };
const cases = [_]Case{
    .{ .by = "frames[1]", .code = "parent.frames[0].location = '/other.html'", .came = "SecurityError" },
    .{ .by = "frames[1]", .code = "parent.frames[0].location.href = '/other.html'", .came = "SecurityError" },
    .{ .by = "frames[1]", .code = "parent.frames[0].location.replace('/other.html')", .came = "SecurityError" },
    .{ .by = "frames[1]", .code = "parent.frames[0].location.assign('/other.html')", .came = "SecurityError" },
    .{ .by = "frames[1]", .code = "parent.frames[0].location = 'javascript:parent.took = 1'", .came = "SecurityError", .after = "where(frames[0]) + globalThis.took", .is = "/own.htmlundefined" },
    .{ .by = "frames[1]", .code = "parent.frames[0].history.back()", .came = "SecurityError" },
    // By its name: another navigable is chosen, if any.
    .{ .by = "frames[1]", .code = "Object.assign(document.createElement('a'), { href: '/other.html', target: 'own' }).click()", .came = "goes" },
    .{ .by = "frames[1]", .code = "const f = document.createElement('form'); f.action = '/other.html'; f.target = 'own'; document.body.append(f); f.submit(); f.remove()", .came = "goes" },
    .{ .by = "frames[1]", .code = "open('/other.html', 'own')", .came = "goes" },
    // A frame around it that is not the page.
    .{ .by = "frames[3].frames[0]", .code = "parent.location = '/other.html'", .came = "SecurityError", .after = "frames[3].length", .is = "1" },
    .{ .by = "frames[3].frames[0]", .code = "Object.assign(document.createElement('a'), { href: '/other.html', target: '_parent' }).click()", .came = "goes", .after = "frames[3].length", .is = "1" },
    .{ .by = "frames[3].frames[0]", .code = "const f = document.createElement('form'); f.action = '/other.html'; f.target = '_parent'; document.body.append(f); f.submit()", .came = "goes", .after = "frames[3].length", .is = "1" },
    .{ .by = "frames[3].frames[0]", .code = "open('/other.html', '_parent')", .came = "goes", .after = "frames[3].length", .is = "1" },
    .{ .by = "frames[4]", .code = "parent.frames[0].location = '/other.html'", .came = "SecurityError" },
    // What it may: a frame under it, one under a document of its origin, a document of its origin.
    .{ .by = "frames[1]", .code = "frames[0].location = 'http://site.test/other.html'", .came = "goes", .after = "where(frames[1].frames[0])", .is = "/other.html" },
    .{ .by = "frames[1]", .code = "parent.frames[2].frames[0].location = 'http://site.test/other.html'", .came = "goes", .after = "where(frames[2].frames[0])", .is = "/other.html" },
    .{ .by = "frames[1]", .code = "parent.frames[2].location = 'http://site.test/other.html'", .came = "goes", .after = "where(frames[2])", .is = "/other.html" },
};

const Fixture = struct {
    server: *http.Server,
    proxy_buf: [64]u8 = undefined,
    browser: *browser_mod.Browser = undefined,

    fn start(self: *Fixture, url: []const u8, script: []const u8) !void {
        self.* = .{ .server = try http.Server.start(testing.allocator, &routes) };
        errdefer self.server.stop();
        const proxy = try self.server.proxyUrl(&self.proxy_buf);
        self.browser = try browser_mod.Browser.init(testing.allocator, .{ .snapshot_path = "", .proxy = .{ .manual = .{ .http = proxy, .https = proxy, .no_proxy = "" } } });
        errdefer self.browser.deinit();
        try self.browser.navigate("about:blank", .window);
        const shown = self.browser.current_context orelse return error.NoPage;
        try shown.loadHTML("<!doctype html><body></body>", .{ .base_url = url });
        try shown.runScript(script);
        try loop_settle.settle(self.browser);
    }

    fn stop(self: *Fixture) void {
        self.browser.deinit();
        self.server.stop();
    }

    fn run(self: *Fixture, script: []const u8) !void {
        try (self.browser.current_context orelse return error.NoPage).runScript(script);
        try loop_settle.settle(self.browser);
    }

    fn expect(self: *Fixture, expected: []const u8, expression: []const u8) !void {
        const said = try (self.browser.current_context orelse return error.NoPage).evaluateScriptToString(expression, testing.allocator);
        defer testing.allocator.free(said);
        try testing.expectEqualStrings(expected, said);
    }

    fn ask(self: *Fixture, by: []const u8, code: []const u8) !void {
        const script = try std.fmt.allocPrint(testing.allocator, "said.length = 0; {s}.postMessage({{ code: {f} }}, '*')", .{ by, std.json.fmt(code, .{}) });
        defer testing.allocator.free(script);
        try self.run(script);
    }
};

fn theFrames() !void {
    var fixture: Fixture = undefined;
    try fixture.start("http://site.test/page.html", begin);
    defer fixture.stop();
    for (cases) |case| {
        errdefer std.debug.print("{s}: {s}\n", .{ case.by, case.code });
        try fixture.ask(case.by, case.code);
        try fixture.expect(case.came, "said.join()");
        try fixture.expect(case.is, case.after);
    }
}

test "a frame may not navigate every other frame of its page" {
    try helpers.onFreshThread(theFrames);
}

fn oneDomain() !void {
    var fixture: Fixture = undefined;
    try fixture.start("http://site.test/page.html", begin);
    defer fixture.stop();
    // Frame 5 has said that it is of site.test; the page's own frame has not, and then has.
    try fixture.ask("frames[5]", "parent.frames[0].location = 'http://site.test/other.html'");
    try fixture.expect("SecurityError", "said.join()");
    try fixture.run("frames[0].eval(\"document.domain = 'site.test'\")");
    try fixture.ask("frames[5]", "parent.frames[0].location = 'http://site.test/other.html'");
    try fixture.expect("goes", "said.join()");
    try fixture.expect("/other.html", "where(frames[0])");
}

test "it may when both documents set the same document.domain" {
    try helpers.onFreshThread(oneDomain);
}

fn popups() !void {
    var fixture: Fixture = undefined;
    try fixture.start("http://site.test/page.html", "globalThis.said = []; onmessage = (e) => { if (e.data && e.data.came) said.push(e.data.came); }; globalThis.popup = open('http://two.test/nest.html')");
    defer fixture.stop();
    // A frame in the popup is neither's.
    try fixture.ask("popup", "frames[0].location = 'http://middle.test/asks.html'");
    try fixture.ask("popup.frames[0]", "top.opener.location = 'http://site.test/page.html#by-frame'");
    try fixture.expect("SecurityError ", "said.join() + ' ' + location.hash");
    // The opener navigates its popup, and the popup its opener, each of another origin.
    try fixture.ask("popup", "opener.location = 'http://site.test/page.html#by-popup'");
    try fixture.expect("goes #by-popup", "said.join() + ' ' + location.hash");
    try fixture.run("popup.location = 'http://site.test/other.html'");
    try fixture.expect("/other.html", "popup.location.pathname");
    // One that has no opener any more is nobody's.
    try fixture.run("globalThis.gone = open('about:blank'); gone.opener = null; gone.location = 'http://two.test/asks.html'");
    try fixture.run("said.length = 0; try { gone.location = 'http://site.test/other.html'; } catch (x) { said.push(x.name); }");
    try fixture.expect("SecurityError", "said.join()");
    // One that is made without an opener goes where it was opened for, by open() and by a link.
    try fixture.run(
        \\open('http://two.test/first.html', '_blank', 'noopener');
        \\Object.assign(document.body.appendChild(document.createElement('a')), { href: 'http://two.test/second.html', target: '_blank' }).click();
    );
    for ([_][]const u8{ "/first.html", "/second.html" }) |path| try testing.expectEqual(@as(u32, 1), fixture.server.count(path));
}

test "a popup and its opener navigate one another, and nobody else's" {
    try helpers.onFreshThread(popups);
}
