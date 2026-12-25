//! One read in a frame asks each container around it a fixed number of times, however many there are (GitHub #1373): each level asked the one above it two to four
//! times, so one `innerHeight` in the innermost of eleven hidden frames took two seconds, and a page whose advertisers nest theirs never came up.
const std = @import("std");
const testing = std.testing;
const builtin = @import("builtin");
const platform = @import("platform");
const dom = @import("dom");
const helpers = @import("edges_node_holders_helpers.zig");

/// How often containers were asked for the size of their frames' windows while `source` ran.
fn asked(page: helpers.Page, source: []const u8) !u64 {
    const reads = try page.browser.scope.of(dom.frame_reads.Reads);
    const before = reads.containers;
    try page.run(source);
    return reads.containers - before;
}

fn counts() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const kinds = [_]struct { what: []const u8, css: []const u8 }{ .{ .what = "hidden", .css = "display: none" }, .{ .what = "shown", .css = "width: 200px; height: 100px" } };
    // (A Debug build proves some answers by asking once more.)
    const reads = [_]struct { what: []const u8, most: u64 }{
        .{ .what = "innerHeight", .most = 1 },
        .{ .what = "document.body.offsetWidth", .most = if (builtin.mode == .debug) 24 else 8 },
        .{ .what = "getComputedStyle(document.body).width", .most = if (builtin.mode == .debug) 40 else 16 },
    };
    var off: usize = 0;
    for (kinds) |kind| for (reads) |read| for ([_]usize{ 3, 6, 12 }) |depth| {
        const page = try helpers.Page.open();
        defer page.close();
        try page.run(@embedFile("sel667_nested_frames.js"));
        var buffer: [256]u8 = undefined;
        try page.run(try std.fmt.bufPrint(&buffer, "globalThis.last = nest({d}, '{s}').at(-1);", .{ depth, kind.css }));
        const count = try asked(page, try std.fmt.bufPrint(&buffer, "last.{s};", .{read.what}));
        if (count <= read.most * depth) continue;
        std.debug.print("{s} in {d} {s} frames asks their containers {d} times\n", .{ read.what, depth, kind.what, count });
        off += 1;
        // (The next one would take hours.)
        break;
    };
    try testing.expectEqual(0, off);
}

test "a read in frames in one another asks each container a fixed number of times" {
    try helpers.onFreshThread(counts);
}

fn steps() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(@embedFile("sel667_nested_frames.js"));
    const answer = try page.evaluate("nestedSteps()");
    defer testing.allocator.free(answer);
    try testing.expectEqualStrings("first 200 100 184; narrower 90 100 74; hidden 0 0 0; shown 90 100 74; hidden twice 0 0 0; once 0 0 0; shown again 90 100 74; " ++
        "in percent 100 100 84; the one around it 60 100 44; by a media query 60 100 44; which holds 50 30 34; and does not 65 100 49", answer);
}

test "a frame has its container's size at the read after that changed, was hidden or came back" {
    try helpers.onFreshThread(steps);
}
