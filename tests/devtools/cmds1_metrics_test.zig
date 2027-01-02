//! Performance.getMetrics (GitHub #1001): Puppeteer's `page.metrics()`, whose client
//! sends Performance.enable to each page when it opens it
//! (packages/puppeteer-core/src/cdp/Page.ts, FrameManager.ts).
//!
//! The names, their order and what each step adds are Chrome for Testing 160.0.8195.19's
//! (wpt-results/lanes/cmds1/evidence/metrics/); a metric of its that Crane does not
//! measure is not among them.

const std = @import("std");
const testing = std.testing;
const cdp = @import("cdp_client.zig");
const events = @import("page_events.zig");
const Tab = @import("cmds1_tabs.zig").Tab;

const get = "Performance.getMetrics";
const pages = [_]events.Page{
    .{ "/page", "<!doctype html><title>page</title><p id=p>text</p>", "" },
    .{ "/frame", "<!doctype html>frame", "" },
};

/// What the page's metrics are at one moment.
const Metrics = struct {
    list: []const std.json.Value,

    fn of(tab: Tab) !Metrics {
        return .{ .list = cdp.at(try tab.ok(get, .{}), "metrics").?.array.items };
    }

    fn value(self: Metrics, name: []const u8) !f64 {
        for (self.list) |metric| if (std.mem.eql(u8, cdp.stringAt(metric, "name").?, name)) return switch (cdp.at(metric, "value").?) {
            .integer => |number| @floatFromInt(number),
            .float => |number| number,
            else => error.NoNumber,
        };
        std.debug.print("no metric {s}\n", .{name});
        return error.NoMetric;
    }

    /// How much more of `name` there is than at `earlier`.
    fn more(self: Metrics, earlier: Metrics, name: []const u8) !f64 {
        return try self.value(name) - try earlier.value(name);
    }

    /// `text`: what there is more of than at `earlier`, of what a page's script adds.
    fn expectMore(self: Metrics, earlier: Metrics, text: []const u8) !void {
        var buffer: [128]u8 = undefined;
        var out: std.Io.Writer = .fixed(&buffer);
        inline for (.{ "Documents", "Frames", "JSEventListeners", "Nodes", "LayoutCount", "RecalcStyleCount" }) |name| {
            const added = try self.more(earlier, name);
            if (added != 0) try out.print("{s}{s} {d}", .{ if (out.end == 0) "" else ", ", name, added });
        }
        try testing.expectEqualStrings(text, out.buffered());
    }

    fn expectOneMore(self: Metrics, earlier: Metrics, name: []const u8) !void {
        const added = try self.more(earlier, name);
        errdefer std.debug.print("{d} more of {s}\n", .{ added, name });
        try testing.expect(added >= 1);
    }

    /// `names`, none more than the next.
    fn expectOrder(self: Metrics, names: []const []const u8) !void {
        var last: f64 = 0;
        for (names) |name| {
            const now = try self.value(name);
            errdefer std.debug.print("{s} {d} after {d}\n", .{ name, now, last });
            try testing.expect(last <= now);
            last = now;
        }
    }
};

test "a client reads what a page has made and what it has spent" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    const page: Tab = .first(&fx);
    // None before the domain is enabled.
    try testing.expectEqual(0, (try Metrics.of(page)).list.len);
    _ = try page.ok("Performance.enable", .{});
    try page.go("/page");
    var before: Metrics = try .of(page);
    var names: std.ArrayListUnmanaged(u8) = .empty;
    for (before.list) |metric| try names.print(fx.arena_state.allocator(), "{s} ", .{cdp.stringAt(metric, "name").?});
    try testing.expectEqualStrings("Timestamp Documents Frames JSEventListeners Nodes LayoutCount RecalcStyleCount LayoutDuration RecalcStyleDuration DevToolsCommandDuration ScriptDuration TaskDuration TaskOtherDuration JSHeapUsedSize JSHeapTotalSize DomContentLoaded NavigationStart ", names.items);
    // The page began, had its DOMContentLoaded and is asked now, on one clock.
    try before.expectOrder(&.{ "NavigationStart", "DomContentLoaded", "Timestamp" });
    try before.expectOrder(&.{ "JSHeapUsedSize", "JSHeapTotalSize" });
    try testing.expect(try before.value("JSHeapUsedSize") > 0);
    // Each as many as the page's script made, wherever they are.
    for ([_][2][]const u8{
        .{ "1", "" },
        .{ "keep = Array.from({ length: 100 }, () => document.createElement('i'))", "Nodes 100" },
        .{ "for (let i = 0; i < 4; i++) p.addEventListener('x' + i, () => {}); document.onclick = () => {}; addEventListener('y', () => {}); request = new XMLHttpRequest; request.onload = () => {}", "JSEventListeners 7" },
        .{ "same = () => {}; p.addEventListener('one', same); p.addEventListener('two', same)", "JSEventListeners 2" },
    }) |step| {
        try page.run(step[0]);
        const after: Metrics = try .of(page);
        errdefer std.debug.print("after {s}\n", .{step[0]});
        try after.expectMore(before, step[1]);
        before = after;
    }
    // A frame with its document, in which the parser put four nodes.
    try page.expect("loaded", "new Promise(there => { const frame = document.createElement('iframe'); frame.onload = () => there('loaded'); frame.src = '/frame'; document.body.append(frame) })");
    var after: Metrics = try .of(page);
    try testing.expectEqual(1, try after.more(before, "Frames"));
    try after.expectOneMore(before, "Documents");
    // A style that the page's script asks for, and a layout. (What a client evaluates by
    // itself is the client's: its time is a command's.)
    before = after;
    try page.expect("rgb(255, 0, 0)", "new Promise(there => setTimeout(() => { p.style.color = 'red'; there(getComputedStyle(p).color) }))");
    after = try .of(page);
    try after.expectOneMore(before, "RecalcStyleCount");
    before = after;
    try page.expect("90", "new Promise(there => setTimeout(() => { p.style.width = '90px'; there(p.offsetWidth) }))");
    after = try .of(page);
    try after.expectOneMore(before, "LayoutCount");
}

test "a script's time is the page's from when the client measures it, and no longer" {
    var fx: events.Fixture = .{};
    // (One of its pages takes all the memory that it may.)
    try fx.start(.{ .js_memory_limit = events.memory_limit }, &pages);
    defer fx.stop();
    const page: Tab = .first(&fx);
    try page.go("/page");
    const work = "new Promise(there => setTimeout(() => { let sum = 0; for (let i = 0; i < 300000; i++) sum += i % 7; there(String(sum > 0)) }))";
    try page.expect("true", work);
    _ = try page.ok("Performance.enable", .{});
    const none: Metrics = try .of(page);
    try testing.expectEqual(0, try none.value("ScriptDuration"));
    try page.expect("true", work);
    const some: Metrics = try .of(page);
    try testing.expect(try some.value("ScriptDuration") > 0);
    try testing.expect(try some.value("TaskDuration") >= try some.value("ScriptDuration"));
    // Its own evaluations are the client's.
    try testing.expect(try some.value("DevToolsCommandDuration") > 0);
    // Another session measures from its own beginning, and one that never asked has none.
    const second = try page.another();
    try testing.expectEqual(0, (try Metrics.of(second)).list.len);
    _ = try second.ok("Performance.enable", .{});
    try testing.expectEqual(0, try (try Metrics.of(second)).value("ScriptDuration"));
    // Enabled again, it goes on.
    _ = try page.ok("Performance.enable", .{});
    try testing.expect(try (try Metrics.of(page)).value("ScriptDuration") >= try some.value("ScriptDuration"));
    try page.refused("Performance.enable", .{ .timeDomain = "threadTicks" }, -32000, "Cannot change time domain while performance metrics collection is enabled.");
    _ = try page.ok("Performance.disable", .{});
    try testing.expectEqual(0, (try Metrics.of(page)).list.len);
    // After a crash the client measures on, in the page's new renderer.
    _ = try second.ok("Page.enable", .{});
    try second.crash();
    try second.goOn("/page");
    try testing.expect((try Metrics.of(second)).list.len > 0);
    try testing.expectEqual(0, (try Metrics.of(page)).list.len);
}
