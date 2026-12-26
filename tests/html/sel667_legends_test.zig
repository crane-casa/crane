//! A fieldset's legend stands on its border (HTML 15.3.12; GitHub #1432). It was laid out as the first block of the contents: below the border, as wide as the fieldset, and
//! everything in the fieldset stood a line lower than in a browser.
//!
//! The rows are in sel667_legends.js, which a browser runs as it stands behind sel667_shared_rules.js.
const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

fn expectAnswer(call: []const u8, expected: []const u8) !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(@embedFile("sel667_shared_rules.js"));
    try page.run(@embedFile("sel667_legends.js"));
    const answer = try page.evaluate(call);
    defer testing.allocator.free(answer);
    try testing.expectEqualStrings(expected, answer);
}

fn rows() !void {
    try expectAnswer("legends()", "ok");
}

test "a fieldset's legend stands on its border, as wide as what is in it, and the contents are below it with the display of the fieldset" {
    try helpers.onFreshThread(rows);
}

fn steps() !void {
    try expectAnswer("legendSteps()", "ok");
}

test "a fieldset whose legend or contents change is as one that was made so" {
    try helpers.onFreshThread(steps);
}

fn points() !void {
    try expectAnswer("legendPoints()", "fieldset legend legend fieldset fieldset div");
}

test "at the border of a fieldset there is the legend that stands on it" {
    try helpers.onFreshThread(points);
}
