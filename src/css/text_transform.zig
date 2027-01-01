//! CSS Text 4 text-transform's code point mappings that are not casing:
//! full-size-kana's small Kana to full-size Kana (Appendix G, normative),
//! and the transform order. full-width's mapping is Unicode's <wide> and
//! <narrow> decompositions (UAX #11 / UAX #44), which src/infra/unicode_case
//! generates from UnicodeData.txt (`fullWidth`).
//!
//! Spec: https://drafts.csswg.org/css-text-4/#text-transform-property
//! Spec: https://drafts.csswg.org/css-text-4/#small-kana

const std = @import("std");

/// Appendix G "Small Kana Mappings": each small Kana and its full-size
/// equivalent, sorted by the small one (CSS Text 4 ED 14 Aug 2026).
const small_kana = [_][2]u21{
    .{ 0x3041, 0x3042 },  .{ 0x3043, 0x3044 },  .{ 0x3045, 0x3046 },  .{ 0x3047, 0x3048 },
    .{ 0x3049, 0x304A },  .{ 0x3063, 0x3064 },  .{ 0x3083, 0x3084 },  .{ 0x3085, 0x3086 },
    .{ 0x3087, 0x3088 },  .{ 0x308E, 0x308F },  .{ 0x3095, 0x304B },  .{ 0x3096, 0x3051 },
    .{ 0x30A1, 0x30A2 },  .{ 0x30A3, 0x30A4 },  .{ 0x30A5, 0x30A6 },  .{ 0x30A7, 0x30A8 },
    .{ 0x30A9, 0x30AA },  .{ 0x30C3, 0x30C4 },  .{ 0x30E3, 0x30E4 },  .{ 0x30E5, 0x30E6 },
    .{ 0x30E7, 0x30E8 },  .{ 0x30EE, 0x30EF },  .{ 0x30F5, 0x30AB },  .{ 0x30F6, 0x30B1 },
    .{ 0x31F0, 0x30AF },  .{ 0x31F1, 0x30B7 },  .{ 0x31F2, 0x30B9 },  .{ 0x31F3, 0x30C8 },
    .{ 0x31F4, 0x30CC },  .{ 0x31F5, 0x30CF },  .{ 0x31F6, 0x30D2 },  .{ 0x31F7, 0x30D5 },
    .{ 0x31F8, 0x30D8 },  .{ 0x31F9, 0x30DB },  .{ 0x31FA, 0x30E0 },  .{ 0x31FB, 0x30E9 },
    .{ 0x31FC, 0x30EA },  .{ 0x31FD, 0x30EB },  .{ 0x31FE, 0x30EC },  .{ 0x31FF, 0x30ED },
    .{ 0xFF67, 0xFF71 },  .{ 0xFF68, 0xFF72 },  .{ 0xFF69, 0xFF73 },  .{ 0xFF6A, 0xFF74 },
    .{ 0xFF6B, 0xFF75 },  .{ 0xFF6C, 0xFF94 },  .{ 0xFF6D, 0xFF95 },  .{ 0xFF6E, 0xFF96 },
    .{ 0xFF6F, 0xFF82 },  .{ 0x1B132, 0x3053 }, .{ 0x1B150, 0x3090 }, .{ 0x1B151, 0x3091 },
    .{ 0x1B152, 0x3092 }, .{ 0x1B155, 0x30B3 }, .{ 0x1B164, 0x30F0 }, .{ 0x1B165, 0x30F1 },
    .{ 0x1B166, 0x30F2 }, .{ 0x1B167, 0x30F3 },
};

/// math-auto: the italic letter of mathematics for `cp`, else `cp` (MathML Core 4.2 and Appendix C.1, whose table this is).
pub fn mathItalic(cp: u21) u21 {
    return switch (cp) {
        'h' => 0x210E,
        'A'...'Z' => cp + 0x1D3F3,
        'a'...'g', 'i'...'z' => cp + 0x1D3ED,
        0x131 => 0x1D6A4,
        0x237 => 0x1D6A5,
        0x391...0x3A1, 0x3A3...0x3A9 => cp + 0x1D351,
        0x3F4 => 0x1D6F3,
        0x2207 => 0x1D6FB,
        0x3B1...0x3C9 => cp + 0x1D34B,
        0x2202 => 0x1D715,
        0x3F5 => 0x1D716,
        0x3D1 => 0x1D717,
        0x3F0 => 0x1D718,
        0x3D5 => 0x1D719,
        0x3F1 => 0x1D71A,
        0x3D6 => 0x1D71B,
        else => cp,
    };
}

test "math-auto has the italic letter of each that Appendix C.1 has, and of no other" {
    const mapped = [_][2]u21{
        .{ 'A', 0x1D434 },    .{ 'Z', 0x1D44D },   .{ 'a', 0x1D44E },   .{ 'g', 0x1D454 },    .{ 'h', 0x210E },    .{ 'i', 0x1D456 },   .{ 'z', 0x1D467 },
        .{ 0x131, 0x1D6A4 },  .{ 0x237, 0x1D6A5 }, .{ 0x391, 0x1D6E2 }, .{ 0x3A1, 0x1D6F2 },  .{ 0x3F4, 0x1D6F3 }, .{ 0x3A3, 0x1D6F4 }, .{ 0x3A9, 0x1D6FA },
        .{ 0x2207, 0x1D6FB }, .{ 0x3B1, 0x1D6FC }, .{ 0x3C9, 0x1D714 }, .{ 0x2202, 0x1D715 }, .{ 0x3F5, 0x1D716 }, .{ 0x3D6, 0x1D71B },
    };
    for (mapped) |one| try std.testing.expectEqual(one[1], mathItalic(one[0]));
    for ([_]u21{ '0', ' ', '+', 0x3A2, 0xE9, 0x410, 0x221E, 0x1D434 }) |cp| try std.testing.expectEqual(cp, mathItalic(cp));
}

/// full-size-kana: the full-size Kana for a small Kana, else `cp`.
pub fn fullSizeKana(cp: u21) u21 {
    var low: usize = 0;
    var high: usize = small_kana.len;
    while (low < high) {
        const middle = low + (high - low) / 2;
        const entry = small_kana[middle];
        if (cp < entry[0]) high = middle else if (cp > entry[0]) low = middle + 1 else return entry[1];
    }
    return cp;
}

test "full-size-kana maps every small Kana of Appendix G and nothing else" {
    try std.testing.expectEqual(@as(usize, 58), small_kana.len);
    for (small_kana[1..], 1..) |entry, i| try std.testing.expect(small_kana[i - 1][0] < entry[0]);
    try std.testing.expectEqual(@as(u21, 0x3042), fullSizeKana(0x3041)); // ぁ -> あ
    try std.testing.expectEqual(@as(u21, 0x30C4), fullSizeKana(0x30C3)); // ッ -> ツ
    try std.testing.expectEqual(@as(u21, 0x3053), fullSizeKana(0x1B132)); // 𛄲 -> こ
    try std.testing.expectEqual(@as(u21, 0xFF71), fullSizeKana(0xFF67)); // ｧ -> ｱ
    try std.testing.expectEqual(@as(u21, 0x3042), fullSizeKana(0x3042)); // full-size already
    try std.testing.expectEqual(@as(u21, 'a'), fullSizeKana('a'));
}
