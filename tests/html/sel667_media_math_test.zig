//! A math function in a media query is of the window, whatever its units are (GitHub #1516): `@media (width >= calc(1rem * 40))`.
//!
//! The rows are in sel667_media_math.js, which a browser runs as it stands; the units and the other features are in src/css/media_queries.zig.
const std = @import("std");
const testing = std.testing;
const browser_mod = @import("browser");
const helpers = @import("edges_node_holders_helpers.zig");

fn says() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(@embedFile("sel667_media_math.js"));
    try page.run("mediaMathSays().then((v) => { globalThis.said = v; }, (e) => { globalThis.said = String(e); });");
    try page.settle();
    const answer = try page.evaluate("String(globalThis.said)");
    defer testing.allocator.free(answer);
    try testing.expectEqualStrings("ok", answer);
}

test "a math function of rem, em or vw matches for a script, in a rule, for a style sheet and for a picture, as in Chrome and Firefox" {
    try helpers.onFreshThread(says);
}

fn asksAgain() !void {
    const page = try helpers.Page.open();
    defer page.close();
    const tab = page.browser.hostTraversableId() orelse return error.NoTab;
    try page.run(@embedFile("sel667_media_math.js"));
    try testing.expect(browser_mod.viewport.setOverride(page.browser.scope, tab, .{ .width = 600, .height = 400 }));
    try page.settle();
    try page.run("mediaMathWatches()");
    try page.settle();
    for ([_]u32{ 600, 640, 639, 1200 }, [_][]const u8{
        "600: 10px 0px false false [] []",
        "640: 20px 20px true true [true] [true]",
        "639: 10px 0px false false [true,false] [true,false]",
        "1200: 20px 20px true true [true,false,true] [true,false,true]",
    }) |width, expected| {
        _ = browser_mod.viewport.setOverride(page.browser.scope, tab, .{ .width = width, .height = 400 });
        try page.settle();
        const answer = try page.evaluate("mediaMathHeard()");
        defer testing.allocator.free(answer);
        try testing.expectEqualStrings(expected, answer);
    }
}

test "a window that is made wider or narrower asks such a query again, and tells of it" {
    try helpers.onFreshThread(asksAgain);
}
