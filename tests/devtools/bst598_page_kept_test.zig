//! What a client had set in a page, and the tab's history, are there again in the tab's next page, whose process is another one (GitHub #691, #420).
//!
//! The browser holds both at every moment, for a process may end without a word: the page's process says what a command changed ahead of the command's answer, and what
//! has changed of the history as it changes. Chrome's browser holds the same (its session's state cookie and its NavigationController), Firefox's parent process too
//! (session data, SessionHistoryEntry); Safari's inspector says all of it again.

const std = @import("std");
const testing = std.testing;
const cdp = @import("cdp_client.zig");
const ends = @import("bst598_page_ends.zig");
const events = @import("page_events.zig");

const site = [_]events.Page{ .{ "/began", "", "" }, .{ "/echo", events.echo, "Content-Type: text/plain\r\n" } };

/// How the tab comes to its next page.
const Way = enum {
    /// Its process is killed, and the client loads the page again.
    killed,
    /// Its script hears nothing, and the client goes somewhere else.
    left,
};

/// The page's process ends, and the tab is at `/echo` in another.
fn next(two: *ends.Two, way: Way) !void {
    const process = try two.processOf(two.mine.target);
    switch (way) {
        .killed => {
            const from = two.mine.rec.log.items.len;
            @import("platform").killPageProcess(process);
            _ = try two.mine.untilEnded(from);
            try two.mine.comesBack("/plain");
            try two.mine.navigate("/echo");
        },
        .left => {
            try two.mine.begin("const ask = new XMLHttpRequest(); ask.open('GET', '/began', false); ask.send(); for (let i = 0; ; i++) new Array(100).fill(0)");
            if (!two.site.awaitAsked("/began")) return error.TheScriptNeverBegan;
            two.hurry();
            try two.mine.navigate("/echo");
            two.rest();
            try two.untilEndedBySystem(process, two.mine.target);
        },
    }
    try two.untilGone(process);
    try testing.expect(process != try two.processOf(two.mine.target));
}

test "what a client has set in a page is set in the tab's next page" {
    if (!ends.supported) return error.SkipZigTest;
    for (std.enums.values(Way)) |way| {
        errdefer std.debug.print("\nthe page was {t}\n", .{way});
        var two: ends.Two = .{};
        try two.startWith(&site);
        defer two.stop();
        const page = &two.mine;
        for ([_][2][]const u8{
            .{ "Runtime.enable", "{}" },
            .{ "Network.enable", "{}" },
            .{ "Page.enable", "{}" },
            .{ "Emulation.setDeviceMetricsOverride", "{\"width\":555,\"height\":444,\"deviceScaleFactor\":3,\"mobile\":false}" },
            .{ "Emulation.setTimezoneOverride", "{\"timezoneId\":\"Pacific/Auckland\"}" },
            .{ "Network.setExtraHTTPHeaders", "{\"headers\":{\"X-Mine\":\"seven\"}}" },
            .{ "Page.addScriptToEvaluateOnNewDocument", "{\"source\":\"globalThis.mine = 6 * 7\"}" },
            .{ "Runtime.addBinding", "{\"name\":\"tellMe\"}" },
        }) |command| _ = try page.call(command[0], command[1]);
        const from = page.rec.log.items.len;
        try next(&two, way);

        try testing.expectEqualStrings("555 444 3 Pacific/Auckland 42 function", try page.evaluate("[innerWidth, innerHeight, devicePixelRatio, Intl.DateTimeFormat().resolvedOptions().timeZone, mine, typeof tellMe].join(' ')"));
        try testing.expectEqualStrings("seven", try page.evaluate("/^X-Mine: (.*)$/mi.exec(document.body.textContent)[1]"));
        // It hears what it had asked to hear.
        const contexts = page.rec.countEvents("Runtime.executionContextCreated", page.session, from, &.{});
        try testing.expect(contexts >= 1);
        _ = try page.call("Runtime.evaluate", "{\"expression\":\"tellMe('here')\"}");
        _ = try page.rec.awaitEvent("Runtime.bindingCalled", page.session, from, &.{.{ .path = "params.payload", .equals = "here" }});
        const heard = page.rec.log.items.len;
        try page.navigate("/plain");
        _ = try page.rec.awaitEvent("Network.requestWillBeSent", page.session, heard, &.{});
        try two.othersGoOn(if (way == .killed) &.{page.target} else &.{});
    }
}

test "what a page did to its tab's history in its last moment is there in the tab's next page" {
    if (!ends.supported) return error.SkipZigTest;
    var two: ends.Two = .{};
    try two.startWith(&site);
    defer two.stop();
    const page = &two.mine;
    try page.navigate("/next");
    const from = page.rec.log.items.len;
    try page.begin("history.replaceState({ turn: 'first' }, '', '/next?first'); history.pushState({ turn: 'second' }, '', '/next?second'); const ask = new XMLHttpRequest(); ask.open('GET', '/began', false); ask.send(); for (;;) (() => 0)();");
    if (!two.site.awaitAsked("/began")) return error.TheScriptNeverBegan;

    // The page is in that very turn still. The browser knows.
    const history = try page.call("Page.getNavigationHistory", "{}");
    const entries = history.object.get("entries").?.array.items;
    try testing.expectEqual(3, entries.len);
    try testing.expectEqual(2, history.object.get("currentIndex").?.integer);
    for ([_][]const u8{ "/plain", "/next?first", "/next?second" }, entries) |path, entry| try testing.expect(std.mem.endsWith(u8, entry.object.get("url").?.string, path));

    @import("platform").killPageProcess(try two.processOf(page.target));
    _ = try page.untilEnded(from);
    try page.comesBack("/next?second");
    try testing.expectEqualStrings("?second 3", try page.evaluate("location.search + ' ' + history.length"));
    // The entry before it is a page of its own by now, as in Chrome (crash420_reload_after_crash_test.zig), and has its state.
    _ = try page.evaluate("setTimeout(() => history.back()), 'asked'");
    try page.arrived("/next?first");
    try testing.expectEqualStrings("first 3", try page.evaluate("history.state?.turn + ' ' + history.length"));
}

test "a tab that has gone nowhere yet is loaded again as any other" {
    if (!ends.supported) return error.SkipZigTest;
    var two: ends.Two = .{};
    try two.start();
    defer two.stop();
    var page = try two.connect();
    defer page.close();
    page.target = (try page.rec.result(try page.rec.send("Target.createTarget", "{\"url\":\"about:blank\"}", ""))).object.get("targetId").?.string;
    page.session = try page.attach();
    _ = try page.call("Page.enable", "{}");
    var from = page.rec.log.items.len;
    @import("platform").killPageProcess(try two.processOf(page.target));
    _ = try page.untilEnded(from);
    from = page.rec.log.items.len;
    _ = try page.call("Page.reload", "{}");
    _ = try page.rec.awaitEvent("Page.frameNavigated", page.session, from, &.{.{ .path = "params.frame.url", .equals = "about:blank" }});
    _ = try page.rec.awaitEvent("Page.loadEventFired", page.session, from, &.{});
}

test "a tab that was still to be made as its process went goes where its client had sent it" {
    if (!ends.supported) return error.SkipZigTest;
    var two: ends.Two = .{ .processes = 2 };
    try two.startWith(&site);
    defer two.stop();
    const process = try two.processOf(two.mine.target);
    try two.mine.begin("const ask = new XMLHttpRequest(); ask.open('GET', '/began', false); ask.send(); for (let i = 0; ; i++) new Array(100).fill(0)");
    if (!two.site.awaitAsked("/began")) return error.TheScriptNeverBegan;
    // Its place is beside that page, whose thread is to make it and stands in the script.
    var page = try two.connect();
    defer page.close();
    page.target = (try page.rec.result(try page.rec.send("Target.createTarget", "{\"url\":\"about:blank\"}", ""))).object.get("targetId").?.string;
    page.session = try page.attach();
    try testing.expectEqual(process, try two.processOf(page.target));
    const from = page.rec.log.items.len;
    const asked = try page.send("Runtime.evaluate", "{\"expression\":\"1\"}");
    const sent = try page.send("Page.navigate", try two.format("{{\"url\":\"{s}/next\"}}", .{two.origin}));
    _ = try page.rec.result(try page.rec.send("Browser.getVersion", "{}", ""));
    @import("platform").killPageProcess(process);
    try testing.expect(cdp.stringAt(try page.rec.result(sent), "frameId") != null);
    try page.arrived("/next");
    try testing.expect(process != try two.processOf(page.target));
    // What else it was asked has the answer of a page that ended.
    try testing.expectEqualStrings("Target crashed", cdp.stringAt(page.rec.at(page.rec.responseIndex(asked).?), "error.message").?);
    _ = try page.rec.awaitEvent("Inspector.targetReloadedAfterCrash", page.session, from, &.{});
}

test "a popup that its opener can reach shares its process: both end, and each is heard of" {
    if (!ends.supported) return error.SkipZigTest;
    var two: ends.Two = .{};
    try two.startWith(&site);
    defer two.stop();
    const page = &two.mine;
    const from = page.rec.log.items.len;
    _ = try page.evaluate("globalThis.popup = open('/next'); 'opened'");
    const made = page.rec.at(try page.rec.awaitEvent("Target.targetCreated", "", from, &.{ .{ .path = "params.targetInfo.type", .equals = "page" }, .{ .path = "params.targetInfo.openerId", .equals = page.target } }));
    const popup = cdp.stringAt(made, "params.targetInfo.targetId").?;
    const process = try two.processOf(page.target);
    try testing.expectEqual(process, try two.processOf(popup));
    @import("platform").killPageProcess(process);
    _ = try page.untilEnded(from);
    _ = try page.rec.awaitEvent("Target.targetCrashed", "", from, &.{.{ .path = "params.targetId", .equals = popup }});
    try two.untilGone(process);
    try page.comesBack("/plain");
}
