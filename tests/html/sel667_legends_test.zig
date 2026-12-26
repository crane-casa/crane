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

fn scrolls() !void {
    try expectAnswer("legendScrolls()",
        \\0 15,0 15,30 legend fieldset fieldset fieldset div fieldset
        \\17 15,0 15,13 legend fieldset div div div fieldset
        \\75 15,0 15,-45 legend fieldset div div fieldset fieldset
        \\120 120 legend
    );
}

test "a fieldset that scrolls or clips leaves its legend where it is" {
    try helpers.onFreshThread(scrolls);
}

fn texts() !void {
    try expectAnswer("legendTexts()",
        \\["XX\n\none","one\ntwo\nthree"]
    );
}

test "the text of a fieldset has its legend where the document has it" {
    try helpers.onFreshThread(texts);
}

fn displays() !void {
    try expectAnswer("legendDisplays()",
        \\inline: inline "one\ntwo"
        \\inline-block: inline-block "one\ntwo"
        \\inline-flex: inline-flex "one\ntwo"
        \\inline-grid: inline-grid "one\ntwo"
        \\inline-table: inline-table "one\ntwo"
        \\table-cell: table-cell "one\ntwo"
        \\table-row: table-row "one\ntwo"
        \\ruby: ruby "one\ntwo"
        \\flex: flex "one\ntwo"
        \\list-item: list-item "one\ntwo"
        \\contents: contents "onetwo"
        \\none: none "two"
        \\the second: inline "zero\naonetwo"
        \\the second, behind one that floats: inline "zero\na\none\ntwo"
        \\behind a text: inline "a\none\ntwo"
        \\it floats: block "a\none\ntwo"
        \\in a div: inline "aonetwo"
        \\on the line
    );
}

test "a legend has the display that the page gives it, and is a block where a fieldset has it on its border alone" {
    try helpers.onFreshThread(displays);
}

fn observed() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(@embedFile("sel667_shared_rules.js"));
    try page.run(@embedFile("sel667_legends.js"));
    try page.run("legendObserved().then((said) => { globalThis.said = said; });");
    try page.settle();
    const answer = try page.evaluate("said");
    defer testing.allocator.free(answer);
    try testing.expectEqualStrings("10 10 570 35 35 65", answer);
}

test "a ResizeObserver hears of a fieldset's height with the room of its legend in it" {
    try helpers.onFreshThread(observed);
}
