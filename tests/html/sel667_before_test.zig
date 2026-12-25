//! A box that lies wholly before the place where a scroll container or a page begins can be scrolled to by nobody, and makes neither of them any wider or
//! higher (CSS Overflow 3 3.3; GitHub #513): a menu that waits at `top: -999px` gave its page a place to scroll to on the right.
//!
//! The rows are in sel667_before.js, which a browser runs as it stands.
const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

fn rows() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(@embedFile("sel667_before.js"));
    const answer = try page.evaluate("before()");
    defer testing.allocator.free(answer);
    try testing.expectEqualStrings("ok", answer);
}

test "a box that lies wholly before the beginning of what scrolls does not make it scroll any farther the other way" {
    try helpers.onFreshThread(rows);
}
