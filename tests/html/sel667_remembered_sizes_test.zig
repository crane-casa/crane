//! The last remembered size (GitHub #1397; CSS Sizing 4 5.2.1): an element whose `contain-intrinsic-size` says `auto` is as large while it skips its contents as it was
//! when it did not, at the last rendering of the page. Crane had it as large as the length beside that word, so that a list whose parts were hidden by
//! `content-visibility: hidden` lost its height.
//!
//! The rows are in sel667_remembered_sizes.js, which a browser runs as it stands.
const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

fn answers(comptime function: []const u8) !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(@embedFile("sel667_remembered_sizes.js"));
    try page.run("globalThis.said = 'nothing yet'; " ++ function ++ "().then((all) => { said = all; }, (e) => { said = String(e); })");
    try page.settle();
    const answer = try page.evaluate("said");
    defer testing.allocator.free(answer);
    try testing.expectEqualStrings("ok", answer);
}

fn moments() !void {
    try answers("rememberedMoments");
}

test "an element that says `auto` of its intrinsic size is as large as it was when it was seen last, while it skips its contents" {
    try helpers.onFreshThread(moments);
}

fn kinds() !void {
    try answers("rememberedKinds");
}

test "a scroller, a grid, a picture, a frame and a control remember their size, each axis for itself, and nobody need have read it" {
    try helpers.onFreshThread(kinds);
}

fn places() !void {
    try answers("rememberedPlaces");
}

test "an element of a shadow tree and one of a frame's document remember their size" {
    try helpers.onFreshThread(places);
}
