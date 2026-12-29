//! What is at a point beside a round corner (CSS Borders 4 3.1: what clips "painting or event handling to the border, padding, or content edge must clip
//! to their respective curves"; GitHub #1199). A click in the corner of a round button went to the button, and one in the corner of a card to the picture
//! that the card clips.
//!
//! The rows are in sel667_corners.js, which a browser runs after sel667_above.js as it stands.
const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

fn corners() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(@embedFile("sel667_above.js"));
    try page.run(@embedFile("sel667_corners.js"));
    for ([_][]const u8{ "above(cornerRows)", "above(oneAxisRows)", "above(shapeRows)" }) |source| {
        const answer = try page.evaluate(source);
        defer testing.allocator.free(answer);
        testing.expectEqualStrings("ok", answer) catch |err| {
            std.debug.print("{s}\n", .{source});
            return err;
        };
    }
}

test "outside of a round corner's curve there is neither the box nor what it clips" {
    try helpers.onFreshThread(corners);
}

fn styled() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    // A corner is as round as the style says now, with nothing laid out for it.
    try page.run(
        \\document.body.innerHTML = '<style>* { margin: 0 } .round { border-radius: 50% }</style><button id=a style="border: 0; width: 100px; height: 100px"></button>';
        \\globalThis.at = (x, y) => document.elementFromPoint(x, y).localName;
    );
    for ([_][2][]const u8{
        .{ "at(5, 5)", "button" },
        .{ "a.className = 'round'; at(5, 5)", "body" },
        .{ "at(50, 50)", "button" },
        .{ "a.style.borderRadius = '0'; at(5, 5)", "button" },
        // (At 5, 5 the curve goes through the pixel: Chrome 160 and Safari 27.3 have the button there, Firefox 162 the body.)
        .{ "a.style.borderRadius = '20%'; at(4, 4)", "body" },
        .{ "at(10, 10)", "button" },
        .{ "a.style.width = '400px'; at(10, 3)", "body" },
        .{ "a.className = ''; a.style.borderRadius = ''; at(1, 1)", "button" },
    }) |case| {
        const source, const expected = case;
        errdefer std.debug.print("{s}\n", .{source});
        const got = try page.evaluate(source);
        defer testing.allocator.free(got);
        try testing.expectEqualStrings(expected, got);
    }
}

test "a corner is as round as the style says when somebody asks" {
    try helpers.onFreshThread(styled);
}
