//! Five older issues of the layout that nothing else held to what their pages show (GitHub #1931, #1240, #1239, #1238, #1268).
//!
//! The pages are in sel667_settled.js, which a browser runs as it stands. Chrome 160, Firefox 162 and Safari 27.3 answer what stands here, but for a tenth of a pixel in a
//! text, and where a line beside a row says more.
const std = @import("std");
const testing = std.testing;
const html = @import("html");
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

fn open() !helpers.Page {
    const page = try helpers.Page.open();
    errdefer page.close();
    try page.run(@embedFile("sel667_settled.js"));
    return page;
}

fn expect(page: helpers.Page, source: []const u8, expected: []const u8) !void {
    const answer = try page.evaluate(source);
    defer testing.allocator.free(answer);
    errdefer std.debug.print("{s}\n", .{source});
    try testing.expectEqualStrings(expected, answer);
}

fn answers(source: []const u8, expected: []const u8) !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try open();
    defer page.close();
    try expect(page, source, expected);
}

fn hiddenPseudos() !void {
    // Wider than 100 px with it; hidden, and a child comes; the child goes; shown again, and a child comes. (Each ::before and ::after by `display` and by `content`, then a
    // ::marker by `content`.)
    try answers("settled.hidden_pseudos()", "true 58 29 154, true 58 29 77, true 58 29 154, true 58 29 77, true 58 29 77");
}

test "a pseudo-element that a rule hides has no room any more where a child comes before the next question (#1931)" {
    try helpers.onFreshThread(hiddenPseudos);
}

fn topLayer() !void {
    // In a popover, after what is above it has grown, and the same in a modal dialog.
    try answers("settled.top_layer()", "1 2 0 0, 1 2 0 0, 1 2 0 0, 1 2 0 0");
}

test "a fixed box in a popover or a modal dialog stands from the window, whatever holds fixed boxes around the element (#1240)" {
    try helpers.onFreshThread(topLayer);
}

fn italics() !void {
    // Italic, bold italic, bold, upright. The texts: a sentence, pairs that stand closer, the small letters, the capitals with the digits, letters with accents, Cyrillic, Greek.
    try answers("settled.italics()", "304.3 159 185.7 342.2 71.1 87.6 63.9 | 312 171.8 192 358.3 74.7 91.9 67.5 | 324.8 177.8 203.6 373.4 77.4 90 71.4 | 306.6 167.5 191.1 357.3 72.9 83.2 67");
}

test "a text in italic or bold italic Times is as wide as its own letters (#1239)" {
    try helpers.onFreshThread(italics);
}

fn tabs() !void {
    // Safari has whole pixels for a space of Arial, and so 35 for 35.6, 17 for 17.8 and 8 for 8.9; with letter- and word-spacing it has 19 for 37.8, for it leaves them out of
    // the stops, which CSS Text 3 4.2 has in them.
    try answers("settled.tabs()", "35.6 35.6 17.8 40 80 80 37.8 8.9");
}

test "a tab goes to the next stop, by tab-size as a number and as a length (#1238)" {
    try helpers.onFreshThread(tabs);
}

fn paths() !void {
    // The eighth, `border-box`, is where the direction changes: Firefox stands on the path at 280 190 40 20, before the corner that Chrome and Safari are behind.
    try answers("settled.paths()", "40 60 20 40 | 30 70 40 20 | 90 20 40 20 | 80 140 40 20 | 114 43 42 42 | 50 30 40 20 | 265 180 40 20 | 290 180 20 40 | 100 30 40 20");
}

test "a box is where its motion path puts it, along each kind of path (#1268)" {
    try helpers.onFreshThread(paths);
}

fn travels() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try open();
    defer page.close();
    try page.run("travel.begin();");
    try expect(page, "travel.to(0)", "40 10 20 40");
    try page.settle();
    try expect(page, "travel.said()", "true");
    const adapter = html.platform_state.of(page.browser.getRealm() orelse return error.NoRealm) orelse return error.NoPlatform;
    // (Each new place is a pass of the layout, in which no box is laid out.)
    const verifies = platform.adapter.setLayoutVerification(adapter, false);
    defer _ = platform.adapter.setLayoutVerification(adapter, verifies);
    const before = platform.adapter.layoutBoxLayouts(adapter);
    for ([_]struct { []const u8, []const u8, []const u8 }{
        .{ "travel.to(100)", "40 210 20 40", "nothing" },
        .{ "travel.to(500)", "40 1010 20 40", "false" },
        .{ "travel.to(250)", "40 510 20 40", "true" },
    }) |step| {
        try expect(page, step[0], step[1]);
        try page.settle();
        try expect(page, "travel.said()", step[2]);
    }
    try testing.expectEqual(before, platform.adapter.layoutBoxLayouts(adapter));
    // (Another width is laid out, and counted.)
    try expect(page, "travel.box.style.width = '60px'; travel.to(250)", "40 500 20 60");
    try testing.expect(platform.adapter.layoutBoxLayouts(adapter) > before);
}

test "an animation of offset-distance moves the box and an observer hears of it, and nothing is laid out for it (#1268)" {
    try helpers.onFreshThread(travels);
}
