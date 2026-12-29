//! The marks of Arabic that stand on its letters: in which order they are put there (UTR #53, "Unicode Arabic Mark Rendering"; the classes are those of UnicodeData.txt 18.0.0). So Chrome and Firefox have it, by
//! HarfBuzz, whose rule this follows: `reorder_marks_arabic`, src/hb-ot-shaper-arabic.cc at a51c49678, under HarfBuzz's own notice (THIRD_PARTY_NOTICES.md).

const std = @import("std");

/// Its canonical combining class; 0 for a letter, and for a mark of any other script.
pub fn classOf(character: u21) u8 {
    return switch (character) {
        0x64B...0x652 => @intCast(character - 0x64B + 27),
        0x618...0x61A => @intCast(character - 0x618 + 30),
        0x670 => 35,
        0x655, 0x656, 0x65C, 0x65F, 0x6E3, 0x6EA, 0x6ED => 220,
        0x610...0x617, 0x653, 0x654, 0x657...0x65B, 0x65D, 0x65E, 0x6D6...0x6DC, 0x6DF...0x6E2, 0x6E4, 0x6E7, 0x6E8, 0x6EB, 0x6EC => 230,
        else => 0,
    };
}

/// Which of two marks on one letter comes first: the lower one. "Modifier combining marks" do: those under the letter, and then those over it.
///
/// APPROXIMATION: the annex has them so only where no other mark of their class is before them in the text.
pub fn placeOf(mark: u21) u8 {
    const class = classOf(mark);
    return switch (mark) {
        0x654, 0x655, 0x658, 0x6DC, 0x6E3, 0x6E7, 0x6E8 => if (class == 220) 1 else 2,
        else => class,
    };
}

test "the hamza over a letter is before its vowels, however they are written" {
    try std.testing.expect(placeOf(0x654) < placeOf(0x670) and placeOf(0x655) < placeOf(0x654) and placeOf(0x651) < placeOf(0x653));
    try std.testing.expectEqual(34, classOf(0x652));
    try std.testing.expectEqual(0, classOf(0x628));
}
