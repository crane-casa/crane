//! A client may dispose of a browser context on a session that is in it: on a page's, on the connection that a page has for itself, on a worker's.
//! The context's Browser is freed by that command, and the session's own half was let go only after it, through that Browser: the browser ended with a
//! read of freed memory.
//!
//! - Guarded: Target.disposeBrowserContext on each kind of session has its answer, and what comes after it too; the context is gone, and the session.

const std = @import("std");
const testing = std.testing;
const cdp = @import("cdp_client.zig");
const events = @import("page_events.zig");
const Tab = @import("cmds1_tabs.zig").Tab;

const pages = [_]events.Page{
    .{ "/page", "<!doctype html><title>page</title>", "" },
    .{ "/worker.js", "postMessage(0)", "" },
};

const Kind = enum { page, own_connection, worker };

fn disposesItsOwn(fx: *events.Fixture, kind: Kind) !void {
    const browser: Tab = .browser(fx);
    const context = cdp.stringAt(try browser.ok("Target.createBrowserContext", .{}), "browserContextId").?;
    const page = try browser.opened("/page", context);
    switch (kind) {
        .page => _ = try page.ok("Target.disposeBrowserContext", .{ .browserContextId = context }),
        .own_connection => {
            const own = try cdp.Client.openWebSocket(testing.allocator, fx.server.port, try page.format("/devtools/page/{s}", .{page.target}), null);
            defer own.close();
            const answer = try own.call("Target.disposeBrowserContext", try page.format("{{\"browserContextId\":\"{s}\"}}", .{context}), "");
            defer answer.deinit();
            try testing.expect(cdp.at(answer.value, "result") != null);
        },
        .worker => {
            const from = fx.rec.log.items.len;
            _ = try page.ok("Target.setAutoAttach", .{ .autoAttach = true, .waitForDebuggerOnStart = false, .flatten = true });
            try page.run("new Worker('/worker.js')");
            const attached = fx.rec.at(try page.hears("Target.attachedToTarget", from, &.{}));
            const worker: Tab = .{ .fx = fx, .session = cdp.stringAt(attached, "params.sessionId").? };
            _ = try worker.ok("Target.disposeBrowserContext", .{ .browserContextId = context });
        },
    }
    const left = try browser.ok("Target.getBrowserContexts", .{});
    try testing.expectEqual(0, cdp.at(left, "browserContextIds").?.array.items.len);
    try page.refused("Runtime.evaluate", .{ .expression = "1" }, -32001, "Session with given id not found.");
}

test "cmds1 own context: a page's session may dispose of the browser context that it is in" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    for (0..3) |_| try disposesItsOwn(&fx, .page);
}

test "cmds1 own context: a page's own connection may dispose of the browser context that it is in" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    for (0..3) |_| try disposesItsOwn(&fx, .own_connection);
}

test "cmds1 own context: a worker's session may dispose of the browser context that it is in" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    for (0..3) |_| try disposesItsOwn(&fx, .worker);
}
