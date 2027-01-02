//! A tab whose user has it stay, when Page.close asks for it, obeys its client as it did before (GitHub #1549): Runtime.terminateExecution, a navigation
//! and Target.closeTarget each get past a script that it runs. And Page.close closes a tab whatever its page does as it is asked.
//!
//! Chrome 160 (wpt-results/lanes/bst598/evidence/hunt/stays.py): the same for Runtime.terminateExecution and Target.closeTarget. A navigation waits there
//! for the script, and Page.close for the page's answer, eight seconds and longer. Firefox and Safari do not speak this protocol.

const std = @import("std");
const testing = std.testing;
const cdp = @import("cdp_client.zig");
const events = @import("page_events.zig");
const page_ways = @import("page_ways.zig");
const PagesIn = page_ways.Way;
const all_ways = page_ways.ways;
const Tab = @import("cmds1_tabs.zig").Tab;

const pages = [_]events.Page{
    .{ "/page", "<!doctype html><title>page</title>", "" },
    .{ "/other", "<!doctype html><title>other</title>", "" },
};

/// What the client does about the script that the tab runs.
const Does = enum { terminates, navigates, closes_target, closes };

test "a tab whose user has it stay obeys its client as before" {
    for (all_ways) |pages_in| {
        errdefer std.debug.print("the pages have {t}\n", .{pages_in});
        var fx: events.Fixture = .{ .own_processes = pages_in == .processes };
        try fx.start(.{}, &pages);
        defer fx.stop();
        const browser: Tab = .browser(&fx);
        _ = try browser.ok("Target.setDiscoverTargets", .{ .discover = true });
        for (std.enums.values(Does)) |does| {
            errdefer std.debug.print("the client {t}\n", .{does});
            const page = try Tab.first(&fx).opened("/page", null);
            _ = try page.ok("Runtime.enable", .{});
            try stays(page);
            try obeys(browser, page, does);
        }
    }
}

/// Page.close, to which the user of `page` says no.
fn stays(page: Tab) !void {
    const from = page.fx.rec.log.items.len;
    _ = try page.ok("Runtime.evaluate", .{ .expression = "onbeforeunload = event => event.preventDefault()", .userGesture = true });
    _ = try page.ok("Page.close", .{});
    _ = try page.hears("Page.javascriptDialogOpening", from, &.{.{ .path = "params.type", .equals = "beforeunload" }});
    _ = try page.ok("Page.handleJavaScriptDialog", .{ .accept = false });
    try page.expect("page", "document.title");
}

fn obeys(browser: Tab, page: Tab, does: Does) !void {
    const from = page.fx.rec.log.items.len;
    const loop = "console.log('runs'); for (;;) (() => 0)();";
    // (Asked to close, the page runs that in the handler of the question.)
    const script = if (does == .closes) "onbeforeunload = () => { " ++ loop ++ " }" else "onbeforeunload = null; " ++ loop;
    const evaluated = try page.tell("Runtime.evaluate", .{ .expression = script });
    if (does == .closes) _ = try page.ok("Page.close", .{});
    _ = try page.hears("Runtime.consoleAPICalled", from, &.{});
    switch (does) {
        .terminates => {
            _ = try page.ok("Runtime.terminateExecution", .{});
            const answer = page.fx.rec.at(try page.answerAt(evaluated));
            try testing.expectEqualStrings("Execution was terminated", cdp.stringAt(answer, "error.message") orelse return error.NotTerminated);
            return page.expect("page", "document.title");
        },
        .navigates => {
            page_ways.setLimits(page.fx.server, .{ .busy_ms = 100 });
            defer page_ways.setLimits(page.fx.server, .{});
            try page.goOn("/other");
            return page.expect("other", "document.title");
        },
        .closes_target => _ = try browser.ok("Target.closeTarget", .{ .targetId = page.target }),
        .closes => {},
    }
    // (Its user is asked no more: it has no time but for that loop.)
    page_ways.timeIsOver(page.fx.server);
    defer page_ways.hasTime(page.fx.server);
    _ = try browser.hears("Target.targetDestroyed", from, &.{.{ .path = "params.targetId", .equals = page.target }});
}
