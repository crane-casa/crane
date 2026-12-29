//! Syllables of Khmer, Burmese, Thai and Lao (GitHub #2061), for syllables.zig, which has those of India: signs of vowels before the consonant that they are spoken behind, consonants that stand under others, and marks
//! on both, in the order that fonts for them want (https://learn.microsoft.com/en-us/typography/script-development/khmer and .../myanmar).
//!
//! The grammars and the reorderings are translated from HarfBuzz, with changes (src/hb-ot-shaper-khmer.cc, src/hb-ot-shaper-khmer-machine.rl, src/hb-ot-shaper-myanmar.cc and
//! src/hb-ot-shaper-myanmar-machine.rl of https://github.com/harfbuzz/harfbuzz at 15.2.0; THIRD_PARTY_NOTICES.md, "HarfBuzz's shapers"). Thai and Lao need no grammar: their vowels to the left are written
//! there, and all that a font wants otherwise than it is written is the sign of an AM (`amApart`, by src/hb-ot-shaper-thai.cc). Left out of that file: the marks of other places that fonts for Windows and for the
//! Mac had in the nineties for want of rules, with numbers of their own.
//!
//! What a letter is, is from the files of Unicode 18.0.0 that syllable_letters.zig names, by the rules of HarfBuzz's src/gen-indic-table.py. Left out: the selectors of a letter's form (U+FE00), with which some
//! texts in Khamti are written, and texts in the older code of Burmese that Unicode does not have (Zawgyi).

const std = @import("std");
const grammar = @import("grammar.zig");
const rules = @import("rules.zig");
const Item = rules.Item;
const Ends = grammar.Ends;

pub const Script = enum {
    khmer,
    burmese,
    thai,
    lao,

    /// Whether letters are all that it has, and marks on them.
    pub fn isPlain(self: Script) bool {
        return self == .thai or self == .lao;
    }
};

/// Which one `character` is of; null for a letter of any other script.
pub fn scriptOf(character: u21) ?Script {
    return switch (character) {
        0x1000...0x109F, 0xA9E0...0xA9FF, 0xAA60...0xAA7F => .burmese,
        0x1780...0x17FF => .khmer,
        // (Not the sign of the baht, which stands for itself.)
        0xE01...0xE3A, 0xE40...0xE7F => .thai,
        0xE80...0xEFF => .lao,
        else => null,
    };
}

/// What a character is in a syllable. (An `Item.kind` of these two scripts is one of these.)
pub const Kind = enum(u8) {
    other,
    consonant,
    vowel,
    /// Khmer's sign before a consonant that stands under the one before it, and Burmese's.
    under,
    non_joiner,
    joiner,
    placeholder,
    dotted_circle,
    /// Khmer's R, and what may be Burmese's hook over a consonant.
    ra,
    vowel_above,
    vowel_below,
    vowel_before,
    vowel_behind,
    /// Khmer's signs that make another sound of a consonant, and those at the vowel and at the end.
    register,
    sign,
    last_sign,
    /// Burmese: the dot below, the sign of the nose, the one that takes a vowel, tones, and the four consonants in the middle and Mon's.
    dot_below,
    nose,
    killer,
    tone,
    shan_tone,
    medial_y,
    medial_r,
    medial_w,
    medial_h,
    medial_l,
};

const Row = struct { first: u21, kinds: []const u8 };

const rows = [_]Row{
    .{ .first = 0x1780, .kinds = "CCCCCCCCCCCCCCCCCCCCCCCCCCrCCCCCCCCVVVVVVVVVVVVVVVVV..>^^^^___^>><<<>>xyyooxoxxxxxHy.....P...y..PPPPPPPPPP......................" },
    .{ .first = 0x1000, .kinds = "CCCCrCCCCCCCCCCCCCCCCCCCCCCrCCCCCVVVVVVVVVV>>^^__<A^^^ANSHaYRWhCPPPPPPPPPPPP..C.CCVVVV>>__rCCCYYlC>TTCC>>TTTTTCCC^^^^CCCCCCCCCCCCCW><^^SSSSSSSCSPPPPPPPPPPSSS^.." },
    .{ .first = 0xA9E0, .kinds = "CCCCC^.CCCCCCCCCPPPPPPPPPPCCCCC." },
    .{ .first = 0xAA60, .kinds = "CCCCCCCCCCCCCCCC.CCCPPP...CTNNCC" },
};

/// The two that a sign of a vowel is which stands on both sides of a letter (Khmer: the one on the left, and what is left of it, which fonts have under its own name); null for any other.
pub fn partsOf(character: u21) ?[2]u21 {
    return switch (character) {
        0x17BE...0x17C0, 0x17C4, 0x17C5 => .{ 0x17C1, character },
        else => null,
    };
}

pub fn kindOf(character: u21) Kind {
    switch (character) {
        0x200C => return .non_joiner,
        0x200D => return .joiner,
        0x25CC => return .dotted_circle,
        else => {},
    }
    if (character >= 0xE00 and character < 0xF00) return switch (character & ~@as(u21, 0x80)) {
        // (An AM is a mark and a letter: with the one before it that is one.)
        0xE31, 0xE33...0xE3C, 0xE47...0xE4E => .sign,
        else => .consonant,
    };
    for (&rows) |*row| if (character >= row.first and character - row.first < row.kinds.len) return switch (row.kinds[character - row.first]) {
        'C' => .consonant,
        'V' => .vowel,
        'H' => .under,
        'P' => .placeholder,
        'r' => .ra,
        '^' => .vowel_above,
        '_' => .vowel_below,
        '<' => .vowel_before,
        '>' => .vowel_behind,
        'o' => .register,
        'x' => .sign,
        'y' => .last_sign,
        'N' => .dot_below,
        'A' => .nose,
        'a' => .killer,
        'S' => .tone,
        'T' => .shan_tone,
        'Y' => .medial_y,
        'R' => .medial_r,
        'W' => .medial_w,
        'h' => .medial_h,
        'l' => .medial_l,
        else => .other,
    };
    return .other;
}

// ---- Which characters are a syllable ----

const Text = grammar.Text(Kind);

const joiners = [_]Kind{ .joiner, .non_joiner };

const Khmer = struct {
    const consonants = [_]Kind{ .consonant, .ra, .vowel };

    fn consonant(text: *const Text, from: Ends) Ends {
        const own = text.one(from, &consonants);
        return own | text.one(text.maybe(own, &joiners), &.{.register});
    }

    fn sign(text: *const Text, from: Ends) Ends {
        return text.one(text.many(from, &joiners), &.{.sign});
    }

    fn signs(text: *const Text, from: Ends) Ends {
        return text.often(from, sign);
    }

    fn consonantUnder(text: *const Text, from: Ends) Ends {
        return consonant(text, text.one(from, &.{.under}));
    }

    fn rest(text: *const Text, from: Ends) Ends {
        const all = text.often(text.maybe(from, &.{.register}), consonantUnder);
        var vowels = signs(text, text.maybe(signs(text, all), &.{.vowel_before}));
        vowels = signs(text, text.maybe(vowels, &.{.vowel_below}));
        vowels = signs(text, vowels | text.one(text.maybe(vowels, &joiners), &.{.vowel_above}));
        const tail = signs(text, text.maybe(vowels, &.{.vowel_behind}));
        const last = tail | text.one(text.one(tail, &.{.under}), &consonants);
        return text.one(all, &.{.under}) | text.many(last, &.{.last_sign});
    }

    fn whole(text: *const Text) Ends {
        return rest(text, consonant(text, grammar.start) | text.one(grammar.start, &.{ .placeholder, .dotted_circle }));
    }

    fn broken(text: *const Text) Ends {
        return rest(text, grammar.start);
    }
};

const Burmese = struct {
    fn vowelsAndSigns(text: *const Text, from: Ends) Ends {
        return text.many(text.many(from, &.{.vowel_above}), &.{.nose});
    }

    fn dot(text: *const Text, from: Ends) Ends {
        return from | text.maybe(text.one(from, &.{.dot_below}), &.{.killer});
    }

    fn medials(text: *const Text, from: Ends) Ends {
        const first = text.maybe(text.maybe(text.maybe(from, &.{.medial_y}), &.{.killer}), &.{.medial_r});
        const w = text.maybe(text.maybe(text.one(first, &.{.medial_w}), &.{.medial_h}), &.{.medial_l});
        const h = text.maybe(text.one(first, &.{.medial_h}), &.{.medial_l});
        return first | text.maybe(w | h | text.one(first, &.{.medial_l}), &.{.killer});
    }

    fn vowelBehind(text: *const Text, from: Ends) Ends {
        const own = text.maybe(text.maybe(text.one(from, &.{.vowel_behind}), &.{.medial_h}), &.{.medial_l});
        return dot(text, vowelsAndSigns(text, text.many(own, &.{.killer})));
    }

    fn tones(text: *const Text, from: Ends) Ends {
        const shan = text.many(text.one(from, &.{.shan_tone}), &.{.nose});
        return text.one(from, &.{.tone}) | text.maybe(text.maybe(shan, &.{.dot_below}), &.{.killer});
    }

    fn consonantUnder(text: *const Text, from: Ends) Ends {
        return text.one(text.one(from, &.{.under}), &.{ .consonant, .ra, .vowel });
    }

    fn rest(text: *const Text, from: Ends) Ends {
        const all = text.often(from, consonantUnder);
        const middle = medials(text, text.many(all, &.{.killer}));
        const above = text.many(text.many(middle, &.{.vowel_before}), &.{.vowel_above});
        const main = dot(text, text.many(text.many(above, &.{.vowel_below}), &.{.nose}));
        const tail = text.often(text.often(main, vowelBehind), tones);
        return text.one(all, &.{.under}) | text.maybe(tail, &joiners);
    }

    /// The hook that an NGA, or an R, becomes with the two signs behind it.
    fn hook(text: *const Text) Ends {
        return text.one(text.one(text.one(grammar.start, &.{.ra}), &.{.killer}), &.{.under});
    }

    fn whole(text: *const Text) Ends {
        return rest(text, text.one(grammar.start | hook(text), &.{ .consonant, .ra, .vowel, .placeholder, .dotted_circle }));
    }

    fn broken(text: *const Text) Ends {
        return rest(text, grammar.start | hook(text));
    }
};

pub const Sort = enum { whole, broken, other };

/// How many characters `kinds` begins a syllable with, and whether it lacks what its signs stand on.
pub fn begins(script: Script, kinds: []const Kind) struct { usize, Sort } {
    const text: Text = .of(kinds);
    const whole, const broken = switch (script) {
        .khmer => .{ grammar.last(Khmer.whole(&text)), grammar.last(Khmer.broken(&text)) },
        .burmese => .{ grammar.last(Burmese.whole(&text)), grammar.last(Burmese.broken(&text)) },
        .thai, .lao => return .{ 1, .other },
    };
    if (whole != 0 and whole >= broken) return .{ whole, .whole };
    // (A joiner alone is no syllable.)
    if (broken == 0 or (script == .burmese and broken == 1 and (kinds[0] == .joiner or kinds[0] == .non_joiner))) return .{ 1, .other };
    return .{ broken, .broken };
}

/// How many characters of `text` are its first syllable.
pub fn length(script: Script, text: []const u21) usize {
    if (script.isPlain()) {
        // The ring of an AM and the AA that it is with, whichever marks are between them.
        var has_ring = text[0] & ~@as(u21, 0x80) == ring;
        return for (text[1..], 1..) |character, i| {
            const own = character & ~@as(u21, 0x80);
            if (own == ring) has_ring = true else if (own == aa and has_ring) has_ring = false else if (kindOf(character) != .sign) break i;
        } else text.len;
    }
    var kinds: [grammar.most]Kind = undefined;
    // (The two parts of a sign that stands on both sides of a letter are read as two.)
    var ends: [grammar.most]usize = undefined;
    var count: usize = 0;
    for (text, 1..) |character, end| {
        const both: [2]u21 = partsOf(character) orelse .{ character, 0 };
        for (both) |one| if (one != 0 and count < kinds.len) {
            kinds[count], ends[count] = .{ kindOf(one), end };
            count += 1;
        };
    }
    return ends[begins(script, kinds[0..count])[0] - 1];
}

/// Of Thai; those of Lao are 0x80 behind them.
const aa = 0xE32;
const am = 0xE33;
const ring = 0xE4D;

/// `text` with each sign of an AM as the ring that it is on the letter before it, below the marks that stand over that, and an AA.
pub fn amApart(text: []const u21, out: []u21) []const u21 {
    var count: usize = 0;
    for (text) |character| {
        if (count + 2 > out.len) break;
        if (character & ~@as(u21, 0x80) != am) {
            out[count] = character;
            count += 1;
            continue;
        }
        var at = count;
        while (at > 0 and switch (out[at - 1] & ~@as(u21, 0x80)) {
            0xE31, 0xE34...0xE37, 0xE3B, 0xE47...0xE4E => true,
            else => false,
        }) : (at -= 1) out[at] = out[at - 1];
        out[at] = character - am + ring;
        out[count + 1] = character - am + aa;
        count += 2;
    }
    return out[0..count];
}

// ---- Where its letters go ----

fn of(item: *const Item) Kind {
    return @fromBackingInt(item.kind);
}

/// Khmer: an R under another goes to the left of all, and so does the sign of a vowel that stands there. The masks are those of the features by which what is behind the first letter has its shapes; `behind_ra`
/// is of the one for what comes after such an R.
pub fn reorderKhmer(items: []Item, others: u32, ra: u32, behind_ra: u32) void {
    if (items.len == 0) return;
    for (items[1..]) |*item| item.mask |= others;
    var count: usize = 0;
    for (1..items.len) |i| {
        if (of(&items[i]) == .under and count < 2 and i + 1 < items.len) {
            count += 1;
            if (of(&items[i + 1]) != .ra) continue;
            for (items[i..][0..2]) |*item| item.mask |= ra;
            for (items[i + 2 ..]) |*item| item.mask |= behind_ra;
            std.mem.rotate(Item, items[0 .. i + 2], i);
            count = 2;
        } else if (of(&items[i]) == .vowel_before) std.mem.rotate(Item, items[0 .. i + 1], i);
    }
}

/// Where a letter goes in a syllable of Burmese, from its beginning to its end.
const Place = enum(u8) { vowels_before, before, base, hook, before_below, below, behind };

pub fn reorderBurmese(items: []Item) void {
    const has_hook = items.len >= 3 and of(&items[0]) == .ra and of(&items[1]) == .killer and of(&items[2]) == .under;
    const from: usize = if (has_hook) 3 else 0;
    const base = for (items[from..], from..) |*item, i| {
        if (!item.is_ligated and switch (of(item)) {
            .consonant, .ra, .vowel, .placeholder, .dotted_circle => true,
            else => false,
        }) break i;
    } else from;
    var place: Place = .hook;
    for (items, 0..) |*item, i| item.place = @backingInt(@as(Place, if (i < from) .hook else if (i < base) .before else if (i == base) .base else switch (of(item)) {
        .medial_r => .before,
        .vowel_before => .vowels_before,
        .nose => if (place == .below) .before_below else place,
        .vowel_below => own: {
            if (place == .hook) place = .below;
            break :own place;
        },
        else => own: {
            if (place == .below) place = .behind;
            break :own place;
        },
    }));
    for (1..items.len) |i| {
        const item = items[i];
        var j = i;
        while (j > 0 and items[j - 1].place > item.place) : (j -= 1) items[j] = items[j - 1];
        items[j] = item;
    }
    // Of several vowels to the left the last one is the first.
    var count: usize = 0;
    while (count < items.len and items[count].place == @backingInt(Place.vowels_before)) count += 1;
    std.mem.reverse(Item, items[0..count]);
}

test "a syllable of Khmer and of Burmese ends where its last sign does, and a sign without a letter is one that lacks it" {
    const testing = std.testing;
    const cases = [_]struct { Script, []const u21, []const usize }{
        // "Khmer", its language: a consonant under another, signs of vowels on both sides, and one that is two.
        .{ .khmer, &.{ 0x1781, 0x17D2, 0x1798, 0x17C2, 0x179A }, &.{ 4, 1 } },
        .{ .khmer, &.{ 0x1797, 0x17B6, 0x179F, 0x17B6 }, &.{ 2, 2 } },
        .{ .khmer, &.{ 0x178F, 0x17D2, 0x179A, 0x17BC, 0x179C, 0x1791, 0x17C5, 0x17C7 }, &.{ 4, 1, 3 } },
        .{ .khmer, &.{ 0x17C1, 0x17C6, 0x1780 }, &.{ 2, 1 } },
        // (The left half of the second sign may not stand behind the first one.)
        .{ .khmer, &.{ 0x178D, 0x17BA, 0x17C4 }, &.{ 2, 1 } },
        // "Myanmar" in it: a medial R and a killer; the hook of an NGA over the consonant behind it; a consonant under another; a dot below.
        .{ .burmese, &.{ 0x1019, 0x103C, 0x1014, 0x103A, 0x1019, 0x102C }, &.{ 2, 2, 2 } },
        .{ .burmese, &.{ 0x1021, 0x1004, 0x103A, 0x1039, 0x1002, 0x101C, 0x102D, 0x1015, 0x103A }, &.{ 1, 4, 2, 2 } },
        .{ .burmese, &.{ 0x1000, 0x1039, 0x1000, 0x1031, 0x102C, 0x1037, 0x103A, 0x1038 }, &.{8} },
        .{ .burmese, &.{ 0x103C, 0x1000 }, &.{ 1, 1 } },
        // "Water" and "is" in Thai: a tone below the sign of an AM, as it is written and as fonts have it, in two parts; and the vowel to the left is a letter of its own.
        .{ .thai, &.{ 0xE19, 0xE49, 0xE33, 0xE40, 0xE1B, 0xE47, 0xE19 }, &.{ 3, 1, 2, 1 } },
        .{ .thai, &.{ 0xE19, 0xE4D, 0xE49, 0xE32, 0xE19, 0xE32 }, &.{ 4, 1, 1 } },
        .{ .lao, &.{ 0xE99, 0xEC9, 0xEB3, 0xEA5, 0xEB2, 0xEA7 }, &.{ 3, 1, 1, 1 } },
    };
    for (cases) |row| {
        errdefer std.debug.print("{any}\n", .{row[1]});
        var at: usize = 0;
        for (row[2]) |wanted| {
            const own = length(row[0], row[1][at..]);
            try testing.expectEqual(wanted, own);
            at += own;
        }
        try testing.expectEqual(row[1].len, at);
    }
    var kinds: [3]Kind = undefined;
    for (&kinds, [_]u21{ 0x17D2, 0x1780, 0x17B6 }) |*kind, character| kind.* = kindOf(character);
    try testing.expectEqual(Sort.broken, begins(.khmer, &kinds)[1]);
    try testing.expectEqual(Sort.whole, begins(.khmer, kinds[1..])[1]);
}

test "a vowel to the left, an R to the left and one in the middle go before the letter that they are spoken behind" {
    const testing = std.testing;
    var items: [6]Item = undefined;
    const put = struct {
        fn put(out: []Item, text: []const u21) []Item {
            for (out[0..text.len], text) |*item, character| item.* = .{ .glyph = @intCast(character), .kind = @backingInt(kindOf(character)) };
            return out[0..text.len];
        }
    }.put;
    const seen = struct {
        fn expect(own: []const Item, wanted: []const u16) !void {
            for (own, wanted) |*item, glyph| try testing.expectEqual(glyph, item.glyph);
        }
    };
    // Of an R under a TA what comes behind it is told so.
    const khmer = put(&items, &.{ 0x178F, 0x17D2, 0x179A, 0x17C1, 0x17D2, 0x1780 });
    reorderKhmer(khmer, 2, 4, 8);
    try seen.expect(khmer, &.{ 0x17C1, 0x17D2, 0x179A, 0x178F, 0x17D2, 0x1780 });
    try testing.expectEqual([6]u32{ 11, 7, 7, 1, 11, 11 }, .{ khmer[0].mask, khmer[1].mask, khmer[2].mask, khmer[3].mask, khmer[4].mask, khmer[5].mask });
    const burmese = put(&items, &.{ 0x1000, 0x103C, 0x103D, 0x1031, 0x102F, 0x1036 });
    reorderBurmese(burmese);
    try seen.expect(burmese, &.{ 0x1031, 0x103C, 0x1000, 0x103D, 0x1036, 0x102F });
    const hook = put(&items, &.{ 0x1004, 0x103A, 0x1039, 0x1002, 0x1031 });
    reorderBurmese(hook);
    try seen.expect(hook, &.{ 0x1031, 0x1002, 0x1004, 0x103A, 0x1039 });
}
