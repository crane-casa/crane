//! The marker that stands beside a list item is a part of the item: a click on the number, the bullet or the picture is one on the item (CSS Lists 3 3.5, CSS Pseudo-Elements 4; GitHub #1750), and
//! the marker says how large it is (CSSOM 1 9; GitHub #1292). It has no box of its own here, and a point on it was on whatever is behind.
//!
//! The rows are in sel667_beside_items.js, which a browser runs as it stands.
const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

/// As in Chrome 160, but that what is between a symbol or a picture and the item is the item's too, as in Firefox 162, and that three of them reach half a pixel further, for half of a
/// line's leading is not cut to whole pixels here (style.zig `leadingAbove`). In Firefox symbols are as wide as their glyphs; Safari 27.3 has other heights.
fn rows() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(@embedFile("sel667_beside_items.js"));
    const said = try page.evaluate("String(markerRows.length)");
    defer testing.allocator.free(said);
    var all: std.Io.Writer.Allocating = .init(testing.allocator);
    defer all.deinit();
    for (0..try std.fmt.parseInt(usize, said, 10)) |i| {
        var buffer: [32]u8 = undefined;
        try page.run(try std.fmt.bufPrint(&buffer, "placeItem({d})", .{i}));
        // (Its picture comes.)
        try page.settle();
        const row = try page.evaluate(try std.fmt.bufPrint(&buffer, "askItem({d})", .{i}));
        defer testing.allocator.free(row);
        try all.writer.print("{s}{s}", .{ if (i == 0) "" else "\n", row });
    }
    try testing.expectEqualStrings(
        \\disc: 1-20, 0-29, 8 30
        \\circle: 1-20, 0-29, 8 30
        \\square: 1-20, 0-29, 8 30
        \\decimal: 1-37, 0-29, 36 30
        \\upper-roman: 1-37, 0-29, 36 30
        \\string: 1-49, 0-29, 48 30
        \\content: 1-49, 0-29, 48 30
        \\no content: none, none, auto auto
        \\none: none, none, auto auto
        \\picture: 1-57, 0-29, 50 30
        \\high picture: 1-27, 0-68, 20 68
        \\picture as content: 1-50, 0-29, 50 30
        \\text and picture: 1-45, 0-48, 44 48
        \\large: 1-73, 0-49, 72 50
        \\small: 1-19, 12-24, 18 12
        \\two lines: 1-37, 0-29, 36 30
        \\a block first: 1-37, 20-49, 36 30
        \\nothing in it: 1-37, 0-29, 36 30
        \\paddings: 1-37, 13-42, 36 30
        \\from right to left: 1-37, 0-29, 36 30
        \\a disc at the right: 1-20, 0-29, 8 30
        \\a small disc: 1-14, none, 5 30
        \\a large disc: 1-32, 0-49, 14 50
        \\clipped by the item: none, none, 36 30
        \\in the item: none, none, auto auto
        \\not for a pointer: none, none, 8 30
    , all.written());
}

test "a point on the marker beside a list item is on the item, and the marker says how large it is" {
    try helpers.onFreshThread(rows);
}

/// The widths are those of Chrome 159 and Firefox 161 but for the last one: a `counter-reset` of `list-item` counts in Firefox, as in CSS Lists 3 4.6, and not in Chrome, which has 3 letters there.
fn numbers() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(@embedFile("sel667_beside_items.js"));
    const answer = try page.evaluate("numbersThen()");
    defer testing.allocator.free(answer);
    try testing.expectEqualStrings(
        \\nine: 3 true true false
        \\red: 3 true true false
        \\ten: 4 true true false
        \\from 991: 6 true true false
        \\its own: 3 true true false
        \\roman: 3 true true false
        \\nine again: 3 true true false
        \\ten again: 4 true true false
        \\one gone: 3 true true false
        \\reset: 5 true true false
    , answer);
}

test "the marker beside a list item is as wide as the number that the item has now" {
    try helpers.onFreshThread(numbers);
}

/// A pointer that moves beside a long list has the elements styled anew that it is on: their numbers are not counted again for that.
fn counted() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run("document.body.innerHTML = '<style>body { margin: 0 } ol { margin: 0; padding: 0 0 0 200px; font: 20px/30px monospace } .red { color: red }</style><ol id=list>' + '<li>x</li>'.repeat(300) + '</ol>'; globalThis.list = document.getElementById('list'); globalThis.on = (i) => document.elementFromPoint(190, 30 * i + 15) === list.children[i];");
    const first = try page.evaluate("String(on(3) && on(4))");
    defer testing.allocator.free(first);
    try testing.expectEqualStrings("true", first);
    const engine = @import("dom").style.engine.engineOf(page.browser.current_context.?.document_instance.?).?;
    const before = engine.rare.?.marker_text.?.counts;
    const all = try page.evaluate("(() => { let k = 0; for (let i = 0; i < 40; i++) { list.children[i % 15].classList.toggle('red'); k += on(i % 15); } return String(k); })()");
    defer testing.allocator.free(all);
    try testing.expectEqualStrings("40", all);
    try testing.expectEqual(before, engine.rare.?.marker_text.?.counts);
}

test "a point beside a list item counts the numbers of the list once, whatever color the items have" {
    try helpers.onFreshThread(counted);
}
