//! A browser context that a client makes has no page until the client opens one, as Chrome's has no window. Crane started its Browser with a first
//! page, a document with a realm and a window, and closed that page again before the client heard of the context: a fifth of the work of a
//! context for one page, done for nobody (GitHub #1868).
//!
//! - Guarded: between the last page of one context and the first of the next no other browsing context is made, nor between two pages of one,
//!   the second of which may have a Browser of its own.

const std = @import("std");
const testing = std.testing;
const cdp = @import("cdp_client.zig");
const events = @import("page_events.zig");
const Tab = @import("cmds1_tabs.zig").Tab;

const pages = [_]events.Page{.{ "/page", "<!doctype html><title>page</title>", "" }};

/// The number of the page's browsing context, which the process counts: a page's target id ends in it.
fn numberOf(page: Tab) !u64 {
    return std.fmt.parseInt(u64, page.target[page.target.len - 16 ..], 16);
}

/// How many of these numbers a page takes at the most: its own, and that of the context which its first Window makes for itself and gives up.
const for_a_page = 2;

test "a new browser context opens no page of its own" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    const browser: Tab = .browser(&fx);
    var last: ?u64 = null;
    for (0..3) |_| {
        const context = cdp.stringAt(try browser.ok("Target.createBrowserContext", .{}), "browserContextId").?;
        for (0..2) |_| {
            const page = try browser.opened("/page", context);
            try page.run("if (document.title !== 'page') throw 0");
            const number = try numberOf(page);
            if (last) |before| try testing.expectEqual(0, number - before -| for_a_page);
            last = number;
        }
    }
}
