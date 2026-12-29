//! A page's dialog whose last listener goes is answered as one that nobody hears of (GitHub #1845): the client that heard of it closes its
//! connection, detaches or switches its Page domain off, and the page goes on. It stood still for good, and so did every tab that shares its
//! thread. While another client hears of the dialog too, that one has it to answer.
//!
//! Chrome 160 stands still in each of these, in headless mode. Firefox and Safari have not these commands.

const std = @import("std");
const testing = std.testing;
const cdp = @import("cdp_client.zig");
const events = @import("page_events.zig");
const PagesIn = @import("page_ways.zig").Way;
const all_ways = @import("page_ways.zig").ways;
const tabs = @import("cmds1_tabs.zig");
const Tab = tabs.Tab;

const pages = [_]events.Page{.{ "/page", "<!doctype html><title>page</title>", "" }};

const Way = enum { closes_its_connection, detaches, disables_the_domain };

/// `client`, which has heard of the dialog, hears nothing more of its page.
fn goes(client: *tabs.Client, way: Way, open: *bool) !void {
    switch (way) {
        .closes_its_connection => {
            open.* = false;
            client.socket.close();
        },
        .detaches => try client.detach(),
        // (The answer comes when the page has gone on.)
        .disables_the_domain => try client.tell("Page.disable", "{}"),
    }
}

/// The page asks `question`, and what it was answered is in its title.
fn asks(page: Tab, question: []const u8) !void {
    try page.run(try page.format("document.title = 'asks', setTimeout(() => document.title = String({s}))", .{question}));
}

test "a dialog whose last listener goes is answered as one that nobody hears of" {
    for (all_ways) |pages_in| {
        errdefer std.debug.print("the pages have {t}\n", .{pages_in});
        try lastGoes(pages_in);
    }
}

fn lastGoes(pages_in: PagesIn) !void {
    for (std.enums.values(Way)) |way| {
        errdefer std.debug.print("{t}\n", .{way});
        var fx: events.Fixture = .{ .own_processes = pages_in == .processes };
        try fx.start(.{}, &pages);
        defer fx.stop();
        // It hears nothing of the page's dialogs.
        const page: Tab = .first(&fx);
        for ([_][2][]const u8{ .{ "confirm('?')", "false" }, .{ "prompt('?', 'yes')", "null" }, .{ "alert('?')", "undefined" } }) |question| {
            var client: tabs.Client = try .start(&fx, fx.target);
            var open = true;
            defer if (open) client.socket.close();
            _ = try client.get("Page.enable", "{}", "result");
            try asks(page, question[0]);
            (try client.socket.waitEventOn("Page.javascriptDialogOpening", client.session)).deinit();
            try goes(&client, way, &open);
            try page.expect(question[1], "document.title");
        }
    }
}

test "a dialog whose listener goes waits for the other one that hears of it" {
    for (all_ways) |pages_in| {
        errdefer std.debug.print("the pages have {t}\n", .{pages_in});
        try oneGoes(pages_in);
    }
}

fn oneGoes(pages_in: PagesIn) !void {
    for (std.enums.values(Way)) |way| {
        errdefer std.debug.print("{t}\n", .{way});
        var fx: events.Fixture = .{ .own_processes = pages_in == .processes };
        try fx.start(.{}, &pages);
        defer fx.stop();
        const page: Tab = .first(&fx);
        _ = try page.ok("Page.enable", .{});
        var client: tabs.Client = try .start(&fx, fx.target);
        var open = true;
        defer if (open) client.socket.close();
        _ = try client.get("Page.enable", "{}", "result");
        const from = fx.rec.log.items.len;
        try asks(page, "confirm('?')");
        (try client.socket.waitEventOn("Page.javascriptDialogOpening", client.session)).deinit();
        _ = try page.hears("Page.javascriptDialogOpening", from, &.{});
        try goes(&client, way, &open);
        // What the server has to say of it is said by then.
        for (0..3) |_| _ = try Tab.browser(&fx).ok("Target.getTargets", .{});
        _ = try page.ok("Page.handleJavaScriptDialog", .{ .accept = true });
        try page.expect("true", "document.title");
    }
}
