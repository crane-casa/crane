//! `inherit` on an element that a slot of the user agent's stands between and its parent: a details has one for its first summary and one
//! for the rest (HTML 15.5.5), a select, an optgroup and an option have one for all that is in them (15.5.16). An element inherits from its
//! slot (CSS Shadow 1 4.1), on which a property that is not inherited by itself has its initial value (GitHub #1701, #1525).
//!
//! slot_inheritance.js asks: a table, held against what Chrome 160, Firefox 162 and Safari 27.3 all say of it
//! (slot_inheritance_three_browsers.txt); what the text says of an optgroup and an option, where they differ; and every property, held
//! against a host whose shadow tree is written as HTML writes that of a details (372 properties in Chrome, 316 in Firefox, 334 in Safari,
//! none of them otherwise).
const std = @import("std");
const helpers = @import("edges_node_holders_helpers.zig");

const a = std.testing.allocator;
const library = @embedFile("slot_inheritance.js");
const of_three_browsers = @embedFile("slot_inheritance_three_browsers.txt");

fn hold(page: helpers.Page, script: []const u8, text: []const u8) !void {
    const said = try page.evaluate(script);
    defer a.free(said);
    var failed: usize = 0;
    var lines = std.mem.splitScalar(u8, said, '\n');
    var wanted = std.mem.splitScalar(u8, std.mem.trimEnd(u8, text, "\n"), '\n');
    while (wanted.next()) |want| {
        const got = lines.next() orelse return error.TestUnexpectedResult;
        if (std.mem.eql(u8, got, want)) continue;
        failed += 1;
        std.debug.print("{s}\n   not: {s}\n", .{ got, want });
    }
    try std.testing.expect(lines.next() == null);
    try std.testing.expectEqual(@as(usize, 0), failed);
}

fn table() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(library);
    try hold(page, "table()", of_three_browsers);
}

test "what is in a details and in a select inherits from the slot that it is in" {
    try helpers.onFreshThread(table);
}

fn ofTheText() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(library);
    // Chrome 160 says the same of all five, Safari 27.3 of the first, and Firefox 162 of none.
    try hold(page, "ofTheText()",
        \\option in an optgroup | content-box 0px 1 1 z f
        \\legend in an optgroup | content-box 0px 1 1 z f
        \\option in an optgroup alone | content-box 0px 1 1 z f
        \\span in an option | content-box 0px 1 1 z f
        \\span in an option alone | content-box 0px 1 1 z f
    );
}

test "and what is in an optgroup and in an option" {
    try helpers.onFreshThread(ofTheText);
}

fn everyProperty() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(library);
    const wrong = try page.evaluate("globalThis.every = everyProperty(); every.wrong.join('\\n')");
    defer a.free(wrong);
    try std.testing.expectEqualStrings("", wrong);
    const asked = try page.evaluate("String(every.asked > 300)");
    defer a.free(asked);
    try std.testing.expectEqualStrings("true", asked);
}

test "every property of a details' child is that of a child whose slot is written by hand" {
    try helpers.onFreshThread(everyProperty);
}
