//! A style sheet that a page has at hand for its next link (GitHub #2542), and a server that has its site's caches cleared: by Clear-Site-Data, in the page's own
//! process and in the browser's.
const std = @import("std");
const testing = std.testing;
const events = @import("page_events.zig");
const Tab = @import("cmds1_tabs.zig").Tab;

const pages = [_]events.Page{
    .{ "/p", "<!doctype html><title>p</title><body>", "" },
    .{ "/kit.css", ".g { color: rgb(0, 128, 0) }", "Content-Type: text/css\r\nCache-Control: no-cache\r\n" },
    .{ "/clear", "cleared", "Clear-Site-Data: \"cache\"\r\n" },
};

test "a sheet is at hand for the next link until its server has the caches cleared" {
    for (events.forms) |in_own_process| {
        errdefer std.debug.print("a process for each page: {}\n", .{in_own_process});
        var fx: events.Fixture = .{ .own_processes = in_own_process };
        try fx.start(.{}, &pages);
        defer fx.stop();
        const tab: Tab = .first(&fx);
        try tab.go("/p");
        try testing.expectEqualStrings("false true false true", try tab.says(
            \\(async () => {
            \\  const said = [], add = () => new Promise(done => {
            \\    const root = document.body.appendChild(document.createElement('div')).attachShadow({ mode: 'open' });
            \\    const link = Object.assign(document.createElement('link'), { rel: 'stylesheet', href: '/kit.css', onload: done });
            \\    const text = Object.assign(document.createElement('p'), { className: 'g' });
            \\    root.append(link, text);
            \\    said.push(getComputedStyle(text).color == 'rgb(0, 128, 0)');
            \\  });
            \\  await add(); await add();
            \\  await fetch('/clear').then(answer => answer.text());
            \\  await add(); await add();
            \\  return said.join(' ');
            \\})()
        ));
    }
}
