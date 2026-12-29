//! A page whose script never ends is left by a navigation, whether the script had begun before the navigation or begins while its answer is
//! on the way. The first kind was stopped (GitHub #130), and the second held the tab for good: the answer came to a thread that took it no
//! more, and Page.navigate, WebDriver's Navigate To and Playwright's goto() ran out of their time. Chrome 160 goes there at once, in another
//! process.

const std = @import("std");
const testing = std.testing;
const give_up = @import("give_up");
const cdp = @import("cdp_client.zig");
const events = @import("page_events.zig");
const Tab = @import("cmds1_tabs.zig").Tab;

/// It says so as its script stands, which is in a task of its own, behind the start of the navigation.
fn standing(comptime again: []const u8) []const u8 {
    return "<!doctype html><title>stands</title><script>onbeforeunload = () => { set" ++ again ++ "(() => { fetch('/stands'); for (;;); }) }</script>";
}

const pages = [_]events.Page{
    .{ "/once", standing("Timeout"), "" },
    .{ "/again", standing("Interval"), "" },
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

test "a page that stays, for the navigation comes to nothing, keeps its scripts" {
    for (events.forms) |in_own_process| {
        errdefer std.debug.print("a process for each page: {}\n", .{in_own_process});
        var fx: events.Fixture = .{ .own_processes = in_own_process };
        try fx.start(.{}, &pages);
        defer fx.stop();
        const tab: Tab = .first(&fx);
        try tab.go("/next");
        _ = fx.rec.at(try fx.rec.awaitResponse(try fx.rec.send("Page.navigate", try tab.format("{{\"url\":\"{s}/none\"}}", .{fx.origin}), tab.session)));
        // Longer than a script may take that is in a navigation's way.
        try tab.expect("true next", "(() => { const end = performance.now() + 1500; while (performance.now() < end); return `${performance.now() >= end} ${document.title}` })()");
    }
}
