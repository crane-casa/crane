//! Lane bst598 (GitHub #1532): a frame that leaves its place has its document hear `pagehide` and `unload` in the middle of the call that moves, removes or
//! replaces it, and a handler may change the tree under that call. A release build ended there, with every page in it.
//!
//! - Guarded: 21 calls with 14 things that a handler does, held against Firefox 162, which runs the handlers there too (moved_frames_firefox_162.txt,
//!   asked once the page had loaded: document.open() does nothing in a script that the parser runs); and
//!   trees changed at random by script and by handlers in handlers, whose links have to be those of trees after each change. A Debug build asks the counts too.
const std = @import("std");
const helpers = @import("edges_node_holders_helpers.zig");

const a = std.testing.allocator;
const library = @embedFile("moved_frames.js");
const of_firefox = @embedFile("moved_frames_firefox_162.txt");

/// Where Crane answers otherwise. (The way and the act; what Crane says.)
///
/// Range.insertNode() removes the node (step 9) before it pre-inserts it (step 12), as DOM has it: a place that a handler gave the node in between is one more
/// place that it is moved from. Firefox and Safari ask where it is before they insert it, and throw.
const otherwise = [_]struct { line: []const u8, says: []const u8 }{
    .{ .line = "range | places the frame elsewhere | ", .says = "range | places the frame elsewhere | ok | ran | main(from(b) to(before a ref last) other) + x + y" },
    .{ .line = "range | places it before the reference | ", .says = "range | places it before the reference | ok | ran | main(from(b) to(before a ref last) other) + x + y" },
};

fn table() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(library);
    const said = try page.evaluate("table()");
    defer a.free(said);
    var failed: usize = 0;
    var lines = std.mem.splitScalar(u8, said, '\n');
    var wanted = std.mem.splitScalar(u8, std.mem.trimEnd(u8, of_firefox, "\n"), '\n');
    while (lines.next()) |line| {
        var want = wanted.next() orelse return error.TestUnexpectedResult;
        for (otherwise) |one| if (std.mem.startsWith(u8, want, one.line)) {
            want = one.says;
        };
        if (std.mem.eql(u8, line, want)) continue;
        failed += 1;
        std.debug.print("{s}\n   not: {s}\n", .{ line, want });
    }
    try std.testing.expect(wanted.next() == null);
    try std.testing.expectEqual(@as(usize, 0), failed);
}

test "a frame is moved, removed and replaced, whatever a handler of it does to the tree in that moment" {
    try helpers.onFreshThread(table);
}

fn wander() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(library);
    var heard: usize = 0;
    for (0..60) |round| {
        const seed = std.testing.random_seed +% @as(u32, @intCast(round)) *% 7919;
        errdefer std.debug.print("seed {d}\n", .{seed});
        const script = try std.fmt.allocPrint(a, "wander({d}, 60)", .{seed});
        defer a.free(script);
        const said = try page.evaluate(script);
        defer a.free(said);
        if (!std.mem.startsWith(u8, said, "whole")) {
            std.debug.print("{s}\n", .{said});
            return error.TestUnexpectedResult;
        }
        heard += @intFromBool(std.mem.indexOf(u8, said, ", heard") != null);
    }
    // The handlers have run in most of them.
    try std.testing.expect(heard > 40);
}

test "trees with frames in them stay trees, changed at random by script and by the frames' own handlers" {
    try helpers.onFreshThread(wander);
}
