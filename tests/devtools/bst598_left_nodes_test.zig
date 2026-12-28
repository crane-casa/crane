//! What a client finds of a page that its tab has left, whose nodes are freed some at a time (GitHub #2121): by none of the ids that it has for them -
//! a backend node id, a node id, a remote object's - a part of the page, at no moment, and nothing at all once it has asked for a collection.

const std = @import("std");
const testing = std.testing;
const cdp = @import("cdp_client.zig");
const events = @import("page_events.zig");
const Tab = @import("cmds1_tabs.zig").Tab;

const pages = [_]events.Page{
    // So much that the collection which a navigation owes is paid.
    .{ "/", "<!doctype html><title>around</title><script>globalThis.room = new ArrayBuffer(16 << 20)</script><iframe src=/rows></iframe>", "" },
    .{ "/rows", "<!doctype html><title>rows</title><ul id=list></ul><script>list.innerHTML = '<li><a href=#>row</a><b>1</b></li>'.repeat(4000)</script>", "" },
    // It has always a message to run, and not a short one, so that the rows go a few at a time and the client's questions come in between.
    .{ "/busy", "<!doctype html><title>busy</title><script>{ const { port1, port2 } = new MessageChannel(); port1.onmessage = () => { const from = performance.now(); while (performance.now() < from + 2); port2.postMessage(0); }; port2.postMessage(0); }</script>", "" },
};

/// How many nodes the browser has of the tab's pages.
fn nodes(tab: Tab) !i64 {
    for (cdp.at(try tab.ok("Performance.getMetrics", .{}), "metrics").?.array.items) |metric| {
        if (std.mem.eql(u8, metric.object.get("name").?.string, "Nodes")) return switch (metric.object.get("value").?) {
            .integer => |number| number,
            .float => |number| @intFromFloat(number),
            else => error.NoNumber,
        };
    }
    return error.NoMetric;
}

test "bst598: a client's id of a node finds nothing of a page that was left, at no moment while it is freed, nor a count behind a collection" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    const tab: Tab = .first(&fx);
    _ = try tab.ok("Performance.enable", .{});
    try tab.go("/");
    const root = cdp.at(try tab.ok("DOM.getDocument", .{}), "root.nodeId").?.integer;
    const frame = cdp.at(try tab.ok("DOM.querySelector", .{ .nodeId = root, .selector = "iframe" }), "nodeId").?.integer;
    const described = try tab.ok("DOM.describeNode", .{ .nodeId = frame, .pierce = true });
    const inner = cdp.at(described, "node.contentDocument.backendNodeId").?.integer;
    const before = try nodes(tab);
    try testing.expect(before > 20_000);
    // No entry of the history leads back to the page, so that the back/forward cache does not keep it.
    const from = fx.rec.log.items.len;
    try tab.run("location.replace('/busy')");
    _ = try fx.rec.awaitEvent("Page.loadEventFired", tab.session, from, &.{});
    // It is there until the collector has taken it, and gone from then on.
    var gone: usize = 0;
    var in_part: usize = 0;
    for (0..40) |_| {
        const answer = try tab.ask("DOM.describeNode", .{ .backendNodeId = inner, .depth = -1 });
        if (cdp.at(answer, "error") == null) try testing.expectEqual(0, gone) else gone += 1;
        const now = try nodes(tab);
        if (gone != 0 and now > 1000 and now + 1000 < before) in_part += 1;
    }
    errdefer std.debug.print("\n{d} of 40 times gone, {d} of them with a part of the rows there\n", .{ gone, in_part });
    try testing.expect(gone > 30 and in_part > 10);
    // Who asks for a collection counts what is held, and no more.
    try testing.expect(try nodes(tab) > 1000);
    _ = try tab.ok("HeapProfiler.collectGarbage", .{});
    try testing.expect(try nodes(tab) < 1000);
}
