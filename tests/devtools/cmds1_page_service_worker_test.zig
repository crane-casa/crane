//! A page's session that attaches by itself (Target.setAutoAttach) has the service worker of the page's site, whichever renderer of the
//! browser the two are in (GitHub #2317). A tab that a client opens has a renderer of its own; a test's tab is in the host that the test
//! made, where the worker runs too, and it alone was given its worker.
//!
//! As Chrome 160 does it (wpt-results/lanes/cmds1/t62-asked/evidence/swaa.py). Firefox and Safari have no such protocol.

const std = @import("std");
const testing = std.testing;
const cdp = @import("cdp_client.zig");
const events = @import("page_events.zig");
const Tab = @import("cmds1_tabs.zig").Tab;

const js = "Content-Type: text/javascript\r\n";

const pages = [_]events.Page{
    .{ "/page", "<!doctype html><title>page</title>", "" },
    .{ "/other", "<!doctype html><title>other</title>", "" },
    .{ "/sw.js", "oninstall = () => skipWaiting(); onactivate = (e) => e.waitUntil(clients.claim());", js },
};

const registers = "navigator.serviceWorker.register('/sw.js').then(() => navigator.serviceWorker.ready).then(() => 'ready')";
const on = .{ .autoAttach = true, .waitForDebuggerOnStart = false, .flatten = true };

fn hearsWorker(page: Tab, from: usize) !Tab {
    const told = page.fx.rec.at(try page.hears("Target.attachedToTarget", from, &.{.{ .path = "params.targetInfo.type", .equals = "service_worker" }}));
    return .{ .fx = page.fx, .target = cdp.stringAt(told, "params.targetInfo.targetId").?, .session = cdp.stringAt(told, "params.sessionId").? };
}

test "a tab that a client opens: its session has the site's service worker, registered before or after, and lets it go when the page leaves the site" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    const first: Tab = .first(&fx);

    const early = try first.opened("/page", null);
    _ = try early.ok("Target.setAutoAttach", on);
    var from = fx.rec.log.items.len;
    try early.expect("ready", registers);
    const worker = try hearsWorker(early, from);
    try worker.expect("ServiceWorkerGlobalScope", "self.constructor.name");

    // The worker runs already, and in another tab's renderer.
    const late = try first.opened("/other", null);
    from = fx.rec.log.items.len;
    _ = try late.ok("Target.setAutoAttach", on);
    const same = try hearsWorker(late, from);
    try testing.expectEqualStrings(worker.target, same.target);

    from = fx.rec.log.items.len;
    try late.go("about:blank");
    _ = try late.hears("Target.detachedFromTarget", from, &.{.{ .path = "params.sessionId", .equals = same.session }});
    from = fx.rec.log.items.len;
    try late.go("/page");
    _ = try hearsWorker(late, from);
}
