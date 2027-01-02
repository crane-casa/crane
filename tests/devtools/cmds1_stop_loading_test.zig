//! Page.stopLoading, the browser's Stop button for a client (GitHub #50): whatever takes the tab elsewhere ends, whoever has asked for it, and the
//! page that it shows stays, with what it was loading ended as by window.stop(). What Chrome 160 does in each case is in
//! wpt-results/lanes/cmds1/evidence/hunt/stoploading.py. Firefox and Safari have a Stop button, and no command for it.

const std = @import("std");
const testing = std.testing;
const cdp = @import("cdp_client.zig");
const events = @import("page_events.zig");
const Tab = @import("cmds1_tabs.zig").Tab;

const hears = "<script>log = []; for (const t of ['load', 'pageshow']) addEventListener(t, () => log.push(t));</script>";

fn page(comptime path: []const u8, comptime body: []const u8) events.Page {
    return .{ path, "<!doctype html><title>" ++ path ++ "</title>" ++ hears ++ body, "" };
}

const pages = [_]events.Page{
    page("/start", "<p>start"),
    page("/image", "<img src=/held onerror=\"log.push('no image')\">"),
    page("/script", "<p>x<script src=/held></script>"),
    page("/frame", "<iframe src=/image></iframe>"),
    page("/both", "<img src=/held><iframe src=/image></iframe>"),
    page("/slow", "<iframe src=/held></iframe>"),
    page("/dialog", "<script>alert('stand'); log.push('goes on')</script><img src=/held>"),
    .{ "/kept", "<!doctype html><title>/kept</title>", "Cache-Control: no-store\r\n" },
    .{ "/later", "<!doctype html><title>/later</title>", "" },
    .{ "/held", "x", "Content-Type: image/png\r\n" },
    .{ "/socket", events.socket, "" },
};

/// The page's list `log`, once `last` is in it.
fn logged(tab: Tab, last: []const u8) ![]const u8 {
    return tab.says(try tab.format("new Promise(r => {{ const l = () => log.includes('{s}') ? r(log.join()) : setTimeout(l, 1); l() }})", .{last}));
}

test "Page.stopLoading ends what takes the tab elsewhere, whoever has asked for it, and the page stays" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    try fx.enable();
    const tab: Tab = .first(&fx);
    for ([_][]const u8{ "the client", "the page", "the client's reload", "the page's reload", "the client's step back", "the page's step back", "the page's form" }) |who| {
        errdefer std.debug.print("{s}\n", .{who});
        const reloads = std.mem.endsWith(u8, who, "reload");
        const back = std.mem.endsWith(u8, who, "back");
        if (back) try tab.go("/kept");
        try tab.go(if (reloads) "/kept" else "/start");
        const shown = try tab.says("window.mark = 'kept', location.pathname");
        try fx.settle();
        const goes = if (reloads or back) "/kept" else "/later";
        fx.site.hold(goes);
        try fx.skip();
        const asked: ?i64 = if (std.mem.eql(u8, who, "the client"))
            try tab.tell("Page.navigate", .{ .url = try tab.format("{s}/later", .{fx.origin}) })
        else if (std.mem.eql(u8, who, "the client's reload"))
            try tab.tell("Page.reload", .{})
        else if (std.mem.eql(u8, who, "the client's step back")) went: {
            const history = try tab.ok("Page.getNavigationHistory", .{});
            const before: usize = @intCast(cdp.at(history, "currentIndex").?.integer - 1);
            break :went try tab.tell("Page.navigateToHistoryEntry", .{ .entryId = cdp.at(history, "entries").?.array.items[before].object.get("id").?.integer });
        } else null;
        if (std.mem.startsWith(u8, who, "the page")) try tab.run(if (reloads) "location.reload()" else if (back) "history.back()" else if (std.mem.endsWith(u8, who, "form")) "f = document.createElement('form'); f.action = '/later'; document.body.append(f); f.submit()" else "location.href = '/later'");
        try testing.expect(fx.site.awaitHeld());
        _ = try tab.ok("Page.stopLoading", .{});
        if (asked) |id| {
            const answer = fx.rec.at(try tab.answerAt(id));
            if (std.mem.eql(u8, who, "the client")) try testing.expectEqualStrings("net::ERR_ABORTED", cdp.stringAt(answer, "result.errorText") orelse "no error");
        }
        try fx.settle();
        try fx.expectHeard("frameStoppedLoading F1", .{ .methods = &.{ "frameStoppedLoading", "frameNavigated", "loadEventFired" } });
        fx.site.letGo();
        try tab.expect(try tab.format("kept {s} complete", .{shown}), "[window.mark, location.pathname, document.readyState].join(' ')");
        // And it goes on: the next address loads.
        try tab.go("/start");
    }
}

test "Page.stopLoading ends what the page and its frames load" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    try fx.enable();
    const tab: Tab = .first(&fx);
    const page_alone = "frameStoppedLoading F1";
    const frame_and_load = "frameStoppedLoading F2\nloadEventFired\nframeStoppedLoading F1";
    // As window.stop() does it (cmds1_stopped_load_test.zig).
    for ([_]struct { []const u8, []const u8 }{
        .{ "/image", page_alone },
        .{ "/script", page_alone },
        .{ "/frame", frame_and_load },
        .{ "/both", "frameStoppedLoading F2\nframeStoppedLoading F1" },
        .{ "/slow", frame_and_load },
    }) |case| {
        const path, const chrome = case;
        errdefer std.debug.print("{s}\n", .{path});
        fx.names.clearRetainingCapacity();
        fx.site.hold("/held");
        _ = try tab.tell("Page.navigate", .{ .url = try tab.format("{s}{s}", .{ fx.origin, path }) });
        try testing.expect(fx.site.awaitHeld());
        // The page has what it said of itself, and waits.
        const inner = if (std.mem.eql(u8, path, "/frame") or std.mem.eql(u8, path, "/both")) "frames[0].document.images.length === 1" else "true";
        const waiting: @import("give_up").Deadline = .default();
        while (waiting.on(path)) {
            if (std.mem.eql(u8, "true", tab.says(try tab.format("location.pathname === '{s}' && {s}", .{ path, inner })) catch "")) break;
        }
        try fx.skip();
        _ = try tab.ok("Page.stopLoading", .{});
        try fx.settle();
        try fx.expectHeard(chrome, .{ .methods = &.{ "frameStoppedLoading", "loadEventFired" } });
        try tab.expect("complete", "document.readyState");
        fx.site.letGo();
    }
}

test "Page.stopLoading ends the requests of a page that has loaded, and nothing else of it" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    const tab: Tab = .first(&fx);
    try tab.go("/start");
    fx.site.hold("/held");
    // The socket has said something and stays, and the timer comes once the page is asked for it.
    fx.site.holdHalf("/socket", false);
    try tab.expect("message", "(s = new WebSocket(origin.replace('http', 'ws') + '/socket'), new Promise(r => s.onmessage = e => r(e.type)))");
    try tab.run("log = []; s.onclose = () => log.push('socket');" ++
        "x = new XMLHttpRequest; x.open('GET', '/held'); x.onabort = () => log.push('xhr abort'); x.send();" ++
        "e = new EventSource('/held'); e.onerror = () => log.push('source ' + e.readyState);" ++
        "fetch('/held').catch(e => log.push('fetch ' + e.name))");
    try testing.expect(fx.site.awaitHeld());
    _ = try tab.ok("Page.stopLoading", .{});
    const said = try tab.says("new Promise(r => { const l = () => log.length == 3 ? r(log.sort().join()) : setTimeout(l, 1); l() })");
    try testing.expectEqualStrings("fetch TypeError,source 2,xhr abort", said);
    try tab.expect("1", "String(s.readyState)");
    fx.site.letGo();
}

test "Page.stopLoading aborts a navigation that the page has intercepted" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    const tab: Tab = .first(&fx);
    try tab.go("/frame");
    const intercepts = "(n => { n.onnavigate = e => e.intercept({handler: () => new Promise(() => {})}); n.onnavigateerror = e => log.push(e.error.name); const g = n.navigate('?there'); g.finished.catch(e => log.push('finished ' + e.name)); return g.committed.then(() => 'on its way') })";
    try tab.expect("on its way", intercepts ++ "(navigation)");
    try tab.expect("on its way", intercepts ++ "(frames[0].navigation)");
    try tab.run("log = []");
    _ = try tab.ok("Page.stopLoading", .{});
    try tab.expect("AbortError,AbortError,finished AbortError,finished AbortError", "new Promise(r => { const l = () => log.length == 4 ? r(log.sort().join()) : setTimeout(l, 1); l() })");
}

test "Page.stopLoading is answered while the page stands, and is carried out once it goes on" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    try fx.enable();
    const tab: Tab = .first(&fx);
    // In a dialog, which stays: the client has it to answer.
    fx.site.hold("/held");
    var from = fx.rec.log.items.len;
    _ = try tab.tell("Page.navigate", .{ .url = try tab.format("{s}/dialog", .{fx.origin}) });
    _ = try tab.hears("Page.javascriptDialogOpening", from, &.{});
    _ = try tab.ok("Page.stopLoading", .{});
    _ = try tab.ok("Page.handleJavaScriptDialog", .{ .accept = true });
    try testing.expectEqualStrings("goes on", try logged(tab, "goes on"));
    try fx.settle();
    try tab.expect("complete", "document.readyState");
    fx.site.letGo();
    // At a breakpoint: what the script loads ends once it goes on.
    try tab.go("/start");
    fx.site.hold("/held");
    _ = try tab.ok("Debugger.enable", .{});
    from = fx.rec.log.items.len;
    const stands = try tab.begin("fetch('/held').catch(e => log.push('fetch ' + e.name)), eval('debugger'), String(log.push('behind'))");
    _ = try tab.hears("Debugger.paused", from, &.{});
    _ = try tab.ok("Page.stopLoading", .{});
    _ = try tab.ok("Debugger.resume", .{});
    _ = try tab.end(stands);
    try testing.expectEqualStrings("load,pageshow,behind,fetch TypeError", try logged(tab, "fetch TypeError"));
    _ = try tab.ok("Debugger.disable", .{});
    // In a loop without end: nothing of the page's is ended but by the client.
    const loops = try tab.tell("Runtime.evaluate", .{ .expression = "for (;;) (() => 0)();" });
    _ = try tab.ok("Page.stopLoading", .{});
    _ = try tab.ok("Runtime.terminateExecution", .{});
    _ = try tab.answerAt(loops);
    try tab.expect("complete", "document.readyState");
    fx.site.letGo();
}

test "Page.stopLoading of a tab that has crashed is answered" {
    var fx: events.Fixture = .{};
    try fx.start(.{ .js_memory_limit = events.memory_limit }, &pages);
    defer fx.stop();
    const tab: Tab = .first(&fx);
    try tab.go("/start");
    try tab.crash();
    _ = try tab.ok("Page.stopLoading", .{});
    try tab.goOn("/later");
}
