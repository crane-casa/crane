//! Where boxes are that the web tests ask for by a picture (GitHub #717): the rows, with the browsers' answers, are in sel667_places.js, which a browser runs as it stands.
const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

fn answers() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(@embedFile("sel667_places.js"));
    const answer = try page.evaluate("places()");
    defer testing.allocator.free(answer);
    try testing.expectEqualStrings("ok", answer);
}

test "boxes are where Chrome, Firefox and Safari have them" {
    try helpers.onFreshThread(answers);
}
