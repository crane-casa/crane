//! A page whose script never ends is left by a navigation, whether the script had begun before the navigation or begins while its answer is
//! on the way. The first kind was stopped (GitHub #130), and the second held the tab for good: the answer came to a thread that took it no
//! more, and Page.navigate, WebDriver's Navigate To and Playwright's goto() ran out of their time. Chrome 160 goes there at once, in another
//! process. A script of the page that comes, or of one that stays, is never stopped for it.

const std = @import("std");
const testing = std.testing;
const give_up = @import("give_up");
const browser_mod = @import("browser");
const cdp = @import("cdp_client.zig");
const events = @import("page_events.zig");
const Tab = @import("cmds1_tabs.zig").Tab;

/// It says so as its script stands, which is in a task of its own, behind the start of the navigation.
fn standing(comptime again: []const u8) []const u8 {
    return "<!doctype html><title>stands</title><script>onbeforeunload = () => { set" ++ again ++ "(() => { fetch('/stands'); for (;;); }) }</script>";
}

/// Work for longer than a script may take that is in a navigation's way, a second and a quarter: two seconds and more on the fastest of
/// the machines that run this, each round waiting for the sum of the one before.
const works = "{ let sum = 0; for (let i = 0; i < 2e9; i++) sum += i; globalThis.sum = sum; }";

const pages = [_]events.Page{
    .{ "/once", standing("Timeout"), "" },
    .{ "/again", standing("Interval"), "" },
    .{ "/leaving", "<!doctype html><title>stands</title><script>onpagehide = () => { for (;;); }</script>", "" },
    .{ "/works", "<!doctype html><title>works</title><script>" ++ works ++ "document.title = 'done'</script>", "" },
    .{ "/next", "<!doctype html><title>next</title>", "" },
    .{ "/none", events.nothing, "" },
    .{ "/stands", "", "" },
};

test "a script that begins to stand while the next page is on its way does not keep the tab" {
    for (events.forms) |in_own_process| {
        for ([_][]const u8{ "/once", "/again" }) |path| {
            errdefer std.debug.print("{s}, a process for each page: {}\n", .{ path, in_own_process });
            var fx: events.Fixture = .{ .own_processes = in_own_process };
            try fx.start(.{}, &pages);
            defer fx.stop();
            const tab: Tab = .first(&fx);
            try tab.go(path);
            fx.site.hold("/next");
            const url = try tab.format("{s}/next", .{fx.origin});
            _ = try fx.rec.send("Page.navigate", try tab.format("{{\"url\":\"{s}\"}}", .{url}), tab.session);
            try testing.expect(fx.site.awaitAsked("/stands"));
            fx.site.letGo();
            const waiting: give_up.Deadline = .default();
            while (waiting.on(url)) {
                const info = try Tab.browser(&fx).ok("Target.getTargetInfo", .{ .targetId = tab.target });
                if (std.mem.eql(u8, cdp.stringAt(info, "targetInfo.url").?, url)) break;
                std.Io.sleep(testing.io, .fromMilliseconds(5), .awake) catch {};
            } else return error.StillThere;
            try tab.expect("next", "document.title");
        }
    }
}

test "a page whose last handler never ends is left" {
    for (events.forms) |in_own_process| {
        errdefer std.debug.print("a process for each page: {}\n", .{in_own_process});
        var fx: events.Fixture = .{ .own_processes = in_own_process };
        try fx.start(.{}, &pages);
        defer fx.stop();
        const tab: Tab = .first(&fx);
        try tab.go("/leaving");
        try tab.go("/next");
        try tab.expect("next", "document.title");
    }
}

test "an embedder's navigation leaves a page whose script begins to stand meanwhile" {
    const Command = struct {
        host: *browser_mod.BrowserHost,
        tab: browser_mod.Browser.TabId,
        url: []const u8,
        landed: anyerror![]u8 = error.NotRun,

        fn run(self: *@This()) void {
            self.landed = self.host.navigate(testing.allocator, self.tab, self.url, .{ .wait = .complete, .timeout_ms = give_up.hostCall(give_up.default_ms) });
        }
    };
    for ([_][]const u8{ "/once", "/again", "/leaving" }) |path| {
        errdefer std.debug.print("{s}\n", .{path});
        var fx: events.Fixture = .{ .own_processes = false };
        try fx.start(.{}, &pages);
        defer fx.stop();
        const tab: Tab = .first(&fx);
        try tab.go(path);
        fx.site.hold("/next");
        var command: Command = .{ .host = fx.host, .tab = fx.tab, .url = try tab.format("{s}/next", .{fx.origin}) };
        const thread = try std.Thread.spawn(.{}, Command.run, .{&command});
        const stood = std.mem.eql(u8, path, "/leaving") or fx.site.awaitAsked("/stands");
        fx.site.letGo();
        thread.join();
        const landed = try command.landed;
        defer testing.allocator.free(landed);
        try testing.expect(stood);
        try testing.expectEqualStrings(command.url, landed);
        try tab.expect("next", "document.title");
    }
}

test "the page that comes keeps its script, however long that runs" {
    for (events.forms) |in_own_process| {
        errdefer std.debug.print("a process for each page: {}\n", .{in_own_process});
        var fx: events.Fixture = .{ .own_processes = in_own_process };
        try fx.start(.{}, &pages);
        defer fx.stop();
        const tab: Tab = .first(&fx);
        try tab.go("/next");
        try tab.go("/works");
        try tab.expect("done", "document.title");
    }
}

test "a page that stays, for the navigation comes to nothing, keeps its scripts" {
    for (events.forms) |in_own_process| {
        errdefer std.debug.print("a process for each page: {}\n", .{in_own_process});
        var fx: events.Fixture = .{ .own_processes = in_own_process };
        try fx.start(.{}, &pages);
        defer fx.stop();
        const tab: Tab = .first(&fx);
        try tab.go("/next");
        _ = fx.rec.at(try fx.rec.awaitResponse(try fx.rec.send("Page.navigate", try tab.format("{{\"url\":\"{s}/none\"}}", .{fx.origin}), tab.session)));
        try tab.expect("next", "(() => { " ++ works ++ " return document.title; })()");
    }
}
