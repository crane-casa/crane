//! The sessions that a client's session on a page has made end with the page, and the client hears of each. Chrome 160.0.8195.19
//! (wpt-results/lanes/cmds1/t60-ends/evidence/children.txt): of those on the page's workers and on its site's service workers, on the page's
//! session, before the page's own; of the page's alone where the client itself ends that. Playwright counts its sessions by what it hears.
//! Firefox and Safari have no DevTools protocol to ask.

const std = @import("std");
const testing = std.testing;
const cdp = @import("cdp_client.zig");
const events = @import("page_events.zig");
const Tab = @import("cmds1_tabs.zig").Tab;

const js = "Content-Type: text/javascript\r\n";
const pages = [_]events.Page{
    .{ "/page", "<!doctype html><title>page</title>", "" },
    .{ "/sw.js", "onfetch = () => {}", js },
    .{ "/outer.js", "new Worker('/inner.js'); postMessage('here')", js },
    .{ "/inner.js", "name_ = 'inner'", js },
};

const Ends = enum { target_closes, page_closes, context_ends, client_detaches };

fn attachedOn(fx: *events.Fixture, session: []const u8, from: usize, kind: []const u8) ![]const u8 {
    const on: Tab = .{ .fx = fx, .session = session };
    return cdp.stringAt(fx.rec.at(try on.hears("Target.attachedToTarget", from, &.{.{ .path = "params.targetInfo.type", .equals = kind }})), "params.sessionId").?;
}

/// Where in the log `session`'s end is told on `parent`; null: nowhere until now.
fn endOf(fx: *events.Fixture, parent: []const u8, session: []const u8, from: usize) ?usize {
    return fx.rec.eventIndex("Target.detachedFromTarget", parent, from, &.{.{ .path = "params.sessionId", .equals = session }});
}

test "a client hears of the end of each session that its session on a page has made, before the page's own" {
    for (events.forms) |own_processes| for (std.enums.values(Ends)) |how| {
        errdefer std.debug.print("processes {}, {t}\n", .{ own_processes, how });
        var fx: events.Fixture = .{ .own_processes = own_processes };
        try fx.start(.{}, &pages);
        defer fx.stop();
        const client: Tab = .browser(&fx);
        const context = cdp.stringAt(try client.ok("Target.createBrowserContext", .{}), "browserContextId").?;
        const page = try Tab.first(&fx).opened("/page", context);
        const every = .{ .autoAttach = true, .waitForDebuggerOnStart = false, .flatten = true };
        _ = try page.ok("Target.setAutoAttach", every);
        const from = fx.rec.log.items.len;
        try page.expect("ready", "navigator.serviceWorker.register('/sw.js').then(() => navigator.serviceWorker.ready).then(() => 'ready')");
        const service = try attachedOn(&fx, page.session, from, "service_worker");
        try page.expect("here", "new Promise((done) => { window.w = new Worker('/outer.js'); w.onmessage = (e) => done(e.data); })");
        const outer = try attachedOn(&fx, page.session, from, "worker");
        _ = try (Tab{ .fx = &fx, .session = outer }).ok("Target.setAutoAttach", every);
        const inner = try attachedOn(&fx, outer, from, "worker");

        const before = fx.rec.log.items.len;
        switch (how) {
            .target_closes => _ = try client.ok("Target.closeTarget", .{ .targetId = page.target }),
            .page_closes => _ = try page.tell("Page.close", .{}),
            .context_ends => _ = try client.ok("Target.disposeBrowserContext", .{ .browserContextId = context }),
            .client_detaches => try page.detach(),
        }
        const its = try client.hears("Target.detachedFromTarget", before, &.{.{ .path = "params.sessionId", .equals = page.session }});
        if (how == .client_detaches) {
            for ([_][]const u8{ service, outer }) |session| try testing.expectEqual(null, endOf(&fx, page.session, session, before));
            continue;
        }
        const nested = endOf(&fx, outer, inner, before) orelse return error.NotTold;
        const dedicated = endOf(&fx, page.session, outer, before) orelse return error.NotTold;
        const of_the_site = endOf(&fx, page.session, service, before) orelse return error.NotTold;
        try testing.expect(nested < dedicated and dedicated < its and of_the_site < its);
    };
}
