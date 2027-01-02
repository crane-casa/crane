//! Lists of names that are asked while the compiler makes the bindings and the vtables: most of them the tables that codegen writes beside an interface, asked by a member's name.
//!
//! Each table is a list of names, or of rows that begin with one, and each of some fifteen thousand members asks a dozen of them. Walking a list costs the compiler
//! half a million instructions for each name of the same length that begins alike (`get_`, `set_on`, `call_`), since it runs `std.mem.eql` byte by byte: the
//! questions were about half of its work on a member (GitHub #2616). The names of an enum it has in a hash of its own, and `@hasField` is one look there. So a table
//! is made an enum's names once, and is asked as such.
//!
//! All of it is gone before any code is made.

const std = @import("std");

/// What a row is asked by.
const Key = enum {
    /// Its name: itself, or what it begins with.
    name,
    /// The function that a row of `Meta.methods` has behind its name.
    function,
    /// A function's name and the number of one of its arguments, which it begins with.
    argument,
};

/// An enum with the key of each row of `rows`, whose value is the place of the row.
fn Keys(comptime rows: anytype, comptime key: Key) type {
    comptime {
        if (rows.len == 0) return enum {};
        @setEvalBranchQuota(100_000);
        var names: [rows.len][]const u8 = undefined;
        var places: [rows.len]u16 = undefined;
        for (&names, &places, 0..) |*name, *place, i| {
            const row = rows[i];
            name.* = switch (key) {
                .name => if (@typeInfo(@TypeOf(row)) == .pointer) row else row[0],
                .function => row[1],
                .argument => argumentOf(row[0], row[1]),
            };
            place.* = i;
        }
        return @Enum(u16, .exhaustive, &names, &places);
    }
}

fn argumentOf(comptime function: []const u8, comptime index: usize) []const u8 {
    return function ++ [_]u8{ '#', '0' + index };
}

fn placeIn(comptime Places: type, comptime key: []const u8) ?comptime_int {
    return if (@hasField(Places, key)) @backingInt(@field(Places, key)) else null;
}

/// Whether `rows` has one for `name`.
// inline: the caller knows the answer while it is compiled.
pub inline fn has(comptime rows: anytype, comptime name: []const u8) bool {
    return comptime @hasField(Keys(rows, .name), name);
}

/// The place of the row for `name` in `rows`, if there is one. No name has two.
// inline: the caller knows the answer while it is compiled.
pub inline fn placeOf(comptime rows: anytype, comptime name: []const u8) ?comptime_int {
    return comptime placeIn(Keys(rows, .name), name);
}

/// The place of the row for argument `index` of `function` in `rows`, if there is one.
// inline: the caller knows the answer while it is compiled.
pub inline fn placeOfArgument(comptime rows: anytype, comptime function: []const u8, comptime index: usize) ?comptime_int {
    return comptime placeIn(Keys(rows, .argument), argumentOf(function, index));
}

/// The place of the row of `Meta.methods` whose function is `function`.
// inline: the caller knows the answer while it is compiled.
pub inline fn placeOfFunction(comptime rows: anytype, comptime function: []const u8) ?comptime_int {
    return comptime placeIn(Keys(rows, .function), function);
}

test "a row is found by its name, and by no other" {
    const testing = std.testing;
    const lists = .{
        .{ "call_fetch", "get_ready", "get_read" },
        [_][]const u8{ "call_fetch", "get_ready", "get_read" },
        .{ .{ "call_fetch", 1 }, .{ "get_ready", 2, "more" }, .{ "get_read", 4 } },
    };
    inline for (lists) |rows| {
        inline for (.{ "call_fetch", "get_ready", "get_read" }, 0..) |name, place| {
            try testing.expect(has(rows, name));
            try testing.expectEqual(place, comptime placeOf(rows, name).?);
        }
        inline for (.{ "", "get_rea", "get_ready_", "Call_fetch", "more" }) |name| {
            try testing.expect(!has(rows, name));
            try testing.expect(comptime placeOf(rows, name) == null);
        }
    }
    try testing.expect(!has(.{}, "get_ready"));
    const methods = .{ .{ "item", "call_item", 1 }, .{ "toString", "get_href", 0 } };
    try testing.expectEqual(1, comptime placeOfFunction(methods, "get_href").?);
    try testing.expect(comptime placeOfFunction(methods, "toString") == null);
    const arguments = .{ .{ "call_append", 1, "Node" }, .{ "call_append", 0, "Element" }, .{ "call_appen", 0, "Text" } };
    inline for (arguments, 0..) |row, place| try testing.expectEqual(place, comptime placeOfArgument(arguments, row[0], row[1]).?);
    try testing.expect(comptime placeOfArgument(arguments, "call_appen", 1) == null and placeOfArgument(arguments, "call_append", 2) == null);
}
