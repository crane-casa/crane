//! Letters that are joined to those beside them: Arabic's, Syriac's and N'Ko's (Unicode 9.2, "Arabic Cursive Joining"). Each has up to four shapes, by whether it is joined to the letter before it and to
//! the one behind it; a font has them as single substitutions (`GSUB` `isol`, `fina`, `init`, `medi`), and some two letters as one that none may do without (`rlig`: a lam and an alef).
//!
//! The types are those of https://www.unicode.org/Public/18.0.0/ucd/ArabicShaping.txt (SHA256 8ccde4ebd070500a68e8bcb9d5514522fb0bebe57b9ebad3ff925b8e1e669f83), and `T` for each mark that it does
//! not list ("those that are not explicitly listed and that are of General Category Mn, Me, or Cf have joining type T"), read with a script that is kept in no commit.
//! Copyright (c) 2026 Unicode, Inc. Unicode and the Unicode Logo are registered trademarks of Unicode, Inc. in the U.S. and other countries. For terms of use and license, see
//! https://www.unicode.org/terms_of_use.html

const std = @import("std");
const Font = @import("font.zig").Font;
const Ligatures = @import("ligatures.zig").Ligatures;
const Ligature = @import("ligatures.zig").Ligature;
const Substitutes = @import("substitutes.zig").Substitutes;
const Allocator = std.mem.Allocator;

const Row = struct { first: u21, types: []const u8 };

/// A letter for each character: `R` joins the one before it, `L` the one behind it, `D` both, `C` both and looks no other way, `T` is seen through, `U` joins none. (`.`: nobody has said.)
const rows = [_]Row{
    .{ .first = 0x600, .types = "" ++
        "UUUUUU..U..U....TTTTTTTTTTT.T...DURRRRDRDRDDDDDRRRRDDDDDDDDDDDDD" ++
        "CDDDDDDDRDDTTTTTTTTTTTTTTTTTTTTT..............DDTRRRURRRDDDDDDDD" ++
        "DDDDDDDDRRRRRRRRRRRRRRRRRRDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDD" ++
        "RDDRRRRRRRRRDRDRDDRR.RTTTTTTTU.TTTTTT..TT.TTTTRR..........DDD..D" },
    .{ .first = 0x710, .types = "" ++
        "RTDDDRRRRRDDDDRDDDDDDDDDRDRDRDDRTTTTTTTTTTTTTTTTTTTTTTTTTTT..RDD" ++
        "DDDDDDDDDRRRDDDDDDDDDDDDDDDRRDDDDRDRRDDDRRDDDDDD" },
    .{ .first = 0x860, .types = "" ++
        "DUDDDDURDRR.....RRRRRRRRRRRRRRRRRRRCCCDUUDDDDDRDUU.....TTTTTTTTT" ++
        "DDDDDDDDDDRRRURDDRRDDDDDDRDDDDDDDDDDDDDDD.TTTTTTTTTTTTTTTTTTTTTT" ++
        "TTUTTTTTTTTTTTTTTTTTTTTTTTTTTTTT" },
};

/// Whether `character` may be joined to another, or stands among such: nearly no text has one, and who asks does so of each letter.
pub inline fn isJoining(character: u21) bool {
    // inline: a line's measure asks this of each letter behind ASCII
    return character -% 0x600 < 0x300;
}

fn typeOf(character: u21) u8 {
    if (character == 0x200D) return 'C';
    for (rows) |row| if (character >= row.first and character - row.first < row.types.len) return row.types[character - row.first];
    return if (character >= 0x300 and character < 0x370) 'T' else 'U';
}

/// Whether what is beside `character` is joined, or not, as if it was not there.
pub fn isTransparent(character: u21) bool {
    return typeOf(character) == 'T';
}

/// Whether `before` and `after` are joined, which stand beside one another but for marks.
pub fn joins(before: u21, after: u21) bool {
    return switch (typeOf(before)) {
        'D', 'L', 'C' => switch (typeOf(after)) {
            'D', 'R', 'C' => true,
            else => false,
        },
        else => false,
    };
}

pub const Form = enum(u2) {
    isolated,
    /// It ends a run of joined letters, begins one, or is in the middle.
    final,
    initial,
    medial,

    pub fn of(to_before: bool, to_after: bool) Form {
        return if (to_before) (if (to_after) .medial else .final) else if (to_after) .initial else .isolated;
    }
};

/// The shapes that a font has, which the caller frees.
pub const Forms = struct {
    each: [4]Substitutes = @splat(.{}),
    ligatures: Ligatures = .{},

    pub fn of(allocator: Allocator, font: *const Font) Allocator.Error!Forms {
        var self: Forms = .{};
        errdefer self.deinit(allocator);
        const gsub = font.table("GSUB") catch return self;
        for (&self.each, [4]*const [4]u8{ "isol", "fina", "init", "medi" }) |*own, tag| own.* = Substitutes.ofScript(allocator, gsub, tag, "arab") catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.BadFont => .{},
        };
        self.ligatures = Ligatures.ofScript(allocator, gsub, &.{}, "arab") catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.BadFont => .{},
        };
        return self;
    }

    pub fn deinit(self: *Forms, allocator: Allocator) void {
        for (&self.each) |*own| own.deinit(allocator);
        self.ligatures.deinit(allocator);
        self.* = undefined;
    }

    /// Letter `glyph` in this shape.
    pub fn shaped(self: *const Forms, glyph: u16, form: Form) u16 {
        return self.each[@backingInt(form)].instead(glyph);
    }

    /// The one letter for the first of `letters`, shaped, and those behind it.
    pub fn together(self: *const Forms, letters: []const u16) ?Ligature {
        return self.ligatures.begins(letters);
    }
};

test "which letters are joined" {
    const testing = std.testing;
    // Beh and beh; alef joins what is before it alone; a hamza nothing.
    try testing.expect(joins(0x628, 0x628));
    try testing.expect(joins(0x628, 0x627));
    try testing.expect(!joins(0x627, 0x628));
    try testing.expect(!joins(0x628, 0x621));
    // Syriac's beth; a tatweel; a joiner; a letter of Latin.
    try testing.expect(joins(0x712, 0x712));
    try testing.expect(joins(0x628, 0x640) and joins(0x640, 0x628));
    try testing.expect(joins(0x628, 0x200D) and !joins(0x628, 0x200C) and !joins(0x628, 'a'));
    // A fatha is seen through, and is no letter.
    try testing.expect(isTransparent(0x64E) and !isTransparent(0x628));
    for (rows) |row| for (row.types) |letter| try testing.expect(std.mem.indexOfScalar(u8, "RLDCTU.", letter) != null);
    try testing.expectEqual(.medial, Form.of(true, true));
    try testing.expectEqual(.initial, Form.of(false, true));
}
