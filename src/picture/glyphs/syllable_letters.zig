//! What a character is in a syllable of the scripts of India, and where such a letter goes in it (syllables.zig).
//!
//! From IndicSyllabicCategory.txt (SHA256 a2b3aacf6b3e7bad4ca351ef985d9543825e20280ff280c25f646d9bc4ce304c), IndicPositionalCategory.txt (SHA256
//! c9ad44d267c317ee0e1ec66cbd4d15033c2964f905d11fc8905915f9a5a9ae52) and UnicodeData.txt (SHA256 0736451de439ae7baf1425136617da495e09ee5afbe6e394374db7009ea08950) of
//! https://www.unicode.org/Public/18.0.0/ucd/, read with a script that is kept in no commit. Which of Unicode's classes is which here, what is different for some letters, and where the signs of a
//! script's vowels go, is by the rules of HarfBuzz's src/gen-indic-table.py at 15.2.0 (THIRD_PARTY_NOTICES.md, "HarfBuzz's shapers").
//! Copyright (c) 2026 Unicode, Inc. Unicode and the Unicode Logo are registered trademarks of Unicode, Inc. in the U.S. and other countries. For terms of use and license, see
//! https://www.unicode.org/terms_of_use.html

const hot = @import("invariant").hot;
const mainland = @import("mainland.zig");
const universal = @import("universal.zig");

pub const Kind = enum(u8) {
    other,
    consonant,
    vowel,
    /// A dot that makes another letter of the one before it.
    nukta,
    /// The sign that takes the vowel from the consonant before it, which joins the next one then.
    halant,
    non_joiner,
    joiner,
    /// The sign of a vowel behind a consonant.
    matra,
    /// One that may stand behind a sign of the nose (Gurmukhi's II).
    late_matra,
    /// What a syllable ends with: the signs of the nose, of a breath.
    modifier,
    /// One that stands where no letter is under it.
    lone_modifier,
    /// Accents of the Vedas.
    accent,
    /// A digit, or whatever else may have signs on it.
    placeholder,
    dotted_circle,
    register,
    /// Malayalam's dot over the consonant behind it.
    repha,
    /// The letter R, which has shapes of its own beside others.
    ra,
    medial,
    symbol,
    /// A consonant that the next one stands under without a sign.
    stacker,
};

/// Where it goes from the beginning of a syllable to its end. The order is that of the syllable's parts.
pub const Place = enum(u8) {
    start,
    ra_to_become_reph,
    before_all,
    before_base,
    base,
    after_main,
    above,
    before_sub,
    below,
    after_sub,
    before_post,
    post,
    after_post,
    modifiers,
    end,
};

const Row = struct { first: u21, kinds: *const [64]u8, places: *const [64]u8 };

const rows = [_]Row{
    .{ .first = 0x900, .kinds = "SSSSVVVVVVVVVVVVVVVVVCCCCCCCCCCCCCCCCCCCCCCCCCCCrCCCCCCCCCMMNYMM", .places = "vvvvbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb)).v)m" },
    .{ .first = 0x940, .kinds = "MMMMMMMMMMMMMHMM.AASSMMMCCCCCCCCVVMM..PPPPPPPPPP..VVVVVVCCCCCCCC", .places = ")))))))))))))lm).vvvv)))bbbbbbbbbb))..bbbbbbbbbb..bbbbbbbbbbbbbb" },
    .{ .first = 0x980, .kinds = "PSSS.VVVVVVVV..VV..VVCCCCCCCCCCCCCCCCCCCC.CCCCCCr.C...CCCC..NYMM", .places = "bvvv.bbbbbbbb..bb..bbbbbbbbbbbbbbbbbbbbbb.bbbbbbb.b...bbbb...v>m" },
    .{ .first = 0x9C0, .kinds = "MMMMM..MM..MMHC........M....CC.CVVMM..PPPPPPPPPPrC..........P.S.", .places = ">))))..mm..>>lb........>....bb.bbb))..bbbbbbbbbbbb..........b.v." },
    .{ .first = 0xA00, .kinds = ".SSS.VVVVVV....VV..VVCCCCCCCCCCCCCCCCCCCC.CCCCCCr.CC.CC.CC..N.MM", .places = ".vvv.bbbbbb....bb..bbbbbbbbbbbbbbbbbbbbbb.bbbbbbb.bb.bb.bb....>m" },
    .{ .first = 0xA40, .kinds = "mMM....MM..MMH...M.......CCCC.C.......PPPPPPPPPPSSCC.c..........", .places = ">>>....>>..>>l...l.......bbbb.b.......bbbbbbbbbbvvbb.b.........." },
    .{ .first = 0xA80, .kinds = ".SSS.VVVVVVVVV.VVV.VVCCCCCCCCCCCCCCCCCCCC.CCCCCCr.CC.CCCCC..NYMM", .places = ".vvv.bbbbbbbbb.bbb.bbbbbbbbbbbbbbbbbbbbbb.bbbbbbb.bb.bbbbb...v>m" },
    .{ .first = 0xAC0, .kinds = "MMMMMM.MMM.MMH..................VVMM..PPPPPPPPPP.........CANANNN", .places = ">>>>>).))>.>>l..................bb>>..bbbbbbbbbb.........bv.v..." },
    .{ .first = 0xB00, .kinds = ".SSS.VVVVVVVV..VV..VVCCCCCCCCCCCCCCCCCCCC.CCCCCCr.CC.CCCCC..NYMM", .places = ".(vv.bbbbbbbb..bb..bbbbbbbbbbbbbbbbbbbbbb.bbbbbbb.bb.bbbbb...v>a" },
    .{ .first = 0xB40, .kinds = "MMMMM..MM..MMH.....MMNMM....CC.CVVMM..PPPPPPPPPP.C..............", .places = ">))))..ma..>>l.....aa.a>....bb.bbb))..bbbbbbbbbb.b.............." },
    .{ .first = 0xB80, .kinds = "..S..VVVVVV...VVV.VVVC...CC.C.CC...CC...CCC...CCrCCCCCCCCC....MM", .places = "..v..bbbbbb...bbb.bbbb...bb.b.bb...bb...bbb...bbbbbbbbbbbb....>>" },
    .{ .first = 0xBC0, .kinds = "MMM...MMM.MMMH.........M..............PPPPPPPPPP................", .places = ")>>...mmm.>>>t.........>..............bbbbbbbbbb................" },
    .{ .first = 0xC00, .kinds = "SSSSSVVVVVVVV.VVV.VVVCCCCCCCCCCCCCCCCCCCC.CCCCCCrCCCCCCCCC..NYMM", .places = "vvvvvbbbbbbbb.bbb.bbbbbbbbbbbbbbbbbbbbbbb.bbbbbbbbbbbbbbbb...v((" },
    .{ .first = 0xC40, .kinds = "MMMMM.MMM.MMMH.......MM.CCC..C..VVMM..PPPPPPPPPP................", .places = "((()).(((.(((t.......((.bbb..b..bb((..bbbbbbbbbb................" },
    .{ .first = 0xC80, .kinds = "PSSS.VVVVVVVV.VVV.VVVCCCCCCCCCCCCCCCCCCCC.CCCCCCrCCC.CCCCC..NYMM", .places = "bvvv.bbbbbbbb.bbb.bbbbbbbbbbbbbbbbbbbbbbb.bbbbbbbbbb.bbbbb...v((" },
    .{ .first = 0xCC0, .kinds = "MMMMM.MMM.MMMH.......MM......CC.VVMM..PPPPPPPPPP.KKS............", .places = "((()).()).))(t.......))......bb.bb((..bbbbbbbbbb.bbv............" },
    .{ .first = 0xD00, .kinds = "SSSSPVVVVVVVV.VVV.VVVCCCCCCCCCCCCCCCCCCCCCCCCCCCrCCCCCCCCCCMMYMM", .places = "vvvvbbbbbbbbb.bbb.bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb))v>>" },
    .{ .first = 0xD40, .kinds = "MMMMM.MMM.MMMHR.....CCCM.......VVVMM..PPPPPPPPPP..........CCCCCC", .places = ">>>>>.mmm.>>>t......bbb>.......bbb>>..bbbbbbbbbb..........bbbbbb" },
    .{ .first = 0x1CC0, .kinds = "................AAA.AAAAAAAAAAAAAAAAAAAAAYYYYAYYYYCCAKKAAAP.....", .places = "................vvv.vvvvvvvvvvvvvvvvvvvvvvvvvvvvvvbbvbbvvvb....." },
    .{ .first = 0xA8C0, .kinds = "................................AAAAAAAAAAAAAAAAAAYYYYYY......VM", .places = "................................vvvvvvvvvvvvvvvvvvvvvvvv......b)" },
    .{ .first = 0x11300, .kinds = ".SSS.......................................................NN...", .places = ".vvv............................................................" },
};

/// Whether a text of these is shaped by syllables: asked of each letter from U+0300 on. (Not the full stop and the double one, which several scripts have, and which stand for themselves.)
pub fn isOne(character: u21) callconv(hot) bool {
    if (character < 0x900) return false;
    if (character < 0xD80) return character | 1 != 0x965;
    // (Most of what is asked beyond is a letter of Han or of Korean.)
    if (character >= 0x1CD0 and character < 0xA800 or character >= 0xAC00 and character < 0x10000) return false;
    return isBeyond(character);
}

fn isBeyond(character: u21) bool {
    return mainland.scriptOf(character) != null or universal.scriptOf(character) != null;
}

pub fn of(character: u21) struct { Kind, Place } {
    switch (character) {
        0x200C => return .{ .non_joiner, .end },
        0x200D => return .{ .joiner, .end },
        0xA0, '-', 0xD7, 0x2010...0x2015, 0x2022, 0x25FB...0x25FE => return .{ .placeholder, .base },
        0x25CC => return .{ .dotted_circle, .base },
        0xB2, 0xB3, 0x2074, 0x2082...0x2084 => return .{ .modifier, .modifiers },
        else => {},
    }
    for (&rows) |*row| if (character >= row.first and character < row.first + 64) {
        const i = character - row.first;
        return .{ switch (row.kinds[i]) {
            'C' => .consonant,
            'V' => .vowel,
            'N' => .nukta,
            'H' => .halant,
            'n' => .non_joiner,
            'j' => .joiner,
            'M' => .matra,
            'm' => .late_matra,
            'S' => .modifier,
            'z' => .lone_modifier,
            'A' => .accent,
            'P' => .placeholder,
            'O' => .dotted_circle,
            's' => .register,
            'R' => .repha,
            'r' => .ra,
            'c' => .medial,
            'Y' => .symbol,
            'K' => .stacker,
            else => .other,
        }, switch (row.places[i]) {
            'm' => .before_all,
            '<' => .before_base,
            'b' => .base,
            'a' => .after_main,
            't' => .above,
            '(' => .before_sub,
            'l' => .below,
            ')' => .after_sub,
            'p' => .post,
            '>' => .after_post,
            'v' => .modifiers,
            else => .end,
        } };
    };
    return .{ .other, .end };
}

/// The characters that are two others, one behind the other (Unicode's canonical decompositions): signs of a vowel that stand on two sides of a letter, and letters with their dot.
const parts = [_][3]u16{
    .{ 0x929, 0x928, 0x93C }, .{ 0x931, 0x930, 0x93C }, .{ 0x934, 0x933, 0x93C }, .{ 0x958, 0x915, 0x93C }, .{ 0x959, 0x916, 0x93C }, .{ 0x95A, 0x917, 0x93C }, .{ 0x95B, 0x91C, 0x93C }, .{ 0x95C, 0x921, 0x93C },
    .{ 0x95D, 0x922, 0x93C }, .{ 0x95E, 0x92B, 0x93C }, .{ 0x95F, 0x92F, 0x93C }, .{ 0x9CB, 0x9C7, 0x9BE }, .{ 0x9CC, 0x9C7, 0x9D7 }, .{ 0x9DC, 0x9A1, 0x9BC }, .{ 0x9DD, 0x9A2, 0x9BC }, .{ 0x9DF, 0x9AF, 0x9BC },
    .{ 0xA33, 0xA32, 0xA3C }, .{ 0xA36, 0xA38, 0xA3C }, .{ 0xA59, 0xA16, 0xA3C }, .{ 0xA5A, 0xA17, 0xA3C }, .{ 0xA5B, 0xA1C, 0xA3C }, .{ 0xA5E, 0xA2B, 0xA3C }, .{ 0xB48, 0xB47, 0xB56 }, .{ 0xB4B, 0xB47, 0xB3E },
    .{ 0xB4C, 0xB47, 0xB57 }, .{ 0xB5C, 0xB21, 0xB3C }, .{ 0xB5D, 0xB22, 0xB3C }, .{ 0xB94, 0xB92, 0xBD7 }, .{ 0xBCA, 0xBC6, 0xBBE }, .{ 0xBCB, 0xBC7, 0xBBE }, .{ 0xBCC, 0xBC6, 0xBD7 }, .{ 0xC48, 0xC46, 0xC56 },
    .{ 0xCC0, 0xCBF, 0xCD5 }, .{ 0xCC7, 0xCC6, 0xCD5 }, .{ 0xCC8, 0xCC6, 0xCD6 }, .{ 0xCCA, 0xCC6, 0xCC2 }, .{ 0xCCB, 0xCCA, 0xCD5 }, .{ 0xD4A, 0xD46, 0xD3E }, .{ 0xD4B, 0xD47, 0xD3E }, .{ 0xD4C, 0xD46, 0xD57 },
};

/// The two that `character` is; null for one that is itself.
pub fn partsOf(character: u21) ?[2]u21 {
    // (Not taken apart: HarfBuzz's `decompose_indic`.)
    switch (character) {
        0x931, 0x9DC, 0x9DD, 0xB94 => return null,
        else => {},
    }
    for (&parts) |*own| if (own[0] == character) return .{ own[1], own[2] };
    return null;
}

/// The one letter for `first` and the dot `second`, where Unicode has it so again; null for signs of vowels, which stay in their parts.
pub fn together(first: u21, second: u21) ?u21 {
    return switch (second) {
        0x93C => switch (first) {
            0x928 => 0x929,
            0x930 => 0x931,
            0x933 => 0x934,
            else => null,
        },
        0x9BC => if (first == 0x9AF) 0x9DF else null,
        0xBD7 => if (first == 0xB92) 0xB94 else null,
        0x102E => if (first == 0x1025) 0x1026 else null,
        else => null,
    };
}

/// In which order the marks of one letter stand, whichever way they are written (Unicode's Canonical_Combining_Class; Telugu's signs of length come before a halant, as HarfBuzz's `_hb_modified_combining_class`
/// has it). 0 for what is no mark, or one that stays where it is.
pub fn orderOf(character: u21) u8 {
    return switch (character) {
        0xC55 => 4,
        0xC56 => 5,
        0xE38, 0xE39 => 3,
        0xE48...0xE4B => 107,
        0xEB8, 0xEB9 => 118,
        0xEC8...0xECB => 122,
        0x93C, 0x9BC, 0xA3C, 0xABC, 0xB3C, 0xC3C, 0xCBC, 0x1037 => 7,
        0x94D, 0x9CD, 0xA4D, 0xACD, 0xB4D, 0xBCD, 0xC4D, 0xCCD, 0xD3B, 0xD3C, 0xD4D, 0xE3A, 0xEBA, 0x1039, 0x103A, 0x17D2 => 9,
        0x1CD4, 0x1CE2...0x1CE8 => 1,
        0x108D, 0x952, 0x1CD5...0x1CD9, 0x1CDC...0x1CDF, 0x1CED => 220,
        0x17DD, 0x951, 0x953, 0x954, 0x9FE, 0x1CD0...0x1CD2, 0x1CDA, 0x1CDB, 0x1CE0, 0x1CF4, 0x1CF8, 0x1CF9, 0xA8E0...0xA8F1 => 230,
        else => 0,
    };
}
