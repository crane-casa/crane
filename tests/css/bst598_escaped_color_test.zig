//! A color that a declaration spells with an escape (GitHub #766's follow-up,
//! found by quirks/hashless-hex-color/quirks.html). The color parser decodes
//! the word, so what it stands for is asked of the decoded word:
//! - a <named-color> keeps its keyword, as one written plainly does;
//! - a hashless hex color, which only a document in quirks mode has (Quirks
//!   3.1), has no keyword and keeps its numbers. An invariant took every
//!   escaped word the parser read for a name, and ended the browser there;
//! - where the quirk does not hold the same word is no color at all.

const std = @import("std");
const css = @import("css");
const testing = std.testing;

const Row = struct {
    property: []const u8 = "color",
    input: []const u8,
    /// What the declaration holds in quirks mode, and out of it; null: it is
    /// refused.
    quirks: ?[]const u8,
    standards: ?[]const u8,
};

const rows = [_]Row{
    .{ .input = "\\31 23", .quirks = "rgb(17, 34, 51)", .standards = null },
    .{ .input = "\\61 bc", .quirks = "rgb(170, 187, 204)", .standards = null },
    .{ .input = "\\41 BC", .quirks = "rgb(170, 187, 204)", .standards = null },
    .{ .input = "\\000061abbcc", .quirks = "rgb(170, 187, 204)", .standards = null },
    .{ .property = "background-color", .input = "\\31 ab", .quirks = "rgb(17, 170, 187)", .standards = null },
    // Not one of the quirk's properties.
    .{ .property = "caret-color", .input = "\\61 bc", .quirks = null, .standards = null },
    // Too long and too short for the quirk, and no name.
    .{ .input = "\\61 bcd", .quirks = null, .standards = null },
    .{ .input = "\\61 b", .quirks = null, .standards = null },
    // Names.
    .{ .input = "\\72 ed", .quirks = "red", .standards = "red" },
    .{ .input = "R\\65 d", .quirks = "red", .standards = "red" },
    .{ .input = "tr\\61nsparent", .quirks = "transparent", .standards = "transparent" },
};

fn holds(row: Row, quirks: bool) !void {
    var block = css.declarations.DeclarationBlock.init(testing.allocator);
    defer block.deinit();
    const set = try block.setProperty(.{ .allocator = testing.allocator, .quirks = quirks }, row.property, row.input, "");
    const expected = (if (quirks) row.quirks else row.standards) orelse return testing.expect(!set);
    try testing.expect(set);
    var text: std.ArrayList(u8) = .empty;
    defer text.deinit(testing.allocator);
    try block.getPropertyValue(row.property, &text);
    try testing.expectEqualStrings(expected, text.items);
}

test "a color written with an escape is what its decoded word is: a name, a hashless hex color in quirks mode, or none" {
    for (rows) |row| for ([_]bool{ true, false }) |quirks| holds(row, quirks) catch |err| {
        std.debug.print("{s}: {s}, quirks {}\n", .{ row.property, row.input, quirks });
        return err;
    };
}
