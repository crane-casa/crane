//! Syllables of the scripts that have no shaper of their own (GitHub #2061): Sinhala, Tibetan, Javanese, Balinese, Tai Tham, Meetei Mayek and all others that are written by the rules of "Creating and supporting
//! OpenType fonts for the Universal Shaping Engine" (https://learn.microsoft.com/en-us/typography/script-development/use), for syllables.zig: one grammar for all, and where the hook of an R and what is drawn
//! before a letter go. Not here: the scripts whose letters are joined (Mongolian, N'Ko, Adlam), for they need the forms of joining.zig beside these, those that are
//! written from right to left (Kharoshthi), and hieroglyphs.
//!
//! The grammar, the reordering and the rules by which Unicode's classes are the kinds below are translated from HarfBuzz, with changes (src/hb-ot-shaper-use.cc, src/hb-ot-shaper-use-machine.rl and
//! src/gen-use-table.py of https://github.com/harfbuzz/harfbuzz at 15.2.0; THIRD_PARTY_NOTICES.md, "HarfBuzz's shapers").
//!
//! The data are from Unicode 18.0.0's IndicSyllabicCategory.txt, IndicPositionalCategory.txt and UnicodeData.txt (syllable_letters.zig has their sums), ArabicShaping.txt (SHA256
//! 8ccde4ebd070500a68e8bcb9d5514522fb0bebe57b9ebad3ff925b8e1e669f83), DerivedCoreProperties.txt (09c928886a178fcafd93c29e4bd59073a058e5a100b716d425cb563ab50f68c9) and Scripts.txt
//! (0071fd81b6aeae25f6e8bce8efec3066a6476a91b49bdb2f52dc76e817862a6a), and from the two files of additions to them that Microsoft keeps for that engine, as HarfBuzz has them (src/ms-use/IndicSyllabicCategory-Additional.txt,
//! IndicPositionalCategory-Additional.txt and IndicShapingInvalidCluster.txt, MIT; THIRD_PARTY_NOTICES.md), read with a script that is kept in no commit.
//! Copyright (c) 2026 Unicode, Inc. Unicode and the Unicode Logo are registered trademarks of Unicode, Inc. in the U.S. and other countries. For terms of use and license, see
//! https://www.unicode.org/terms_of_use.html

const std = @import("std");
const grammar = @import("grammar.zig");
const rules = @import("rules.zig");
const Item = rules.Item;
const Ends = grammar.Ends;

/// What a character is in a syllable. (An `Item.kind` of these scripts is one of these.)
pub const Kind = enum(u8) {
    other,
    base,
    /// A number that others are joined to (Brahmi), and what joins them.
    number,
    placeholder,
    /// A joiner, and what else nobody sees.
    ignored,
    subjoined,
    halant,
    number_joiner,
    non_joiner,
    /// An R that is a hook over what comes behind it.
    repha,
    /// A consonant that the next one stands under without a sign.
    stacking,
    /// The sign that puts the next consonant under this one; Tai Tham's; and Sinhala's, which may be seen as well.
    stacker,
    sakot,
    halant_or_sign,
    /// The sign that takes the vowel, for one that goes to the left with it.
    killer,
    /// A consonant at the end of a syllable, one in the middle, and a sign that changes a consonant, by where they stand.
    final_above,
    final_below,
    final_behind,
    medial_above,
    medial_below,
    medial_behind,
    medial_before,
    mark_above,
    mark_below,
    vowel_above,
    vowel_below,
    vowel_behind,
    vowel_before,
    /// What a syllable has beside its vowel: tones, the signs of the nose, of a breath.
    sign_above,
    sign_below,
    sign_behind,
    sign_before,
    /// Marks on symbols, and what may stand behind all.
    symbol_above,
    symbol_below,
    last_above,
    last_below,
    last_behind,
};

pub const Script = struct {
    tag: *const [4]u8,
    /// A letter that no font for it is without.
    letter: u21,
};

pub const scripts = [_]Script{
    .{ .tag = "tibt", .letter = 0xF00 },   .{ .tag = "sinh", .letter = 0xD85 },   .{ .tag = "buhd", .letter = 0x1740 },  .{ .tag = "hano", .letter = 0x1720 },
    .{ .tag = "tglg", .letter = 0x1700 },  .{ .tag = "tagb", .letter = 0x1760 },  .{ .tag = "limb", .letter = 0x1900 },  .{ .tag = "tale", .letter = 0x1950 },
    .{ .tag = "bugi", .letter = 0x1A00 },  .{ .tag = "sylo", .letter = 0xA800 },  .{ .tag = "bali", .letter = 0x1B05 },  .{ .tag = "cham", .letter = 0xAA00 },
    .{ .tag = "kali", .letter = 0xA90A },  .{ .tag = "lepc", .letter = 0x1C00 },  .{ .tag = "rjng", .letter = 0xA930 },  .{ .tag = "saur", .letter = 0xA882 },
    .{ .tag = "sund", .letter = 0x1B83 },  .{ .tag = "java", .letter = 0xA984 },  .{ .tag = "kthi", .letter = 0x11083 }, .{ .tag = "mtei", .letter = 0xAAE0 },
    .{ .tag = "lana", .letter = 0x1A20 },  .{ .tag = "tavt", .letter = 0xAA80 },  .{ .tag = "batk", .letter = 0x1BC0 },  .{ .tag = "brah", .letter = 0x11005 },
    .{ .tag = "cakm", .letter = 0x11103 }, .{ .tag = "plrd", .letter = 0x16F00 }, .{ .tag = "shrd", .letter = 0x11183 }, .{ .tag = "takr", .letter = 0x11680 },
    .{ .tag = "gran", .letter = 0x11305 }, .{ .tag = "khoj", .letter = 0x11200 }, .{ .tag = "sind", .letter = 0x112B0 }, .{ .tag = "mahj", .letter = 0x11150 },
    .{ .tag = "modi", .letter = 0x11600 }, .{ .tag = "sidd", .letter = 0x11580 }, .{ .tag = "tirh", .letter = 0x11481 }, .{ .tag = "ahom", .letter = 0x11700 },
    .{ .tag = "mult", .letter = 0x11280 }, .{ .tag = "bhks", .letter = 0x11C00 }, .{ .tag = "marc", .letter = 0x11C72 }, .{ .tag = "newa", .letter = 0x11400 },
    .{ .tag = "gonm", .letter = 0x11D00 }, .{ .tag = "soyo", .letter = 0x11A50 }, .{ .tag = "zanb", .letter = 0x11A00 }, .{ .tag = "dogr", .letter = 0x11800 },
    .{ .tag = "gong", .letter = 0x11D60 }, .{ .tag = "maka", .letter = 0x11EE0 }, .{ .tag = "nand", .letter = 0x119A0 }, .{ .tag = "diak", .letter = 0x11900 },
    .{ .tag = "kawi", .letter = 0x11F04 }, .{ .tag = "gukh", .letter = 0x16100 }, .{ .tag = "krai", .letter = 0x16D43 }, .{ .tag = "tutg", .letter = 0x11380 },
};

/// Where the letters of the scripts are, and what each is by `kindFor`; 0x2E for one that is none.
const Row = struct { first: u21, script: u8, kinds: []const u8 };

const rows = [_]Row{
    .{ .first = 0xD81, .script = 1, .kinds = "xtt.BBBBBBBBBBBBBBBBBB...BBBBBBBBBBBBBBBBBBBBBBBB.BBBBBBBBB.B..BBBBBBB...Q....vvvjju.u.vwwwwwwv......BBBBBBBBBB..vv." },
    .{ .first = 0xF00, .script = 0, .kinds = "BB..BBB.................uu......BBBBBBBBBBBBBBBBBBBB.p.p.h....vwBBBBBBBB.BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB....iujjujjjjuuuux.ujxxu.xxBBBBBSSSSSSSSSSS.SSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSS.........p...................." },
    .{ .first = 0x1700, .script = 4, .kinds = "BBBBBBBBBBBBBBBBBBjuuv.........B" },
    .{ .first = 0x1720, .script = 3, .kinds = "BBBBBBBBBBBBBBBBBBjuv" },
    .{ .first = 0x1740, .script = 2, .kinds = "BBBBBBBBBBBBBBBBBBju" },
    .{ .first = 0x1760, .script = 5, .kinds = "BBBBBBBBBBBBB.BBB.ju" },
    .{ .first = 0x1900, .script = 6, .kinds = "BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB.jjuvvjjjjSSS....ccsccccccbxp..........BBBBBBBBBB" },
    .{ .first = 0x1950, .script = 7, .kinds = "BBBBBBBBBBBBBBBBBBBBBBBBBBBBBB..BBBBB" },
    .{ .first = 0x1A00, .script = 8, .kinds = "BBBBBBBBBBBBBBBBBBBBBBBjjwvj...." },
    .{ .first = 0x1A20, .script = 20, .kinds = "BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBgeSaadSSSS.Kvjvvjjjjuujuvwwwwwjxxxxxxjxx..sBBBBBBBBBB......BBBBBBBBBB...................." },
    .{ .first = 0x1B00, .script = 10, .kinds = "xxxatBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBhvjjuuuujjwwwwjjHBBBBBBBB...BBBBBBBBBB.................zzzzzzzzz............" },
    .{ .first = 0x1B80, .script = 16, .kinds = "xatBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBSSSjuwvjjvTSSBBBBBBBBBBBBBBBBBB" },
    .{ .first = 0x1BC0, .script = 22, .kinds = "BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBhvjjvvvjvjaakk............" },
    .{ .first = 0x1C00, .script = 13, .kinds = "BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBSSvwwwvvuaaaaaaayyYi........BBBBBBBBBB...BBB" },
    .{ .first = 0x1CC0, .script = 16, .kinds = "........" },
    .{ .first = 0xA800, .script = 9, .kinds = "BBjBBBHBBBBxBBBBBBBBBBBBBBBBBBBBBBBvvujv....u" },
    .{ .first = 0xA880, .script = 15, .kinds = "ttBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBfvvvvvvvvvvvvvvvHx..........BBBBBBBBBB" },
    .{ .first = 0xA900, .script = 12, .kinds = "BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBjjjjjsss.." },
    .{ .first = 0xA930, .script = 14, .kinds = "BBBBBBBBBBBBBBBBBBBBBBBuuujuuuuaaacv............" },
    .{ .first = 0xA980, .script = 17, .kinds = "xxatBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBhvvjjuuwwjefeH...............BBBBBBBBBB......" },
    .{ .first = 0xAA00, .script = 11, .kinds = "BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBxjjjujwwjufgde.........BBBaBBBBBBBBac..BBBBBBBBBB......" },
    .{ .first = 0xAA80, .script = 21, .kinds = "BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBuBuujBBuuBBBBBuxBxB" },
    .{ .first = 0xAADB, .script = 21, .kinds = "....." },
    .{ .first = 0xAAE0, .script = 19, .kinds = "BBBBBBBBBBBwujwv.....tT" },
    .{ .first = 0xABC0, .script = 19, .kinds = "BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBvvjvvuvv.tu..BBBBBBBBBB" },
    .{ .first = 0x11000, .script = 23, .kinds = "txtCCBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBjjjjuuuuuujjjjH...........NNNNNNNNNNNNNNNNNNNNBBBBBBBBBBjBBjjB.........J" },
    .{ .first = 0x11080, .script = 18, .kinds = "xxtBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBvwvuujjvvHi.......u..........." },
    .{ .first = 0x11100, .script = 24, .kinds = "xxxBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBuuujjwujjujjTh.BBBBBBBBBB....BvvB" },
    .{ .first = 0x11150, .script = 31, .kinds = "BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBi..." },
    .{ .first = 0x11180, .script = 26, .kinds = "xxtBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBvwvuuuuuujjjjHBRR.....piju.wxBBBBBBBBBBB....." },
    .{ .first = 0x111E1, .script = 1, .kinds = "BBBBBBBBBBBBBBBBBBBB" },
    .{ .first = 0x11200, .script = 29, .kinds = "BBBBBBBBBBBBBBBBBB.BBBBBBBBBBBBBBBBBBBBBBBBBvvvujjjjxHhh......xBBu" },
    .{ .first = 0x11280, .script = 36, .kinds = "BBBBBBB.B.BBBB.BBBBBBBBBBBBBBB.BBBBBBBBBB." },
    .{ .first = 0x112B0, .script = 30, .kinds = "BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBxvwvuujjjjiu.....BBBBBBBBBB" },
    .{ .first = 0x11300, .script = 28, .kinds = "xxxx.BBBBBBBB..BB..BBBBBBBBBBBBBBBBBBBBBB.BBBBBBB.BB.BBBBB..iBvvjvvvv..ww..wwH.........v......BBBBvv..xxxxxxx...xxxxx" },
    .{ .first = 0x11380, .script = 51, .kinds = "BBBBBBBBBB.B..B.BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB.Bvjjuuuuuu.w..w.wwvt.ttxiTRi..............xs" },
    .{ .first = 0x11400, .script = 39, .kinds = "BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBvwvuuuuuujjvvHxxtiB........BBBBBBBBBB....YBCC" },
    .{ .first = 0x11480, .script = 34, .kinds = ".BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBvwvuuuuuuwjwwvwxxxHiB...........BBBBBBBBBB" },
    .{ .first = 0x11580, .script = 33, .kinds = "BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBvwvuuuu..wwwwxxtHi.......................BBBBuu" },
    .{ .first = 0x11600, .script = 32, .kinds = "BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBvvvuuuuuujjvvxtHj...............BBBBBBBBBB" },
    .{ .first = 0x11680, .script = 27, .kinds = "BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBxtjwvuujjjjHiB.......BBBBBBBBBB" },
    .{ .first = 0x11700, .script = 35, .kinds = "BBBBBBBBBBBBBBBBBBBBBBBBBBB..egdvvjjuuwjujjj....BBBBBBBBBBBB....BBBBBBB" },
    .{ .first = 0x11800, .script = 43, .kinds = "BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBvwvuuuujjjjxtHi." },
    .{ .first = 0x11900, .script = 47, .kinds = "BBBBBBB..B..BBBBBBBB.BB.BBBBBBBBBBBBBBBBBBBBBBBBvvvvvw.ww..xxvTRfRfi............BBBBBBBBBB" },
    .{ .first = 0x119A0, .script = 46, .kinds = "BBBBBBBB..BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBvwvuuuu..jjvvttHB..w" },
    .{ .first = 0x11A00, .script = 42, .kinds = "BjuujjjjjjuBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBpuxxxxtCSSSSP.....P.T" },
    .{ .first = 0x11A50, .script = 41, .kinds = "BjuujjjvvuuuBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBRRRRRRbbbbbbbbbbbbxthT...B....." },
    .{ .first = 0x11B60, .script = 26, .kinds = "jvuujvjv" },
    .{ .first = 0x11C00, .script = 37, .kinds = "BBBBBBBBB.BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBvjjuuuuu.jjjjxxtHB...............BBBBBBBBBBBBBBBBBBBBBBBBBBBBB" },
    .{ .first = 0x11C70, .script = 38, .kinds = "..BBBBBBBBBBBBBBBBBBBBBBBBBBBBBB..SSSSSSSSSSSSSSSSSSSSSS.SSSSSSSuwujvxx" },
    .{ .first = 0x11D00, .script = 40, .kinds = "BBBBBBB.BB.BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBjjjjju...j.jj.jxxijuTRe........BBBBBBBBBB" },
    .{ .first = 0x11D60, .script = 44, .kinds = "BBBBBB.BB.BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBvvvvv.jj.vvxtT........BBBBBBBBBB" },
    .{ .first = 0x11EE0, .script = 45, .kinds = "BBBBBBBBBBBBBBBBBBPjuwv.." },
    .{ .first = 0x11F00, .script = 48, .kinds = "xxRtBBBBBBBBBBBBB.BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBvvjjuuu...wwjvT.............BBBBBBBBBBh" },
    .{ .first = 0x16100, .script = 49, .kinds = "BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBjjjjjjjjjjjjggfxeuBBBBBBBBBB" },
    .{ .first = 0x16D40, .script = 50, .kinds = "tttBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBvv...BBBBBBBBBB" },
    .{ .first = 0x16F00, .script = 25, .kinds = "BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB....i.uuuuuuuuuuuuuuuuuuuuuuuuuuuuuuuuuuuuuuuuuuuuuuuuuuuuuuu.......ssss............." },
};

fn kindFor(letter: u8) Kind {
    return switch (letter) {
        'B' => .base,
        'N' => .number,
        'P' => .placeholder,
        'I' => .ignored,
        'S' => .subjoined,
        'H' => .halant,
        'J' => .number_joiner,
        'n' => .non_joiner,
        'R' => .repha,
        'C' => .stacking,
        'T' => .stacker,
        'K' => .sakot,
        'Q' => .halant_or_sign,
        'k' => .killer,
        'a' => .final_above,
        'b' => .final_below,
        'c' => .final_behind,
        'd' => .medial_above,
        'e' => .medial_below,
        'f' => .medial_behind,
        'g' => .medial_before,
        'h' => .mark_above,
        'i' => .mark_below,
        'j' => .vowel_above,
        'u' => .vowel_below,
        'v' => .vowel_behind,
        'w' => .vowel_before,
        'x' => .sign_above,
        's' => .sign_below,
        't' => .sign_behind,
        'y' => .sign_before,
        'z' => .symbol_above,
        'X' => .symbol_below,
        'Y' => .last_above,
        'p' => .last_below,
        'q' => .last_behind,
        else => .other,
    };
}

/// In which order the marks of one letter stand, whichever way they are written: Unicode's Canonical_Combining_Class, but for four of Tibetan's and Tai Tham's (HarfBuzz's `_hb_modified_combining_class`).
const orders = [_]struct { u21, u21, u8 }{
    .{ 0xDCA, 0xDCA, 9 },     .{ 0xF18, 0xF19, 220 },     .{ 0xF35, 0xF35, 220 },     .{ 0xF37, 0xF37, 220 },   .{ 0xF39, 0xF39, 127 },     .{ 0xF71, 0xF71, 129 },   .{ 0xF72, 0xF72, 132 },
    .{ 0xF74, 0xF74, 131 },   .{ 0xF7A, 0xF7D, 132 },     .{ 0xF80, 0xF80, 132 },     .{ 0xF82, 0xF83, 230 },   .{ 0xF84, 0xF84, 9 },       .{ 0xF86, 0xF87, 230 },   .{ 0xFC6, 0xFC6, 254 },
    .{ 0x1714, 0x1715, 9 },   .{ 0x1734, 0x1734, 9 },     .{ 0x1939, 0x1939, 222 },   .{ 0x193A, 0x193A, 230 }, .{ 0x193B, 0x193B, 220 },   .{ 0x1A17, 0x1A17, 230 }, .{ 0x1A18, 0x1A18, 220 },
    .{ 0x1A60, 0x1A60, 254 }, .{ 0x1A75, 0x1A7C, 230 },   .{ 0x1A7F, 0x1A7F, 220 },   .{ 0x1B34, 0x1B34, 7 },   .{ 0x1B44, 0x1B44, 9 },     .{ 0x1B6B, 0x1B6B, 230 }, .{ 0x1B6C, 0x1B6C, 220 },
    .{ 0x1B6D, 0x1B73, 230 }, .{ 0x1BAA, 0x1BAB, 9 },     .{ 0x1BE6, 0x1BE6, 7 },     .{ 0x1BF2, 0x1BF3, 9 },   .{ 0x1C37, 0x1C37, 7 },     .{ 0xA806, 0xA806, 9 },   .{ 0xA82C, 0xA82C, 9 },
    .{ 0xA8C4, 0xA8C4, 9 },   .{ 0xA92B, 0xA92D, 220 },   .{ 0xA953, 0xA953, 9 },     .{ 0xA9B3, 0xA9B3, 7 },   .{ 0xA9C0, 0xA9C0, 9 },     .{ 0xAAB0, 0xAAB0, 230 }, .{ 0xAAB2, 0xAAB3, 230 },
    .{ 0xAAB4, 0xAAB4, 220 }, .{ 0xAAB7, 0xAAB8, 230 },   .{ 0xAABE, 0xAABF, 230 },   .{ 0xAAC1, 0xAAC1, 230 }, .{ 0xAAF6, 0xAAF6, 9 },     .{ 0xABED, 0xABED, 9 },   .{ 0x11046, 0x11046, 9 },
    .{ 0x11070, 0x11070, 9 }, .{ 0x1107F, 0x1107F, 9 },   .{ 0x110B9, 0x110B9, 9 },   .{ 0x110BA, 0x110BA, 7 }, .{ 0x11100, 0x11102, 230 }, .{ 0x11133, 0x11134, 9 }, .{ 0x11173, 0x11173, 7 },
    .{ 0x111C0, 0x111C0, 9 }, .{ 0x111CA, 0x111CA, 7 },   .{ 0x11235, 0x11235, 9 },   .{ 0x11236, 0x11236, 7 }, .{ 0x112E9, 0x112E9, 7 },   .{ 0x112EA, 0x112EA, 9 }, .{ 0x1133C, 0x1133C, 7 },
    .{ 0x1134D, 0x1134D, 9 }, .{ 0x11366, 0x1136C, 230 }, .{ 0x11370, 0x11374, 230 }, .{ 0x113CE, 0x113D0, 9 }, .{ 0x11442, 0x11442, 9 },   .{ 0x11446, 0x11446, 7 }, .{ 0x1145E, 0x1145E, 230 },
    .{ 0x114C2, 0x114C2, 9 }, .{ 0x114C3, 0x114C3, 7 },   .{ 0x115BF, 0x115BF, 9 },   .{ 0x115C0, 0x115C0, 7 }, .{ 0x1163F, 0x1163F, 9 },   .{ 0x116B6, 0x116B6, 9 }, .{ 0x116B7, 0x116B7, 7 },
    .{ 0x1172B, 0x1172B, 9 }, .{ 0x11839, 0x11839, 9 },   .{ 0x1183A, 0x1183A, 7 },   .{ 0x1193D, 0x1193E, 9 }, .{ 0x11943, 0x11943, 7 },   .{ 0x119E0, 0x119E0, 9 }, .{ 0x11A34, 0x11A34, 9 },
    .{ 0x11A47, 0x11A47, 9 }, .{ 0x11A99, 0x11A99, 9 },   .{ 0x11C3F, 0x11C3F, 9 },   .{ 0x11D42, 0x11D42, 7 }, .{ 0x11D44, 0x11D45, 9 },   .{ 0x11D97, 0x11D97, 9 }, .{ 0x11F41, 0x11F42, 9 },
    .{ 0x1612F, 0x1612F, 9 },
};

/// The characters that are two others (Unicode's canonical decompositions), and whether the two are that one again where they stand beside one another.
const parts = [_]struct { u21, u21, u21, bool }{
    .{ 0xDDA, 0xDD9, 0xDCA, false },       .{ 0xDDC, 0xDD9, 0xDCF, false },       .{ 0xDDD, 0xDDC, 0xDCA, false },       .{ 0xDDE, 0xDD9, 0xDDF, false },       .{ 0xF43, 0xF42, 0xFB7, false },
    .{ 0xF4D, 0xF4C, 0xFB7, false },       .{ 0xF52, 0xF51, 0xFB7, false },       .{ 0xF57, 0xF56, 0xFB7, false },       .{ 0xF5C, 0xF5B, 0xFB7, false },       .{ 0xF69, 0xF40, 0xFB5, false },
    .{ 0xF73, 0xF71, 0xF72, false },       .{ 0xF75, 0xF71, 0xF74, false },       .{ 0xF76, 0xFB2, 0xF80, false },       .{ 0xF78, 0xFB3, 0xF80, false },       .{ 0xF81, 0xF71, 0xF80, false },
    .{ 0xF93, 0xF92, 0xFB7, false },       .{ 0xF9D, 0xF9C, 0xFB7, false },       .{ 0xFA2, 0xFA1, 0xFB7, false },       .{ 0xFA7, 0xFA6, 0xFB7, false },       .{ 0xFAC, 0xFAB, 0xFB7, false },
    .{ 0xFB9, 0xF90, 0xFB5, false },       .{ 0x1B06, 0x1B05, 0x1B35, true },     .{ 0x1B08, 0x1B07, 0x1B35, true },     .{ 0x1B0A, 0x1B09, 0x1B35, true },     .{ 0x1B0C, 0x1B0B, 0x1B35, true },
    .{ 0x1B0E, 0x1B0D, 0x1B35, true },     .{ 0x1B12, 0x1B11, 0x1B35, true },     .{ 0x1B3B, 0x1B3A, 0x1B35, false },    .{ 0x1B3D, 0x1B3C, 0x1B35, false },    .{ 0x1B40, 0x1B3E, 0x1B35, false },
    .{ 0x1B41, 0x1B3F, 0x1B35, false },    .{ 0x1B43, 0x1B42, 0x1B35, false },    .{ 0x1109A, 0x11099, 0x110BA, true },  .{ 0x1109C, 0x1109B, 0x110BA, true },  .{ 0x110AB, 0x110A5, 0x110BA, true },
    .{ 0x1112E, 0x11131, 0x11127, false }, .{ 0x1112F, 0x11132, 0x11127, false }, .{ 0x1134B, 0x11347, 0x1133E, false }, .{ 0x1134C, 0x11347, 0x11357, false }, .{ 0x11383, 0x11382, 0x113C9, true },
    .{ 0x11385, 0x11384, 0x113BB, true },  .{ 0x1138E, 0x1138B, 0x113C2, true },  .{ 0x11391, 0x11390, 0x113C9, true },  .{ 0x113C5, 0x113C2, 0x113C2, false }, .{ 0x113C7, 0x113C2, 0x113B8, false },
    .{ 0x113C8, 0x113C2, 0x113C9, false }, .{ 0x114BB, 0x114B9, 0x114BA, false }, .{ 0x114BC, 0x114B9, 0x114B0, false }, .{ 0x114BE, 0x114B9, 0x114BD, false }, .{ 0x115BA, 0x115B8, 0x115AF, false },
    .{ 0x115BB, 0x115B9, 0x115AF, false }, .{ 0x11938, 0x11935, 0x11930, false }, .{ 0x16121, 0x1611E, 0x1611E, false }, .{ 0x16122, 0x1611E, 0x16129, false }, .{ 0x16123, 0x1611E, 0x1611F, false },
    .{ 0x16124, 0x16129, 0x1611F, false }, .{ 0x16125, 0x1611E, 0x16120, false }, .{ 0x16126, 0x16121, 0x1611F, false }, .{ 0x16127, 0x16122, 0x1611F, false }, .{ 0x16128, 0x16121, 0x16120, false },
    .{ 0x16D68, 0x16D67, 0x16D67, true },  .{ 0x16D69, 0x16D63, 0x16D67, true },  .{ 0x16D6A, 0x16D69, 0x16D67, true },
};

/// The sign of a vowel that is none of a syllable behind this one (syllables.zig `isApart`).
pub fn apartFrom(character: u21) []const u21 {
    return switch (character) {
        0xD85 => &.{ 0xDCF, 0xDD0, 0xDD1 },
        0xD8B => &.{0xDDF},
        0xD8D => &.{0xDD8},
        0xD8F => &.{0xDDF},
        0xD91 => &.{ 0xDCA, 0xDD9, 0xDDA, 0xDDC, 0xDDD, 0xDDE },
        0xD94 => &.{0xDDF},
        0x11005 => &.{0x11038},
        0x1100B => &.{0x1103E},
        0x1100F => &.{0x11042},
        0x11680 => &.{ 0x116AD, 0x116B4, 0x116B5 },
        0x11686 => &.{0x116B2},
        0x11200 => &.{ 0x1122C, 0x11231, 0x11233 },
        0x11240 => &.{0x1122E},
        0x11206 => &.{0x1122C},
        0x1122C => &.{ 0x11230, 0x11231 },
        0x112B0 => &.{ 0x112E0, 0x112E5, 0x112E6, 0x112E7, 0x112E8 },
        0x11481 => &.{0x114B0},
        0x114AA => &.{ 0x114B5, 0x114B6 },
        0x1148B => &.{0x114BA},
        0x1148D => &.{0x114BA},
        0x11600 => &.{ 0x11639, 0x1163A },
        0x11601 => &.{ 0x11639, 0x1163A },
        else => &.{},
    };
}

fn rowOf(character: u21) ?*const Row {
    const Order = struct {
        fn of(asked: u21, row: Row) std.math.Order {
            return if (asked < row.first) .lt else if (asked - row.first >= row.kinds.len) .gt else .eq;
        }
    };
    return &rows[std.sort.binarySearch(Row, &rows, character, Order.of) orelse return null];
}

/// Which of `scripts` `character` is of; null for a letter of any other.
pub fn scriptOf(character: u21) ?usize {
    // (Most of what is asked is a letter of Han.)
    if (character < 0xD80 or character >= 0x1CD0 and character < 0xA800 or character >= 0xAC00 and character < 0x10000) return null;
    return (rowOf(character) orelse return null).script;
}

pub fn kindOf(character: u21) Kind {
    switch (character) {
        0x200C => return .non_joiner,
        0x200D => return .ignored,
        0x25CC => return .placeholder,
        else => {},
    }
    const row = rowOf(character) orelse return .other;
    return kindFor(row.kinds[character - row.first]);
}

/// As syllable_letters.zig has it.
pub fn orderOf(character: u21) u8 {
    for (&orders) |*own| if (character >= own[0] and character <= own[1]) return own[2];
    return 0;
}

pub fn partsOf(character: u21) ?[2]u21 {
    for (&parts) |*own| if (own[0] == character) return .{ own[1], own[2] };
    return null;
}

pub fn together(first: u21, second: u21) ?u21 {
    for (&parts) |*own| if (own[3] and own[1] == first and own[2] == second) return own[0];
    return null;
}

/// Whether it is a sign on a letter for Unicode: what a non-joiner before it does not part from that.
fn isMark(kind: Kind) bool {
    return switch (kind) {
        .other, .base, .number, .placeholder, .non_joiner, .repha, .stacking => false,
        else => true,
    };
}

// ---- Which characters are a syllable ----

const Text = grammar.Text(Kind);

const Parts = struct {
    fn marks(text: *const Text, from: Ends) Ends {
        return text.many(text.many(from, &.{.mark_above}), &.{.mark_below});
    }

    fn under(text: *const Text, from: Ends) Ends {
        return marks(text, text.one(text.one(from, &.{ .halant, .halant_or_sign, .stacker, .sakot }), &.{.base}) | text.one(from, &.{.subjoined}));
    }

    fn consonants(text: *const Text, from: Ends) Ends {
        return text.often(marks(text, from), under);
    }

    fn sakotAndBase(text: *const Text, from: Ends) Ends {
        return text.one(text.one(from, &.{.sakot}), &.{.base});
    }

    fn middle(text: *const Text, from: Ends) Ends {
        const all = consonants(text, from);
        const medials = text.maybe(text.maybe(text.maybe(text.maybe(all, &.{.medial_before}), &.{.medial_above}), &.{.medial_below}), &.{.medial_behind});
        const vowels = text.many(text.many(text.many(text.many(medials, &.{.vowel_before}), &.{.vowel_above}), &.{.vowel_below}), &.{.vowel_behind}) | text.one(medials, &.{.halant});
        const signs = text.many(text.many(text.many(text.many(text.maybe(vowels, &.{.halant_or_sign}), &.{.sign_before}), &.{.sign_above}), &.{.sign_below}), &.{.sign_behind});
        return text.often(signs, sakotAndBase);
    }

    fn whole(text: *const Text, from: Ends) Ends {
        const finals = text.many(text.many(text.many(middle(text, from), &.{.final_above}), &.{.final_below}), &.{.final_behind});
        return text.many(text.many(finals, &.{.last_above}), &.{.last_below}) | text.maybe(finals, &.{.last_behind});
    }

    fn sakot(text: *const Text, from: Ends) Ends {
        return text.one(middle(text, from), &.{.sakot});
    }

    fn virama(text: *const Text, from: Ends) Ends {
        return text.one(consonants(text, from), &.{ .stacker, .killer });
    }

    fn symbols(text: *const Text, from: Ends) Ends {
        const above = text.many(text.one(from, &.{.symbol_above}), &.{.symbol_above});
        return text.many(above | text.one(from, &.{.symbol_below}), &.{.symbol_below});
    }

    fn tail(text: *const Text, from: Ends) Ends {
        return whole(text, from) | sakot(text, from) | symbols(text, from) | virama(text, from);
    }

    fn joinerAndNumber(text: *const Text, from: Ends) Ends {
        return text.one(text.one(from, &.{.number_joiner}), &.{.number});
    }

    fn numbersJoined(text: *const Text, from: Ends) Ends {
        return text.one(text.often(from, joinerAndNumber), &.{.number_joiner});
    }

    fn numbers(text: *const Text, from: Ends) Ends {
        return text.often(joinerAndNumber(text, from), joinerAndNumber);
    }
};

/// What a syllable is: `joins`, it has a form by the ones beside it, and `moves`, its letters go to other places.
pub const Sort = enum {
    virama,
    sakot,
    standard,
    numbers_joined,
    numbers,
    symbol,
    broken,
    other,

    fn moves(self: Sort) bool {
        return switch (self) {
            .virama, .sakot, .standard, .symbol, .broken => true,
            else => false,
        };
    }

    fn joins(self: Sort) bool {
        return switch (self) {
            .symbol, .other => false,
            else => true,
        };
    }
};

fn begins(kinds: []const Kind) struct { usize, Sort } {
    const text: Text = .of(kinds);
    const first = grammar.start;
    const base = text.one(text.maybe(first, &.{ .repha, .stacking }), &.{ .base, .placeholder });
    const number = text.one(first, &.{.number});
    const symbol = text.one(first, &.{ .other, .placeholder });
    const hook = text.maybe(first, &.{.repha});
    var count: usize = 0;
    var sort: Sort = .other;
    const ends = [_]struct { Ends, Sort }{
        .{ Parts.virama(&text, base), .virama },
        .{ Parts.sakot(&text, base), .sakot },
        .{ Parts.whole(&text, base), .standard },
        .{ Parts.numbersJoined(&text, number), .numbers_joined },
        .{ number | Parts.numbers(&text, number), .numbers },
        .{ symbol | Parts.tail(&text, symbol), .symbol },
        .{ Parts.tail(&text, hook) | Parts.numbersJoined(&text, hook) | Parts.numbers(&text, hook), .broken },
    };
    for (ends) |own| {
        const its = grammar.last(text.maybe(own[0], &.{.non_joiner}));
        // (What stands behind all, alone, is none that lacks a letter.)
        if (its > count and !(own[1] == .broken and its == 1 and kinds[0] == .last_behind)) count, sort = .{ its, own[1] };
    }
    return .{ @max(1, count), sort };
}

/// The letters that the grammar sees: without joiners, and without a non-joiner before a mark. Calls `add` for each with its number.
fn see(kinds: []const Kind, out: []Kind, numbers: []usize) usize {
    var count: usize = 0;
    for (kinds, 0..) |kind, i| {
        if (kind == .ignored) continue;
        if (kind == .non_joiner) {
            const next = for (kinds[i + 1 ..]) |other| {
                if (other != .ignored) break other;
            } else .other;
            if (isMark(next)) continue;
        }
        if (count == out.len) break;
        out[count], numbers[count] = .{ kind, i };
        count += 1;
    }
    return count;
}

/// How many characters of `text` are its first syllable. (The two parts of a sign that stands on both sides of a letter are read as two.)
pub fn length(text: []const u21) usize {
    var kinds: [grammar.most]Kind = undefined;
    var ends: [grammar.most]usize = undefined;
    var count: usize = 0;
    for (text, 1..) |character, end| {
        var room: [4]u21 = undefined;
        const both = apart(character, &room);
        // (A letter and the sign that makes another letter of it are that one.)
        if (end > 1 and both.len == 1 and together(text[end - 2], character) != null) {
            ends[count - 1] = end;
            continue;
        }
        for (both) |one| if (count < kinds.len) {
            kinds[count], ends[count] = .{ kindOf(one), end };
            count += 1;
        };
    }
    return ends[firstOf(kinds[0..count])[0] - 1];
}

/// `character`, or what it is made of: a sign that stands on both sides of a letter, and never a letter that its parts would be again.
pub fn apart(character: u21, room: *[4]u21) []const u21 {
    var from: usize = room.len - 1;
    room[from] = character;
    while (from > 0) : (from -= 1) {
        const own = for (&parts) |*own| {
            if (own[0] == room[from] and !own[3]) break own;
        } else break;
        room[from - 1], room[from] = .{ own[1], own[2] };
    }
    return room[from..];
}

/// How many of `kinds` are the first syllable, and what it is.
pub fn firstOf(kinds: []const Kind) struct { usize, Sort } {
    var seen: [grammar.most]Kind = undefined;
    var numbers: [grammar.most]usize = undefined;
    const count = see(kinds[0..@min(kinds.len, grammar.most)], &seen, &numbers);
    if (count == 0) return .{ kinds.len, .other };
    const own = begins(seen[0..count]);
    return .{ if (own[0] < count) numbers[own[0]] else kinds.len, own[1] };
}

// ---- Where its letters go ----

fn of(item: *const Item) Kind {
    return @fromBackingInt(item.kind);
}

fn isHalant(item: *const Item) bool {
    return !item.is_ligated and switch (of(item)) {
        .halant, .halant_or_sign, .stacker => true,
        else => false,
    };
}

/// Gives `mask` to the letters that may become the hook of an R: the first three, or that alone.
pub fn markHook(items: []Item, mask: u32) void {
    const most: usize = if (items.len != 0 and of(&items[0]) == .repha) 1 else 3;
    for (items[0..@min(items.len, most)]) |*item| item.mask |= mask;
}

/// The first of the letters with `mask` that the font has just made another letter of is of `kind` now.
pub fn tell(items: []Item, mask: u32, kind: Kind) void {
    for (items) |*item| {
        if (item.mask & mask == 0) return;
        if (!item.is_substituted) continue;
        item.kind = @backingInt(kind);
        return;
    }
}

pub fn reorder(sort: Sort, items: []Item) void {
    if (!sort.moves() or items.len == 0) return;
    // The hook of an R goes before the first sign behind the letters, or to the end.
    if (of(&items[0]) == .repha and items.len > 1) {
        const to: usize = for (items[1..], 1..) |*item, i| {
            if (isBehind(of(item)) or isHalant(item)) break i - 1;
        } else items.len - 1;
        std.mem.rotate(Item, items[0 .. to + 1], 1);
    }
    // What stands on the left goes behind the last halant before it, or to the beginning.
    var to: usize = 0;
    for (0..items.len) |i| {
        const item = &items[i];
        if (isHalant(item)) {
            to = i + 1;
        } else if ((of(item) == .vowel_before or of(item) == .sign_before) and item.partOf() == 0 and to < i) {
            std.mem.rotate(Item, items[to .. i + 1], i - to);
        }
    }
}

fn isBehind(kind: Kind) bool {
    return switch (kind) {
        .final_above, .final_below, .final_behind, .last_above, .last_below, .last_behind, .medial_above, .medial_below, .medial_behind, .medial_before, .vowel_above, .vowel_below, .vowel_behind, .vowel_before, .sign_above, .sign_below, .sign_behind, .sign_before => true,
        else => false,
    };
}

/// How a syllable stands beside the others of its word, for fonts that have forms for that (`isol`, `init`, `medi`, `fina`).
pub const Form = enum { alone, first, middle, last };

/// What `Joining` has to know of a syllable.
pub const Beside = struct {
    joins: bool,
    /// It has a non-joiner: the next one does not go with it.
    ends: bool,

    pub fn read(sort: Sort, kinds: []const Kind) Beside {
        const at: usize = if (kinds.len != 0 and (kinds[0] == .repha or kinds[0] == .stacking)) 1 else 0;
        return .{ .joins = sort.joins() and !(at < kinds.len and kinds[at] == .placeholder), .ends = std.mem.indexOfScalar(Kind, kinds, .non_joiner) != null };
    }
};

/// The form of each syllable; null for one that has none.
pub fn formsOf(all: []const Beside, out: []?Form) void {
    var before: ?Form = null;
    for (all, 0..) |*own, i| {
        out[i] = null;
        if (own.joins) {
            const is_joined = before == .last or before == .alone;
            if (is_joined) out[i - 1] = if (before == .last) .middle else .first;
            out[i] = if (is_joined) .last else .alone;
        }
        before = if (own.ends) null else out[i];
    }
}

test "the rows go up, no letter is in two of them, and what is asked first of a letter's script agrees with them" {
    const testing = std.testing;
    for (rows[1..], rows[0 .. rows.len - 1]) |*own, *before| try testing.expect(own.first >= before.first + before.kinds.len);
    for (&rows) |*row| {
        try testing.expectEqual(row.script, scriptOf(row.first));
        try testing.expectEqual(row.script, scriptOf(row.first + @as(u21, @intCast(row.kinds.len)) - 1));
    }
    for (&scripts, 0..) |*script, i| {
        try testing.expectEqual(i, scriptOf(script.letter));
        try testing.expectEqual(Kind.base, kindOf(script.letter));
    }
    for ([_]u21{ 'k', 0x915, 0x1780, 0x1000, 0x4E00, 0xAC00, 0x1F600, 0x10FFFF }) |other| try testing.expectEqual(null, scriptOf(other));
}

test "where a syllable ends, and what moves in it" {
    const testing = std.testing;
    const cases = [_]struct { []const u21, []const usize }{
        // "Sri Lanka" in Sinhala: a letter, the halant, a joiner and an R; "Tibet" and a stack of three; "Java", and an R that goes under another.
        .{ &.{ 0xDC1, 0xDCA, 0x200D, 0xDBB, 0xDD3, 0xDBD, 0xD82 }, &.{ 5, 2 } },
        .{ &.{ 0xF56, 0xF7C, 0xF51, 0xF66, 0xF90, 0xFB2, 0xF72 }, &.{ 2, 1, 4 } },
        .{ &.{ 0xA997, 0xA9AE, 0xA98F, 0xA9BF, 0xA9A0, 0xA9C0, 0xA9A0 }, &.{ 1, 1, 2, 3 } },
        // A sign of a vowel that is two others is one letter's all the same; and a letter with the sign that makes another of it is that one.
        .{ &.{ 0xD9A, 0xDDC, 0xD9A }, &.{ 2, 1 } },
        .{ &.{ 0x1B05, 0x1B35, 0x1B37 }, &.{3} },
        .{ &.{ 0xDCF, 0xD9A }, &.{ 1, 1 } },
    };
    for (cases) |own| {
        errdefer std.debug.print("{any}\n", .{own[0]});
        var at: usize = 0;
        for (own[1]) |wanted| {
            const count = length(own[0][at..]);
            try testing.expectEqual(wanted, count);
            at += count;
        }
        try testing.expectEqual(own[0].len, at);
    }
    // The vowel of a KA with a YA under it stands before both, but not before a halant that is seen.
    var items: [4]Item = undefined;
    for ([_][2][4]u16{ .{ .{ 0xD9A, 0xDBA, 0xDCF, 0xDD9 }, .{ 0xDD9, 0xD9A, 0xDBA, 0xDCF } }, .{ .{ 0xD9A, 0xDCA, 0xDBA, 0xDD9 }, .{ 0xD9A, 0xDCA, 0xDD9, 0xDBA } } }) |own| {
        for (&items, own[0]) |*item, character| item.* = .{ .glyph = character, .kind = @backingInt(kindOf(character)) };
        reorder(.standard, &items);
        for (&items, own[1]) |*item, wanted| try testing.expectEqual(wanted, item.glyph);
    }
}

test "the forms of syllables beside one another" {
    const testing = std.testing;
    const own: Beside = .{ .joins = true, .ends = false };
    var forms: [7]?Form = undefined;
    formsOf(&.{ own, own, own, .{ .joins = false, .ends = false }, own, .{ .joins = true, .ends = true }, own }, &forms);
    try testing.expectEqual([7]?Form{ .first, .middle, .last, null, .first, .last, .alone }, forms);
}
