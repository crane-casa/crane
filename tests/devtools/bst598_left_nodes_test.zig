//! What a client finds of a page that its tab has left, whose nodes are freed some at a time (GitHub #2121): by none of the ids that it has for them -
//! a backend node id, a node id, a remote object's - a part of the page, at no moment, and nothing at all once it has asked for a collection.

const std = @import("std");
const testing = std.testing;
const give_up = @import("give_up");
const cdp = @import("cdp_client.zig");
const events = @import("page_events.zig");
const Tab = @import("cmds1_tabs.zig").Tab;

const pages = [_]events.Page{
    // So much that the collection which a navigation owes is paid.
    .{ "/", "<!doctype html><title>around</title><script>globalThis.room = new ArrayBuffer(16 << 20)</script><iframe src=/rows></iframe>", "" },
    .{ "/rows", "<!doctype html><title>rows</title><ul id=list></ul><script>list.innerHTML = '<li><a href=#>row</a><b>1</b></li>'.repeat(4000)</script>", "" },
    // It has always a next message, and stands still in each at a breakpoint: its loop turns only between two looks of the client, and never with nothing
    // to do, so that the rows go a few at a time.
    .{ "/busy", "<!doctype html><title>busy</title><script>const { port1, port2 } = new MessageChannel(); port1.onmessage = () => { port2.postMessage(0); debugger; }; port2.postMessage(0);</script>", "" },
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
    _ = try tab.ok("Debugger.enable", .{});
    // No entry of the history leads back to the page, so that the back/forward cache does not keep it.
    var from = fx.rec.log.items.len;
    try tab.run("location.replace('/busy')");
    _ = try tab.hears("Debugger.paused", from, &.{});
    // It is there until the collector has taken it, and gone from then on, while most of its nodes are there still.
    var looks: usize = 0;
    var fell: usize = 0;
    var last = before;
    const waiting: give_up.Deadline = .default();
    while (looks < 25) {
        if (!waiting.on("the page that was left is gone")) return error.PageStays;
        const answer = try tab.ask("DOM.describeNode", .{ .backendNodeId = inner, .depth = -1 });
        const now = try nodes(tab);
        errdefer std.debug.print("\n{d} nodes at look {d}, {d} at the one before\n", .{ now, looks, last });
        if (cdp.at(answer, "error") == null) {
            try testing.expectEqual(0, looks);
        } else {
            try testing.expect(now > 1000 and now <= last);
            // (More than one message may have come in a turn.)
            fell += @intFromBool(now < last);
            looks += 1;
        }
        last = now;
        from = fx.rec.log.items.len;
        _ = try tab.ok("Debugger.resume", .{});
        _ = try tab.hears("Debugger.paused", from, &.{});
    }
    try testing.expect(fell > 3);
    // Who asks for a collection counts what is held, and no more.
    _ = try tab.ok("Debugger.disable", .{});
    _ = try tab.ok("HeapProfiler.collectGarbage", .{});
    try testing.expect(try nodes(tab) < 1000);
}
