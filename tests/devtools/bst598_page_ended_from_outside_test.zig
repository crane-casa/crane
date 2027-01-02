//! A page that does not answer any more is ended from outside, whatever its script does (GitHub #691, #1613, #130).
//!
//! A client that sends the tab somewhere else gets the page that it asked for, with the tab's history, in a process of its own, and hears of no crash. The page
//! has its time before that, and some behind it where nobody sees it (GitHub #2559; procs691_left_busy_test.zig). Then, and where it is closed, its script is asked
//! to stop, and where that does not help the system ends its process; the browser waits for neither.
//!
//! What the others do with a page in an endless loop (December 27, 2026; none answered in 45 s): Chrome 160.0.8195.19 answers `Page.navigate` to the
//! same site and `Page.reload` at once, and the page never comes; to another site it comes in a new process. Firefox 162.0.2 (WebDriver BiDi) never
//! answers, and Safari 27.3 neither, whose driver then answers for no other page. A tab that is closed goes at once in all three, its process 23 s
//! later in Chrome, 4 s in Safari. `Runtime.terminateExecution` stops the first of the loops below in Chrome, and is never answered for the second.

const std = @import("std");
const testing = std.testing;
const cdp = @import("cdp_client.zig");
const ends = @import("bst598_page_ends.zig");
const page_ways = @import("page_ways.zig");

/// Why the page does not answer.
const Hang = enum {
    /// A script that never returns.
    loop,
    /// One whose check for interrupts V8 takes out (GitHub #1613): asked to stop, it does not.
    deaf_loop,
    /// The process stands still.
    stands_still,

    fn script(self: Hang) []const u8 {
        // The site has been asked when the loop begins.
        const began = "const ask = new XMLHttpRequest(); ask.open('GET', '/began', false); ask.send(); ";
        return switch (self) {
            .loop => began ++ "for (;;) (() => 0)();",
            .deaf_loop => began ++ "for (let i = 0; ; i++) new Array(100).fill(0)",
            .stands_still => began,
        };
    }
};

/// Two pages, the first of which hangs. The number of its process.
fn hanging(two: *ends.Two, hang: Hang) !i64 {
    try two.startWith(&.{.{ "/began", "", "" }});
    errdefer two.stop();
    try two.mine.navigate("/next");
    const process = try two.processOf(two.mine.target);
    try two.mine.begin(hang.script());
    if (!two.site.awaitAsked("/began")) return error.TheScriptNeverBegan;
    if (hang == .stands_still) try std.posix.kill(@intCast(process), .STOP);
    try two.othersGoOn(&.{});
    return process;
}

/// Until the page's process has gone: one that stops when it is asked to goes by itself.
fn goes(two: *ends.Two, hang: Hang, process: i64, target: []const u8) !void {
    return if (hang == .loop) two.untilGone(process) else two.untilEndedBySystem(process, target);
}

/// Nobody was told that the page has crashed.
fn expectNoCrash(two: *ends.Two, from: usize) !void {
    try testing.expectEqual(0, two.mine.rec.countEvents("Inspector.targetCrashed", two.mine.session, from, &.{}));
    try testing.expectEqual(0, two.mine.rec.countEvents("Target.targetCrashed", "", from, &.{}));
    try two.othersGoOn(&.{});
}

/// The addresses in the tab's history, without the site, and the current one.
fn expectHistory(two: *ends.Two, current: i64, comptime paths: []const []const u8) !void {
    const history = try two.mine.call("Page.getNavigationHistory", "{}");
    const entries = history.object.get("entries").?.array.items;
    try testing.expectEqual(paths.len, entries.len);
    for (paths, entries) |path, entry| try testing.expect(std.mem.endsWith(u8, entry.object.get("url").?.string, path));
    try testing.expectEqual(current, history.object.get("currentIndex").?.integer);
}

test "a page that does not answer goes where its client sends the tab" {
    if (!ends.supported) return error.SkipZigTest;
    for (std.enums.values(Hang)) |hang| {
        errdefer std.debug.print("\nthe page: {t}\n", .{hang});
        var two: ends.Two = .{};
        const process = try hanging(&two, hang);
        defer two.stop();
        const from = two.mine.rec.log.items.len;
        two.hurry();
        _ = try two.mine.call("Page.navigate", try two.format("{{\"url\":\"{s}/plain?again\"}}", .{two.origin}));
        try two.mine.arrived("/plain?again");
        two.rest();
        try expectHistory(&two, 2, &.{ "/plain", "/next", "/plain?again" });
        try expectNoCrash(&two, from);
        try goes(&two, hang, process, two.mine.target);
    }
}

test "a page that does not answer is loaded again" {
    if (!ends.supported) return error.SkipZigTest;
    for (std.enums.values(Hang)) |hang| {
        errdefer std.debug.print("\nthe page: {t}\n", .{hang});
        var two: ends.Two = .{};
        const process = try hanging(&two, hang);
        defer two.stop();
        const from = two.mine.rec.log.items.len;
        two.hurry();
        _ = try two.mine.call("Page.reload", "{}");
        _ = try two.mine.rec.awaitEvent("Target.targetInfoChanged", "", from, &.{.{ .path = "params.targetInfo.targetId", .equals = two.mine.target }});
        try two.mine.arrived("/next");
        two.rest();
        try expectHistory(&two, 1, &.{ "/plain", "/next" });
        try expectNoCrash(&two, from);
        try goes(&two, hang, process, two.mine.target);
    }
}

test "a page that does not answer goes back in its tab's history" {
    if (!ends.supported) return error.SkipZigTest;
    for (std.enums.values(Hang)) |hang| {
        errdefer std.debug.print("\nthe page: {t}\n", .{hang});
        var two: ends.Two = .{};
        const process = try hanging(&two, hang);
        defer two.stop();
        const from = two.mine.rec.log.items.len;
        // The browser knows the history of a page that does not answer.
        const history = try two.mine.call("Page.getNavigationHistory", "{}");
        const first = history.object.get("entries").?.array.items[0].object.get("id").?.integer;
        two.hurry();
        _ = try two.mine.call("Page.navigateToHistoryEntry", try two.format("{{\"entryId\":{d}}}", .{first}));
        _ = try two.mine.rec.awaitEvent("Target.targetInfoChanged", "", from, &.{.{ .path = "params.targetInfo.targetId", .equals = two.mine.target }});
        try two.mine.arrived("/plain");
        two.rest();
        try expectHistory(&two, 0, &.{ "/plain", "/next" });
        try expectNoCrash(&two, from);
        try goes(&two, hang, process, two.mine.target);
    }
}

test "the tab of a page that does not answer closes, and its process goes" {
    if (!ends.supported) return error.SkipZigTest;
    for (std.enums.values(Hang)) |hang| for ([_][]const u8{ "Target.closeTarget", "Page.close" }) |method| {
        errdefer std.debug.print("\nthe page: {t}, by {s}\n", .{ hang, method });
        var two: ends.Two = .{};
        const process = try hanging(&two, hang);
        defer two.stop();
        const from = two.mine.rec.log.items.len;
        const closed = if (method[0] == 'P') try two.mine.send(method, "{}") else try two.mine.rec.send(method, try two.format("{{\"targetId\":\"{s}\"}}", .{two.mine.target}), "");
        _ = try two.mine.rec.result(closed);
        try goes(&two, hang, process, two.mine.target);
        _ = try two.mine.rec.awaitEvent("Target.targetDestroyed", "", from, &.{.{ .path = "params.targetId", .equals = two.mine.target }});
        try expectNoCrash(&two, from);
    };
}

test "a browser context goes with a page in it that does not answer" {
    if (!ends.supported) return error.SkipZigTest;
    for (std.enums.values(Hang)) |hang| {
        errdefer std.debug.print("\nthe page: {t}\n", .{hang});
        var two: ends.Two = .{};
        try two.startWith(&.{.{ "/began", "", "" }});
        defer two.stop();
        var page = try two.connect();
        defer page.close();
        const context = (try page.rec.result(try page.rec.send("Target.createBrowserContext", "{}", ""))).object.get("browserContextId").?.string;
        page.target = (try page.rec.result(try page.rec.send("Target.createTarget", try two.format("{{\"url\":\"about:blank\",\"browserContextId\":\"{s}\"}}", .{context}), ""))).object.get("targetId").?.string;
        page.session = try page.attach();
        try page.navigate("/plain");
        const process = try two.processOf(page.target);
        try page.begin(hang.script());
        if (!two.site.awaitAsked("/began")) return error.TheScriptNeverBegan;
        if (hang == .stands_still) try std.posix.kill(@intCast(process), .STOP);
        const from = page.rec.log.items.len;
        const disposed = try page.rec.send("Target.disposeBrowserContext", try two.format("{{\"browserContextId\":\"{s}\"}}", .{context}), "");
        try goes(&two, hang, process, page.target);
        _ = try page.rec.result(disposed);
        _ = try page.rec.awaitEvent("Target.targetDestroyed", "", from, &.{.{ .path = "params.targetId", .equals = page.target }});
        try expectNoCrash(&two, from);
    }
}

test "a script is stopped, and its page stays as it was" {
    if (!ends.supported) return error.SkipZigTest;
    var two: ends.Two = .{};
    const process = try hanging(&two, .loop);
    defer two.stop();
    const from = two.mine.rec.log.items.len;
    _ = try two.mine.call("Runtime.terminateExecution", "{}");
    try testing.expectEqualStrings("/next", try two.mine.evaluate("location.pathname"));
    try testing.expectEqual(process, try two.processOf(two.mine.target));
    try expectNoCrash(&two, from);
}

test "a page that does not answer, and whose client has left, is ended by itself: the program is not asked to end" {
    if (!ends.supported) return error.SkipZigTest;
    // (The input of `crane --mcp` has ended: mcp/server.zig `Stdio.afterInput`.)
    for (std.enums.values(Hang)) |hang| {
        errdefer std.debug.print("\nthe page: {t}\n", .{hang});
        var two: ends.Two = .{};
        const process = try hanging(&two, hang);
        defer two.stop();
        const from = two.mine.rec.log.items.len;
        two.server.stopHungScripts();
        if (hang == .loop) {
            try page_ways.scriptIsOver(two.server, two.mine.target);
            try testing.expectEqualStrings("/next", try two.mine.evaluate("location.pathname"));
        } else {
            try two.untilEndedBySystem(process, two.mine.target);
            _ = try two.mine.untilEnded(from);
        }
        two.server.stopHungScripts();
        page_ways.nobodyHangs(two.server);
        try two.othersGoOn(if (hang == .loop) &.{} else &.{two.mine.target});
        try testing.expectEqual(0, two.server.closed.load(.acquire));
        if (hang != .loop) try two.mine.comesBack("/next");
    }
}

test "a page that stands still is crashed by its client all the same" {
    if (!ends.supported) return error.SkipZigTest;
    var two: ends.Two = .{};
    const process = try hanging(&two, .stands_still);
    defer two.stop();
    const from = two.mine.rec.log.items.len;
    _ = try two.mine.send("Page.crash", "{}");
    const told = two.mine.rec.at(try two.mine.untilEnded(from));
    try testing.expectEqualStrings("crashed", cdp.stringAt(told, "params.status").?);
    try two.untilGone(process);
    try two.othersGoOn(&.{two.mine.target});
    try two.mine.comesBack("/next");
}

test "the browser ends beside a page that does not answer, and leaves no process behind" {
    if (!ends.supported) return error.SkipZigTest;
    // One of each at once: the browser has one time for all of them to leave in.
    var two: ends.Two = .{};
    var processes: [3]i64 = undefined;
    processes[0] = try hanging(&two, .loop);
    {
        errdefer two.stop();
        for ([_]Hang{ .deaf_loop, .stands_still }, processes[1..]) |hang, *process| {
            errdefer std.debug.print("\nthe page: {t}\n", .{hang});
            var page = try two.connect();
            defer page.close();
            try page.open("/next");
            testing.allocator.free(try two.site.takeAsked(testing.allocator));
            process.* = try two.processOf(page.target);
            try page.begin(hang.script());
            if (!two.site.awaitAsked("/began")) return error.TheScriptNeverBegan;
            if (hang == .stands_still) try std.posix.kill(@intCast(process.*), .STOP);
        }
    }
    const other = try two.processOf(two.other.target);
    page_ways.leaveSoon(two.server);
    two.stop();
    for (processes) |process| try testing.expect(!ends.Two.lives(process));
    try testing.expect(!ends.Two.lives(other));
}
