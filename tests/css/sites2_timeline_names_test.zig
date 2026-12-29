//! What an element says of the timelines that it names (Scroll-driven Animations 1: `scroll-timeline`, `view-timeline`, `timeline-scope`; GitHub #1657). The rows are those of the web tests, which
//! Chrome 160, Firefox 162 and Safari 27.3 pass, all of them; `timeline-scope: all` Chrome does not have.
const std = @import("std");
const css = @import("css");
const testing = std.testing;

/// `specified` null: no value of the property. `computed` null: as specified.
fn check(name: []const u8, input: []const u8, specified: ?[]const u8, computed: ?[]const u8) !void {
    errdefer std.debug.print("{s}: {s}\n", .{ name, input });
    var block = css.declarations.DeclarationBlock.init(testing.allocator);
    defer block.deinit();
    try testing.expectEqual(specified != null, try block.setProperty(.{ .allocator = testing.allocator }, name, input, ""));
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(testing.allocator);
    try block.getPropertyValue(name, &out);
    try testing.expectEqualStrings(specified orelse "", out.items);
    if (specified == null) return;
    const style = try css.cascade.cascade(.{ .allocator = testing.allocator, .parent = null }, &.{.{ .block = &block, .source = .{ .origin = .author } }});
    defer style.destroy();
    out.clearRetainingCapacity();
    switch (css.properties.lookup(name).?) {
        .longhand => |l| {
            try style.serializeResolved(l, &out, testing.allocator);
            try testing.expectEqualStrings(computed orelse specified.?, out.items);
        },
        .shorthand => {},
    }
}

test "the names, the axes and the insets are lists" {
    for ([_][]const u8{ "scroll-timeline-name", "view-timeline-name" }) |name| {
        for ([_][]const u8{ "none", "--abc", "--aBc", "--foo, --bar", "none, none", "--a, none, --b" }) |text| try check(name, text, text, null);
        for ([_][]const u8{ "auto", "abc", "10px", "--foo --bar", "\"foo\"", "#fefefe", "--a,", "--" }) |text| try check(name, text, null, null);
    }
    for ([_][]const u8{ "scroll-timeline-axis", "view-timeline-axis" }) |name| {
        for ([_][]const u8{ "block", "inline", "x", "y", "block, y, x, inline", "inline, inline" }) |text| try check(name, text, text, null);
        for ([_][]const u8{ "abc", "auto", "none", "block inline", "block / inline" }) |text| try check(name, text, null, null);
    }
    for ([_][2][]const u8{ .{ "1px", "1px" }, .{ "1px 2px, 3px 4px", "1px 2px, 3px 4px" }, .{ "1px auto, auto 4px", "1px auto, auto 4px" }, .{ "1px 1px, 2px 3px", "1px, 2px 3px" }, .{ "auto auto, auto auto", "auto, auto" }, .{ "auto", "auto" } }) |row| try check("view-timeline-inset", row[0], row[1], null);
    try check("view-timeline-inset", "calc(1px + 1em) 2px", "calc(1em + 1px) 2px", "17px 2px");
    for ([_][]const u8{ "none", "1px 2px 3px", "auto auto auto", "1px / 2px", "1" }) |text| try check("view-timeline-inset", text, null, null);
    for ([_][]const u8{ "none", "all", "--abc", "--foo, --bar", "--auto" }) |text| try check("timeline-scope", text, text, null);
    for ([_][]const u8{ "none, --abc", "all, --abc", "--abc, all", "abc", "auto", "10px" }) |text| try check("timeline-scope", text, null, null);
}

test "the shorthands say the name first, and leave out what is initial" {
    for ([_][2][]const u8{ .{ "none block", "none" }, .{ "none inline", "none inline" }, .{ "--abc x", "--abc x" }, .{ "--inline block", "--inline" }, .{ "--a inline, --b block, --c y", "--a inline, --b, --c y" } }) |row| try check("scroll-timeline", row[0], row[1], null);
    for ([_][]const u8{ "", "--abc --abc", "block none", "inline --abc", "default", ",", "--abc 1px" }) |text| try check("scroll-timeline", text, null, null);
    for ([_][2][]const u8{ .{ "--abcd block auto auto", "--abcd" }, .{ "--abcd inline 1px 2px", "--abcd inline 1px 2px" }, .{ "--abcd 1px 2px inline", "--abcd inline 1px 2px" }, .{ "--abcd block 1px 1px", "--abcd 1px" }, .{ "--a inline, --b block, --c y", "--a inline, --b, --c y" } }) |row| try check("view-timeline", row[0], row[1], null);
    for ([_][]const u8{ "--abc --abc", "block none", "none none", "auto", "--abc 500kg", "--abc red red" }) |text| try check("view-timeline", text, null, null);
}

// https://github.com/w3c/csswg-drafts/issues/13500
test "longhands of other lengths make no shorthand" {
    for ([_][4][]const u8{
        .{ "--a, --b", "inline, block", "1px 2px, 3px 3px", "--a inline 1px 2px, --b 3px" },
        .{ "--a, --b", "inline, inline", "auto, auto, auto", "" },
        .{ "--a, --b, --c", "inline, inline", "auto, auto", "" },
    }) |row| {
        var block = css.declarations.DeclarationBlock.init(testing.allocator);
        defer block.deinit();
        for ([_][]const u8{ "view-timeline-name", "view-timeline-axis", "view-timeline-inset" }, row[0..3]) |name, text| _ = try block.setProperty(.{ .allocator = testing.allocator }, name, text, "");
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(testing.allocator);
        try block.getPropertyValue("view-timeline", &out);
        try testing.expectEqualStrings(row[3], out.items);
    }
}
