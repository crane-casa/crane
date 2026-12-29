//! With a process for each page the browser's process has no event loop, which is what gives the allocator's free memory back to the system
//! in one process (src/browser/memory_release.zig). What its pages said left memory free there, and once they rest it goes (GitHub #2273).
const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const browser = @import("browser");
const give_up = @import("give_up");
const events = @import("page_events.zig");
const Tab = @import("cmds1_tabs.zig").Tab;

const pages = [_]events.Page{.{ "/page", "<!doctype html><title>page</title>", "" }};

test "with a process for each page the browser's process sees its pages come to rest, each time that one has said something" {
    if (comptime platform.capabilities.page_processes == .unsupported) return error.SkipZigTest;
    var fx: events.Fixture = .{ .own_processes = true };
    try fx.start(.{}, &pages);
    defer fx.stop();
    const tab: Tab = .first(&fx);
    try tab.go("/page");
    const thread = fx.profile.scope.existing(browser.ProfileThread).?;
    for (0..2) |_| {
        const before = thread.pages.rests.load(.monotonic);
        try testing.expectEqualStrings("1048576", try tab.says("String('x'.repeat(1 << 20).length)"));
        const waiting: give_up.Deadline = .default();
        while (thread.pages.rests.load(.monotonic) == before) try waiting.check("the rest of the pages");
    }
}

test "a client's own threads count too: what they let go of last is looked at, though no page says anything by then" {
    if (comptime platform.capabilities.page_processes == .unsupported) return error.SkipZigTest;
    var fx: events.Fixture = .{ .own_processes = true };
    try fx.start(.{}, &pages);
    defer fx.stop();
    const tab: Tab = .first(&fx);
    try tab.go("/page");
    const thread = fx.profile.scope.existing(browser.ProfileThread).?;
    // The browser answers this one itself. (The first rest may be the page's own.)
    for (0..4) |_| {
        const before = thread.pages.rests.load(.monotonic);
        _ = try Tab.browser(&fx).ok("Browser.getVersion", .{});
        const waiting: give_up.Deadline = .default();
        while (thread.pages.rests.load(.monotonic) == before) try waiting.check("the rest behind an answer");
    }
}
