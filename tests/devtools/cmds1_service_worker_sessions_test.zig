//! A page session that attaches by itself has the running service workers of its page's origin, and lets go of them when the page goes to
//! another one (Server.rematchServiceWorkers). With a session its children go, and what a service worker's session has attached may be the page
//! once more, with a session on the same worker of its own (GitHub #1853).

const std = @import("std");
const testing = std.testing;
const cdp = @import("cdp_client.zig");
const fixture = @import("f3_worker_fixture.zig");

test "a page that leaves its service worker's origin ends the worker's session, and with it the page's and the worker's that hang on it" {
    var gpa: fixture.LeakChecked = .init;
    defer testing.expect(gpa.deinit() == .ok) catch @panic("leak");
    const allocator = gpa.allocator();
    var fx = try fixture.Fixture.open(allocator, .{ .page_auto_attach = false });
    defer fx.close();

    allocator.free(try fx.evaluate("navigator.serviceWorker.register('/sw.js').then(() => 1)"));
    const attached = try fx.awaitEvent("Target.attachedToTarget", fx.page_session, "service_worker");
    defer attached.deinit();
    const worker_session = cdp.stringAt(attached.value, "params.sessionId").?;
    // The page, attached by the worker's session, and the worker once more, attached by that one.
    var buffer: [128]u8 = undefined;
    const inner = try fx.call("Target.attachToTarget", try std.fmt.bufPrint(&buffer, "{{\"targetId\":\"{s}\",\"flatten\":true}}", .{fx.pageId()}), worker_session);
    defer inner.deinit();
    const inner_session = cdp.stringAt(inner.value, "result.sessionId").?;
    try fx.ok("Target.setAutoAttach", "{\"autoAttach\":true,\"waitForDebuggerOnStart\":false,\"flatten\":true}", inner_session);
    const innermost = try fx.awaitEvent("Target.attachedToTarget", inner_session, "service_worker");
    defer innermost.deinit();

    try fx.ok("Page.navigate", "{\"url\":\"about:blank\"}", fx.page_session);
    const detached = try fx.awaitEvent("Target.detachedFromTarget", fx.page_session, null);
    defer detached.deinit();
    try testing.expectEqualStrings(worker_session, cdp.stringAt(detached.value, "params.sessionId").?);
    for ([_][]const u8{ worker_session, inner_session, cdp.stringAt(innermost.value, "params.sessionId").? }) |gone| {
        const answer = try fx.call("Runtime.enable", "{}", gone);
        defer answer.deinit();
        try testing.expectEqualStrings("Session with given id not found.", cdp.stringAt(answer.value, "error.message").?);
    }
    try fx.ok("Runtime.enable", "{}", fx.page_session);
}
