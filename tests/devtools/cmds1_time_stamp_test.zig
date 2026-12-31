//! `console.timeStamp()` reaches a client that has the Performance domain on: `Performance.metrics` with the label for its title and what the page has (GitHub #1562); Puppeteer's `metrics` event is made of it. As in
//! Chrome 160.0.8195.19 (evidence: stamp.mjs); Firefox and Safari have no such protocol.

const std = @import("std");
const testing = std.testing;
const cdp = @import("cdp_client.zig");
const events = @import("page_events.zig");
const Tab = @import("cmds1_tabs.zig").Tab;

const pages = [_]events.Page{
    .{ "/page", "<!doctype html><title>page</title><iframe src=/frame></iframe>", "" },
    .{ "/frame", "<!doctype html><title>frame</title>", "" },
};
const told = "Performance.metrics";

test "a time stamp gives a client the page's metrics with its label, a frame's too, and nobody else" {
    for (events.forms) |in_processes| {
        var fx: events.Fixture = .{ .own_processes = in_processes };
        try fx.start(.{}, &pages);
        defer fx.stop();
        const page = try Tab.first(&fx).opened("/page", null);
        const other = try page.another();
        // The label is made into a text for who waits for it alone.
        try page.run("globalThis.read = 0; globalThis.own = { toString() { read++; return 'own'; } }; console.timeStamp(own)");
        try page.expect("0", "String(read)");
        _ = try page.ok("Performance.enable", .{});
        for ([_][2][]const u8{
            .{ "'mark'", "mark" },
            .{ "", "default" },
            .{ "undefined", "default" },
            .{ "null", "null" },
            .{ "5, 'b'", "5" },
            .{ "own", "own" },
            .{ "'x\\ud800'", "x\u{fffd}" },
        }) |row| {
            const from = fx.rec.log.items.len;
            try page.run(try page.format("console.timeStamp({s})", .{row[0]}));
            const event = fx.rec.at(try page.hears(told, from, &.{}));
            try testing.expectEqualStrings(row[1], cdp.stringAt(event, "params.title").?);
            const metrics = cdp.at(event, "params.metrics").?.array.items;
            try testing.expectEqualStrings("Timestamp", cdp.stringAt(metrics[0], "name").?);
            const answered = cdp.at(try page.ok("Performance.getMetrics", .{}), "metrics").?.array.items;
            try testing.expectEqual(answered.len, metrics.len);
            for (answered, metrics) |a, b| try testing.expectEqualStrings(cdp.stringAt(a, "name").?, cdp.stringAt(b, "name").?);
        }
        try page.expect("1", "String(read)");
        const from = fx.rec.log.items.len;
        try page.run("frames[0].console.timeStamp('of the frame')");
        try testing.expectEqualStrings("of the frame", cdp.stringAt(fx.rec.at(try page.hears(told, from, &.{})), "params.title").?);
        try page.expect("", "''");
        try testing.expectEqual(0, fx.rec.countEvents(told, other.session, 0, &.{}));
        _ = try page.ok("Performance.disable", .{});
        const after = fx.rec.log.items.len;
        try page.run("console.timeStamp('nobody')");
        try page.expect("", "''");
        try testing.expectEqual(0, fx.rec.countEvents(told, page.session, after, &.{}));
    }
}
