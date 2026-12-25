//! The quotation marks of `quotes: auto` (CSS Content 3 4.1): the ones that a language is written with.
//!
//! The table is Unicode's: `delimiters` of each locale in CLDR 49.1 (cldr-misc-full 49.1.0, licence Unicode-3.0). A locale is left out where the
//! one that is found next for it - its tag without the last part, and English in the end - has the same marks: 129 of 656 are left, of 26
//! kinds. Gecko has its table from CLDR too (cldr-quotes.inc), Blink asks ICU, WebKit has a list of its own (RenderQuote.cpp).

const std = @import("std");

/// What opens and closes a quotation, and one inside it.
pub const Marks = [4][]const u8;

const Row = struct { marks: Marks, languages: []const u8 };

const english: Marks = .{ "“", "”", "‘", "’" };

const table = [_]Row{
    .{ .marks = .{ "«", "»", "“", "”" }, .languages = "ast blo bm br ca cv dyo el es-US eu ewo ie it kab kk lij mg mua nnh pms pt-AO pt-CH pt-CV pt-GQ pt-GW pt-LU pt-MO pt-MZ pt-PT pt-ST pt-TL sc sg ti" },
    .{ .marks = .{ "„", "“", "‚", "‘" }, .languages = "bs-Cyrl cs de dsb et hr hsb is ksh lb luy mk nds sk sl" },
    .{ .marks = .{ "«", "»", "‹", "›" }, .languages = "am az-Cyrl fa fr-CH gsw jgo kkj mzn rm wae" },
    .{ .marks = .{ "«", "»", "‘", "’" }, .languages = "ady dua el-polyton kbd ksf nb nn no rw" },
    .{ .marks = .{ "«", "»", "„", "“" }, .languages = "bas be bua ky os ru sah tyv uk" },
    .{ .marks = .{ "”", "”", "’", "’" }, .languages = "fi he lag rn se sn sv yi" },
    .{ .marks = .{ "「", "」", "『", "』" }, .languages = "ja yue zh-HK zh-Hant zh-MO zh-TW" },
    .{ .marks = .{ "”", "“", "’", "‘" }, .languages = "ar lld syr ur" },
    .{ .marks = .{ "«", "»", "«", "»" }, .languages = "fr hy oc yav" },
    .{ .marks = .{ "„", "“", "„", "“" }, .languages = "bg lt prg" },
    .{ .marks = .{ "“", "”", "‘", "’" }, .languages = "ff-Adlm uz-Arab uz-Cyrl" },
    .{ .marks = .{ "‘", "’", "“", "”" }, .languages = "fur ia ti-ER" },
    .{ .marks = .{ "„", "”", "«", "»" }, .languages = "nmg pl ro" },
    .{ .marks = .{ "„", "”", "‚", "’" }, .languages = "agq ff" },
    .{ .marks = .{ "„", "”", "»", "«" }, .languages = "hu szl" },
    .{ .marks = .{ "«", "»", "„", "”" }, .languages = "shi zgh" },
    .{ .marks = .{ "“", "”", "“", "”" }, .languages = "tk tn" },
    .{ .marks = .{ "»", "«", "›", "‹" }, .languages = "kk-Arab ug" },
    .{ .marks = .{ "„", "”", "‘", "’" }, .languages = "bs" },
    .{ .marks = .{ "“", "”", "«", "»" }, .languages = "eo" },
    .{ .marks = .{ "«", "»", "”", "“" }, .languages = "fr-CA" },
    .{ .marks = .{ "„", "“", "«", "»" }, .languages = "ka" },
    .{ .marks = .{ "‘", "’", "‘", "’" }, .languages = "nl" },
    .{ .marks = .{ "„", "”", "’", "’" }, .languages = "sr" },
    .{ .marks = .{ "“", "’", "“", "”" }, .languages = "st" },
    .{ .marks = .{ "“", "”", "’", "‘" }, .languages = "uz" },
};

/// The marks of `language`, a BCP 47 tag: of the longest part of it that the table knows (RFC 4647 3.4, "lookup"), in any case of its letters.
pub fn of(language: []const u8) *const Marks {
    var tag = language;
    while (tag.len != 0) {
        for (&table) |*row| {
            var languages = std.mem.splitScalar(u8, row.languages, ' ');
            while (languages.next()) |known| if (std.ascii.eqlIgnoreCase(known, tag)) return &row.marks;
        }
        tag = tag[0 .. std.mem.lastIndexOfScalar(u8, tag, '-') orelse 0];
    }
    return &english;
}

test "a language's marks, a region's own, and English for the others" {
    const testing = std.testing;
    for ([_]struct { []const u8, []const u8, []const u8 }{
        .{ "en", "“", "‘" },
        .{ "en-GB", "“", "‘" },
        .{ "de", "„", "‚" },
        .{ "de-AT", "„", "‚" },
        .{ "de-CH", "„", "‚" },
        .{ "fr", "«", "«" },
        .{ "fr-CH", "«", "‹" },
        .{ "FR-ca", "«", "”" },
        .{ "pt", "“", "‘" },
        .{ "pt-PT", "«", "“" },
        .{ "ja", "「", "『" },
        .{ "zh", "“", "‘" },
        .{ "zh-TW", "「", "『" },
        .{ "zh-Hant-HK", "「", "『" },
        .{ "sv", "”", "’" },
        .{ "", "“", "‘" },
        .{ "tlh", "“", "‘" },
        .{ "x-default", "“", "‘" },
    }) |case| {
        const marks = of(case[0]);
        try testing.expectEqualStrings(case[1], marks[0]);
        try testing.expectEqualStrings(case[2], marks[2]);
    }
}
