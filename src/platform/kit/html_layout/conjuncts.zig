//! Consonants that are one letter for a reader, because a sign between them takes the vowel from the first (UAX #29, GB9c "Do not break within certain combinations with Indic_Conjunct_Break=Linker"): `text_metrics.letterLength`.
//!
//! From DerivedCoreProperties.txt (SHA256 09c928886a178fcafd93c29e4bd59073a058e5a100b716d425cb563ab50f68c9) of https://www.unicode.org/Public/18.0.0/ucd/, read with a script that is kept in no commit.
//! Copyright (c) 2026 Unicode, Inc. Unicode and the Unicode Logo are registered trademarks of Unicode, Inc. in the U.S. and other countries. For terms of use and license, see
//! https://www.unicode.org/terms_of_use.html

const std = @import("std");

/// Whether `cp` joins the consonant before it to the one behind it (Indic_Conjunct_Break=Linker, but for three rare letters that are so by themselves).
pub fn isLinker(cp: u21) bool {
    return switch (cp) {
        0x94D, 0x9CD, 0xACD, 0xB4D, 0xC4D, 0xD4D, 0x1039, 0x17D2, 0x1A60, 0x1B44, 0x1BAB, 0xA9C0, 0xAAF6, 0x10A3F, 0x11133, 0x113D0, 0x1193E, 0x11A47, 0x11A99, 0x11F42 => true,
        else => false,
    };
}

/// Whether `cp` is one that such a sign joins (Indic_Conjunct_Break=Consonant).
pub fn isConsonant(cp: u21) bool {
    const Order = struct {
        fn of(asked: u21, range: [2]u21) std.math.Order {
            return if (asked < range[0]) .lt else if (asked > range[1]) .gt else .eq;
        }
    };
    return std.sort.binarySearch([2]u21, &consonants, cp, Order.of) != null;
}

const consonants = [_][2]u21{
    .{ 0x915, 0x939 },     .{ 0x958, 0x95F },     .{ 0x978, 0x97F },     .{ 0x995, 0x9A8 },     .{ 0x9AA, 0x9B0 },     .{ 0x9B2, 0x9B2 },     .{ 0x9B6, 0x9B9 },     .{ 0x9DC, 0x9DD },     .{ 0x9DF, 0x9DF },
    .{ 0x9F0, 0x9F1 },     .{ 0xA95, 0xAA8 },     .{ 0xAAA, 0xAB0 },     .{ 0xAB2, 0xAB3 },     .{ 0xAB5, 0xAB9 },     .{ 0xAF9, 0xAF9 },     .{ 0xB15, 0xB28 },     .{ 0xB2A, 0xB30 },     .{ 0xB32, 0xB33 },
    .{ 0xB35, 0xB39 },     .{ 0xB5C, 0xB5D },     .{ 0xB5F, 0xB5F },     .{ 0xB71, 0xB71 },     .{ 0xC15, 0xC28 },     .{ 0xC2A, 0xC39 },     .{ 0xC58, 0xC5A },     .{ 0xD15, 0xD3A },     .{ 0x1000, 0x102A },
    .{ 0x103F, 0x103F },   .{ 0x1050, 0x1055 },   .{ 0x105A, 0x105D },   .{ 0x1061, 0x1061 },   .{ 0x1065, 0x1066 },   .{ 0x106E, 0x1070 },   .{ 0x1075, 0x1081 },   .{ 0x108E, 0x108E },   .{ 0x1780, 0x17B3 },
    .{ 0x1A20, 0x1A54 },   .{ 0x1B0B, 0x1B0C },   .{ 0x1B13, 0x1B33 },   .{ 0x1B45, 0x1B4C },   .{ 0x1B83, 0x1BA0 },   .{ 0x1BAE, 0x1BAF },   .{ 0x1BBB, 0x1BBD },   .{ 0xA989, 0xA98B },   .{ 0xA98F, 0xA9B2 },
    .{ 0xA9E0, 0xA9E4 },   .{ 0xA9E7, 0xA9EF },   .{ 0xA9FA, 0xA9FE },   .{ 0xAA60, 0xAA6F },   .{ 0xAA71, 0xAA73 },   .{ 0xAA7A, 0xAA7A },   .{ 0xAA7E, 0xAA7F },   .{ 0xAAE0, 0xAAEA },   .{ 0xABC0, 0xABDA },
    .{ 0x10A00, 0x10A00 }, .{ 0x10A10, 0x10A13 }, .{ 0x10A15, 0x10A17 }, .{ 0x10A19, 0x10A35 }, .{ 0x11103, 0x11126 }, .{ 0x11144, 0x11144 }, .{ 0x11147, 0x11147 }, .{ 0x11380, 0x11389 }, .{ 0x1138B, 0x1138B },
    .{ 0x1138E, 0x1138E }, .{ 0x11390, 0x113B5 }, .{ 0x11900, 0x11906 }, .{ 0x11909, 0x11909 }, .{ 0x1190C, 0x11913 }, .{ 0x11915, 0x11916 }, .{ 0x11918, 0x1192F }, .{ 0x11A00, 0x11A00 }, .{ 0x11A0B, 0x11A32 },
    .{ 0x11A50, 0x11A50 }, .{ 0x11A5C, 0x11A83 }, .{ 0x11B0A, 0x11B0A }, .{ 0x11DF1, 0x11DF1 }, .{ 0x11F04, 0x11F10 }, .{ 0x11F12, 0x11F33 },
};

test "a sign joins consonants of its own script's block, and the ranges go up" {
    const testing = std.testing;
    for (consonants[1..], consonants[0 .. consonants.len - 1]) |own, before| try testing.expect(own[0] > before[1] + 1 and own[1] >= own[0]);
    for ([_]u21{ 0x915, 0x9DC, 0x1000, 0x17B3, 0x11F33 }) |cp| try testing.expect(isConsonant(cp));
    // Gurmukhi, Tamil and Kannada have none, whose sign is seen.
    for ([_]u21{ 0x905, 0x93E, 0xA15, 0xB95, 0xC95, 'k', 0x4E00 }) |cp| try testing.expect(!isConsonant(cp));
    try testing.expect(isLinker(0x94D) and isLinker(0x17D2) and !isLinker(0xBCD) and !isLinker(0x93C));
}
