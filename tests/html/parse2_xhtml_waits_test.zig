//! The parser of a page served as XHTML stops where an HTML page's does (HTML 14.2; GitHub #1201): at the end tag of a script while a style sheet
//! above it is on its way, or while the script itself is. It read the whole page in one call, so that a script asked for styles which the page did
//! not have yet, and the tab did nothing while a script was fetched.
//!
//! Each page is a frame of one that goes on: what the server still holds is let go once the page around has done its turns.
const std = @import("std");
const testing = std.testing;
const helpers = @import("edges_node_holders_helpers.zig");
const http = @import("module1_http_server.zig");
const loop_settle = @import("loop_settle.zig");
const give_up = @import("give_up");
const Browser = @import("browser").Browser;

const head = "<html xmlns=\"http://www.w3.org/1999/xhtml\"><head><script>var log = ['first'], ticks = 0; setInterval(() => { ticks++; }, 1);" ++
    "document.addEventListener('DOMContentLoaded', () => log.push('DOMContentLoaded')); addEventListener('load', () => log.push('load'));</script>";
/// What a page says of itself at a script: the style of the element before it, and whether the one after it is there.
const look = "<script>log.push(getComputedStyle(document.getElementById('t')).position + ' ' + !!document.getElementById('after'))</script>";
const body = "</head><body><div id=\"t\">t</div>" ++ look ++ "<p id=\"after\">after</p></body></html>";
const sheet = "#t { position: fixed }";

const xhtml = "application/xhtml+xml";
const routes = [_]http.Route{
    .{ .path = "/host.html", .content_type = "text/html", .body = "<!doctype html><title>host</title><body>" },
    .{ .path = "/held.css", .content_type = "text/css", .body = sheet, .held = true },
    .{ .path = "/quick.css", .content_type = "text/css", .body = sheet },
    .{ .path = "/link.xhtml", .content_type = xhtml, .body = head ++ "<link rel=\"stylesheet\" href=\"/held.css\"/>" ++ body },
    .{ .path = "/import.xhtml", .content_type = xhtml, .body = head ++ "<style>@import '/held.css';</style>" ++ body },
    .{ .path = "/instruction.xhtml", .content_type = xhtml, .body = "<?xml version=\"1.0\"?>\n<?xml-stylesheet type=\"text/css\" href=\"/held.css\"?>\n" ++ head ++ body },
    .{ .path = "/other.xhtml", .content_type = xhtml, .body = head ++ "<link rel=\"stylesheet\" media=\"print\" href=\"/held.css\"/><link rel=\"stylesheet\" href=\"/quick.css\"/>" ++ body },
    .{ .path = "/held.js", .body = "log.push('external ' + !!document.getElementById('after') + ' ' + document.currentScript.id)", .held = true },
    .{ .path = "/script.xhtml", .content_type = xhtml, .body = head ++ "</head><body><div id=\"t\">t</div><script id=\"s\" src=\"/held.js\"/><script>log.push('next')</script><p id=\"after\">after</p></body></html>" },
    .{ .path = "/broken.xhtml", .content_type = xhtml, .body = head ++ "</head><body><div id=\"t\">t</div><script id=\"s\" src=\"/held.js\"></script><p id=\"after\">after</q></body></html>" },
    .{ .path = "/late.js", .body = "log.push('deferred ' + !!document.getElementById('after') + ' ' + document.readyState)" },
    .{ .path = "/order.xhtml", .content_type = xhtml, .body = head ++ "<script defer=\"\" src=\"/late.js\"/><script type=\"module\">log.push('module ' + document.readyState)</script></head>" ++
        "<body><div id=\"t\">t</div><script>log.push('inline ' + document.readyState)</script><p id=\"after\">after</p></body></html>" },
};

const Fixture = struct {
    server: *http.Server,
    browser: *Browser,
    proxy: [64]u8 = undefined,

    fn open(self: *Fixture) !void {
        self.server = try http.Server.start(testing.allocator, &routes);
        errdefer self.server.stop();
        const proxy = try self.server.proxyUrl(&self.proxy);
        self.browser = try Browser.init(testing.allocator, .{ .snapshot_path = "", .enable_test_utils = true, .proxy = .{ .manual = .{ .http = proxy, .no_proxy = "" } } });
        errdefer self.browser.deinit();
        try self.browser.navigate("http://xhtml.test/host.html", .window);
        try loop_settle.settle(self.browser);
    }

    fn close(self: *Fixture) void {
        self.browser.deinit();
        self.server.stop();
    }

    fn run(self: *Fixture, source: []const u8) !void {
        try self.browser.current_context.?.runScript(source);
    }

    fn says(self: *Fixture, source: []const u8, expected: []const u8) !void {
        const text = try self.browser.current_context.?.evaluateScriptToString(source, testing.allocator);
        defer testing.allocator.free(text);
        try testing.expectEqualStrings(expected, text);
    }

    fn until(self: *Fixture, source: []const u8) !void {
        const waiting: give_up.Deadline = .default();
        while (waiting.on(source)) {
            const text = try self.browser.current_context.?.evaluateScriptToString(source, testing.allocator);
            defer testing.allocator.free(text);
            if (std.mem.eql(u8, text, "true")) return;
            _ = try self.browser.runEventLoopBlocking(5);
        }
        return error.TimedOut;
    }

    /// The page `path` in a frame, stopped at what the server holds of `held` - and the turns of the page around it, which go on.
    fn stopAt(self: *Fixture, comptime path: []const u8, held: []const u8) !void {
        const before = self.server.count(held);
        try self.run("globalThis.turns = 0; globalThis.frame = document.createElement('iframe'); frame.src = '" ++ path ++ "'; document.body.append(frame);");
        const waiting: give_up.Deadline = .default();
        while (self.server.count(held) == before) {
            if (!waiting.on(held)) return error.NeverAsked;
            _ = try self.browser.runEventLoopBlocking(5);
        }
        try self.run("(function turn() { if (turns++ < 20) setTimeout(turn) })()");
        try self.until("turns > 20 && frames[0].ticks > 3");
    }
};

fn sheetsBlock() !void {
    var fixture: Fixture = undefined;
    try fixture.open();
    defer fixture.close();
    inline for (.{ "/link.xhtml", "/import.xhtml", "/instruction.xhtml" }) |path| {
        errdefer std.debug.print("{s}\n", .{path});
        fixture.server.hold("/held.css");
        try fixture.stopAt(path, "/held.css");
        try fixture.says("[frames[0].log, frames[0].document.readyState, !!frames[0].document.getElementById('t')].join()", "first,loading,true");
        fixture.server.release("/held.css");
        try fixture.until("frames[0].log.includes('load')");
        try fixture.says("frames[0].log.join()", "first,fixed false,DOMContentLoaded,load");
        try fixture.run("frame.remove()");
    }
    // One whose media is another waits for nobody.
    fixture.server.hold("/held.css");
    try fixture.run("globalThis.frame = document.createElement('iframe'); frame.src = '/other.xhtml'; document.body.append(frame);");
    try fixture.until("frames[0].log?.includes('DOMContentLoaded')");
    try fixture.says("frames[0].log.join()", "first,fixed false,DOMContentLoaded");
}

test "a script of an XHTML page waits for the style sheets above it" {
    try helpers.onFreshThread(sheetsBlock);
}

fn scriptsBlock() !void {
    var fixture: Fixture = undefined;
    try fixture.open();
    defer fixture.close();
    try fixture.stopAt("/script.xhtml", "/held.js");
    try fixture.says("[frames[0].log, frames[0].document.readyState, frames[0].document.getElementById('after')].join()", "first,loading,");
    fixture.server.release("/held.js");
    try fixture.until("frames[0].log.includes('load')");
    try fixture.says("frames[0].log.join()", "first,external false s,next,DOMContentLoaded,load");
    try fixture.run("frame.src = '/order.xhtml'");
    try fixture.until("frames[0].document.URL.endsWith('/order.xhtml') && frames[0].log?.includes('load')");
    try fixture.says("frames[0].log.join()", "first,inline loading,deferred true interactive,module interactive,DOMContentLoaded,load");
}

test "a script of an XHTML page is fetched while the page and the one around it go on" {
    try helpers.onFreshThread(scriptsBlock);
}

fn pageGoesOn() !void {
    var fixture: Fixture = undefined;
    try fixture.open();
    defer fixture.close();
    // What the parser stands in is taken out of the page and nobody has it: the rest goes into it all the same.
    try fixture.stopAt("/script.xhtml", "/held.js");
    try fixture.run("globalThis.part = new WeakRef(frames[0].document.body); frames[0].document.body.remove(); for (let i = 0; i < 3; i++) TestUtils.gc();");
    fixture.server.release("/held.js");
    try fixture.until("frames[0].log.includes('load')");
    try fixture.says("[frames[0].log, frames[0].document.body, frames[0].document.getElementById('after')].join('|')", "first,external false s,next,DOMContentLoaded,load||");
    // A page that is not well-formed says so where it stops being so, after its script.
    fixture.server.hold("/held.js");
    try fixture.run("frame.remove()");
    try fixture.stopAt("/broken.xhtml", "/held.js");
    try fixture.says("frames[0].document.querySelectorAll('parsererror').length", "0");
    fixture.server.release("/held.js");
    try fixture.until("frames[0].log.includes('load')");
    try fixture.says("[frames[0].log, frames[0].document.querySelectorAll('parsererror').length, !!frames[0].document.getElementById('after')].join()", "first,external false s,DOMContentLoaded,load,1,true");
}

test "an XHTML page goes on where it stood, whatever became of the place" {
    try helpers.onFreshThread(pageGoesOn);
}

fn pageIsLeft() !void {
    var fixture: Fixture = undefined;
    try fixture.open();
    defer fixture.close();
    // It is stopped: nothing more of it is read, and the script that comes does not run.
    try fixture.stopAt("/script.xhtml", "/held.js");
    try fixture.run("frames[0].stop()");
    try fixture.says("[frames[0].log, frames[0].document.readyState].join()", "first,complete");
    fixture.server.release("/held.js");
    try loop_settle.settle(fixture.browser);
    try fixture.says("[frames[0].log, frames[0].document.getElementById('after')].join()", "first,");
    // It is left for another page, then taken out, then the browser ends, each while its parser waits.
    fixture.server.hold("/held.js");
    try fixture.run("frame.remove()");
    try fixture.stopAt("/script.xhtml", "/held.js");
    try fixture.run("frame.src = '/order.xhtml'");
    try fixture.until("frames[0].document.URL.endsWith('/order.xhtml') && frames[0].log?.includes('load')");
    try fixture.run("frame.remove()");
    try fixture.stopAt("/script.xhtml", "/held.js");
    try fixture.run("frame.remove(); frame = null; for (let i = 0; i < 3; i++) TestUtils.gc();");
    try loop_settle.settle(fixture.browser);
    try fixture.stopAt("/link.xhtml", "/held.css");
}

test "an XHTML page is stopped, left and closed while its parser waits" {
    try helpers.onFreshThread(pageIsLeft);
}
