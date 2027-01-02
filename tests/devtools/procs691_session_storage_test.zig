//! A tab's session storage is the tab's, and not its page's process's (GitHub #2558): a page that is loaded again after its process has ended, or its Browser at the
//! memory limit, reads all that the one before it has written, and so do its frames and the tabs that it has opened.
//!
//! Chrome 160 and Firefox 162 keep it when the system ends the page's process (January 1, 2027, on a Mac). Safari 27.3 was not asked: its driver ends with the page.

const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const cdp = @import("cdp_client.zig");
const events = @import("page_events.zig");
const Tab = @import("cmds1_tabs.zig").Tab;
const ends = @import("bst598_page_ends.zig");

const pages = [_]events.Page{
    .{ "/page", "<!doctype html><title>page</title><script>addEventListener('pagehide', () => { if (sessionStorage.notes) sessionStorage.notes += ' ' + location.search })</script>", "" },
    // It writes as it loads, and tells who has it in a frame.
    .{ "/stores", "<!doctype html><title>stores</title><script>sessionStorage.own = (sessionStorage.own ?? '') + location.search; parent.postMessage(JSON.stringify({ ...sessionStorage }), '*')</script>", "" },
    .{ "/framed", "<!doctype html><title>framed</title><script>addEventListener('message', e => framed = e.data)</script><iframe></iframe>", "" },
    .{ "/written", "", "" },
};

/// How the page ends. In one process every page of its Browser ends with it.
const End = enum {
    /// The system ends its process, in the middle of the script that has just written.
    killed,
    /// As at its memory limit.
    asked_to,
};

const Case = struct { own_processes: bool, end: End };
const cases: []const Case = if (platform.capabilities.page_processes == .unsupported) &.{.{ .own_processes = false, .end = .asked_to }} else &.{ .{ .own_processes = false, .end = .asked_to }, .{ .own_processes = true, .end = .asked_to }, .{ .own_processes = true, .end = .killed } };

const Run = struct {
    fx: events.Fixture,
    case: Case,

    fn start(self: *Run, case: Case) !Tab {
        self.* = .{ .fx = .{ .own_processes = case.own_processes }, .case = case };
        try self.fx.start(.{}, &pages);
        errdefer self.fx.stop();
        return self.another("/page");
    }

    fn another(self: *Run, path: []const u8) !Tab {
        const tab = try Tab.first(&self.fx).opened(path, null);
        _ = try tab.ok("Inspector.enable", .{});
        return tab;
    }

    /// `script` runs in `tab`'s page, which ends behind it.
    fn writes(self: *Run, tab: Tab, script: []const u8) !void {
        const from = self.fx.rec.log.items.len;
        switch (self.case.end) {
            .killed => if (comptime platform.capabilities.page_processes != .unsupported) {
                testing.allocator.free(try self.fx.site.takeAsked(testing.allocator));
                _ = try tab.tell("Runtime.evaluate", .{ .expression = try tab.format("{s}; {{ const ask = new XMLHttpRequest(); ask.open('GET', '/written', false); ask.send(); for (;;) (() => 0)(); }}", .{script}) });
                if (!self.fx.site.awaitAsked("/written")) return error.NeverWritten;
                platform.killPageProcess(try self.fx.processOf(tab.target));
            },
            .asked_to => {
                try tab.run(script);
                _ = try tab.tell("Page.crash", .{});
            },
        }
        _ = try tab.hears("Inspector.targetCrashed", from, &.{});
    }

    fn reload(self: *Run, tab: Tab) !void {
        const from = self.fx.rec.log.items.len;
        _ = try tab.tell("Page.reload", .{});
        _ = try tab.hears("Page.loadEventFired", from, &.{});
    }

    /// `tab` goes so many entries of its history on, as its client has it.
    fn goBy(self: *Run, tab: Tab, step: i64) !void {
        const history = try tab.ok("Page.getNavigationHistory", .{});
        const index = cdp.at(history, "currentIndex").?.integer + step;
        const from = self.fx.rec.log.items.len;
        _ = try tab.ok("Page.navigateToHistoryEntry", .{ .entryId = cdp.at(cdp.at(history, "entries").?.array.items[@intCast(index)], "id").?.integer });
        _ = try tab.hears("Page.frameNavigated", from, &.{});
    }
};

/// All that the page has, whatever its order.
const all = "JSON.stringify(Object.entries({ ...sessionStorage }).sort())";

const much = "for (let i = 0; i < 50; i++) sessionStorage['k' + i] = i; sessionStorage.removeItem('k7'); sessionStorage.k3 = 'again'; sessionStorage.setItem('', 'no name'); sessionStorage['\\u00e9'] = '\\ud800'; sessionStorage.long = 'x'.repeat(100000)";

test "a page that is loaded again after the one before it has ended has the tab's session storage, up to the last write" {
    for (cases) |case| {
        errdefer std.debug.print("{}\n", .{case});
        var run: Run = undefined;
        const tab = try run.start(case);
        defer run.fx.stop();
        // What it comes to, in a tab that stays.
        const twin = try run.another("/page");
        try twin.run(much);
        const expected = try twin.says(all);
        try run.writes(tab, much);
        try run.reload(tab);
        try tab.expect(expected, all);

        // Its next page has it from there on: one that writes before it has read, and ends too.
        try run.writes(tab, "sessionStorage.setItem('k3', 'once more'); sessionStorage.removeItem('long')");
        try run.reload(tab);
        try tab.expect("once more null 51", "`${sessionStorage.k3} ${sessionStorage.getItem('long')} ${sessionStorage.length}`");
        try run.writes(tab, "sessionStorage.clear(); sessionStorage.last = 1");
        try tab.goOn("/page?by-its-address");
        try tab.expect("[[\"last\",\"1\"]]", all);
    }
}

test "a frame of another site has its own session storage again, apart from the one that its site has in a tab of its own" {
    for (cases) |case| {
        errdefer std.debug.print("{}\n", .{case});
        var run: Run = undefined;
        const tab = try run.start(case);
        defer run.fx.stop();
        const elsewhere = try tab.format("http://localhost:{d}/stores", .{run.fx.site.listener.port()});
        const shows = try tab.format("new Promise(done => {{ addEventListener('message', e => done(e.data), {{ once: true }}); document.querySelector('iframe').src = '{s}?framed' }})", .{elsewhere});
        try tab.goOn(elsewhere);
        try tab.goOn("/framed");
        try tab.run("sessionStorage.own = 'the page\\'s'");
        try tab.expect("{\"own\":\"?framed\"}", shows);
        try run.writes(tab, "0");
        try run.reload(tab);
        try tab.expect("{\"own\":\"?framed?framed\"}", shows);
        try tab.expect("the page's", "sessionStorage.own");
        try tab.goOn(elsewhere);
        try tab.expect("", "sessionStorage.own");
    }
}

test "a tab that a page has opened has a copy of its session storage, and each has its own when both pages have ended" {
    for (cases) |case| {
        errdefer std.debug.print("{}\n", .{case});
        var run: Run = undefined;
        const tab = try run.start(case);
        defer run.fx.stop();
        try tab.expect("true", "(sessionStorage.both = 'the opener\\'s', sessionStorage.kept = 1, !!window.open('/page?opened'))");
        const opened = try tab.popup("/page?opened");
        for ([_][]const u8{ "Page.enable", "Inspector.enable" }) |method| _ = try opened.ok(method, .{});
        try opened.expect("the opener's", "new Promise(done => { const look = () => document.readyState === 'complete' ? done(sessionStorage.both) : setTimeout(look, 5); look() })");
        try opened.run("sessionStorage.both = 'the other\\'s'; sessionStorage.removeItem('kept')");
        const from = run.fx.rec.log.items.len;
        try run.writes(tab, "sessionStorage.more = 1");
        _ = try opened.hears("Inspector.targetCrashed", from, &.{});
        try run.reload(tab);
        try run.reload(opened);
        try tab.expect("[[\"both\",\"the opener's\"],[\"kept\",\"1\"],[\"more\",\"1\"]]", all);
        try opened.expect("[[\"both\",\"the other's\"]]", all);
    }
}

test "what a page writes as it is left for another one of its site, and what both have, is there for the page that comes back" {
    for (cases) |case| {
        errdefer std.debug.print("{}\n", .{case});
        var run: Run = undefined;
        const tab = try run.start(case);
        defer run.fx.stop();
        try tab.run("sessionStorage.notes = 'first'; window.was_here = true");
        try tab.goOn("/page?second");
        // (Back, and the page of before is shown as it was; and forward.)
        for ([_]i64{ -1, 1 }) |step| try run.goBy(tab, step);
        try tab.expect("first  ?second ", "sessionStorage.notes");
        try run.writes(tab, "sessionStorage.notes += ' end'");
        try run.reload(tab);
        try tab.expect("first  ?second  end", "sessionStorage.notes");
        try run.goBy(tab, -1);
        try tab.expect("first  ?second  end ?second", "sessionStorage.notes");
    }
}

test "what a client has written and cleared in a tab's session storage is as it left it" {
    for (cases) |case| {
        errdefer std.debug.print("{}\n", .{case});
        var run: Run = undefined;
        const tab = try run.start(case);
        defer run.fx.stop();
        const area = .{ .securityOrigin = run.fx.origin, .isLocalStorage = false };
        _ = try tab.ok("DOMStorage.enable", .{});
        try tab.run("sessionStorage.a = 1; sessionStorage.b = 2");
        _ = try tab.ok("DOMStorage.setDOMStorageItem", .{ .storageId = area, .key = "c", .value = "the client's" });
        _ = try tab.ok("DOMStorage.removeDOMStorageItem", .{ .storageId = area, .key = "a" });
        try run.writes(tab, "0");
        try run.reload(tab);
        try tab.expect("[[\"b\",\"2\"],[\"c\",\"the client's\"]]", all);
        _ = try tab.ok("Storage.clearDataForOrigin", .{ .origin = run.fx.origin, .storageTypes = "all" });
        try run.writes(tab, "0");
        try run.reload(tab);
        try tab.expect("[]", all);
    }
}

test "a page that writes more than the stream to the browser holds waits for nobody who waits for it, and has no more than its site may" {
    if (platform.capabilities.page_processes == .unsupported) return error.SkipZigTest;
    var run: Run = undefined;
    const tab = try run.start(.{ .own_processes = true, .end = .killed });
    defer run.fx.stop();
    // 200 texts of a megabyte, each in the place of the one before: the browser takes them as they come. The fifth name has no room any more.
    try tab.expect("QuotaExceededError 4", "(() => { const text = 'x'.repeat(1 << 20); for (let i = 0; i < 200; i++) sessionStorage.one = i + text; try { for (const more of 'abcde') sessionStorage[more] = text } catch (e) { return `${e.name} ${sessionStorage.length}` } })()");
    // One that writes without an end is closed by its client, who hears of it.
    const from = run.fx.rec.log.items.len;
    _ = try tab.tell("Runtime.evaluate", .{ .expression = "for (let i = 0; ; i++) sessionStorage.one = i + 'x'.repeat(1 << 20)" });
    _ = try Tab.browser(&run.fx).ok("Target.closeTarget", .{ .targetId = tab.target });
    _ = try Tab.browser(&run.fx).hears("Target.detachedFromTarget", from, &.{.{ .path = "params.sessionId", .equals = tab.session }});
}

test "a tab has its session storage though the process that was to make it again went before it had begun" {
    if (!ends.supported) return error.SkipZigTest;
    var two: ends.Two = .{ .are_copies = false };
    try two.start();
    defer two.stop();
    _ = try two.mine.evaluate("String(sessionStorage.kept = 'yes')");
    // The program that a page's process is fails the first time that it is asked for, and is this one from then on.
    var folder = testing.tmpDir(.{});
    defer folder.cleanup();
    const own = try std.process.executablePathAlloc(testing.io, testing.allocator);
    defer testing.allocator.free(own);
    try folder.dir.writeFile(testing.io, .{ .sub_path = "page", .data = try two.format("#!/bin/sh\nmkdir \"$0.failed\" 2> /dev/null && exit 1\nexec '{s}' \"$@\"\n", .{own}), .flags = .{ .permissions = .executable_file } });
    const path = try folder.dir.realPathFileAlloc(testing.io, "page", testing.allocator);
    defer testing.allocator.free(path);
    two.server.options.page_processes.?.path = path;
    const from = two.mine.rec.log.items.len;
    platform.killPageProcess(try two.processOf(two.mine.target));
    _ = try two.mine.untilEnded(from);
    try two.mine.comesBack("/plain");
    try testing.expectEqualStrings("yes", try two.mine.evaluate("String(sessionStorage.kept)"));
    try folder.dir.access(testing.io, "page.failed", .{});
}
