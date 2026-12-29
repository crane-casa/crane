//! A custom property whose text has a string that a line's end breaks off (GitHub #2255).
//!
//! A string ends with its quotation mark. One that a line's end comes before is no string (CSS Syntax 3 4.3.5, "Consume a string token": a
//! bad-string token), and a value with one is none (7.2, `<declaration-value>`): the declaration is dropped. One that the text's own end comes
//! before is a string. An escaped quotation mark in a name opens none (4.3.7, "Consume an escaped code point"), so the mark behind it may be
//! the lone one.
//!
//! The walk that reads such a value once said so. The Debug build's comparison beside it asked for the text without the white space at its
//! end, where the lone mark is at the end of the text, and stopped the process.
//!
//! Chrome 160 and Firefox 162 keep and drop the same ones (wpt-results/lanes/cmds1/t45-brokenstring/evidence).

const std = @import("std");
const testing = std.testing;
const css = @import("css");
const DeclarationBlock = css.declarations.DeclarationBlock;

const Case = struct { value: []const u8, kept: bool };

const cases = [_]Case{
    // What the browsers were asked, and the text that the random test of bst598_var_parse_test.zig made.
    .{ .value = "\u{e9}\\\"a b\"\n", .kept = false },
    .{ .value = "a \"b\n", .kept = false },
    .{ .value = "\u{e9}\\\"a b\\\"\n", .kept = true },
    .{ .value = "a \"b\"\n", .kept = true },
    // Each end of a line, and white space or a comment on either side of it.
    .{ .value = "a \"b\r", .kept = false },
    .{ .value = "a \"b\r\n", .kept = false },
    .{ .value = "a \"b\x0c", .kept = false },
    .{ .value = "a \"b  \n\t ", .kept = false },
    .{ .value = "a \"b\n/* c */ ", .kept = false },
    .{ .value = "a 'b\n", .kept = false },
    .{ .value = "a \"\n", .kept = false },
    // An escaped end of a line is part of the string.
    .{ .value = "a \"b\\\n\"\n", .kept = true },
    .{ .value = "a \"b\\\n\n", .kept = false },
};

/// Whether `text`, a value that a script writes, is one.
fn isValue(text: []const u8) !bool {
    const value = try css.custom_properties.parse(.{ .allocator = testing.allocator }, text) orelse return false;
    value.release();
    return true;
}

test "cmds1 broken string: a custom property is dropped where a line's end breaks off a string in it, and nowhere else" {
    for (cases) |case| {
        errdefer std.debug.print("{f}\n", .{std.json.fmt(case.value, .{})});
        var buffer: [96]u8 = undefined;
        var block = try DeclarationBlock.parse(.{ .allocator = testing.allocator }, try std.fmt.bufPrint(&buffer, "--x: {s}; --y: 1", .{case.value}));
        defer block.deinit();
        try testing.expectEqual(case.kept, block.getCustom("--x") != null);
        try testing.expect(block.getCustom("--y") != null);
        try testing.expectEqual(case.kept, try isValue(case.value));
        try testing.expectEqual(case.kept, css.rules.isDeclarationValue(case.value));
    }
}

test "cmds1 broken string: one that the text's own end comes before is a string, with nothing or white space behind it" {
    for ([_][]const u8{ "\u{e9}\\\"a b\"", "a \"b", "a \"b  ", "a '" }) |text| {
        errdefer std.debug.print("{s}\n", .{text});
        try testing.expect(try isValue(text));
        try testing.expect(css.rules.isDeclarationValue(text));
    }
}
