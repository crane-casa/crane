//! Lane bind621 (GitHub #1042): a property is found by its name in any case of letters, and by nothing that is not its name.
const std = @import("std");
const testing = std.testing;
const css = @import("css");
const properties = css.properties;

const Named = struct { name: []const u8, property: properties.Property };

/// Every property by its name. (A legacy name's is held to the others by properties.zig's own test.)
const all = names: {
    @setEvalBranchQuota(1_000_000);
    const longhands = std.enums.values(properties.Longhand);
    const shorthands = std.enums.values(properties.Shorthand);
    const legacy = properties.legacy_alias_names;
    var out: [longhands.len + shorthands.len + legacy.len]Named = undefined;
    for (longhands, 0..) |longhand, i| out[i] = .{ .name = longhand.name(), .property = .{ .longhand = longhand } };
    for (shorthands, longhands.len..) |shorthand, i| out[i] = .{ .name = shorthand.name(), .property = .{ .shorthand = shorthand } };
    for (legacy, longhands.len + shorthands.len..) |name, i| out[i] = .{ .name = name, .property = properties.lookup(name).? };
    break :names out;
};

/// Those with so many letters, one list for each number.
const of_length = lists: {
    @setEvalBranchQuota(1_000_000);
    var out: [64][]const Named = undefined;
    for (all) |one| std.debug.assert(one.name.len < out.len);
    for (&out, 0..) |*list, length| {
        var those: []const Named = &.{};
        for (all) |one| if (one.name.len == length) {
            those = those ++ .{one};
        };
        list.* = those;
    }
    break :lists out;
};

/// What `lookup` said before it had a table: each name of that length after the other, letter by letter.
fn plainly(text: []const u8) ?properties.Property {
    if (text.len >= of_length.len) return null;
    for (of_length[text.len]) |*one| if (std.ascii.eqlIgnoreCase(one.name, text)) return one.property;
    return null;
}

test "a name with any byte in each letter's place is the property of that name, or none" {
    // One name of each length that a property's has: its first eight and last eight letters are read at once, and what is between them.
    var length: usize = 1;
    var seen: usize = 0;
    while (length <= 40) : (length += 1) {
        const name = nameOfLength(length) orelse continue;
        seen += 1;
        var text: [48]u8 = undefined;
        for (0..length) |at| for (0..256) |c| {
            @memcpy(text[0..length], name);
            text[at] = @intCast(c);
            try testing.expectEqual(plainly(text[0..length]), properties.lookup(text[0..length]));
        };
        for (0..length) |shorter| try testing.expectEqual(plainly(name[0..shorter]), properties.lookup(name[0..shorter]));
        for (0..256) |c| {
            @memcpy(text[0..length], name);
            text[length] = @intCast(c);
            try testing.expectEqual(plainly(text[0 .. length + 1]), properties.lookup(text[0 .. length + 1]));
        }
    }
    try testing.expect(seen > 20);
    try testing.expectEqual(@as(?properties.Property, null), properties.lookup(&@as([200]u8, @splat('a'))));
}

fn nameOfLength(length: usize) ?[]const u8 {
    for (&all) |*one| if (one.name.len == length) return one.name;
    return null;
}

test "every property is found by its name, in lower case and in upper case" {
    for (&all) |*one| {
        var upper: [64]u8 = undefined;
        try testing.expectEqual(one.property, properties.lookup(one.name).?);
        try testing.expectEqual(one.property, properties.lookup(std.ascii.upperString(&upper, one.name)).?);
        try testing.expectEqualStrings(one.name, properties.nameOf(one.name).?);
        try testing.expect(properties.nameOf(upper[0..one.name.len]) == null);
    }
    for ([_][]const u8{ "", "-", "--", "--color", "colour", "margin top", "margin\rtop", "margin_top", "color ", " color", "\x03olor", "c\u{f6}lor" }) |name|
        try testing.expectEqual(@as(?properties.Property, null), properties.lookup(name));
}
