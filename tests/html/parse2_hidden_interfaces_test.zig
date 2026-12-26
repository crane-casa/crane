//! GitHub #1605, #1617: an interface object that promises what Crane has not is off the window, so that a page that asks for it takes its other way.
//! youtube.com asks `typeof GroupEffect` before it plays the ripple of a button: with the name each press ended in an exception, for an animation of a
//! group is refused. A library that shows XML asks for XSLTProcessor before it brings a transformer of its own, and Crane's threw at every
//! transformation. The table is src/webidl/codegen/interface_object_removals.zig; what it hides keeps its source and its tests.
//!
//! None of Chrome 160, Firefox 162 and Safari 27.3 has GroupEffect or SequenceEffect. Chrome has XSLTProcessor no more; Firefox and Safari have it.

const std = @import("std");
const testing = std.testing;
const give_up = @import("give_up");
const engine = @import("engine");
const html = @import("html");
const interfaces = @import("interfaces");
const runtime = @import("runtime");
const browser_mod = @import("browser");
const helpers = @import("edges_node_holders_helpers.zig");
const hidden = @import("hidden_interface_objects.zig");
const http = @import("module1_http_server.zig");

const names = "['GroupEffect', 'SequenceEffect', 'XSLTProcessor']";

const rows = [_][2][]const u8{
    .{ names ++ ".filter((name) => name in window || Object.hasOwn(window, name) || typeof globalThis[name] !== 'undefined').join() || 'none'", "none" },
    .{ "(() => { const frame = document.body.appendChild(document.createElement('iframe')).contentWindow; return " ++ names ++ ".filter((name) => name in frame).join() || 'none'; })()", "none" },
    // The rest of the draft's tree of effects is where it was: an effect that is in no group says so.
    .{ "typeof AnimationNodeList + ' ' + ['parent', 'previousSibling', 'nextSibling', 'before', 'after', 'replace', 'remove'].filter((name) => !(name in AnimationEffect.prototype)).length", "function 0" },
    .{ "(() => { const effect = new KeyframeEffect(null, [], 100); return [effect.parent, effect.previousSibling, effect.nextSibling].map(String).join(); })()", "null,null,null" },
    // What a press of a button does on youtube.com.
    .{
        \\(() => {
        \\  const button = document.body.appendChild(document.createElement('button'));
        \\  const effects = [new KeyframeEffect(button, { opacity: [0, 1] }, 105), new KeyframeEffect(button, { transform: ['scale(0)', 'scale(1)'] }, 225)];
        \\  const one = (effect) => { const animation = new Animation(effect, document.timeline); animation.play(); return animation; };
        \\  const played = typeof GroupEffect === 'function' ? [one(new GroupEffect(effects))] : effects.map(one);
        \\  return played.map((animation) => animation.playState).join();
        \\})()
        ,
        "running,running",
    },
};

fn asked() !void {
    const browser = try browser_mod.Browser.init(testing.allocator, .{ .snapshot_path = "" });
    defer browser.deinit();
    try browser.navigateWithOptions("https://parse2-hidden.test/page", .window, .{ .skip_load = true });
    const page = browser.current_context orelse return error.NoPage;
    try page.loadHTML("<!doctype html><body></body>", .{ .base_url = "https://parse2-hidden.test/page" });
    var wrong: usize = 0;
    for (rows) |row| {
        const said = page.evaluateScriptToString(row[0], testing.allocator) catch |err| try testing.allocator.dupe(u8, @errorName(err));
        defer testing.allocator.free(said);
        if (std.mem.eql(u8, row[1], said)) continue;
        wrong += 1;
        std.debug.print("{s}\n   wanted {s}\n   got    {s}\n", .{ row[0], row[1], said });
    }
    try testing.expectEqual(0, wrong);
}

test "parse2_hidden_interfaces: GroupEffect, SequenceEffect and XSLTProcessor are off the window, and a page that asks takes its other way" {
    try helpers.onFreshThread(asked);
}

// What Crane's web test crane/hd-xsltprocessor-parameters.html held while a page could reach it.
const parameters = [_][2][]const u8{
    .{ "(() => { const value = {}; processor.setParameter(null, 'one', value); processor.setParameter(null, 'two', {}); const kept = processor.getParameter(null, 'one') === value; processor.removeParameter(null, 'one'); return [kept, processor.getParameter(null, 'one')].map(String).join(); })()", "true,undefined" },
    .{ "(() => { const second = {}; processor.setParameter(null, 'set', {}); processor.setParameter(null, 'set', second); const kept = processor.getParameter(null, 'set') === second; processor.clearParameters(); return [kept, processor.getParameter(null, 'set')].map(String).join(); })()", "true,undefined" },
    .{ "(() => { processor.setParameter(null, 'number', 5); processor.setParameter(null, 'string', 'crane'); return [processor.getParameter(null, 'number'), processor.getParameter(null, 'string')].join(); })()", "5,crane" },
};

fn processed() !void {
    const browser = try browser_mod.Browser.init(testing.allocator, .{ .snapshot_path = "" });
    defer browser.deinit();
    try browser.navigate("about:blank", .window);
    const page = browser.current_context orelse return error.NoPage;
    try hidden.give(page, interfaces.XSLTProcessor);
    try page.runScript("globalThis.processor = new XSLTProcessor()");
    for (parameters) |row| {
        const said = try page.evaluateScriptToString(row[0], testing.allocator);
        defer testing.allocator.free(said);
        errdefer std.debug.print("{s}\n", .{row[0]});
        try testing.expectEqualStrings(row[1], said);
    }
}

test "parse2_hidden_interfaces: an XSLTProcessor keeps the parameters that it was given" {
    try helpers.onFreshThread(processed);
}

const list = "<list><item>a</item><item>b</item></list>";
const documents = [_]http.Route{
    .{ .path = "/transformed.xml", .content_type = "text/xml", .body = "<?xml version='1.0'?><?xml-stylesheet type='text/xsl' href='/sheet.xsl'?>" ++ list },
    .{ .path = "/sheet.xsl", .content_type = "text/xsl", .body = "<xsl:stylesheet version='1.0' xmlns:xsl='http://www.w3.org/1999/XSL/Transform'><xsl:template match='/'><html><body>it ran</body></html></xsl:template></xsl:stylesheet>" },
    .{ .path = "/styled.xml", .content_type = "text/xml", .body = "<?xml version='1.0'?><?xml-stylesheet type='text/css' href='/sheet.css'?>" ++ list },
    .{ .path = "/sheet.css", .content_type = "text/css", .body = "item { color: rgb(1, 2, 3) }" },
};

/// A document that names a style sheet of XSLT is shown as it is written, and one that names a sheet of CSS with it: as before the name went.
fn shown() !void {
    const server = try http.Server.start(testing.allocator, &documents);
    defer server.stop();
    var proxy_buffer: [64]u8 = undefined;
    const browser = try browser_mod.Browser.init(testing.allocator, .{ .snapshot_path = "", .proxy = .{ .manual = .{ .http = try server.proxyUrl(&proxy_buffer), .no_proxy = "" } } });
    defer browser.deinit();
    const id = try browser.createTab(.{});
    const context: *html.BrowsingContext = for (browser.tabs.items) |each| {
        const own = each.browsing_context orelse continue;
        if (own.id == id) break own;
    } else return error.NoTab;
    for ([_][2][]const u8{
        .{ "/transformed.xml", "text/xml | xml-stylesheet | " ++ list ++ " | 0 | rgb(0, 0, 0)" },
        .{ "/styled.xml", "text/xml | xml-stylesheet | " ++ list ++ " | 1 | rgb(1, 2, 3)" },
    }) |row| {
        errdefer std.debug.print("{s}\n", .{row[0]});
        const url = try std.fmt.allocPrint(testing.allocator, "http://xml.test{s}", .{row[0]});
        defer testing.allocator.free(url);
        try browser.navigateTraversable(id, url);
        const waiting: give_up.Deadline = .default();
        while (waiting.on("the document")) {
            _ = try browser.runEventLoopBlocking(10);
            const state = ask(context, "document.readyState + ' ' + location.pathname") catch continue;
            defer testing.allocator.free(state);
            if (std.mem.startsWith(u8, state, "complete ") and std.mem.endsWith(u8, state, row[0])) break;
        } else return error.TimedOut;
        const said = try ask(context, "[document.contentType, document.firstChild.target, new XMLSerializer().serializeToString(document.documentElement), document.styleSheets.length, getComputedStyle(document.querySelector('item')).color].join(' | ')");
        defer testing.allocator.free(said);
        try testing.expectEqualStrings(row[1], said);
    }
}

fn ask(context: *html.BrowsingContext, source: []const u8) ![]u8 {
    const window: *runtime.Instance = @ptrCast(@alignCast(context.getActiveWindow() orelse return error.NoWindow));
    return engine.evaluateClassicScriptToString(window.ctx, .{ .utf8 = source }, "", null, testing.allocator, .{ .report = quiet });
}

fn quiet(_: ?*anyopaque, _: *const engine.ErrorInfo) void {}

test "parse2_hidden_interfaces: an XML document with a style sheet's instruction is shown as before" {
    try helpers.onFreshThread(shown);
}
