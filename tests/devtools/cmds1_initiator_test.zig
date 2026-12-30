//! Network.requestWillBeSent says what asked for a request, and where (GitHub #1556): the script that ran, by its stack; the line of the
//! page behind the tag; the style sheet; the module. It says it to a client that has the Network domain on alone.
//!
//! The lines are Chrome 160's (wpt-results/lanes/cmds1/t62-asked/evidence/initiator.txt), but for three things that it says more or
//! less of: the whole stack is here, where Chrome has the last call alone; a module's import has no line here; and a worker's script
//! has no address of the page.

const std = @import("std");
const testing = std.testing;
const cdp = @import("cdp_client.zig");
const events = @import("page_events.zig");
const Tab = @import("cmds1_tabs.zig").Tab;

const js = "Content-Type: text/javascript\r\n";
const css = "Content-Type: text/css\r\n";
const plain = "Content-Type: text/plain\r\n";

const pages = [_]events.Page{
    .{
        "/page",
        \\<!doctype html>
        \\<title>p</title>
        \\<link rel=stylesheet href=/style.css>
        \\<style>
        \\@import "/inline-import.css"; .bg { background: url(/inline-bg.png) }
        \\</style>
        \\<script src=/a.js></script>
        \\<script src=/defer.js defer></script>
        \\  <script>
        \\  function asks() { return fetch('/by-fetch') }
        \\  asks();
        \\  document.write('<img src=/written.png>');
        \\  </script>
        \\<div class=bg>x</div><div class=ext>y</div>
        \\<img src=/parsed.png>
        \\<iframe src=/inner></iframe>
        \\<script type=module>
        \\import '/module.js';
        \\const x = new XMLHttpRequest(); x.open('GET', '/by-xhr'); x.send();
        \\setTimeout(function later() { fetch('/by-timer') }, 10);
        \\import('/dynamic.js');
        \\</script>
        ,
        "",
    },
    .{ "/inner", "<!doctype html>\n<link rel=stylesheet href=/inner.css>\n<script>\nfetch('/inner-fetch')\n</script>", "" },
    .{ "/a.js", "const s = document.createElement('script');\n  s.src = '/from-a.js'; document.head.append(s);", js },
    .{ "/defer.js", "0", js },
    .{ "/from-a.js", "0", js },
    .{ "/module.js", "import '/deep.js';\nfetch('/module-fetch')", js },
    .{ "/deep.js", "0", js },
    .{ "/dynamic.js", "0", js },
    .{ "/style.css", ".ext { background: url(/sheet-bg.png) }", css },
    .{ "/inline-import.css", "@import '/deep-import.css';", css },
    .{ "/deep-import.css", "", css },
    .{ "/inner.css", "", css },
    .{ "/other", "<!doctype html><title>other</title>", "" },
    .{ "/worker.js", "function asks() {\n  fetch('/worker-fetch') }\nonmessage = () => asks();", js },
    .{ "/worker-fetch", "x", plain },
    .{ "/again", "x", plain },
};

/// What was said of the request for `path` since `from`: the type, the address and the place, or the calls of the stack.
fn said(tab: Tab, from: usize, path: []const u8) ![]const u8 {
    const url = try tab.format("{s}{s}", .{ tab.fx.origin, path });
    const index = try tab.hears("Network.requestWillBeSent", from, &.{.{ .path = "params.request.url", .equals = url }});
    const initiator = cdp.at(tab.fx.rec.at(index), "params.initiator").?;
    var text = try tab.format("{s}", .{cdp.stringAt(initiator, "type").?});
    if (cdp.stringAt(initiator, "url")) |its| text = try tab.format("{s} {s}", .{ text, pathOf(tab, its) });
    if (cdp.at(initiator, "lineNumber")) |line| text = try tab.format("{s} {f}:{f}", .{ text, std.json.fmt(line, .{}), std.json.fmt(cdp.at(initiator, "columnNumber").?, .{}) });
    if (cdp.at(initiator, "stack.callFrames")) |calls| for (calls.array.items) |call| {
        text = try tab.format("{s} <{s}@{s} {f}:{f}>", .{ text, cdp.stringAt(call, "functionName").?, pathOf(tab, cdp.stringAt(call, "url").?), std.json.fmt(cdp.at(call, "lineNumber").?, .{}), std.json.fmt(cdp.at(call, "columnNumber").?, .{}) });
    };
    return text;
}

fn pathOf(tab: Tab, url: []const u8) []const u8 {
    return if (std.mem.startsWith(u8, url, tab.fx.origin)) url[tab.fx.origin.len..] else url;
}

fn expect(tab: Tab, from: usize, rows: []const [2][]const u8) !void {
    for (rows) |row| testing.expectEqualStrings(row[1], try said(tab, from, row[0])) catch |err| {
        std.debug.print("of {s}\n", .{row[0]});
        return err;
    };
}

test "a page's requests: a script by its calls, a tag by its place in the page, a style sheet's files by the sheet, a module's by the module" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    const page: Tab = .first(&fx);
    _ = try page.ok("Network.enable", .{});
    const from = fx.rec.log.items.len;
    try page.go("/page");
    try expect(page, from, &.{
        .{ "/page", "other" },
        .{ "/style.css", "parser /page 2:37" },
        .{ "/a.js", "parser /page 6:18" },
        .{ "/from-a.js", "script <@/a.js 1:38>" },
        .{ "/defer.js", "parser /page 7:28" },
        .{ "/by-fetch", "script <asks@/page 9:27> <@/page 10:2>" },
        .{ "/written.png", "parser /page 12:33" },
        .{ "/parsed.png", "parser /page 14:21" },
        .{ "/inner", "parser /page 15:19" },
        .{ "/inner.css", "parser /inner 1:37" },
        .{ "/inner-fetch", "script <@/inner 3:0>" },
        .{ "/deep-import.css", "parser /inline-import.css 0:0" },
        .{ "/sheet-bg.png", "parser /style.css" },
        .{ "/by-xhr", "script <@/page 18:60>" },
        .{ "/by-timer", "script <later@/page 19:30>" },
        .{ "/dynamic.js", "script <@/page 20:0>" },
        .{ "/deep.js", "script /module.js" },
        .{ "/module-fetch", "script <@/module.js 1:0>" },
    });
    // Those of a style element are the page's: at a line of it, or where the page ends.
    for ([_][]const u8{ "/inline-import.css", "/inline-bg.png" }) |path| try testing.expect(std.mem.startsWith(u8, try said(page, from, path), "parser /page"));
}

test "what a client's own script asks for, what a redirect leads to, and what a worker asks for" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    const page: Tab = .first(&fx);
    try page.go("/other");
    _ = try page.ok("Network.enable", .{});
    const from = fx.rec.log.items.len;
    try page.run("fetch('/again')\n//# sourceURL=its.js");
    try expect(page, from, &.{.{ "/again", "script <@its.js 0:0>" }});
    _ = try page.ok("Target.setAutoAttach", .{ .autoAttach = true, .waitForDebuggerOnStart = false, .flatten = true });
    try page.run("window.w = new Worker('/worker.js')");
    const attached = fx.rec.at(try page.hears("Target.attachedToTarget", from, &.{}));
    const worker: Tab = .{ .fx = &fx, .target = cdp.stringAt(attached, "params.targetInfo.targetId").?, .session = cdp.stringAt(attached, "params.sessionId").? };
    _ = try worker.ok("Network.enable", .{});
    try page.run("w.postMessage(1)");
    try expect(worker, from, &.{.{ "/worker-fetch", "script <asks@/worker.js 1:2> <onmessage@/worker.js 2:18>" }});
}
