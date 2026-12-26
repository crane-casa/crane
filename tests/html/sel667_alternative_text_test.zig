//! What stands where a picture is not there (HTML 15.4.2 "Images"; GitHub #1505): its alternative text, once nothing says that the picture may still come.
//!
//! The rows, with Chrome's answers, are in sel667_alternative_text.js, which a browser runs as it stands.
const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

fn answers(comptime source: []const u8) !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(@embedFile("sel667_alternative_text.js"));
    try page.run("globalThis.said = 'nothing'; " ++ source ++ ".then((v) => { said = v; }, (e) => { said = String(e); });");
    try page.settle();
    const answer = try page.evaluate("said");
    defer testing.allocator.free(answer);
    try testing.expectEqualStrings("ok", answer);
}

fn places() !void {
    try answers("alternativeText()");
}

test "a picture that did not load, or has no source, is as large as its text" {
    try helpers.onFreshThread(places);
}

fn steps() !void {
    try answers("alternativeSteps()");
}

test "a picture on its way is not its text, one that is replaced stays until the next is there, and a change of either lays it out again" {
    try helpers.onFreshThread(steps);
}

fn signs() !void {
    try answers("signs()");
}

test "a picture that did not come, with no text, has the ratio of its width and height" {
    try helpers.onFreshThread(signs);
}
