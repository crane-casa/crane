//! Where a page begins whose body has an overflow (CSS Overflow 3 3.1.4; GitHub #1469): that is the viewport's, and the body a block as any other, so that the
//! margin of the first thing in the page goes through it. The body held that margin in, and its floats, and all of such a page stood up to a margin too low.
//!
//! The rows are in sel667_body_overflow.js, which a browser runs as it stands.
const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

fn expectOk(comptime expression: []const u8) !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(@embedFile("sel667_body_overflow.js"));
    const answer = try page.evaluate(expression);
    defer testing.allocator.free(answer);
    try testing.expectEqualStrings("ok", answer);
}

fn pages() !void {
    try expectOk("bodyPages()");
}

test "a body whose overflow is the viewport's holds neither margins nor floats in, and one with an overflow of its own both" {
    try helpers.onFreshThread(pages);
}

fn changes() !void {
    try expectOk("bodyChanges()");
}

test "a script that gives the body or the html element another overflow has the page where it would have been from the start" {
    try helpers.onFreshThread(changes);
}

fn behindFrameset() !void {
    try expectOk("bodyBehindFrameset()");
}

test "the overflow of the first body element is the viewport's, whether a frameset is before it or not" {
    try helpers.onFreshThread(behindFrameset);
}
