//! Lane bind621 (GitHub #1042): a property is found by its name in any case of letters, and by nothing that is not its name.
const std = @import("std");
const testing = std.testing;
const css = @import("css");
const properties = css.properties;
const NameTable = css.name_table.NameTable;

/// What `lookup` said before it had a table: the name in lower case, letter by letter.
fn plainly(names: []const []const u8, text: []const u8) ?usize {
    for (names, 0..) |name, i| if (std.ascii.eqlIgnoreCase(name, text)) return i;
    return null;
}

test "a name is found in any case, and one letter off it is not" {
    const names = [_][]const u8{ "a", "to", "top", "left", "color", "bottom", "z-index", "position", "font-size", "margin-top", "-webkit-box-shadow", "border-bottom-right-radius", "scroll-margin-inline-start-and-more-now" };
    const table: NameTable(usize, 40) = comptime table: {
        var list: [names.len]struct { []const u8, usize } = undefined;
        for (names, 0..) |name, i| list[i] = .{ name, i };
        break :table .of(list);
    };
    for (names, 0..) |name, i| {
        var text: [48]u8 = undefined;
        try testing.expectEqual(@as(?usize, i), table.get(name));
        try testing.expectEqual(@as(?usize, i), table.get(std.ascii.upperString(&text, name)));
        // Every byte in each letter's place, and one letter more and one less.
        for (0..name.len) |at| for (0..256) |c| {
            @memcpy(text[0..name.len], name);
            text[at] = @intCast(c);
            try testing.expectEqual(plainly(&names, text[0..name.len]), table.get(text[0..name.len]));
        };
        for (0..name.len) |len| try testing.expectEqual(plainly(&names, name[0..len]), table.get(name[0..len]));
        for (0..256) |c| {
            @memcpy(text[0..name.len], name);
            text[name.len] = @intCast(c);
            try testing.expectEqual(plainly(&names, text[0 .. name.len + 1]), table.get(text[0 .. name.len + 1]));
        }
    }
    try testing.expectEqual(@as(?usize, null), table.get(""));
    try testing.expectEqual(@as(?usize, null), table.get(&@as([200]u8, @splat('a'))));
}

test "every property is found by its name, in lower case and in upper case" {
    for (std.enums.values(properties.Longhand)) |longhand| try found(longhand.name(), .{ .longhand = longhand });
    for (std.enums.values(properties.Shorthand)) |shorthand| try found(shorthand.name(), .{ .shorthand = shorthand });
    for (properties.legacy_alias_names) |name| try testing.expect(properties.lookup(name) != null);
    for ([_][]const u8{ "", "-", "--", "--color", "colour", "margin top", "margin\rtop", "margin_top", "color ", " color", "\x03olor", "c\u{f6}lor" }) |name|
        try testing.expectEqual(@as(?properties.Property, null), properties.lookup(name));
}

fn found(name: []const u8, property: properties.Property) !void {
    var upper: [64]u8 = undefined;
    // (A legacy name may stand for another.)
    const by_name = properties.lookup(name) orelse return error.NoSuchProperty;
    try testing.expectEqual(property, by_name);
    try testing.expectEqual(by_name, properties.lookup(std.ascii.upperString(&upper, name)).?);
}
