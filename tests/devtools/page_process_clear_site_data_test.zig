//! A response's Clear-Site-Data where its page has a process of its own (GitHub #691): the browser's process clears the site's storage before it says that there is an answer, and the page
//! that hears the answer finds nothing of it any more, as it does in one process.

const std = @import("std");
const testing = std.testing;
const events = @import("page_events.zig");
const Tab = @import("cmds1_tabs.zig").Tab;

const pages = [_]events.Page{
    .{ "/p", "<!doctype html><title>p</title>", "" },
    .{ "/clear", "cleared", "Clear-Site-Data: \"storage\"\r\n" },
};

test "a page's localStorage is gone when it hears the answer that clears it, what it had written in the task that asked too" {
    for (events.forms) |in_own_process| {
        errdefer std.debug.print("a process for each page: {}\n", .{in_own_process});
        var fx: events.Fixture = .{ .own_processes = in_own_process };
        try fx.start(.{}, &pages);
        defer fx.stop();
        const tab: Tab = .first(&fx);
        try tab.go("/p");
        try testing.expectEqualStrings("0 of 200", try tab.says(
            \\(async () => {
            \\  let left = 0;
            \\  for (let i = 0; i < 200; i++) {
            \\    localStorage.setItem('before', i);
            \\    const answer = fetch('/clear');
            \\    if (i % 8 === 0) { const a = []; for (let n = 0; n < 200000; n++) a.push(n); }
            \\    await answer;
            \\    if (localStorage.length !== 0) left++;
            \\    localStorage.clear();
            \\  }
            \\  return `${left} of 200`;
            \\})()
        ));
        // And what is written after it stays.
        try testing.expectEqualStrings("1", try tab.says("fetch('/clear').then(() => { localStorage.setItem('after', 1); return fetch('/p') }).then(() => localStorage.getItem('after'))"));
    }
}
