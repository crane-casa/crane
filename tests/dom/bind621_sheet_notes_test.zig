//! Lane bind621 (GitHub #1011): what a sheet notes of its rules, that none declares a transition or an animation, is what they say.
//!
//! `all` stands for every property, transition-* and animation-* with them, and a rule that has it says so. The text of a sheet that is not read yet does not:
//! the note was taken from it, and the rules said another thing once they were made (css/css-viewport/zoom/computed-initial.html, html/semantics/
//! forms/the-select-element/customizable-select/all-revert-crash.html).
const std = @import("std");
const testing = std.testing;
const dom = @import("dom");
const SheetRecord = dom.style.SheetRecord;

test "a sheet with `all` in it may animate, and what its text says before it is read is not kept" {
    for ([_][]const u8{
        ".a { all: initial }",
        "@media all { .a { all: revert } }",
        ".a { color: red; .b & { ALL : unset } }",
        "@layer x { @supports (color: red) { .a { color: red;all: inherit!important } } }",
        // The text does not say it, nor a comment.
        ".a { \\61nimation-name: x }",
        ".a { all/**/: initial }",
    }) |text| {
        errdefer std.debug.print("{s}\n", .{text});
        const sheet = try SheetRecord.create(testing.allocator, text, .{});
        defer sheet.unref();
        _ = sheet.says(.{ .animates = true }).animates;
        try testing.expect(!sheet.unsaid.animates);
        _ = try sheet.rulesWith(.{ .allocator = testing.allocator });
        try testing.expect(sheet.says(.{ .animates = true }).animates);
    }
}

test "a sheet that animates nothing notes it when its rules say so" {
    const sheet = try SheetRecord.create(testing.allocator, ".a { color: red } .all { overflow: auto } @media all { all { white-space: nowrap } }", .{});
    defer sheet.unref();
    try testing.expect(!sheet.says(.{ .animates = true }).animates);
    try testing.expect(!sheet.unsaid.animates);
    _ = try sheet.rulesWith(.{ .allocator = testing.allocator });
    try testing.expect(!sheet.says(.{ .animates = true }).animates);
    try testing.expect(sheet.unsaid.animates);
}
