//! Where a mark stands on the letter before it, as its font says (`GPOS`, the features `mark` and `mkmk`: lookup types 4, 5 and 6): each of the two has a point, and the one lies on the other. So an
//! accent stands over a wide letter and a narrow one, a vowel of Hebrew, Arabic or Thai in the place that is its own, and a second one over the first.
//!
//! The features of all scripts are read alike: which of a font's letters have such points no two scripts say differently. (APPROXIMATION: a point that moves on the axes of a variable font stands where
//! the font has it by itself.)

const std = @import("std");
const bytes = @import("bytes.zig");
const Ligatures = @import("ligatures.zig").Ligatures;
const u16At = bytes.u16At;
const i16At = bytes.i16At;

pub const On = enum {
    letter,
    /// Another mark.
    mark,

    fn tag(self: On) *const [4]u8 {
        return switch (self) {
            .letter => "mark",
            .mark => "mkmk",
        };
    }
};

/// How far to the right and up of the origin of glyph `base` that of `mark` is, in the font's units. Null: the font says nothing of the two.
pub fn placeOf(gpos: []const u8, base: u16, mark: u16, on: On) ?[2]i32 {
    return find(gpos, base, mark, on) catch null;
}

fn find(gpos: []const u8, base: u16, mark: u16, on: On) bytes.Error!?[2]i32 {
    const features = try bytes.from(gpos, try u16At(gpos, 6));
    const lookups = try bytes.from(gpos, try u16At(gpos, 8));
    var out: ?[2]i32 = null;
    // (Of several lookups the last one says it.)
    var last: usize = 0;
    for (0..try u16At(features, 0)) |i| {
        const record = try bytes.some(features, 2 + 6 * i, 6);
        if (!std.mem.eql(u8, record[0..4], on.tag())) continue;
        const feature = try bytes.from(features, try u16At(record, 4));
        for (0..try u16At(feature, 2)) |j| {
            const number: usize = try u16At(feature, 4 + 2 * j);
            if (out != null and number <= last) continue;
            const lookup = try bytes.from(lookups, try u16At(lookups, 2 + 2 * number));
            if (try inLookup(lookup, base, mark)) |place| {
                out = place;
                last = number;
            }
        }
    }
    return out;
}

fn inLookup(lookup: []const u8, base: u16, mark: u16) bytes.Error!?[2]i32 {
    const said = try u16At(lookup, 0);
    for (0..try u16At(lookup, 4)) |i| {
        var table = try bytes.from(lookup, try u16At(lookup, 6 + 2 * i));
        var kind = said;
        if (kind == 9) {
            kind = try u16At(table, 2);
            table = try bytes.from(table, try bytes.u32At(table, 4));
        }
        if (kind < 4 or kind > 6 or try u16At(table, 0) != 1) continue;
        const its = try Ligatures.covered(try bytes.from(table, try u16At(table, 2)), mark) orelse continue;
        const under = try Ligatures.covered(try bytes.from(table, try u16At(table, 4)), base) orelse continue;
        const classes: usize = try u16At(table, 6);
        const marks = try bytes.from(table, try u16At(table, 8));
        const bases = try bytes.from(table, try u16At(table, 10));
        if (its >= try u16At(marks, 0) or under >= try u16At(bases, 0)) continue;
        const class: usize = try u16At(marks, 2 + 4 * its);
        if (class >= classes) return error.BadFont;
        // (Of a ligature the last part has it: APPROXIMATION, for which part a mark is of is known before they are joined alone.)
        const rows = if (kind == 5) try bytes.from(bases, try u16At(bases, 2 + 2 * under)) else bases;
        const row = if (kind == 5) (std.math.sub(usize, try u16At(rows, 0), 1) catch continue) else under;
        const there = try u16At(rows, 2 + 2 * (row * classes + class));
        if (there == 0) continue;
        const a = try pointAt(rows, there);
        const b = try pointAt(marks, try u16At(marks, 4 + 4 * its));
        return .{ a[0] - b[0], a[1] - b[1] };
    }
    return null;
}

fn pointAt(table: []const u8, at: usize) bytes.Error![2]i32 {
    return .{ try i16At(table, at + 2), try i16At(table, at + 4) };
}

test "a mark's place is where its point lies on the letter's, and on another mark's by the other feature" {
    var room: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer room.deinit();
    const Bytes = @import("made_fonts.zig").Bytes;
    var gpos: Bytes = .{ .arena = room.allocator() };
    // A header without scripts, two features and two lookups, the second one behind an extension, and both of one table.
    try gpos.int(u16, &.{ 1, 0, 0, 10, 36, 2 });
    try gpos.put("mark");
    try gpos.int(u16, &.{14});
    try gpos.put("mkmk");
    try gpos.int(u16, &.{ 20, 0, 1, 0, 0, 1, 1 });
    try gpos.int(u16, &.{ 2, 6, 14, 4, 0, 1, 24, 9, 0, 1, 8, 1, 6 });
    try gpos.int(u32, &.{8});
    // Marks 20 and 21 on letters 5 to 7, of two classes: letter 6 has a point for the first one alone.
    try gpos.int(u16, &.{ 1, 12, 20, 2, 30, 52, 1, 2, 20, 21, 2, 1, 5, 7, 0 });
    try gpos.int(u16, &.{ 2, 0, 10, 1, 16 });
    try gpos.int(i16, &.{ 1, 100, 500, 1, 90, -10 });
    try gpos.int(u16, &.{ 3, 14, 20, 14, 0, 14, 20 });
    try gpos.int(i16, &.{ 1, 300, 700, 1, 280, 0 });
    const all = gpos.all.items;
    for ([_]On{ .letter, .mark }) |on| {
        try std.testing.expectEqual(@as(?[2]i32, .{ 200, 200 }), placeOf(all, 5, 20, on));
        try std.testing.expectEqual(@as(?[2]i32, .{ 190, 10 }), placeOf(all, 7, 21, on));
        for ([_][2]u16{ .{ 6, 21 }, .{ 8, 20 }, .{ 5, 22 } }) |pair| try std.testing.expectEqual(@as(?[2]i32, null), placeOf(all, pair[0], pair[1], on));
        // However it is cut off, nothing but nothing comes of it.
        for (0..all.len) |end| _ = placeOf(all[0..end], 7, 21, on);
    }
}
