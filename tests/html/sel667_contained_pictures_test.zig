//! A replaced element with size containment has no size of its own (CSS Contain 2 3.1, 3.2). Since the sign for a missing picture has one, `contain:
//! inline-size` has to take it away again (GitHub #1505; WPT css/css-contain/contain-inline-size-replaced.html).
//!
//! The rows, in which Chrome and Firefox agree, are in sel667_contained_pictures.js, which a browser runs as it stands.
const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

fn contained() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(@embedFile("sel667_contained_pictures.js"));
    try page.run("globalThis.said = 'nothing'; contained().then((v) => { said = v; }, (e) => { said = String(e); });");
    try page.settle();
    const answer = try page.evaluate("said");
    defer testing.allocator.free(answer);
    try testing.expectEqualStrings("ok", answer);
}

test "a picture, a canvas, a drawing, a video or a frame with size containment is as large as it is said to be, and has no ratio" {
    try helpers.onFreshThread(contained);
}
