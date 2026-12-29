//! Syllables of the scripts of India: Devanagari (Hindi, Marathi, Nepali), Bengali, Gurmukhi, Gujarati, Odia, Tamil, Telugu, Kannada and Malayalam (GitHub #2061), and what Khmer, Burmese, Thai and Lao (mainland.zig) and the scripts of universal.zig have alike. Several characters are one sign there:
//! a vowel may stand before the consonant that it is spoken behind, two consonants are joined, an R becomes a hook over what comes after it. The font has the signs, by features that are asked for in a
//! certain order; which letter is the syllable's main one and where the others go is said by "Developing OpenType Fonts for Devanagari Script" and its kin
//! (https://learn.microsoft.com/en-us/typography/script-development/devanagari), and by what shaping engines have done since.
//!
//! The grammar of a syllable, both reorderings and the features are translated from HarfBuzz, with changes (src/hb-ot-shaper-indic.cc and src/hb-ot-shaper-indic-machine.rl of
//! https://github.com/harfbuzz/harfbuzz at 15.2.0; THIRD_PARTY_NOTICES.md, "HarfBuzz's shapers"), and so is the order in which letters are taken apart and put together (src/hb-ot-shape-normalize.cc). So
//! a page's words are as Chrome and Firefox have them, which shape with it.
//!
//! One syllable is shaped by itself, and what a font does between two (kerning) is asked of both together (`Shaper.between`). Left out: the letters that a font has for one language alone (`locl` of
//! Marathi).

const std = @import("std");
const grammar = @import("grammar.zig");
const letters = @import("syllable_letters.zig");
const mainland = @import("mainland.zig");
const morx = @import("morx.zig");
const universal = @import("universal.zig");
const rules = @import("rules.zig");
const Moved = @import("marks.zig").Moved;
const Allocator = std.mem.Allocator;
const Kind = letters.Kind;
const Place = letters.Place;
const Item = rules.Item;
pub const Buffer = rules.Buffer;
pub const isOne = letters.isOne;

/// Of one syllable no more characters than that are read.
pub const most = 32;

const Script = struct {
    /// Where its block of Unicode begins, which has 128 characters. (Burmese has three. Of one of universal.zig a letter.)
    first: u21,
    /// What fonts call it: the newer way to write one for it, and the older.
    tags: [2]*const [4]u8,
    halant: u21,
    /// Where an R goes that is a hook.
    reph: Place = .after_main,
    /// By what an R becomes one: by a halant behind it, by that and a joiner, or by a character of its own.
    by: enum { halant, halant_and_joiner, character } = .halant,
    /// Shapes below are asked for behind the main letter alone.
    below_behind_only: bool = false,

    const Name = enum { devanagari, bengali, gurmukhi, gujarati, odia, tamil, telugu, kannada, malayalam, khmer, burmese, thai, lao, universal };

    fn name(self: *const Script) Name {
        return @fromBackingInt(@intCast(@min(self - &scripts[0], own_count)));
    }

    /// Which of those that are not of India (mainland.zig) it is.
    fn beyond(self: *const Script) ?mainland.Script {
        return switch (self.name()) {
            .khmer => .khmer,
            .burmese => .burmese,
            .thai => .thai,
            .lao => .lao,
            else => null,
        };
    }

    fn of(character: u21) ?*const Script {
        if (character < 0x900) return null;
        if (character < 0xD80) return &scripts[(character - 0x900) / 0x80];
        if (mainland.scriptOf(character)) |script| return &scripts[
            @backingInt(@as(Name, switch (script) {
                .khmer => .khmer,
                .burmese => .burmese,
                .thai => .thai,
                .lao => .lao,
            }))
        ];
        return &scripts[own_count + (universal.scriptOf(character) orelse return null)];
    }
};

/// How many scripts have rules of their own; the others of `scripts` are those of universal.zig.
const own_count = @backingInt(Script.Name.universal);

const scripts: [own_count + universal.scripts.len]Script = all: {
    var out: [own_count + universal.scripts.len]Script = undefined;
    @memcpy(out[0..own_count], &own_scripts);
    for (out[own_count..], universal.scripts) |*script, its| script.* = .{ .first = its.letter, .tags = .{ its.tag, its.tag }, .halant = 0 };
    break :all out;
};

const own_scripts = [own_count]Script{
    .{ .first = 0x900, .tags = .{ "dev2", "deva" }, .halant = 0x94D, .reph = .before_post },
    .{ .first = 0x980, .tags = .{ "bng2", "beng" }, .halant = 0x9CD, .reph = .after_sub },
    .{ .first = 0xA00, .tags = .{ "gur2", "guru" }, .halant = 0xA4D, .reph = .before_sub },
    .{ .first = 0xA80, .tags = .{ "gjr2", "gujr" }, .halant = 0xACD, .reph = .before_post },
    .{ .first = 0xB00, .tags = .{ "ory2", "orya" }, .halant = 0xB4D, .reph = .after_main },
    .{ .first = 0xB80, .tags = .{ "tml2", "taml" }, .halant = 0xBCD, .reph = .after_post },
    .{ .first = 0xC00, .tags = .{ "tel2", "telu" }, .halant = 0xC4D, .reph = .after_post, .by = .halant_and_joiner, .below_behind_only = true },
    .{ .first = 0xC80, .tags = .{ "knd2", "knda" }, .halant = 0xCCD, .reph = .after_post, .below_behind_only = true },
    .{ .first = 0xD00, .tags = .{ "mlm2", "mlym" }, .halant = 0xD4D, .reph = .after_main, .by = .character },
    .{ .first = 0x1780, .tags = .{ "khmr", "khmr" }, .halant = 0x17D2 },
    // (A font that calls it by its older name has its shapes by other rules, which nobody wrote down.)
    .{ .first = 0x1000, .tags = .{ "mym2", "mym2" }, .halant = 0x1039 },
    .{ .first = 0xE01, .tags = .{ "thai", "thai" }, .halant = 0 },
    .{ .first = 0xE81, .tags = .{ "lao ", "lao " }, .halant = 0 },
};

// ---- Which characters are a syllable ----

const Sort = enum { consonant, vowel, standalone, symbol, broken, other };

const Ends = grammar.Ends;
const Text = grammar.Text(Kind);

/// The parts of a syllable.
const Parts = struct {
    const joiners = [_]Kind{ .joiner, .non_joiner };
    const modifiers = [_]Kind{ .modifier, .lone_modifier };

    fn joined(text: *const Text, from: Ends) Ends {
        return text.one(from, &joiners);
    }

    /// What may change a letter, or nothing.
    fn changed(text: *const Text, from: Ends) Ends {
        const registered = from | text.one(text.maybe(from, &.{.non_joiner}), &.{.register});
        return text.maybe(text.maybe(registered, &.{.nukta}), &.{.nukta});
    }

    fn reph(text: *const Text, from: Ends) Ends {
        return text.one(text.one(from, &.{.ra}), &.{.halant}) | text.one(from, &.{.repha});
    }

    fn consonant(text: *const Text, from: Ends) Ends {
        return changed(text, text.maybe(text.one(from, &.{ .consonant, .ra }), &.{.joiner}));
    }

    fn matra(text: *const Text, from: Ends) Ends {
        const there = text.often(from, joined);
        const sign = text.one(there, &.{.matra}) | text.one(text.maybe(there, &modifiers), &.{.late_matra});
        return text.maybe(text.maybe(sign, &.{.nukta}), &.{.halant});
    }

    fn accent(text: *const Text, from: Ends) Ends {
        return text.one(from, &.{.accent});
    }

    fn tail(text: *const Text, from: Ends) Ends {
        const sign = text.one(from | joined(text, from), &modifiers);
        return text.often(from | text.maybe(text.maybe(sign, &modifiers), &.{.non_joiner}), accent);
    }

    fn halant(text: *const Text, from: Ends) Ends {
        const sign = text.one(from | joined(text, from), &.{.halant});
        return sign | text.maybe(text.one(sign, &.{.joiner}), &.{.nukta});
    }

    fn halantAndConsonant(text: *const Text, from: Ends) Ends {
        return consonant(text, halant(text, from));
    }

    fn rest(text: *const Text, from: Ends) Ends {
        const all = text.maybe(text.often(from, halantAndConsonant), &.{.medial});
        const last = halant(text, all) | text.one(text.one(all, &.{.halant}), &.{.non_joiner});
        return tail(text, last | text.often(all, matra));
    }
};

/// How many of the characters of `kinds` are the first syllable, and what it is.
fn begins(kinds: []const Kind) struct { usize, Sort } {
    const text: *const Text = &.of(kinds);
    const start = grammar.start;
    const led = start | text.one(start, &.{ .repha, .stacker });
    const vowel = Parts.changed(text, text.one(start | Parts.reph(text, start), &.{.vowel}));
    const ends = [_]struct { Ends, Sort }{
        .{ Parts.rest(text, Parts.consonant(text, led)), .consonant },
        .{ text.one(vowel, &.{.joiner}) | Parts.rest(text, vowel), .vowel },
        .{ Parts.rest(text, Parts.changed(text, text.one(led, &.{.placeholder}) | text.one(start | Parts.reph(text, start), &.{.dotted_circle}))), .standalone },
        .{ Parts.tail(text, text.maybe(text.one(start, &.{.symbol}), &.{.nukta})), .symbol },
        .{ text.one(start, &.{.lone_modifier}), .other },
        .{ Parts.rest(text, Parts.changed(text, start | Parts.reph(text, start))), .broken },
    };
    var count: usize = 0;
    var sort: Sort = .other;
    for (ends) |own| {
        const its = grammar.last(own[0]);
        if (its > count) count, sort = .{ its, own[1] };
    }
    return .{ @max(1, count), sort };
}

/// How many characters of `text` are its first syllable, all of one script.
pub fn length(text: []const u21) usize {
    var kinds: [most]Kind = undefined;
    var script: ?*const Script = null;
    const count = for (text[0..@min(text.len, most)], 0..) |character, i| {
        // (A joiner is of every script, and so are the double full stop and the accents of the Vedas.)
        if (Script.of(character)) |own| {
            if (script != null and script != own) break i;
            script = own;
        }
        kinds[i] = letters.of(character)[0];
    } else @min(text.len, most);
    if (script) |its| if (its.beyond()) |other| return mainland.length(other, text[0..count]);
    const own = if (script != null and script.?.name() == .universal) universal.length(text[0..count]) else begins(kinds[0..count])[0];
    return for (1..own) |i| {
        if (isApart(text[0..own], i)) break i;
    } else own;
}

/// Whether character `at` of a syllable begins another one: the sign of a vowel, behind one that it would look like a third with, stands on a circle of dots (Microsoft's "Creating and supporting OpenType
/// fonts for the Universal Shaping Engine", "independent vowels"). The pairs are those of Microsoft's IndicShapingInvalidCluster.txt, by which HarfBuzz's src/hb-ot-shaper-vowel-constraints.cc is made
/// (src/ms-use/ there, under a licence of its own: THIRD_PARTY_NOTICES.md).
fn isApart(text: []const u21, at: usize) bool {
    var before = at;
    const character = while (before != 0) {
        before -= 1;
        if (text[before] != 0x200C and text[before] != 0x200D) break text[before];
    } else return false;
    const signs: []const u21 = switch (character) {
        0x905 => &.{ 0x93A, 0x93B, 0x93E, 0x945, 0x946, 0x949, 0x94A, 0x94B, 0x94C, 0x94F, 0x956, 0x957 },
        0x906 => &.{ 0x93A, 0x945, 0x946, 0x947, 0x948 },
        0x909 => &.{0x941},
        0x90F => &.{ 0x945, 0x946, 0x947 },
        // (An R with a halant and an I look as an II does.)
        0x94D => return text[at] == 0x907 and before != 0 and text[before - 1] == 0x930,
        0x985 => &.{0x9BE},
        0x98B => &.{0x9C3},
        0x98C => &.{0x9E2},
        0xA05 => &.{ 0xA3E, 0xA48, 0xA4C },
        0xA72 => &.{ 0xA3F, 0xA40, 0xA47 },
        0xA73 => &.{ 0xA41, 0xA42, 0xA4B },
        0xA85 => &.{ 0xABE, 0xAC5, 0xAC7, 0xAC8, 0xAC9, 0xACB, 0xACC },
        0xAC5 => &.{0xABE},
        0xB05 => &.{0xB3E},
        0xB0F, 0xB13 => &.{0xB57},
        0xB85 => &.{0xBC2},
        0xC12 => &.{ 0xC4C, 0xC55 },
        0xC3F, 0xC46, 0xC4A => &.{0xC55},
        0xC89, 0xC8B => &.{0xCBE},
        0xC92 => &.{0xCCC},
        0xD07, 0xD09 => &.{0xD57},
        0xD0E => &.{0xD46},
        0xD12 => &.{ 0xD3E, 0xD57 },
        else => universal.apartFrom(character),
    };
    return std.mem.indexOfScalar(u21, signs, text[at]) != null;
}

pub const script_count = scripts.len;

/// Which of the scripts `character` is of; null for a letter of any other, and for a joiner.
pub fn scriptOf(character: u21) ?usize {
    return if (isOne(character)) Script.of(character).? - &scripts[0] else null;
}

/// A letter that no font for script number `script` is without: its K.
pub fn letterOf(script: usize) u21 {
    const own = &scripts[script];
    return own.first + @as(u21, if (script < @backingInt(Script.Name.khmer)) 0x15 else 0);
}

// ---- What a font has for a script ----

const Feature = enum {
    localized,
    nukt,
    akhn,
    rphf,
    rkrf,
    pref,
    blwf,
    abvf,
    half,
    pstf,
    vatu,
    cjct,
    /// All that are asked for together when the letters are in their last order.
    last,

    const count = @typeInfo(Feature).@"enum".field_names.len;

    /// Which letters a feature is for that is not for all.
    fn mask(self: Feature) u32 {
        return switch (self) {
            .rphf, .pref, .blwf, .abvf, .half, .pstf => @as(u32, 2) << @intCast(@backingInt(self)),
            else => rules.everywhere,
        };
    }

    const word_begin: u32 = 1 << 31;
};

/// The features of a script of universal.zig, by when they are asked for: in the place of `localized`, `rphf` and `pref`, all others of a syllable in that of `blwf`, the forms that it has beside others in that of
/// `vatu`, and those for all of the text last.
fn universalOf(feature: Feature) []const struct { tag: ?*const [4]u8, mask: u32 = rules.everywhere, past_joiners: bool = false } {
    return switch (feature) {
        .localized => &.{ .{ .tag = null, .past_joiners = true }, .{ .tag = "locl", .past_joiners = true }, .{ .tag = "ccmp", .past_joiners = true }, .{ .tag = "nukt", .past_joiners = true }, .{ .tag = "akhn" } },
        .rphf => &.{.{ .tag = "rphf", .mask = comptime Feature.rphf.mask() }},
        .pref => &.{.{ .tag = "pref" }},
        .blwf => &.{ .{ .tag = "rkrf" }, .{ .tag = "abvf" }, .{ .tag = "blwf" }, .{ .tag = "half" }, .{ .tag = "pstf" }, .{ .tag = "vatu" }, .{ .tag = "cjct" } },
        .vatu => &.{ .{ .tag = "isol", .mask = comptime maskOf(.alone), .past_joiners = true }, .{ .tag = "init", .mask = comptime maskOf(.first), .past_joiners = true }, .{ .tag = "medi", .mask = comptime maskOf(.middle), .past_joiners = true }, .{ .tag = "fina", .mask = comptime maskOf(.last), .past_joiners = true } },
        .last => &.{ .{ .tag = "abvs" }, .{ .tag = "blws" }, .{ .tag = "haln" }, .{ .tag = "pres" }, .{ .tag = "psts" }, .{ .tag = "calt", .past_joiners = true }, .{ .tag = "clig", .past_joiners = true }, .{ .tag = "liga", .past_joiners = true }, .{ .tag = "rclt", .past_joiners = true }, .{ .tag = "rlig", .past_joiners = true } },
        else => &.{},
    };
}

fn maskOf(form: universal.Form) u32 {
    return @as(u32, 1 << 24) << @backingInt(form);
}

/// What one font has for the letters of one script.
pub const Shaper = struct {
    script: *const Script,
    is_old: bool,
    shapes: rules.Rules,
    places: ?rules.Rules,
    /// Those of each feature, in their order, and those that move letters behind them.
    lookups: []const rules.Lookup,
    ends: [Feature.count]u16,
    halant: u16,
    /// The rules of a font that has them in Apple's way alone (morx.zig): they do all of it, the order too.
    states: ?[]const u8 = null,

    pub const Tables = struct { gsub: []const u8 = &.{}, gpos: []const u8 = &.{}, gdef: []const u8 = &.{}, morx: []const u8 = &.{}, moved: ?*const Moved = null };

    /// Null for a font that has no rules for the script of `character`: its letters stand one behind the other. `reader.glyphOf(character)` is 0 for one that it has not got. The tables are borrowed.
    pub fn of(allocator: Allocator, reader: anytype, tables: Tables, character: u21) Allocator.Error!?Shaper {
        const script = Script.of(character) orelse return null;
        const classes: rules.Classes = .{ .gdef = tables.gdef };
        const shapes: rules.Rules = .{ .table = tables.gsub, .classes = classes, .kind = .shapes };
        const is_new = shapes.languageOf(script.tags[0]);
        const language = is_new orelse shapes.languageOf(script.tags[1]) orelse if (tables.morx.len != 0) &.{} else return null;
        var all: std.ArrayList(rules.Lookup) = .empty;
        errdefer all.deinit(allocator);
        var self: Shaper = .{ .script = script, .is_old = is_new == null, .shapes = shapes, .places = null, .lookups = &.{}, .ends = undefined, .halant = reader.glyphOf(script.halant) };
        if (is_new == null and shapes.languageOf(script.tags[1]) == null) self.states = tables.morx;
        const Taker = struct {
            allocator: Allocator,
            all: *std.ArrayList(rules.Lookup),
            from: usize,
            mask: u32,
            past_joiners: bool,
            past_non_joiners: bool = false,
            is_within: bool = true,

            /// By their numbers, and one that two features have once for the letters of both.
            pub fn take(taker: *const @This(), number: u16) Allocator.Error!void {
                var at = taker.all.items.len;
                while (at > taker.from and taker.all.items[at - 1].number > number) at -= 1;
                if (at > taker.from and taker.all.items[at - 1].number == number) {
                    const own = &taker.all.items[at - 1];
                    own.mask |= taker.mask;
                    own.past_non_joiners = (own.past_joiners or own.past_non_joiners) and (taker.past_joiners or taker.past_non_joiners);
                    own.past_joiners = own.past_joiners and taker.past_joiners;
                    own.is_within = own.is_within and taker.is_within;
                    return;
                }
                if (taker.all.items.len >= 512) return;
                try taker.all.insert(taker.allocator, at, .{ .number = number, .mask = taker.mask, .past_joiners = taker.past_joiners, .past_non_joiners = taker.past_non_joiners, .is_within = taker.is_within });
            }
        };
        const beyond = script.beyond();
        for (std.enums.values(Feature)) |feature| {
            var taker: Taker = .{ .allocator = allocator, .all = &all, .from = all.items.len, .mask = feature.mask(), .past_joiners = false };
            if (script.name() == .universal) {
                taker.past_non_joiners = true;
                for (universalOf(feature)) |own| {
                    taker.mask = own.mask;
                    taker.past_joiners = own.past_joiners;
                    taker.is_within = switch (feature) {
                        .vatu, .last => false,
                        else => true,
                    };
                    try shapes.eachLookup(language, own.tag, &taker);
                }
                self.ends[@backingInt(feature)] = @intCast(all.items.len);
                continue;
            }
            // Thai and Lao have all of a font's rules at once.
            if (beyond) |other| if (other.isPlain()) {
                if (feature == .last) {
                    taker.is_within = false;
                    for ([_]?*const [4]u8{ null, "locl", "ccmp", "rlig" }) |tag| try shapes.eachLookup(language, tag, &taker);
                    taker.past_joiners = true;
                    for ([_]*const [4]u8{ "calt", "clig", "liga", "rclt" }) |tag| try shapes.eachLookup(language, tag, &taker);
                }
                self.ends[@backingInt(feature)] = @intCast(all.items.len);
                continue;
            };
            if (beyond) |other| switch (feature) {
                .localized => {},
                // Khmer has all of a syllable's shapes at once, each for its own letters, and Burmese one after the other, for all letters.
                .pref => if (other == .khmer) {
                    for ([_]Feature{ .pref, .blwf, .abvf, .pstf }) |own| {
                        taker.mask = own.mask();
                        try shapes.eachLookup(language, @tagName(own)[0..4], &taker);
                    }
                    taker.mask = behind_ra;
                    try shapes.eachLookup(language, "cfar", &taker);
                    self.ends[@backingInt(feature)] = @intCast(all.items.len);
                    continue;
                } else {
                    taker.mask = rules.everywhere;
                    taker.past_non_joiners = true;
                },
                .rphf, .blwf, .pstf => if (other == .burmese) {
                    taker.mask = rules.everywhere;
                    taker.past_non_joiners = true;
                } else {
                    self.ends[@backingInt(feature)] = @intCast(all.items.len);
                    continue;
                },
                .last => {
                    taker.is_within = false;
                    taker.past_non_joiners = other == .burmese;
                    for ([_]*const [4]u8{ "pres", "abvs", "blws", "psts" }) |tag| try shapes.eachLookup(language, tag, &taker);
                    taker.past_joiners = true;
                    for ([_]*const [4]u8{ "calt", "clig", "rclt", "rlig" }) |tag| try shapes.eachLookup(language, tag, &taker);
                    if (other == .burmese) try shapes.eachLookup(language, "liga", &taker);
                    self.ends[@backingInt(feature)] = @intCast(all.items.len);
                    continue;
                },
                else => {
                    self.ends[@backingInt(feature)] = @intCast(all.items.len);
                    continue;
                },
            };
            switch (feature) {
                .localized => {
                    taker.past_joiners = true;
                    try shapes.eachLookup(language, null, &taker);
                    for ([_]*const [4]u8{ "locl", "ccmp" }) |tag| try shapes.eachLookup(language, tag, &taker);
                },
                .last => {
                    for ([_]*const [4]u8{ "pres", "abvs", "blws", "psts", "haln" }) |tag| try shapes.eachLookup(language, tag, &taker);
                    taker.mask = Feature.word_begin;
                    try shapes.eachLookup(language, "init", &taker);
                    // (These may look at the letters of the next syllable.)
                    taker.mask = rules.everywhere;
                    taker.past_joiners = true;
                    taker.is_within = false;
                    for ([_]*const [4]u8{ "calt", "clig", "rclt", "rlig" }) |tag| try shapes.eachLookup(language, tag, &taker);
                },
                else => try shapes.eachLookup(language, @tagName(feature)[0..4], &taker),
            }
            self.ends[@backingInt(feature)] = @intCast(all.items.len);
        }
        if (tables.gpos.len != 0) {
            const places: rules.Rules = .{ .table = tables.gpos, .classes = classes, .kind = .places, .moved = tables.moved };
            if (places.languageOf(script.tags[0]) orelse places.languageOf(script.tags[1]) orelse places.languageOf("DFLT")) |its| {
                var taker: Taker = .{ .allocator = allocator, .all = &all, .from = all.items.len, .mask = rules.everywhere, .past_joiners = true, .is_within = false };
                try places.eachLookup(its, null, &taker);
                for ([_]*const [4]u8{ "abvm", "blwm", "curs", "kern", "dist" }) |tag| try places.eachLookup(its, tag, &taker);
                taker.past_joiners = false;
                for ([_]*const [4]u8{ "mark", "mkmk" }) |tag| try places.eachLookup(its, tag, &taker);
                self.places = places;
            }
        }
        self.lookups = try all.toOwnedSlice(allocator);
        return self;
    }

    pub fn deinit(self: *Shaper, allocator: Allocator) void {
        allocator.free(self.lookups);
        self.* = undefined;
    }

    fn ofFeature(self: *const Shaper, feature: Feature) []const rules.Lookup {
        const i = @backingInt(feature);
        return self.lookups[if (i == 0) 0 else self.ends[i - 1]..self.ends[i]];
    }

    fn has(self: *const Shaper, feature: Feature) bool {
        return self.ofFeature(feature).len != 0;
    }

    fn apply(self: *const Shaper, feature: Feature, buffer: *Buffer) void {
        for (self.ofFeature(feature)) |lookup| self.shapes.apply(lookup, buffer);
    }

    fn would(self: *const Shaper, feature: Feature, glyphs: []const u16) bool {
        // (The newer fonts have what is around apart. Those of Malayalam do not.)
        const alone = !self.is_old and self.script.name() != .malayalam;
        return for (self.ofFeature(feature)) |lookup| {
            if (self.shapes.wouldApply(lookup, glyphs, alone)) break true;
        } else false;
    }

    /// The letters that the font has for `given`, one syllable or more, in the order of the line, each with its place from where the one before it ends, and the number of its syllable. `reader.advanceOf(glyph)`
    /// is how wide one is, in the font's units. `begins_word`: no letter stands before the text.
    pub fn shape(self: *const Shaper, reader: anytype, given: []const u21, begins_word: bool, buffer: *Buffer) void {
        buffer.len = 0;
        if (self.states) |states| return self.shapeByStates(states, reader, given, buffer);
        var room: [2 * Buffer.most]u21 = undefined;
        const text = self.prepared(reader, given, &room);
        const is_universal = self.script.name() == .universal;
        var from: usize = 0;
        var number: u8 = 0;
        var beside: [Buffer.most]universal.Beside = undefined;
        while (from < text.len) : (number +|= 1) {
            const count = length(text[from..]);
            defer from += count;
            if (is_universal) {
                const own = self.universalSyllable(reader, text[from..][0..count], number, buffer);
                if (number < beside.len) beside[number] = own;
                continue;
            }
            self.syllable(reader, text[from..][0..count], if (from == 0) begins_word else isDigit(text[from - 1]), number, buffer);
        }
        if (is_universal and self.has(.vatu)) {
            var forms: [Buffer.most]?universal.Form = undefined;
            const count = @min(number, beside.len);
            universal.formsOf(beside[0..count], forms[0..count]);
            for (buffer.all()) |*item| if (item.syllable < count) if (forms[item.syllable]) |form| {
                item.mask |= maskOf(form);
            };
            self.apply(.vatu, buffer);
        }
        self.apply(.last, buffer);
        for (buffer.all()) |*item| item.advance = reader.advanceOf(item.glyph);
        // A mark takes no room, whatever the font says; where that has no places it hangs over the letter before it. (Not so of India's and Khmer's, whose fonts say it. Of Thai and Lao once its places are known.)
        const name = self.script.name();
        const is_plain = name == .thai or name == .lao;
        if (name == .burmese or is_universal) self.withoutRoom(buffer);
        self.applyPlaces(buffer);
        if (is_plain) self.withoutRoom(buffer);
        rules.settle(buffer.all());
        // Nothing is seen of the joiners that did their work.
        var i = buffer.len;
        while (i != 0) {
            i -= 1;
            if (buffer.items[i].joiner != .no and !buffer.items[i].is_substituted) buffer.remove(i);
        }
    }

    /// (TODO: how near some of its letters stand to one another, which such a font says in `kerx`: a sixtieth of an em between a few of Malayalam's.)
    noinline fn shapeByStates(self: *const Shaper, states: []const u8, reader: anytype, given: []const u21, buffer: *Buffer) void {
        var room: [2 * Buffer.most]u21 = undefined;
        const text = self.prepared(reader, given, &room);
        const joiners = [2]u16{ reader.glyphOf(0x200C), reader.glyphOf(0x200D) };
        var row: morx.Row = .{};
        var number: u8 = 0;
        var from: usize = 0;
        while (from < text.len) : (number +|= 1) {
            const count = length(text[from..]);
            for (text[from..][0..count]) |character| {
                const glyph = reader.glyphOf(character);
                // (A joiner that the font has not got is none to see either.)
                row.add(if (glyph == 0 and (character == 0x200C or character == 0x200D)) morx.gone else glyph, number);
            }
            from += count;
        }
        morx.show(states, &row);
        for (row.letters[0..row.len], row.from[0..row.len]) |glyph, own| {
            // Nothing is seen of a joiner that did its work.
            if (glyph != 0 and std.mem.indexOfScalar(u16, &joiners, glyph) != null) continue;
            var item: Item = .{ .glyph = glyph, .syllable = own, .advance = reader.advanceOf(glyph) };
            self.shapes.classes.tell(&item);
            // (A font without classes: what has no width is a mark.)
            if (!self.shapes.classes.hasClasses()) item.class = if (item.advance == 0) .mark else .base;
            buffer.append(item);
        }
        self.applyPlaces(buffer);
        rules.settle(buffer.all());
    }

    fn applyPlaces(self: *const Shaper, buffer: *Buffer) void {
        if (self.places) |*places| for (self.lookups[self.ends[Feature.count - 1]..]) |lookup| places.apply(lookup, buffer);
    }

    fn withoutRoom(self: *const Shaper, buffer: *Buffer) void {
        for (buffer.all()) |*item| if (item.class == .mark) {
            if (self.places == null) item.x -= item.advance;
            item.advance = 0;
        };
    }

    /// How far the line goes on for `text`, in the font's units.
    pub fn widthOf(self: *const Shaper, reader: anytype, text: []const u21, begins_word: bool) i32 {
        var buffer: Buffer = .{};
        self.shape(reader, text, begins_word, &buffer);
        var all: i32 = 0;
        for (buffer.all()) |*item| all +|= item.advance;
        return all;
    }

    /// `given` as it is read: its marks in order.
    fn prepared(self: *const Shaper, reader: anytype, given: []const u21, room: *[2 * Buffer.most]u21) []const u21 {
        const is_universal = self.script.name() == .universal;
        var parts: [2 * Buffer.most]u21 = undefined;
        const text = if (is_universal) allApart(reader, given, &parts) else if (self.states == null and self.script.beyond() != null and self.script.beyond().?.isPlain()) mainland.amApart(given, &parts) else given[0..@min(given.len, room.len)];
        return inOrder(text, room, is_universal);
    }

    /// `text` with the signs that are two in their parts, as far as the font has those: they are put in order one by one.
    fn allApart(reader: anytype, text: []const u21, out: []u21) []const u21 {
        var count: usize = 0;
        for (text) |character| {
            var room: [4]u21 = undefined;
            var own = universal.apart(character, &room);
            if (own.len > 1) for (own) |one| if (reader.glyphOf(one) == 0) {
                own = &.{character};
                break;
            };
            if (count + own.len > out.len) break;
            @memcpy(out[count..][0..own.len], own);
            count += own.len;
        }
        return out[0..count];
    }

    /// `text` with the marks of each letter in their order.
    fn inOrder(text: []const u21, room: []u21, is_universal: bool) []const u21 {
        const orderOf = if (is_universal) &universal.orderOf else &letters.orderOf;
        const out = room[0..text.len];
        for (text, 0..) |character, i| {
            const own = orderOf(character);
            var j = i;
            if (own != 0) while (j > 0 and orderOf(out[j - 1]) > own) : (j -= 1) {
                out[j] = out[j - 1];
            };
            out[j] = character;
        }
        return out;
    }

    /// The letters of one syllable, behind what is in `out`, with all but the last features.
    fn syllable(self: *const Shaper, reader: anytype, text: []const u21, begins_word: bool, number: u8, out: *Buffer) void {
        var own: Buffer = .{ .steps = out.steps, .ligatures = out.ligatures };
        defer {
            out.steps = own.steps;
            out.ligatures = own.ligatures;
        }
        self.read(reader, text, &own);
        if (self.script.beyond()) |script| {
            self.shapeBeyond(script, reader, &own);
            for (own.all()) |*item| {
                item.syllable = number;
                out.append(item.*);
            }
            return;
        }
        var kinds: [Buffer.most]Kind = undefined;
        for (own.all(), kinds[0..own.len]) |*item, *kind| kind.* = kindOf(item);
        const sort = begins(kinds[0..own.len])[1];
        self.apply(.localized, &own);
        if (sort == .broken) self.addCircle(reader, &own);
        if (sort != .symbol and sort != .other and own.len != 0) self.reorder(&own);
        for ([_]Feature{ .nukt, .akhn, .rphf, .rkrf, .pref, .blwf, .abvf, .half, .pstf, .vatu, .cjct }) |feature| self.apply(feature, &own);
        if (own.len != 0) self.reorderAgain(&own, begins_word);
        for (own.all()) |*item| {
            item.syllable = number;
            out.append(item.*);
        }
    }

    /// The same for a syllable of a script of universal.zig: what the ones beside it have to know of it.
    fn universalSyllable(self: *const Shaper, reader: anytype, text: []const u21, number: u8, out: *Buffer) universal.Beside {
        var own: Buffer = .{ .steps = out.steps, .ligatures = out.ligatures };
        defer {
            out.steps = own.steps;
            out.ligatures = own.ligatures;
        }
        self.read(reader, text, &own);
        var room: [Buffer.most]universal.Kind = undefined;
        const kinds = room[0..own.len];
        for (own.all(), kinds) |*item, *kind| kind.* = @fromBackingInt(item.kind);
        const sort = universal.firstOf(kinds)[1];
        universal.markHook(own.all(), Feature.rphf.mask());
        self.apply(.localized, &own);
        forget(&own);
        self.apply(.rphf, &own);
        if (self.has(.rphf)) universal.tell(own.all(), Feature.rphf.mask(), .repha);
        forget(&own);
        self.apply(.pref, &own);
        universal.tell(own.all(), rules.everywhere, .vowel_before);
        self.apply(.blwf, &own);
        if (sort == .broken) self.addCircle(reader, &own);
        universal.reorder(sort, own.all());
        for (own.all()) |*item| {
            item.syllable = number;
            out.append(item.*);
        }
        return .read(sort, kinds);
    }

    /// What was made another letter until now is a letter like the others.
    fn forget(buffer: *Buffer) void {
        for (buffer.all()) |*item| item.is_substituted = false;
    }

    /// The same for a syllable of Khmer or of Burmese.
    fn shapeBeyond(self: *const Shaper, script: mainland.Script, reader: anytype, own: *Buffer) void {
        var kinds: [Buffer.most]mainland.Kind = undefined;
        for (own.all(), kinds[0..own.len]) |*item, *kind| kind.* = @fromBackingInt(item.kind);
        const is_broken = own.len != 0 and mainland.begins(script, kinds[0..own.len])[1] == .broken;
        switch (script) {
            .khmer => {
                if (is_broken) self.addCircle(reader, own);
                mainland.reorderKhmer(own.all(), Feature.blwf.mask() | Feature.abvf.mask() | Feature.pstf.mask(), Feature.pref.mask(), behind_ra);
                self.apply(.localized, own);
                self.apply(.pref, own);
            },
            .thai, .lao => {},
            .burmese => {
                self.apply(.localized, own);
                if (is_broken) self.addCircle(reader, own);
                mainland.reorderBurmese(own.all());
                for ([_]Feature{ .rphf, .pref, .blwf, .pstf }) |feature| self.apply(feature, own);
            },
        }
    }

    /// Of Khmer the letters behind an R that went to the left (`cfar`).
    const behind_ra = Feature.half.mask();

    /// The letters for `text` as it is written, with the signs that stand on two sides of a letter in their parts.
    fn read(self: *const Shaper, reader: anytype, text: []const u21, buffer: *Buffer) void {
        var characters: [2 * most + 2]u21 = undefined;
        var count: usize = 0;
        const is_universal = self.script.name() == .universal;
        for (text) |character| count += takeApart(reader, character, characters[count..], is_universal);
        var i: usize = 0;
        while (i < count) : (i += 1) {
            var character = characters[i];
            if (i + 1 < count) if (if (is_universal) universal.together(character, characters[i + 1]) else letters.together(character, characters[i + 1])) |one| if (reader.glyphOf(one) != 0) {
                character = one;
                i += 1;
            };
            const kind, const place = letters.of(character);
            const glyph = reader.glyphOf(character);
            var item: Item = .{ .glyph = glyph, .kind = @backingInt(kind), .place = @backingInt(place), .joiner = switch (character) {
                0x200D => .joiner,
                0x200C => .non_joiner,
                else => .no,
            } };
            if (self.script.beyond() != null) item.kind = @backingInt(mainland.kindOf(character)) else if (is_universal) item.kind = @backingInt(universal.kindOf(character));
            const classes = &self.shapes.classes;
            const is_plain = if (self.script.beyond()) |other| other.isPlain() else false;
            if (classes.hasClasses()) classes.tell(&item) else if (is_plain) item.class = if (mainland.kindOf(character) == .sign) .mark else .base else item.class = switch (kind) {
                // (A font that does not say it: what is no letter by itself is a mark.)
                .nukta, .halant, .modifier, .accent => .mark,
                .matra, .late_matra, .other => if (reader.advanceOf(glyph) == 0) .mark else .base,
                else => .base,
            };
            buffer.append(item);
        }
    }

    /// Writes `character` into `out`, or what it is made of as far as the font has it: how many they are.
    fn takeApart(reader: anytype, character: u21, out: []u21, is_universal: bool) usize {
        const parts = if (is_universal) universal.partsOf(character) else letters.partsOf(character) orelse mainland.partsOf(character);
        if (parts) |two| if (reader.glyphOf(two[1]) != 0) {
            const count: usize = if (letters.partsOf(two[0]) == null and (!is_universal or universal.partsOf(two[0]) == null)) one: {
                if (reader.glyphOf(two[0]) == 0) break :one 0;
                out[0] = two[0];
                break :one 1;
            } else takeApart(reader, two[0], out, is_universal);
            if (count != 0 and count < out.len) {
                out[count] = two[1];
                return count + 1;
            }
        };
        if (out.len == 0) return 0;
        out[0] = character;
        return 1;
    }

    /// Signs that stand on nothing stand on a circle of dots, where the font has one.
    fn addCircle(self: *const Shaper, reader: anytype, buffer: *Buffer) void {
        const glyph = reader.glyphOf(0x25CC);
        if (glyph == 0 or buffer.len == Buffer.most) return;
        const is_beyond = self.script.beyond() != null;
        const is_universal = self.script.name() == .universal;
        const repha = if (is_universal) @backingInt(universal.Kind.repha) else @backingInt(Kind.repha);
        const at = for (buffer.all(), 0..) |*item, i| {
            if (is_beyond or item.kind != repha) break i;
        } else buffer.len;
        std.mem.copyBackwards(Item, buffer.items[at + 1 .. buffer.len + 1], buffer.items[at..buffer.len]);
        buffer.items[at] = .{ .glyph = glyph, .kind = if (is_beyond) @backingInt(mainland.Kind.dotted_circle) else if (is_universal) @backingInt(universal.Kind.base) else @backingInt(Kind.dotted_circle), .place = @backingInt(Place.base) };
        buffer.len += 1;
    }

    /// Where a consonant goes that is not the main one, by the shapes that the font has for it with a halant. (Fonts of the newer kind have the halant before it, those of the older behind, and some that are
    /// called new have the rules of the old.)
    fn placeOfConsonant(self: *const Shaper, consonant: u16) Place {
        const both = [3]u16{ self.halant, consonant, self.halant };
        for ([_]struct { Feature, Place }{ .{ .blwf, .below }, .{ .vatu, .below }, .{ .pstf, .post }, .{ .pref, .post } }) |own| {
            if (self.would(own[0], both[0..2]) or self.would(own[0], both[1..3])) return own[1];
        }
        return .base;
    }

    /// The first reordering, before the font's shapes: which letter is the main one, and all others before it or behind it by what they are.
    fn reorder(self: *const Shaper, buffer: *Buffer) void {
        const items = buffer.all();
        if (self.halant != 0) for (items) |*item| if (item.place == @backingInt(Place.base)) set(item, self.placeOfConsonant(item.glyph));
        const name = self.script.name();
        // (R, halant and joiner of Kannada are as R, joiner and halant are.)
        if (name == .kannada and items.len >= 3 and is(&items[0], .ra) and is(&items[1], .halant) and is(&items[2], .joiner)) std.mem.swap(Item, &items[1], &items[2]);

        // 1. The main consonant: the last one that is not below another or behind it.
        var base = items.len;
        var has_reph = false;
        {
            var limit: usize = 0;
            if (self.has(.rphf) and items.len >= 3 and switch (self.script.by) {
                .halant => !isJoiner(&items[2]),
                .halant_and_joiner => kindOf(&items[2]) == .joiner,
                .character => false,
            }) {
                const glyphs = [3]u16{ items[0].glyph, items[1].glyph, items[2].glyph };
                if (self.would(.rphf, glyphs[0..2]) or (self.script.by == .halant_and_joiner and self.would(.rphf, &glyphs))) {
                    limit = 2;
                    has_reph = true;
                }
            } else if (self.script.by == .character and kindOf(&items[0]) == .repha) {
                limit = 1;
                has_reph = true;
            }
            if (has_reph) {
                while (limit < items.len and isJoiner(&items[limit])) limit += 1;
                base = 0;
            }
            var i = items.len;
            var has_seen_below = false;
            while (true) {
                i -= 1;
                if (isConsonant(&items[i])) {
                    const place = placeOf(&items[i]);
                    base = i;
                    if (place != .below and (place != .post or has_seen_below)) break;
                    if (place == .below) has_seen_below = true;
                } else if (i > 0 and kindOf(&items[i]) == .joiner and kindOf(&items[i - 1]) == .halant) {
                    // (A joiner behind a halant asks for a half letter, and one before it for one below.)
                    break;
                }
                if (i <= limit) break;
            }
            // An R without another consonant is that itself.
            if (has_reph and base == 0 and limit <= 2) has_reph = false;
        }

        // 2. and 3. Everything by its place.
        for (items[0..base]) |*item| item.place = @min(@backingInt(Place.before_base), item.place);
        if (base < items.len) set(&items[base], .base);
        if (has_reph) set(&items[0], .ra_to_become_reph);
        // In a font of the older kind the first halant behind the main consonant stands behind the last one.
        if (self.is_old) for (base + 1..@max(base + 1, items.len)) |i| {
            if (kindOf(&items[i]) != .halant) continue;
            var j = items.len - 1;
            while (j > i) : (j -= 1) if (isConsonant(&items[j]) or (name == .kannada and kindOf(&items[j]) == .halant)) break;
            if (kindOf(&items[j]) != .halant and j > i) std.mem.rotate(Item, items[i .. j + 1], 1);
            break;
        };
        // What has no place of its own goes with the one before it.
        {
            var last: Place = .start;
            for (items, 0..) |*item, i| {
                switch (kindOf(item)) {
                    .joiner, .non_joiner, .nukta, .register, .medial, .halant => {
                        set(item, last);
                        // (A halant does not go with a vowel to the left.)
                        if (kindOf(item) == .halant and last == .before_all) {
                            var j = i;
                            while (j > 0) : (j -= 1) if (placeOf(&items[j - 1]) != .before_all) {
                                set(item, placeOf(&items[j - 1]));
                                break;
                            };
                        }
                    },
                    else => |kind| if (placeOf(item) != .modifiers) {
                        if (kind == .late_matra and i > 0 and kindOf(&items[i - 1]) == .modifier) items[i - 1].place = item.place;
                        last = placeOf(item);
                    },
                }
            }
        }
        // And a consonant behind the main one has what stands between the two.
        {
            var last = base;
            for (base + 1..@max(base + 1, items.len)) |i| {
                if (isConsonant(&items[i])) {
                    for (items[last + 1 .. i]) |*between| if (between.place < @backingInt(Place.modifiers)) {
                        between.place = items[i].place;
                    };
                    last = i;
                } else if (isMatra(&items[i])) last = i;
            }
        }
        for (1..items.len) |i| {
            const item = items[i];
            var j = i;
            while (j > 0 and items[j - 1].place > item.place) : (j -= 1) items[j] = items[j - 1];
            items[j] = item;
        }
        // Of several vowels to the left the last one is the first.
        {
            var left: struct { first: usize, last: usize } = .{ .first = items.len, .last = 0 };
            base = items.len;
            for (items, 0..) |*item, i| switch (placeOf(item)) {
                .base => {
                    base = i;
                    break;
                },
                .before_all => {
                    left.first = @min(left.first, i);
                    left.last = i;
                },
                else => {},
            };
            if (left.first < left.last) {
                std.mem.reverse(Item, items[left.first .. left.last + 1]);
                // (With each its own dot behind it.)
                var i = left.first;
                for (left.first..left.last + 1) |j| if (isMatra(&items[j])) {
                    std.mem.reverse(Item, items[i .. j + 1]);
                    i = j + 1;
                };
            }
        }

        // Which letters each feature is for.
        for (items) |*item| {
            if (placeOf(item) != .ra_to_become_reph) break;
            item.mask |= Feature.rphf.mask();
        }
        const before = Feature.half.mask() | if (!self.is_old and !self.script.below_behind_only) Feature.blwf.mask() else 0;
        for (items[0..base]) |*item| item.mask |= before;
        for (items[@min(base + 1, items.len)..]) |*item| item.mask |= Feature.blwf.mask() | Feature.abvf.mask() | Feature.pstf.mask();
        if (self.is_old and name == .devanagari) for (0..base) |i| {
            // (The R below a half letter.)
            if (i + 1 < base and kindOf(&items[i]) == .ra and kindOf(&items[i + 1]) == .halant and (i + 2 == base or kindOf(&items[i + 2]) != .joiner)) {
                for (items[i .. i + 2]) |*item| item.mask |= Feature.blwf.mask();
            }
        };
        if (self.has(.pref) and base + 2 < items.len) for (base + 1..items.len - 1) |i| {
            if (!self.would(.pref, &.{ items[i].glyph, items[i + 1].glyph })) continue;
            for (items[i .. i + 2]) |*item| item.mask |= Feature.pref.mask();
            break;
        };
        // A non-joiner asks for no half letter.
        for (1..items.len) |i| if (kindOf(&items[i]) == .non_joiner) {
            var j = i;
            while (true) {
                j -= 1;
                items[j].mask &= ~Feature.half.mask();
                if (j == 0 or isConsonant(&items[j])) break;
            }
        };
    }

    /// The second one, when the font has made its shapes: vowels to the left, the hook of an R and an R that goes to the left stand where there is room for them.
    fn reorderAgain(self: *const Shaper, buffer: *Buffer, begins_word: bool) void {
        const items = buffer.all();
        const name = self.script.name();
        // (A halant that was joined and taken apart again is one.)
        if (self.halant != 0) for (items) |*item| if (item.glyph == self.halant and item.is_ligated and item.is_multiplied) {
            item.kind = @backingInt(Kind.halant);
            item.is_ligated = false;
            item.is_multiplied = false;
        };
        var tries_pref = self.has(.pref);
        const pref = Feature.pref.mask();
        var base: usize = 0;
        while (base < items.len and items[base].place < @backingInt(Place.base)) base += 1;
        if (base < items.len) found: {
            if (tries_pref and base + 1 < items.len) {
                for (base + 1..items.len) |i| if (items[i].mask & pref != 0) {
                    if (!(items[i].is_substituted and items[i].is_ligated and !items[i].is_multiplied)) {
                        // One that could have gone to the left and has no shape for it: the main letter is there.
                        base = i;
                        while (base < items.len and isHalant(&items[base])) base += 1;
                        if (base < items.len) set(&items[base], .base);
                        tries_pref = false;
                    }
                    break;
                };
                if (base == items.len) break :found;
            }
            if (name == .malayalam) {
                // Letters below that the font has no shape for.
                var i = base + 1;
                while (i < items.len) : (i += 1) {
                    while (i < items.len and isJoiner(&items[i])) i += 1;
                    if (i == items.len or !isHalant(&items[i])) break;
                    i += 1;
                    while (i < items.len and isJoiner(&items[i])) i += 1;
                    if (i < items.len and isConsonant(&items[i]) and placeOf(&items[i]) == .below) {
                        base = i;
                        set(&items[base], .base);
                    }
                }
            }
            if (base > 0 and items[base].place > @backingInt(Place.base)) base -= 1;
        }
        if (base == items.len and base > 0 and is(&items[base - 1], .joiner)) base -= 1;
        if (base < items.len) while (base > 0 and (is(&items[base], .nukta) or isHalant(&items[base]))) : (base -= 1) {};

        // Vowels to the left stand behind the last halant that is seen before the main letter.
        const has_no_halves = name == .malayalam or name == .tamil;
        if (items.len > 1 and base > 0) {
            var to = if (base == items.len) base -| 2 else base - 1;
            if (!has_no_halves) while (true) {
                while (to > 0 and !(isMatra(&items[to]) or isHalant(&items[to]))) to -= 1;
                if (!isHalant(&items[to]) or placeOf(&items[to]) == .before_all) {
                    to = 0;
                    break;
                }
                // (But one with a joiner behind it is a half letter.)
                if (to + 1 < items.len and kindOf(&items[to + 1]) == .joiner and to > 0) {
                    to -= 1;
                    continue;
                }
                break;
            };
            if (to > 0 and placeOf(&items[to]) != .before_all) {
                var i = to;
                while (i > 0) : (i -= 1) if (placeOf(&items[i - 1]) == .before_all) {
                    if (i - 1 < base and base <= to) base -= 1;
                    std.mem.rotate(Item, items[i - 1 .. to + 1], 1);
                    to -= 1;
                };
            }
        }

        // The hook of an R goes behind the main letter, or behind what is below or beside that.
        if (items.len > 1 and placeOf(&items[0]) == .ra_to_become_reph and (kindOf(&items[0]) == .repha) != (items[0].is_ligated and !items[0].is_multiplied)) {
            const to = self.placeOfReph(items, base);
            std.mem.rotate(Item, items[0 .. to + 1], 1);
            if (base > 0 and base <= to) base -= 1;
        }

        // An R that the font has a shape for on the left of the main letter.
        if (tries_pref and base + 1 < items.len) for (base + 1..items.len) |i| if (items[i].mask & pref != 0) {
            if (items[i].is_ligated and !items[i].is_multiplied) {
                var to = base;
                if (!has_no_halves) while (to > 0 and !(isMatra(&items[to - 1]) or isHalant(&items[to - 1]))) : (to -= 1) {};
                if (to > 0 and isHalant(&items[to - 1]) and to < items.len and isJoiner(&items[to])) to += 1;
                if (to < i) std.mem.rotate(Item, items[to .. i + 1], i - to);
            }
            break;
        };
        if (begins_word and placeOf(&items[0]) == .before_all) items[0].mask |= Feature.word_begin;
    }

    fn placeOfReph(self: *const Shaper, items: []const Item, base: usize) usize {
        // Behind the first halant that is seen between it and the main letter.
        for (1..@max(1, base)) |i| if (isHalant(&items[i])) return if (i + 1 < base and isJoiner(&items[i + 1])) i + 1 else i;
        if (self.script.reph == .after_main and base < items.len) {
            var to = base;
            while (to + 1 < items.len and items[to + 1].place <= @backingInt(Place.after_main)) to += 1;
            return to;
        }
        if (self.script.reph == .after_sub and base < items.len) {
            var to = base;
            while (to + 1 < items.len) : (to += 1) switch (placeOf(&items[to + 1])) {
                .post, .after_post, .modifiers => break,
                else => {},
            };
            return to;
        }
        var to = items.len - 1;
        while (to > 0 and placeOf(&items[to]) == .modifiers) to -= 1;
        // (Before a halant that is on the sign of a vowel.)
        if (isHalant(&items[to])) {
            var i = base + 1;
            while (i < to) : (i += 1) if (isMatra(&items[i])) {
                to -= 1;
            };
        }
        return to;
    }
};

fn kindOf(item: *const Item) Kind {
    return @fromBackingInt(item.kind);
}

fn placeOf(item: *const Item) Place {
    return @fromBackingInt(item.place);
}

/// (A word begins behind one.)
fn isDigit(character: u21) bool {
    return character & 0x7F >= 0x66 and character & 0x7F <= 0x6F and letters.of(character)[0] == .placeholder;
}

fn set(item: *Item, place: Place) void {
    item.place = @backingInt(place);
}

/// (What letters became together is none of them any more.)
fn is(item: *const Item, kind: Kind) bool {
    return !item.is_ligated and kindOf(item) == kind;
}

fn isHalant(item: *const Item) bool {
    return is(item, .halant);
}

fn isJoiner(item: *const Item) bool {
    return is(item, .joiner) or is(item, .non_joiner);
}

fn isMatra(item: *const Item) bool {
    return is(item, .matra) or is(item, .late_matra);
}

/// (Vowels and what stands for a letter are as consonants are.)
fn isConsonant(item: *const Item) bool {
    return !item.is_ligated and switch (kindOf(item)) {
        .consonant, .stacker, .ra, .medial, .vowel, .placeholder, .dotted_circle => true,
        else => false,
    };
}
