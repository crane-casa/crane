//! T1 text metrics (tmp/plans/geo-design.md section 4): a run's advance is
//! the sum of per-character advances from a table per font face, scaled by
//! the font size, plus what the face has between two letters
//! (font_kerning.zig), letter-spacing and word-spacing. No font data is read
//! at run time and no other shaping is done (no ligatures or combining):
//! T2 (geo5) reads the first available font's own advances instead.
//!
//! The faces are the ones Chrome for Testing on Linux lands on for its
//! default families - its font preferences name Times New Roman (standard
//! and serif), Arial (sans-serif) and the fontconfig alias Monospace, which
//! fontconfig resolves to Liberation Serif, Liberation Sans and DejaVu Sans
//! Mono on the pool's hosts (fc-match, 2026-12-15) - and the faces those
//! hosts answer for a few common named families. The tables are each face's
//! advance widths (hmtx through the Windows Unicode cmap) for U+0020..U+00FF
//! and its hhea ascender, descender and line gap, in units of 1/2048 em,
//! read from the font files (Liberation fonts 2.x: SIL Open Font License
//! 1.1; DejaVu fonts: the Bitstream Vera license) with a script kept in no
//! commit (tmp/geo2/font_metrics.py) - numbers, not font data. (The soft
//! hyphen's is 0: `isZeroWidth`.) font_advances.zig has the same numbers for
//! the letters past U+00FF, and for the punctuation and the signs that prose
//! is written with (GitHub #1204). `Ahem` is
//! exact: every glyph 1 em, ascent 0.8 em, descent 0.2 em (WPT's own test
//! font), so a page set in it measures with no font error at all.
//!
//! Line height `normal` is Blink's FontMetrics::LineSpacing: the rounded
//! ascent plus the rounded descent plus the rounded line gap
//! (third_party/blink/renderer/platform/fonts/simple_font_data.cc,
//! SimpleFontData::PlatformInit, read for the rule; no code taken). A 16px
//! paragraph in Liberation Serif is 14 + 3 + 1 = 18 px high, as Chrome
//! measured it in the harness's baseline.

const std = @import("std");
const hot = @import("invariant").hot;
const platform = @import("platform");
const font_advances = @import("font_advances.zig");
const font_ink = @import("font_ink.zig");
const math_letters = @import("math_letters.zig");
const font_kerning = @import("font_kerning.zig");
const capitals = @import("capitals.zig");
const emoji = @import("emoji.zig");
const line_break_classes = @import("line_break_classes.zig");
const line_breaks = @import("line_breaks.zig");
const machine_fonts = @import("machine_fonts.zig");
const glyphs = @import("glyphs");
const joining = glyphs.joining;
const compositions = glyphs.compositions;
const PageFonts = @import("page_fonts.zig").PageFonts;
const conjuncts = @import("conjuncts.zig");
const syllabic = @import("syllabic.zig");
const fractions = @import("fractions.zig");
const trims = @import("trims.zig");

pub const units_per_em: f64 = 2048;

/// A face's metrics: hhea's ascender, descender (positive) and line gap,
/// and the advances of U+0020..U+00FF, all in 1/2048 em. (The first three with
/// their fractions, where the font has another em.)
pub const Face = struct {
    ascent: f64,
    descent: f64,
    line_gap: f64,
    /// How high its small letters and its capitals are: OS/2 sxHeight and
    /// sCapHeight, and in DejaVu's, which have neither, the tops of "x" and "H",
    /// as Skia takes them. (Ahem's em is 1,000 units of its own.)
    x_height: f64,
    cap_height: f64,
    /// Where the hanging and the ideographic-under baseline are over the alphabetic one, in a font that says it (BASE).
    hanging: ?f64 = null,
    ideographic: ?f64 = null,
    /// ... and the ideographic-over and the mathematical one; and where the alphabetic one is over where the letters stand, which a font may say too.
    ideographic_over: ?f64 = null,
    ideographic_ink_over: ?f64 = null,
    ideographic_ink_under: ?f64 = null,
    mathematical: ?f64 = null,
    alphabetic: f64 = 0,
    /// The advance of an average character (OS/2 xAvgCharWidth), and how wide a
    /// box around every glyph is (head xMax less xMin): what a field is sized by
    /// (replaced.zig).
    average: f64,
    widest: ?f64,
    advances: [224]u16,
    /// Those of the characters past U+00FF, and of the face that has them where this one has not.
    past: *const font_advances.Advances = &.{},
    instead: *const font_advances.Advances = &.{},
    /// What stands between two letters beside their advances.
    kerning: *const font_kerning.Kerning = &.{},
    /// What each letter covers.
    ink: ?*const font_ink.Ink = null,
    /// Every glyph is 1 em wide (Ahem).
    square: bool = false,
    /// Which of the machine's fonts stands in for it, where it has not got a character (machine_fonts.zig).
    has_serifs: bool = false,
    is_bold: bool = false,
    is_fixed: bool = false,
    /// The advances of the letters and the digits of ASCII, by their bytes, and 0 for any other byte (`Reading.addWord`).
    letters: [256]u16 = @splat(0),
    /// It is of several fonts, some of them the page's own: whose the characters past U+00FF are, that says.
    page: ?*PageFonts = null,
    /// Of one whose letters are shown in another way than the font has them (`shown`): the face that they are of, and how.
    base: ?*const Face = null,
    how: How = .as_it_is,

    /// A font as far as the lines go that it is on, by what it says in em.
    pub fn ofLines(ascent: f64, descent: f64, line_gap: f64) Face {
        return .{ .ascent = ascent * units_per_em, .descent = descent * units_per_em, .line_gap = line_gap * units_per_em, .x_height = 0, .cap_height = 0, .average = 0, .widest = null, .advances = @splat(0) };
    }

    pub const How = enum {
        as_it_is,
        /// Upright on a line that goes down (`text-orientation: upright`): each takes an em of it, as the "0" does that `ch` is of there (CSS Values 4 6.1.2, "1em tall"; Firefox 162. Chrome 160
        /// takes what the lines of the font are high, and so has a "0" that is no `ch`), and nothing is between two beside that. (APPROXIMATION: what a font says of it itself, `vmtx`, is not read.)
        upright,
        /// Some of them are small capitals (capitals.zig, `LayoutStyle.Capitals`). (APPROXIMATION: what the face has between two capitals is not between those.)
        small_capitals,
        all_small_capitals,
        large_as_small,
        /// Nothing is between two of them beside their advances (`font-kerning: none`).
        apart,
        /// They run from right to left, letters that go the other way too (font_kerning.zig `backwards`). (Of one of the page's own fonts: APPROXIMATION, as any other text.)
        backwards,
        /// Those that are emoji too are the one or the other (emoji.zig `said`).
        emojis_as_text,
        emojis_as_pictures,
        emojis_by_themselves,

        /// How the letters of a text in `style` are, whose font is one of the page's own or not.
        fn of(style: *const platform.LayoutStyle, is_of_page: bool) How {
            if (style.letters == .upright) return .upright;
            return switch (style.capitals) {
                .as_written => if (style.emojis != .normal) .ofEmojis(style.emojis) else if (style.without_kerning and !is_of_page) .apart else if (style.unicode_bidi != .normal and !is_of_page) .ofOrder(style) else .as_it_is,
                .small => .small_capitals,
                .all => .all_small_capitals,
                .large => .large_as_small,
            };
        }

        fn ofOrder(style: *const platform.LayoutStyle) How {
            const is_forced = style.unicode_bidi == .bidi_override or style.unicode_bidi == .isolate_override;
            return if (is_forced and style.direction == .rtl) .backwards else .as_it_is;
        }

        fn ofEmojis(how: platform.LayoutStyle.Emojis) How {
            return switch (how) {
                .normal => .as_it_is,
                .text => .emojis_as_text,
                .emoji => .emojis_as_pictures,
                .unicode => .emojis_by_themselves,
            };
        }

        pub fn emojis(self: How) platform.LayoutStyle.Emojis {
            return switch (self) {
                .emojis_as_text => .text,
                .emojis_as_pictures => .emoji,
                .emojis_by_themselves => .unicode,
                else => .normal,
            };
        }

        pub fn capitals(self: How) platform.LayoutStyle.Capitals {
            return switch (self) {
                .as_it_is, .upright, .apart, .backwards, .emojis_as_text, .emojis_as_pictures, .emojis_by_themselves => .as_written,
                .small_capitals => .small,
                .all_small_capitals => .all,
                .large_as_small => .large,
            };
        }
    };

    /// What `font-size-adjust` measures it by, in 1/2048 em.
    pub fn measure(self: *const Face, by: platform.LayoutFontMeasure) f64 {
        return switch (by) {
            .ex_height => self.x_height,
            .cap_height => self.cap_height,
            .ch_width => @floatFromInt(self.advances['0' - 0x20]),
            .ic_width, .ic_height => units_per_em,
        };
    }

    /// How much wider a text is for `second`, which is joined to `first` in it: each of the two is another shape than by itself (Arabic). `is_joined`: `first` is so to the letter before it.
    // inline: the letters of most texts are read past it one by one, and one comparison says that a letter is none of Arabic.
    pub inline fn joined(self: *const Face, is_joined: bool, first: u21, second: u21) i16 {
        // inline: a line's measure asks this of each two of its letters
        return if (joining.isJoining(second)) self.widerBy(is_joined, first, second) else 0;
    }

    pub noinline fn widerBy(self: *const Face, is_joined: bool, first: u21, second: u21) i16 {
        if (self.how == .upright or !joining.joins(first, second)) return 0;
        return if (self.page) |page| page.joined(is_joined, first, second) else machine_fonts.joined(self, is_joined, first, second);
    }

    /// Whether `first` and `second`, a lam and an alef, are one letter in it.
    pub fn areOne(self: *const Face, is_joined: bool, first: u21, second: u21) bool {
        if (first != joining.lam or std.mem.indexOfScalar(u21, &joining.alefs, second) == null) return false;
        return self.widerBy(is_joined, first, second) != self.widerBy(is_joined, first, joining.joiner) +| self.widerBy(false, joining.joiner, second);
    }

    fn of(comptime face: Face) Face {
        var whole = face;
        for (0..0x80) |byte| if (std.ascii.isAlphanumeric(byte)) {
            whole.letters[byte] = face.advances[byte - 0x20];
        };
        return whole;
    }

    /// `base` with its letters shown so.
    pub fn shown(base: *const Face, how: How) Face {
        var out = base.*;
        out.base = base;
        out.how = how;
        out.kerning = &.{};
        // (Small capitals that the font has itself stand as it has them beside one another.)
        if (how.capitals() != .as_written) if (base.page) |page| if (page.hasSmallCapitals('a')) {
            out.kerning = base.kerning;
        };
        if (how.emojis() != .normal) out.kerning = base.kerning;
        for (others[@backingInt(how)]) |character| {
            out.advances[character - 0x20] = unitsShown(base, how, character);
            if (out.letters[character] != 0) out.letters[character] = out.advances[character - 0x20];
        }
        return out;
    }

    /// The characters up to U+00FF that may have another advance shown so, for each `How`: most ways have a few, and the compiler makes every installed face in all of them for each program
    /// (a second for all characters of each, GitHub #2611).
    const others: [std.enums.values(How).len][]const u8 = others: {
        @setEvalBranchQuota(100_000);
        var lists: [std.enums.values(How).len][]const u8 = @splat(&.{});
        for (std.enums.values(How), &lists) |how, *list| {
            if (how == .as_it_is or how == .apart or how == .backwards) continue;
            for (0x20..0x100) |character| {
                const is_other = how == .upright or if (how.emojis() != .normal) emoji.hasTwoLooks(character) else capitals.shownAs(how.capitals(), character) != null;
                if (is_other) list.* = list.* ++ .{character};
            }
        }
        break :others lists;
    };

    /// The advance of `character` of `base` where it is shown so.
    fn unitsShown(base: *const Face, how: How, character: u21) u16 {
        const own = unitsOf(base, character);
        if (how == .upright) return if (own == 0) 0 else @intCast(@max(0, 2048 + @as(i32, if (base.page) |page| page.standsIn(character) else 0)));
        if (how.emojis() != .normal) {
            if (!emoji.hasTwoLooks(character)) return own;
            var room: [3]u21 = undefined;
            return unitsOfEmoji(base, emoji.said(how.emojis(), &.{character}, &room)) orelse own;
        }
        const capital = capitals.shownAs(how.capitals(), character) orelse return own;
        if (base.page) |page| if (page.hasSmallCapitals(character)) return own;
        return @intFromFloat(@round(capitals.scale * @as(f64, @floatFromInt(unitsOf(base, capital)))));
    }
};

/// Every installed face as it is shown in each other way.
const shown_faces = faces: {
    const all = [_]*const Face{
        &ahem,            &liberation_serif,     &liberation_serif_bold,  &liberation_serif_italic,     &liberation_serif_bold_italic,
        &liberation_sans, &liberation_sans_bold, &liberation_sans_italic, &liberation_sans_bold_italic, &liberation_mono,
        &dejavu_serif,    &dejavu_serif_bold,    &dejavu_sans,            &dejavu_sans_bold,            &dejavu_sans_mono,
    };
    @setEvalBranchQuota(4_000_000);
    const ways = std.enums.values(Face.How)[1..];
    var out: [ways.len][all.len]Face = undefined;
    for (ways, &out) |how, *faces| for (all, faces) |face, *own| {
        own.* = .shown(face, how);
        if (how == .backwards) own.kerning = &struct {
            const seen: font_kerning.Kerning = .backwards(face.kerning);
        }.seen;
    };
    break :faces out;
};

/// `face` with its letters shown so. (Few pages have a text with such letters.)
noinline fn faceShown(face: *const Face, how: Face.How) *const Face {
    if (face.page) |page| return page.shown(how) catch face;
    for (&shown_faces[@backingInt(how) - 1]) |*own| if (own.base == face) return own;
    return face;
}

/// The families that `Font.characterWidths` counts zeros for: each asked of Chrome 160.
/// (It goes by the capitals of the name too, and pages write these as they are.)
const without_average: std.StaticStringMap(void) = .initComptime(.{
    .{"helvetica"},           .{"times"},          .{"courier"},        .{"lucida grande"}, .{"geneva"},
    .{"monaco"},              .{"gill sans"},      .{"symbol"},         .{"hoefler text"},  .{"osaka"},
    .{"american typewriter"}, .{"cochin"},         .{"chalkboard"},     .{"marker felt"},   .{"arial hebrew"},
    .{"corsiva hebrew"},      .{"raanana"},        .{"new peninim mt"}, .{"euphemia ucas"}, .{"inaimathi"},
    .{"mshtakan"},            .{"hei"},            .{"kai"},            .{"stheiti"},       .{"applegothic"},
    .{"applemyungjo"},        .{"apple ligothic"}, .{"apple lisung"},   .{"apple symbols"}, .{"apple braille"},
});

/// A face at a size: what a run is measured with.
/// `@round`, which is a call of some seventy instructions where the processor is any x86-64 (its own instruction came with SSE4.1): a line asks for
/// twenty such numbers (GitHub #1834). What is added to 2^52 has no place left for a fraction, and is rounded as every sum is, a half to the even
/// neighbour; `@round` has it away from zero.
fn rounded(x: f64) f64 {
    const whole_from = 1 << 52;
    const size = @abs(x);
    // (Larger ones are whole, and what is no number stays none.)
    if (!(size < whole_from)) return x;
    const nearest = (size + whole_from) - whole_from;
    return std.math.copysign(if (size - nearest == 0.5) nearest + 1 else nearest, x);
}

test "a number is rounded as @round does it" {
    for ([_]f64{ 0, 0.5, 0.49999999999999994, 0.5000000000000001, 1, 1.5, 2.5, 3.4999999999999996, 1e15 + 0.5, 4503599627370495.5, 4503599627370496, 9007199254740992, 1e300, std.math.inf(f64), std.math.floatMin(f64), std.math.floatTrueMin(f64) }) |size| {
        for ([_]f64{ size, -size }) |x| try testing.expectEqual(@as(u64, @bitCast(@round(x))), @as(u64, @bitCast(rounded(x))));
    }
    try testing.expect(std.math.isNan(rounded(std.math.nan(f64))));
    var prng = std.Random.DefaultPrng.init(testing.random_seed);
    const random = prng.random();
    for (0..100_000) |i| {
        // Any number that a line may have, halves and what is right beside them, and any at all.
        const x: f64 = switch (i % 4) {
            0 => random.float(f64) * 100_000,
            1 => @as(f64, @floatFromInt(random.int(u32))) / 2,
            2 => std.math.nextAfter(f64, @as(f64, @floatFromInt(random.int(u32))) / 2, if (random.boolean()) 0 else 1e18),
            else => @bitCast(random.int(u64)),
        };
        if (std.math.isNan(x)) continue;
        errdefer std.debug.print("{d}\n", .{x});
        try testing.expectEqual(@as(u64, @bitCast(@round(x))), @as(u64, @bitCast(rounded(x))));
    }
}

/// CSS Text 3 4.2: "tab stops occur at points that are multiples of the tab size from the starting content edge of the preserved white space's nearest block container ancestor".
pub const Tabs = struct {
    each: f64,
    /// "If this distance is less than 0.5ch, then the subsequent tab stop is used instead."
    least: f64,

    /// How wide a tab is that begins at `x`.
    pub fn widthAt(self: Tabs, x: f64) f64 {
        if (!(self.each > 0)) return 0;
        // (A stop that a sum of widths came to is not one that it is short of.)
        const next = (@floor(x / self.each + 1e-6) + 1) * self.each;
        const wide = next - x;
        return if (wide < self.least) wide + self.each else wide;
    }
};

pub const Font = struct {
    face: *const Face,
    size: f64,
    letter_spacing: f64 = 0,
    word_spacing: f64 = 0,
    autospace: Autospace = .{},
    /// `text-spacing-trim` (trims.zig).
    trim: trims.How = .space_all,
    han: platform.LayoutHan = .unsaid,
    /// Its lines go by their middle (`LayoutStyle.letters`): that is as far from the one side of the letters as from the other, and `ascent` and `descent`
    /// are from there.
    central: bool = false,

    /// The face for `style`'s family list, weight and size (the family list
    /// is LayoutStyle.font_family: its names, lowercased, comma-separated):
    /// the first name a table knows, else the generic family. A style that the
    /// source gave has the first already (`settleFamilies`).
    pub fn of(style: *const platform.LayoutStyle) Font {
        const families = style.family();
        const cut: Cut = .of(style);
        // (A list that holds a font of the page's own stands as it is: page_fonts.zig.)
        const settled: ?u8 = if (style.fonts == null and families.len > 0 and families.len <= 2 and families[0] -% 1 < names.len) families[0] - 1 else null;
        const of_page = if (style.fonts) |fonts| PageFonts.faceOf(fonts, style) else null;
        const found = of_page orelse if (settled) |number| names[number].face(cut) else faceFor(families, style.font_generic, cut);
        const how: Face.How = .of(style, of_page != null);
        const face = if (how == .as_it_is) found else faceShown(found, how);
        return .{
            .face = face,
            .size = if (style.font_size_adjust < 0) style.font_size else adjusted(style, face),
            .letter_spacing = style.letter_spacing,
            .word_spacing = style.word_spacing,
            // (None beside letters that stand on a line which goes down: CSS Text 4 8.4 has it for those that are "not upright".)
            .autospace = if (how == .upright) .{} else .{ .alpha = style.autospace.alpha, .numeric = style.autospace.numeric },
            // (Nothing is known of the empty halves of letters that are squares.)
            .trim = if (face.square) .space_all else style.spacing_trim,
            .han = style.han,
            .central = style.letters != .along_lines,
        };
    }

    /// CSS Fonts 5 3.4: "the adjusted font size to use u is calculated as u = ( m / m′ ) s", m what `font-size-adjust` says and m′ what `face` has. The faces
    /// have no measure of 水: it is an em, as for the unit `ic` (CSS Values 4 6.1.1). The size is one that an f32 has, as the figure of the font is that
    /// `from-font` was made of (platform.FontMetrics): so that is the size that the font has without it.
    noinline fn adjusted(style: *const platform.LayoutStyle, face: *const Face) f64 {
        return @as(f32, @floatCast(@min(style.font_size * style.font_size_adjust * units_per_em / face.measure(style.font_size_adjust_by), platform.max_layout_length)));
    }

    /// How far the font goes above the baseline and below it, the A and the D of CSS 2 10.8.1: as the font says, and no whole px (GitHub #1664). So has WebKit
    /// them; Chrome 160 rounds each, and Firefox 162 rounds each up, and the lines of a long page are pixels away from where they are by the specification.
    pub fn ascent(self: Font) f64 {
        const own = exact(self.face.ascent * self.size / units_per_em);
        return if (self.central) own - self.centre() else own;
    }

    pub fn descent(self: Font) f64 {
        const own = exact(self.face.descent * self.size / units_per_em);
        return if (self.central) own + self.centre() else own;
    }

    /// How high the central baseline is over where the letters stand: half-way between the two ideographic ones (CSS Inline 3 A.2) in a font that has them, and half-way up all of any other.
    pub noinline fn centre(self: Font) f64 {
        if (self.face.ideographic) |its_under| {
            const its_over = self.face.ideographic_over orelse its_under + units_per_em;
            return exact((its_under + its_over) / 2 * self.size / units_per_em);
        }
        return (exact(self.face.ascent * self.size / units_per_em) - exact(self.face.descent * self.size / units_per_em)) / 2;
    }

    /// How high baseline `which` is over the one that lines go by (`central`).
    pub noinline fn baseline(self: Font, which: platform.LayoutBaseline) f64 {
        const centre_ = self.centre();
        const from: f64 = if (self.central) centre_ else 0;
        const alphabetic = self.face.alphabetic * self.size / units_per_em;
        const own: f64 = switch (which) {
            .auto => if (self.central) centre_ else alphabetic,
            .alphabetic => alphabetic,
            .ideographic => self.ideographic(),
            .middle => (alphabetic + self.xHeight()) / 2,
            .central => centre_,
            // (The middle of the minus sign, for which half of what the letters go up stands in Chrome.)
            .mathematical => if (self.face.mathematical) |its| its * self.size / units_per_em else exact(self.face.ascent * self.size / units_per_em) / 2,
            .hanging => self.hanging(),
            .text_top => exact(self.face.ascent * self.size / units_per_em),
            .text_bottom => -exact(self.face.descent * self.size / units_per_em),
            // No letter has it: it is a box's own (inline.zig `baselinesApart`).
            .box_middle => 0,
        };
        return own - from;
    }

    /// To a 4096th of a px. What a font of 2048 units an em says at a whole size stands as it is then, and so does its half, and every sum of such numbers is
    /// exact: letters as high as their line stand at its top and not a hair beside it, in a font of 1000 units too, whose tenths no sum has.
    fn exact(length: f64) f64 {
        return rounded(length * 4096) / 4096;
    }

    /// How far over the baseline `edge` is (CSS Inline 3 5.1). No font that Crane reads says where an ideograph ends: "in CJK fonts the ascent and descent
    /// typically match the ideographic-over and ideographic-under baselines, so can be used as a fallback" (A.2), and its ink a tenth of the two
    /// together within them, as in Firefox. (Chrome 160 knows neither keyword, and Safari 27.3 takes the ink for the whole.)
    pub fn over(self: Font, edge: platform.TextEdge) f64 {
        const face = self.face;
        return switch (edge) {
            .text => self.ascent(),
            .cap => self.capHeight() - self.middle(),
            .ex => self.xHeight() - self.middle(),
            .alphabetic => -self.middle(),
            .ideographic => if (face.ideographic_over orelse if (face.ideographic) |under_| under_ + units_per_em else null) |own| own * self.size / units_per_em - self.middle() else self.ascent(),
            .ideographic_ink => if (face.ideographic_ink_over) |own| own * self.size / units_per_em - self.middle() else self.ascent() - (self.ascent() + self.descent()) / 10,
        };
    }

    /// The same of how far below it.
    pub fn under(self: Font, edge: platform.TextEdge) f64 {
        const face = self.face;
        return switch (edge) {
            .text, .cap, .ex => self.descent(),
            .alphabetic => self.middle(),
            .ideographic => if (face.ideographic) |own| self.middle() - own * self.size / units_per_em else self.descent(),
            .ideographic_ink => if (face.ideographic_ink_under) |own| self.middle() - own * self.size / units_per_em else self.descent() - (self.ascent() + self.descent()) / 10,
        };
    }

    /// How far above the baseline that is from which its ascent and its descent are: the middle of its letters on a line that goes by that.
    fn middle(self: Font) f64 {
        return if (self.central) self.centre() else 0;
    }

    /// The two in whole px, each by itself: as high as a line of the letters alone, without the gap that the font wants between two lines.
    pub fn wholeAscent(self: Font) f64 {
        return rounded(self.face.ascent * self.size / units_per_em);
    }

    pub fn wholeDescent(self: Font) f64 {
        return rounded(self.face.descent * self.size / units_per_em);
    }

    /// How much of the em is over the baseline (CSS Inline 3 A.1): "the ascent and descent are both proportionally augmented or reduced to add up to
    /// exactly 1em".
    pub fn emAscent(self: Font) f64 {
        return self.size * self.face.ascent / (self.face.ascent + self.face.descent);
    }

    /// The hanging and the ideographic-under baseline over the alphabetic one, and where the font says neither what is assumed (CSS Inline 3 A.2): "hanging
    /// baseline: .6em", and the font's descent.
    pub fn hanging(self: Font) f64 {
        return self.size * if (self.face.hanging) |its| its / units_per_em else 0.6;
    }

    pub fn ideographic(self: Font) f64 {
        return if (self.face.ideographic) |its| self.size * its / units_per_em else -self.wholeDescent();
    }

    /// The x-height (CSS Values 4's ex).
    pub fn xHeight(self: Font) f64 {
        return self.face.x_height * self.size / units_per_em;
    }

    pub fn capHeight(self: Font) f64 {
        return self.face.cap_height * self.size / units_per_em;
    }

    /// `line-height: normal`: what the font wants, each part of it in whole px. So in Chrome 160 and in WebKit (Blink's and WebKit's `lineSpacing`); Firefox 162
    /// has it to a 60th of a px.
    pub fn normalLineHeight(self: Font) f64 {
        return self.wholeAscent() + self.wholeDescent() + rounded(self.face.line_gap * self.size / units_per_em);
    }

    /// How wide an average character is, in whole px where that is more, and the
    /// widest one, in whole px: what a text field and a text area are as wide as, as
    /// Chrome 160 answers. In `style` the list may begin with the name of a font whose
    /// files on a Mac do not say the first: it is a zero's advance then, and nothing is
    /// known of the widest, whatever font the list comes to (LayoutTextControl::
    /// HasValidAvgCharWidth; so does WebKit). A font of the page's own says that by itself
    /// (`FontAdvances.widest`).
    pub fn characterWidths(self: Font, style: *const platform.LayoutStyle) [2]f64 {
        const begins_with_own = if (style.fonts) |fonts| fonts.faces[0].behind == 0 else false;
        if (!begins_with_own and countsZeros(style.family())) return .{ self.ofFace(@floatFromInt(self.face.advances['0' - 0x20])), 0 };
        const average = self.ofFace(self.face.average);
        const widest = self.face.widest orelse return .{ average, 0 };
        return .{ @max(average, rounded(average)), rounded(self.ofFace(widest)) };
    }

    /// `units` of the face at the size that FreeType gives it, in 64ths of a px: 13.3333 px is 13.328.
    fn ofFace(self: Font, units: f64) f64 {
        return units * (@floor(self.size * 64) / 64) / units_per_em;
    }

    /// The advance of one code point, before letter- and word-spacing.
    pub fn advance(self: Font, cp: u21) f64 {
        return @as(f64, @floatFromInt(unitsOf(self.face, cp))) * self.size / units_per_em;
    }

    /// What a line ends with where it ends at a soft hyphen: "a user-agent-chosen string ... U+2010 HYPHEN or U+002D HYPHEN-MINUS ... depending on what is available" (CSS Text 4 6.3.2).
    pub fn hyphenText(self: Font, style: *const platform.LayoutStyle) []const u8 {
        if (style.hyphen_len != platform.LayoutStyle.auto_hyphen) return style.hyphen_text[0..style.hyphen_len];
        const is_there = if (self.face.page) |page| switch (page.fontOf(0x2010)) {
            .page => |own| page.fontOf('-') == .page and page.fontOf('-').page == own,
            .installed => page.fontOf('-') == .installed,
        } else true;
        return if (is_there) "\u{2010}" else "-";
    }

    /// How wide that is: no letter of the text, it has no spacing behind it.
    pub fn hyphen(self: Font, style: *const platform.LayoutStyle) f64 {
        var plain = self;
        plain.letter_spacing = 0;
        plain.word_spacing = 0;
        return plain.width(self.hyphenText(style));
    }

    /// Where the tab stops of a block container are whose style is `style`, which this is the font of.
    pub fn tabsOf(self: Font, style: *const platform.LayoutStyle) Tabs {
        const each: f64 = style.tab_size;
        return .{ .each = if (style.tab_in_px) each else each * self.width(" "), .least = self.advance('0') / 2 };
    }

    /// What stands between `first` and `second` beside their advances, where they are next to one another, and less the empty half that one of them loses.
    pub fn between(self: Font, first: u21, second: u21) f64 {
        const own = self.besides(first, second);
        // (No mark is before U+2018 but behind one that is.)
        return if (self.trim != .space_all and (first >= 0x3000 or second >= 0x2018)) own + self.lostBetween(first, second)[0] + self.lostBetween(first, second)[1] else own;
    }

    /// How much wider each of the two is beside the other, which is less than nothing for the one that loses its empty half, and nothing for who loses it everywhere.
    pub noinline fn lostBetween(self: Font, first: u21, second: u21) [2]f64 {
        if (self.trim == .space_all or self.trim == .trim_all) return .{ 0, 0 };
        const one: trims.Mark = .of(self.face, first, self.line());
        const other: trims.Mark = .of(self.face, second, self.line());
        return switch (trims.between(one.class, other.class, false)) {
            .none => .{ 0, 0 },
            .first => .{ self.inPx(one.narrows()), 0 },
            .second => .{ 0, self.inPx(other.narrows()) },
        };
    }

    /// What of `character` is an empty half in its font, how far that moves it and how much wider it is without it, in px; null where it has none.
    pub fn halfIn(self: Font, character: u21) ?[2]f64 {
        if (self.trim == .space_all) return null;
        const mark: trims.Mark = .of(self.face, character, self.line());
        const half = mark.half orelse return null;
        return .{ self.inPx(half.moves), self.inPx(half.narrows) };
    }

    pub fn line(self: *const Font) trims.On {
        return .{ .down = self.central, .han = self.han };
    }

    pub fn inPx(self: Font, units: i16) f64 {
        return @as(f64, @floatFromInt(units)) * self.size / units_per_em;
    }

    /// `between` without the last of it.
    pub fn besides(self: Font, first: u21, second: u21) f64 {
        const own = @as(f64, @floatFromInt(self.face.kerning.between(first, second))) * self.size / units_per_em;
        return if (self.autospace.any() and self.autospace.isBetween(first, second)) own + self.size / 8 else own;
    }

    /// The width of `text` (UTF-8): its code points' advances and what the face
    /// has between two of them, with letter-spacing after each and word-spacing
    /// after each space (CSS Text 3 8.1, 8.2). What has no width of its own is
    /// no letter: it has no spacing, and does not come between two others.
    /// Bytes that are not UTF-8 count one replacement each.
    pub fn width(self: Font, text: []const u8) f64 {
        return self.widthOf(text, true);
    }

    /// `width` of a space: each text of a page with one asks for that.
    pub fn spaceWidth(self: Font) callconv(hot) f64 {
        if (self.face.page) |page| if (page.has_words) return self.width(" ");
        const own = unitsOf(self.face, ' ');
        if (own == 0) return 0;
        const all = @as(f64, @floatFromInt(own)) * self.size / units_per_em;
        return all + self.letter_spacing + self.word_spacing;
    }

    /// The width of `text` where a space is no letter of a pair: Blink measures
    /// the options of a drop-down select word by word (CachingWordShaper), and
    /// no other text of a layout.
    pub fn widthInWords(self: Font, text: []const u8) f64 {
        return self.widthOf(text, false);
    }

    /// The width of `word` where its font shows it as one glyph (page_fonts.zig `unitsOfWord`); null for any other.
    pub fn widthAsOne(self: Font, word: []const u8) callconv(hot) ?f64 {
        const page = self.face.page orelse return null;
        if (!page.has_words or self.face.base != null) return null;
        return @as(f64, @floatFromInt(page.unitsOfWord(word) orelse return null)) * self.size / units_per_em + self.letter_spacing;
    }

    /// `width` of a word whose first letter is joined to one that stands before the text where `begins_joined`.
    pub fn widthBehind(self: Font, text: []const u8, begins_joined: bool) f64 {
        if (!begins_joined) return self.width(text);
        var read: Reading = .{ .autospace = self.autospace, .trim = self.trim, .on = self.line(), .begins_joined = true };
        return self.widthAfter(&read, text, true);
    }

    fn widthOf(self: Font, text: []const u8, comptime spaces_pair: bool) f64 {
        if (self.face.page) |page| if (page.has_words) return self.widthInParts(text, spaces_pair);
        return self.widthByLetters(text, spaces_pair);
    }

    /// `widthOf` for a font that may show a whole word as one glyph.
    noinline fn widthInParts(self: Font, text: []const u8, comptime spaces_pair: bool) f64 {
        var all: f64 = 0;
        var at: usize = 0;
        while (at < text.len) {
            const end = std.mem.indexOfScalarPos(u8, text, at, ' ') orelse text.len;
            all += self.widthAsOne(text[at..end]) orelse self.widthByLetters(text[at..end], spaces_pair);
            if (end != text.len) all += self.widthByLetters(" ", spaces_pair);
            at = end + 1;
        }
        return all;
    }

    fn widthByLetters(self: Font, text: []const u8, comptime spaces_pair: bool) f64 {
        var read: Reading = .{ .autospace = self.autospace, .trim = self.trim, .on = self.line() };
        return self.widthAfter(&read, text, spaces_pair);
    }

    fn widthAfter(self: Font, read: *Reading, text: []const u8, comptime spaces_pair: bool) f64 {
        var i: usize = 0;
        while (i < text.len) {
            if (self.face.letters[text[i]] != 0) {
                i = read.addWord(self.face, text, i);
                continue;
            }
            const from = i;
            const cp = decoded(text, &i);
            if (cp >= 0x300) if (if (syllabic.isOne(cp)) read.addSyllables(self.face, text, from) else if (joining.isJoining(cp) and self.face.page != null) read.addJoined(self.face, text, from) else null) |end| {
                i = end;
                continue;
            };
            if (fractions.isIn(self.face, cp)) if (read.addFraction(self.face, text, from)) |end| {
                i = end;
                continue;
            };
            if (!spaces_pair and cp == ' ') read.before = 0;
            read.add(self.face, cp);
            if (!spaces_pair and cp == ' ') read.before = 0;
        }
        return read.width(self);
    }
};

/// What the letters of a text come to as they are read, one after the other: `Font.width` of them, for who goes over them anyway (inline.zig
/// `Collector.text`).
/// CSS Text 4 8.4, `text-autospace`: which neighbours of an ideograph have an eighth of an em between it and them.
pub const Autospace = packed struct(u3) {
    alpha: bool = false,
    numeric: bool = false,
    /// (Nothing of the property:) the letter before is a mark that closes and has its empty half yet (trims.zig), which what comes may take away. It is here because each letter asks for one of these.
    closes: bool = false,

    pub fn any(self: Autospace) callconv(hot) bool {
        return @as(u3, @bitCast(self)) != 0;
    }

    /// Whether the property says anything.
    pub fn isSpaced(self: Autospace) bool {
        return self.alpha or self.numeric;
    }

    pub fn isBetween(self: Autospace, first: u21, second: u21) bool {
        const one = classOf(first);
        const other = classOf(second);
        if ((one == .ideograph) == (other == .ideograph)) return false;
        return switch (if (one == .ideograph) other else one) {
            .letter => self.alpha,
            .numeral => self.numeric,
            else => false,
        };
    }

    /// 8.4's classes. APPROXIMATION: by blocks, of the scripts whose letters are none of East Asia's.
    fn classOf(character: u21) enum { ideograph, letter, numeral, other } {
        return switch (character) {
            '0'...'9', 0x660...0x669, 0x6F0...0x6F9, 0x7C0...0x7C9, 0x966...0x96F => .numeral,
            'A'...'Z', 'a'...'z', 0xAA, 0xB5, 0xBA, 0xC0...0xD6, 0xD8...0xF6, 0xF8...0x2AF, 0x370...0x373, 0x376...0x37D, 0x386...0x65F, 0x66E...0x6EF, 0x6FA...0x7BF => .letter,
            0x7CA...0x965, 0x970...0x10FF, 0x1200...0x1FFF, 0x2C00...0x2DFF, 0xA4D0...0xA95F, 0xA980...0xABFF, 0xFB00...0xFDFF, 0xFE70...0xFEFC, 0x10000...0x16FFF => .letter,
            // (Kana but the punctuation among them, strokes, and all of Han.)
            0x2E80...0x2FDF, 0x3005, 0x3007, 0x3021...0x3029, 0x3038...0x303B, 0x3041...0x3096, 0x3099...0x309F, 0x30A1...0x30FA, 0x30FC...0x30FF => .ideograph,
            0x31C0...0x31EF, 0x31F0...0x31FF, 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF, 0x20000...0x3FFFD => .ideograph,
            else => .other,
        };
    }
};

pub const Reading = struct {
    /// Their advances, and what the face has between them, in 1/2048 em.
    units: i64 = 0,
    /// How many have `letter-spacing` behind them.
    letters: u32 = 0,
    spaces: u32 = 0,
    /// The last one, which the next one may be a pair with; 0 for none. `is_joined`: where that is one of Arabic's, whether it is joined to the letter before it.
    before: u21 = 0,
    is_joined: bool = false,
    /// The first letter that is read is joined to one that was read before all of these, whose word goes on here.
    begins_joined: bool = false,
    /// Which letters have an eighth of an em between them, and how many have here.
    autospace: Autospace = .{},
    gaps: u32 = 0,
    /// Where the marks of Chinese and Japanese lose their empty halves (trims.zig), and on which line and in which language.
    trim: trims.How = .space_all,
    on: trims.On = .{},
    /// The characters of an emoji that the text is in, behind the first of them, and what they came to so far.
    emoji: emoji.Sequence = .{},
    emoji_units: i32 = 0,
    emoji_letters: u32 = 1,
    /// They began so, which `begins_joined` says no more once the first letter is read; and how much of the first letter is in the box of another element (inline.zig `Collector.widerAt`).
    began_joined: bool = false,
    given: i32 = 0,
    /// `marks`: some are marks of Chinese or Japanese with an empty half (trims.zig), which `units` has as they are beside one another. `others`: some are of the scripts of India, or are joined by the rules of a font of the page's own, which are counted by the word: who reads one letter by letter asks for it anew (`Font.width`).
    rules: enum(u8) { none, marks, others } = .none,

    /// Another word begins beside the last letter: that, and how it is joined, are as they were, and nothing else.
    // inline: once for each word of a page, and it is six stores.
    pub inline fn beginAnother(self: *Reading) void {
        self.units = 0;
        self.letters = 0;
        self.spaces = 0;
        self.gaps = 0;
        self.begins_joined = false;
        self.began_joined = false;
        self.given = 0;
        self.emoji.count = 0;
        self.rules = .none;
    }

    pub fn add(self: *Reading, face: *const Face, cp: u21) callconv(hot) void {
        self.addKnown(true, face, cp, trims.mayMatter(cp));
    }

    /// ... where it is known whether that is one that its neighbours may matter to (trims.zig `mayMatter`): who reads a text asks it once for each letter. `has_marks`: there may be some at all (`mayBeIn`).
    pub inline fn addKnown(self: *Reading, comptime has_marks: bool, face: *const Face, cp: u21, matters: bool) void {
        if (cp >= 0x200D and (self.emoji.count != 0 or emoji.mayGoOn(cp))) if (self.goesOn(face, cp)) return;
        if (cp >= 0x300) {
            if (compositions.mayEnd(cp)) if (self.composes(face, cp)) return;
            if (syllabic.isOne(cp)) self.rules = .others;
            if (has_marks and cp >= 0x2018 and matters and self.trim != .space_all) self.mark(face, cp);
        }
        if (fractions.isIn(face, cp)) self.rules = .others;
        const own = unitsOf(face, cp);
        // (What has no width of its own is no letter.)
        if (own == 0) return if (cp == joining.joiner or joining.isJoining(self.before)) self.parts(face, cp);
        self.units += @as(i64, own) + face.kerning.between(self.before, cp);
        if (self.autospace.any()) {
            if (has_marks and self.autospace.closes and (cp < 0x2018 or !matters)) self.mark(face, cp);
            self.gaps += @intFromBool(self.autospace.isBetween(self.before, cp));
        }
        // (None that may be joined: CSS Text 3 7.2.1, who "cannot expand text from a cursive script without breaking its cursive connections" applies no spacing "between any pair" of its letters. Chrome 160 and Firefox 162 the same; Safari 27 parts them.)
        // (Nor does one that is a part of the letter before it: a vowel of Khmer or Thai has the spacing behind it that is that letter's, 8.2.)
        if (joining.isJoining(cp)) self.join(face, cp) else self.letters += @intFromBool(!isSpacingMark(cp));
        self.spaces += @intFromBool(cp == ' ' or cp == 0xA0);
        self.before = cp;
    }

    /// Reads the letters of a script of India that begin at `from` in `text`, as wide as the signs that they are together: where they end. Null for a font without rules for them.
    noinline fn addSyllables(self: *Reading, face: *const Face, text: []const u8, from: usize) ?usize {
        const run = syllabic.runAt(text, from);
        var widths: syllabic.Widths = .{ .each = undefined };
        if (!syllabic.widthsOf(face, &run, &widths)) return null;
        self.units += widths.total();
        if (self.autospace.any()) self.gaps += @intFromBool(self.autospace.isBetween(self.before, run.characters[0]));
        self.letters += syllabic.lettersOf(text, &run);
        self.before = lastLetter(text[from..run.end]);
        self.is_joined = false;
        self.emoji.count = 0;
        return run.end;
    }

    /// The same of a number that is a fraction (fractions.zig).
    noinline fn addFraction(self: *Reading, face: *const Face, text: []const u8, from: usize) ?usize {
        const run = fractions.runAround(face, text, from) orelse return null;
        self.units += run.unitsIn(from, run.end) + face.kerning.between(self.before, run.characters[0]);
        if (self.autospace.any()) self.gaps += @intFromBool(self.autospace.isBetween(self.before, run.characters[0]));
        self.letters += @intCast(run.count);
        self.before = run.characters[run.count - 1];
        self.is_joined = false;
        self.emoji.count = 0;
        return run.end;
    }

    /// The same of letters that are joined, by the rules of a font of the page's own.
    noinline fn addJoined(self: *Reading, face: *const Face, text: []const u8, from: usize) ?usize {
        const run = syllabic.Joined.at(face, text, from, text.len, 0, if (self.begins_joined) joining.joiner else self.before, 0) orelse return null;
        self.units += run.unitsIn(from, run.end);
        if (self.autospace.any()) self.gaps += @intFromBool(self.autospace.isBetween(self.before, run.characters[@intFromBool(run.begins)]));
        self.before, self.is_joined = run.last();
        self.begins_joined = false;
        self.emoji.count = 0;
        return run.end;
    }

    /// Whether `cp` is of the emoji that the last letter is, which is as wide as the one letter for all of them then, or as those for its parts.
    noinline fn goesOn(self: *Reading, face: *const Face, cp: u21) bool {
        // (Another letter came between.)
        if (self.emoji.all[0] != self.before) self.emoji.count = 0;
        if (self.emoji.count == 0) self.emoji_units, self.emoji_letters = .{ if (self.before == 0) 0 else unitsOf(face, self.before), 1 };
        if (!self.emoji.takes(self.before, cp)) {
            self.emoji.count = 0;
            return false;
        }
        const all = self.emoji.slice();
        const units: i32, const letters: u32 = if (unitsOfEmoji(face, all)) |own| .{ own, 1 } else unitsOfParts(face, all);
        self.units += units - self.emoji_units;
        self.letters = self.letters + letters - self.emoji_letters;
        self.emoji_units, self.emoji_letters = .{ units, letters };
        return true;
    }

    /// `cp` comes, a mark that may have an empty half or what is behind one that closes: of the two beside one another one may lose it.
    noinline fn mark(self: *Reading, face: *const Face, cp: u21) void {
        const own: trims.Mark = .of(face, cp, self.on);
        defer self.autospace.closes = own.class == .close and own.half != null and self.trim != .trim_all;
        // (One of which its font says nothing in this language is told too: who looks for its letters asks again.)
        if (self.rules == .none and (own.half != null or self.on.han != .unsaid and trims.isOne(cp))) self.rules = .marks;
        if (self.trim == .trim_all) {
            self.units += own.narrows();
            return;
        }
        // (What is before one that does not open matters where that closes alone.)
        if (own.class == .none or self.before == 0 or own.class != .open and !self.autospace.closes) return;
        const last: trims.Mark = .of(face, self.before, self.on);
        switch (trims.between(last.class, own.class, false)) {
            .none => {},
            .first => if (self.autospace.closes) {
                self.units += last.narrows();
            },
            .second => self.units += own.narrows(),
        }
    }

    /// Whether `cp`, a mark or a part of a Korean syllable, is one letter with the one before it.
    noinline fn composes(self: *Reading, face: *const Face, cp: u21) bool {
        const one = oneFor(face, self.before, cp) orelse return false;
        self.units += @as(i32, unitsOf(face, one)) - unitsOf(face, self.before);
        self.before = one;
        return true;
    }

    /// `cp` is a letter of Arabic, which may be joined to the one before it.
    noinline fn join(self: *Reading, face: *const Face, cp: u21) void {
        self.units += face.joined(self.is_joined, self.before, cp);
        if (face.page) |page| if (page.joinsByRules()) {
            self.rules = .others;
            self.began_joined = self.began_joined or self.begins_joined;
        };
        self.is_joined = self.begins_joined or joining.joins(self.before, cp);
        self.begins_joined = false;
    }

    /// `cp`, which has no width, is behind a letter of Arabic, or is a joiner before one: a joiner has it joined, and a non-joiner has it not joined to what comes.
    noinline fn parts(self: *Reading, face: *const Face, cp: u21) void {
        if (!joining.isJoining(self.before) and self.before > ' ') return;
        if (cp == joining.joiner) self.units += face.widerBy(self.is_joined, self.before, cp);
        if (cp != joining.joiner and cp != joining.non_joiner) return;
        self.before = if (cp == joining.joiner) cp else 0;
        self.is_joined = false;
    }

    /// Reads the letters and digits of ASCII that begin at `from` in `text`: where they end. Most of a page's text is read here, so there is
    /// nothing in the loop but the table of the advances, and that of the letters which begin a pair.
    pub inline fn addWord(self: *Reading, face: *const Face, text: []const u8, from: usize) usize {
        const kerning = face.kerning;
        var last = text[from];
        if (self.autospace.any()) {
            self.gaps += @intFromBool(self.autospace.isBetween(self.before, last));
            if (self.autospace.closes) self.autospace.closes = false;
        }
        var units: i64 = @as(i64, face.letters[last]) + kerning.between(self.before, last);
        var i = from + 1;
        while (i < text.len) : (i += 1) {
            const letter = text[i];
            const own = face.letters[letter];
            if (own == 0) break;
            units += own;
            const row = kerning.ascii[last];
            if (row != 0) units += kerning.inAscii(row, last, letter);
            last = letter;
        }
        self.units += units;
        self.letters += @intCast(i - from);
        self.before = last;
        return i;
    }

    pub inline fn width(self: *const Reading, font: Font) f64 {
        var all = @as(f64, @floatFromInt(self.units)) * font.size / units_per_em;
        if (font.letter_spacing != 0) all += @as(f64, @floatFromInt(self.letters)) * font.letter_spacing;
        if (self.gaps != 0) all += @as(f64, @floatFromInt(self.gaps)) * font.size / 8;
        if (self.spaces != 0) all += @as(f64, @floatFromInt(self.spaces)) * font.word_spacing;
        return all;
    }
};

/// The character of `text` at `at.*`, which goes on to the next one: U+FFFD for a byte that is no UTF-8.
///
/// (std's decoder is a call for each character, with a switch and checks of its own: a fourth of what a Japanese text's layout took. Those of
/// two and three bytes are read here, and what is not plainly one of them there.)
pub inline fn decoded(text: []const u8, at: *usize) u21 {
    const first = text[at.*];
    if (first < 0x80) {
        at.* += 1;
        return first;
    }
    const rest = text[at.* + 1 ..];
    if (first >= 0xE1 and first < 0xF0 and first != 0xED and rest.len >= 2 and rest[0] & 0xC0 == 0x80 and rest[1] & 0xC0 == 0x80) {
        at.* += 3;
        return @as(u21, first & 0x0F) << 12 | @as(u21, rest[0] & 0x3F) << 6 | (rest[1] & 0x3F);
    }
    if (first >= 0xC2 and first < 0xE0 and rest.len >= 1 and rest[0] & 0xC0 == 0x80) {
        at.* += 2;
        return @as(u21, first & 0x1F) << 6 | (rest[0] & 0x3F);
    }
    return decodedSlow(text, at);
}

noinline fn decodedSlow(text: []const u8, at: *usize) u21 {
    const first = text[at.*];
    var len: usize = 1;
    defer at.* += len;
    const said = std.unicode.utf8ByteSequenceLength(first) catch return 0xFFFD;
    if (at.* + said > text.len) return 0xFFFD;
    len = said;
    return std.unicode.utf8Decode(text[at.*..][0..len]) catch 0xFFFD;
}

test "small capitals are the capitals in seven tenths of the size, and a text without kerning is as wide as its letters" {
    var style: platform.LayoutStyle = .{ .font_size = 2048 };
    const width = struct {
        fn width(of: *const platform.LayoutStyle, text: []const u8) f64 {
            return Font.of(of).width(text);
        }
    }.width;
    // Liberation Serif: A is 1479, B 1366 and b 1024, a digit 1024; É 1251.
    try testing.expectEqual(1479 + 1024 + 1024, width(&style, "Ab1"));
    style.capitals = .small;
    try testing.expectEqual(1479 + 956 + 1024, width(&style, "Ab1"));
    try testing.expectEqual(876, width(&style, "\u{e9}"));
    // (Past the tables too, and what has no capital is as it was.)
    try testing.expectEqual(@round(0.7 * width(&.{ .font_size = 2048 }, "\u{42f}")), width(&style, "\u{44f}"));
    try testing.expectEqual(2048, width(&style, "\u{4e00}"));
    style.capitals = .all;
    try testing.expectEqual(1035 + 956 + 1024, width(&style, "Ab1"));
    style.capitals = .large;
    try testing.expectEqual(1035 + 1024 + 1024, width(&style, "Ab1"));
    // An "A" and a "V" stand 264 nearer to one another than they are wide.
    style.capitals = .as_written;
    const pair = width(&style, "AV");
    style.without_kerning = true;
    try testing.expectEqual(1479 + 1479, width(&style, "AV"));
    try testing.expect(pair < 1479 + 1479);
    // As a line has them, so do they stand under ink: the "a" is an "A".
    style = .{ .font_size = 2048, .capitals = .small };
    const ink = coveredBy(Font.of(&style).face, 'a').?;
    const whole = coveredBy(Font.of(&.{ .font_size = 2048 }).face, 'A').?;
    for (ink, whole) |own, large| try testing.expectApproxEqAbs(large * 0.7, own, 1e-9);
}

test "a character is the one that std decodes, and as long" {
    // Every code point, and what is no character: a surrogate, a sequence that is too long, one that is cut off, a byte that begins none.
    var cp: u32 = 0;
    while (cp <= 0x10FFFF) : (cp += if (cp < 0x3000) 1 else 97) {
        if (cp >= 0xD800 and cp <= 0xDFFF) continue;
        var bytes: [5]u8 = @splat('x');
        const len = try std.unicode.utf8Encode(@intCast(cp), bytes[0..4]);
        var at: usize = 0;
        try std.testing.expectEqual(@as(u21, @intCast(cp)), decoded(bytes[0 .. len + 1], &at));
        try std.testing.expectEqual(@as(usize, len), at);
    }
    for ([_]struct { []const u8, usize }{ .{ "\xED\xA0\x80", 3 }, .{ "\xC0\x80", 2 }, .{ "\xE0\x80\x80", 3 }, .{ "\xE3\x81", 1 }, .{ "\x80a", 1 }, .{ "\xFFa", 1 }, .{ "\xC3a", 2 }, .{ "\xF0\x9F\x98", 1 } }) |case| {
        var at: usize = 0;
        try std.testing.expectEqual(@as(u21, 0xFFFD), decoded(case[0], &at));
        try std.testing.expectEqual(case[1], at);
    }
}

/// The first and the last letter of `text`, for what stands between it and its neighbours; 0 for none.
pub fn ends(text: []const u8) [2]u21 {
    if (text.len == 0) return .{ 0, 0 };
    var at: usize = 0;
    const first = decoded(text, &at);
    var last = text.len - 1;
    while (last != 0 and text[last] & 0xC0 == 0x80) last -= 1;
    return .{ first, decoded(text, &last) };
}

/// The last letter of `text` that takes room, for what stands between it and the next one: a mark stands on one. 0 for none.
pub fn lastLetter(text: []const u8) u21 {
    var end = text.len;
    while (end != 0) {
        var at = end - 1;
        while (at != 0 and text[at] & 0xC0 == 0x80) at -= 1;
        end = at;
        const cp = decoded(text, &at);
        if (!isZeroWidth(cp)) return cp;
    }
    return 0;
}

/// Whether `cp` has room of its own and is a part of the letter before it for a reader all the same (UAX #29, SpacingMark): vowels and signs of the scripts of India and
/// of those that come from them, among them the two that are letters where a line may end.
// inline: asked of each letter of a text, and one comparison is the answer for those of Latin.
pub inline fn isSpacingMark(cp: u21) bool {
    if (cp < 0x903 or cp >= 0x1D000) return false;
    return switch (cp) {
        0x903...0x1CFF, 0xA800...0xABFF, 0x11000...0x11FFF => cp == 0xE33 or cp == 0xEB3 or (line_break_classes.of(cp).class == .cm and !isZeroWidth(cp)),
        else => false,
    };
}

/// The first letter of `text`, which has one, in bytes: what is one character for a reader (UAX #29's clusters), a code point with the marks that
/// stand on it, a syllable of Korean letters, a flag, an emoji of several people, the consonants of India that are joined. There is no place for a caret or a line break in it.
pub fn letterLength(text: []const u8) usize {
    if (text[0] < 0x80 and (text.len == 1 or text[1] < 0x80)) return 1;
    var before: line_breaks.Before = .{};
    var at: usize = 0;
    // A sign before joins the next consonant to the last one (conjuncts.zig), whatever marks are between, but for a non-joiner.
    var links = false;
    while (at < text.len) {
        var next = at;
        const cp = decoded(text, &next);
        const may_end = before.takes(.{ .strictness = .anywhere }, cp, text[next..]) and !isZeroWidth(cp);
        // (Thai's and Lao's sara am, a letter for a line's end and a part of the one before it for a reader: UAX #29, SpacingMark.)
        if (may_end and !isSpacingMark(cp) and !(links and conjuncts.isConsonant(cp))) break;
        if (cp >= 0x900) links = conjuncts.isLinker(cp) or links and cp != 0x200C and isZeroWidth(cp);
        at = next;
    }
    return at;
}

/// A text of the document, and the letters that are shown for it (LayoutSource.shownText): borrowed, both.
pub const Text = struct {
    /// What the offsets are of that the layout is asked about and answers with.
    own: []const u8 = "",
    /// What is laid out.
    shown: []const u8 = "",
    /// Where in `shown` what is shown for each byte of `own` begins, and behind the last one where it ends. Null: at the same offset.
    starts: ?[*]const u32 = null,
    /// What `starts` says of the first byte of `shown`, where that is a part of a longer text (`part`).
    base: u32 = 0,

    pub fn same(text: []const u8) Text {
        return .{ .own = text, .shown = text };
    }

    /// What stands from `first` to `last` in `own`, or to its end, and what is shown for that: pictures are among a pseudo-element's text.
    pub fn part(self: *const Text, first: usize, last: usize) Text {
        const from = @min(first, self.own.len);
        const to = @min(last, self.own.len);
        const starts = self.starts orelse return .{ .own = self.own[from..to], .shown = self.shown[from..to] };
        return .{ .own = self.own[from..to], .shown = self.shownFor(from, to - from), .starts = starts + from, .base = starts[from] };
    }

    /// What is shown for the `len` bytes of `own` at `from`, which are whole letters.
    pub fn shownFor(self: *const Text, from: usize, len: usize) []const u8 {
        const starts = self.starts orelse return self.shown[from..][0..len];
        return self.shown[starts[from] - self.base .. starts[from + len] - self.base];
    }

    /// The offset in `own` of the letter that shows what is at `at` in `shown`.
    pub fn ownOffset(self: *const Text, at: usize) usize {
        const starts = (self.starts orelse {
            // (Two letters of one byte may be shown for one of two, "SS" for "ß".)
            var letter = at;
            while (letter != 0 and letter < self.own.len and self.own[letter] & 0xC0 == 0x80) letter -= 1;
            return letter;
        })[0 .. self.own.len + 1];
        // The first byte of the last letter that begins there or before; of some that begin at one place, the first that shows something.
        const behind = std.sort.partitionPoint(u32, starts, at + self.base, beginsBy);
        if (behind == 0) return 0;
        const begins = starts[behind - 1];
        return std.sort.partitionPoint(u32, starts, @as(usize, begins), beginsBefore);
    }

    /// The first letter from `from` on that shows something; the end of the text where none does. (An accent of its own under
    /// `uppercase` in Greek shows nothing, and stands nowhere.)
    pub fn nextShown(self: *const Text, from: usize) usize {
        const starts = self.starts orelse return from;
        var at = from;
        while (at < self.own.len and starts[at] == starts[at + letterLength(self.own[at..])]) at += letterLength(self.own[at..]);
        return at;
    }

    /// The last letter that shows something; null where none does.
    pub fn lastShown(self: *const Text) ?usize {
        var at = self.own.len;
        if (self.starts) |starts| while (at != 0 and starts[at - 1] == starts[self.own.len]) : (at -= 1) {};
        while (at != 0) {
            at -= 1;
            if (self.own[at] & 0xC0 != 0x80) return at;
        }
        return null;
    }

    /// Whether `at`, in `shown`, is within what is shown for one letter: no line ends there, so that each letter is on one line.
    pub fn isInside(self: *const Text, at: usize) bool {
        const own = self.ownOffset(at);
        return if (self.starts) |starts| starts[own] - self.base != at else own != at;
    }

    /// How long the first letter is of what is shown from `at` to `end`, with all else that is shown for the same one.
    pub fn letterAt(self: *const Text, at: usize, end: usize) usize {
        var len = letterLength(self.shown[at..end]);
        while (at + len < end and self.isInside(at + len)) len += letterLength(self.shown[at + len .. end]);
        return len;
    }

    fn beginsBy(at: usize, start: u32) bool {
        return start <= at;
    }

    fn beginsBefore(at: usize, start: u32) bool {
        return start < at;
    }

    /// The text with `more` behind it, which is shown as it is.
    pub fn with(self: *const Text, allocator: std.mem.Allocator, more: []const u8) std.mem.Allocator.Error!Text {
        const own = try std.mem.concat(allocator, u8, &.{ self.own, more });
        const starts = self.starts orelse return .same(if (self.own.ptr == self.shown.ptr) own else try std.mem.concat(allocator, u8, &.{ self.shown, more }));
        const all = try allocator.alloc(u32, own.len + 1);
        for (all[0..self.own.len], starts) |*start, was| start.* = was - self.base;
        for (all[self.own.len..], 0..) |*start, i| start.* = @intCast(self.shown.len + i);
        return .{ .own = own, .shown = try std.mem.concat(allocator, u8, &.{ self.shown, more }), .starts = all.ptr };
    }
};

test "the last letter of a text that shows something is before those that show nothing" {
    // ("ß" is shown as "SS", and an accent as nothing.)
    const whole: Text = .{ .own = "\u{301}a \u{301}\u{DF}\u{301}\u{301}", .shown = "A SS", .starts = &.{ 0, 0, 0, 1, 2, 2, 2, 2, 4, 4, 4, 4, 4 } };
    for ([_]struct { usize, ?usize }{ .{ 0, null }, .{ 2, null }, .{ 3, 2 }, .{ 4, 3 }, .{ 6, 3 }, .{ 8, 6 }, .{ 10, 6 }, .{ 12, 6 } }) |row| {
        errdefer std.debug.print("the first {d} bytes\n", .{row[0]});
        try testing.expectEqual(row[1], whole.part(0, row[0]).lastShown());
    }
    try testing.expectEqual(1, Text.same("a\u{DF}").lastShown());
    try testing.expectEqual(null, Text.same("").lastShown());
}

test "a part of a text says of its letters what the whole says of them" {
    // ("ß" is shown as "SS", and an accent as nothing.)
    const whole: Text = .{ .own = "a\u{DF}\u{301}-b", .shown = "ASS-B", .starts = &.{ 0, 1, 1, 3, 3, 3, 4, 5 } };
    for (0..whole.own.len + 1) |first| for (first..whole.own.len + 2) |last| {
        const part = whole.part(first, last);
        const from: usize = whole.starts.?[@min(first, whole.own.len)];
        try testing.expectEqualStrings(whole.own[@min(first, whole.own.len)..@min(last, whole.own.len)], part.own);
        try testing.expectEqualStrings(whole.shownFor(@min(first, whole.own.len), part.own.len), part.shown);
        for (0..part.own.len) |at| try testing.expectEqualStrings(whole.shownFor(first + at, 1), part.shownFor(at, 1));
        for (0..part.shown.len) |at| {
            try testing.expect(part.ownOffset(at) >= whole.ownOffset(from + at) -| first);
            if (whole.ownOffset(from + at) >= first) try testing.expectEqual(whole.ownOffset(from + at) - first, part.ownOffset(at));
        }
    };
}

test "a place in what is shown leads back to its letter, and a letter to what is shown for it" {
    // "aßŉb" in capitals: "ASSʼNB". The first two are as long as what they show, the third is a byte shorter.
    const starts = [_]u32{ 0, 1, 1, 3, 3, 6, 7 };
    const text: Text = .{ .own = "a\u{DF}\u{149}b", .shown = "ASS\u{2BC}NB", .starts = &starts };
    try std.testing.expectEqualStrings("SS", text.shownFor(1, 2));
    try std.testing.expectEqualStrings("\u{2BC}N", text.shownFor(3, 2));
    try std.testing.expectEqualStrings("B", text.shownFor(5, 1));
    for ([_]bool{ false, false, true, false, true, true, false, false }, 0..) |inside, at| try std.testing.expectEqual(inside, text.isInside(at));
    // As long as what it shows.
    const same_length: Text = .{ .own = "a\u{DF}b", .shown = "ASSB" };
    for ([_]bool{ false, false, true, false, false }, [_]usize{ 0, 1, 1, 3, 4 }, 0..) |inside, own, at| {
        try std.testing.expectEqual(inside, same_length.isInside(at));
        try std.testing.expectEqual(own, same_length.ownOffset(at));
    }
    for ([_][2]usize{ .{ 0, 1 }, .{ 1, 2 }, .{ 3, 3 }, .{ 6, 1 } }) |row| try std.testing.expectEqual(row[1], text.letterAt(row[0], 7));
    for ([_][2]usize{ .{ 0, 0 }, .{ 1, 1 }, .{ 2, 1 }, .{ 3, 3 }, .{ 5, 3 }, .{ 6, 5 }, .{ 7, 6 } }) |row| try std.testing.expectEqual(row[1], text.ownOffset(row[0]));
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const longer = try text.with(arena.allocator(), ".-");
    try std.testing.expectEqualStrings("ASS\u{2BC}NB.-", longer.shown);
    try std.testing.expectEqualStrings(".", longer.shownFor(6, 1));
    try std.testing.expectEqual(@as(usize, 8), longer.ownOffset(9));
    try std.testing.expectEqual(@as(usize, 7), longer.ownOffset(8));
}

/// What the font that shows `character`, a mark that may have an empty half, takes away of it for that, in 1/2048 em (trims.zig); null for nothing.
pub fn halfOf(face: *const Face, character: u21, on: trims.On) ?platform.FontHalf {
    if (face.base) |base| return halfOf(base, character, on);
    if (face.page) |page| return page.halfOf(character, on);
    // (The built-in fonts have quotation marks that are as wide as they are.)
    return if (face.square or character < 0x3000) null else machine_fonts.halfOf(face, character, on);
}

/// Whether `quote`, ‘ or “, is as wide as an ideograph in the font that shows it. What a feature of the style makes of it says nothing: a mark without its empty half is one of Chinese as before.
pub fn isWideQuote(face: *const Face, quote: u21) bool {
    if (face.base) |base| return isWideQuote(base, quote);
    const fonts = face.page orelse return unitsOf(face, quote) >= units_per_em;
    return switch (fonts.fontOf(quote)) {
        .page => |own| own.advances.wide_quotes[@intFromBool(quote == 0x201C)],
        .installed => |own| isWideQuote(own.face, quote),
    };
}

pub fn unitsOf(face: *const Face, cp: u21) callconv(hot) u16 {
    return if (cp >= 0x20 and cp <= 0xFF) face.advances[cp - 0x20] else unitsPast(face, cp);
}

/// The one letter that a text in `face` shows for `first` and the mark or the part `second` behind it (glyphs/compositions.zig); null where it shows the two. A font of the page's shows it that has it,
/// where it is the one that `first` is in, or `first` is in none of them: "considering canonical equivalents" (CSS Fonts 4 5.3, cluster matching).
pub fn oneFor(face: *const Face, first: u21, second: u21) ?u21 {
    const one = compositions.of(first, second) orelse return null;
    if (face.page orelse if (face.base) |base| base.page else null) |fonts| {
        const own = fonts.fontOf(one);
        const plain = fonts.fontOf(first);
        return switch (own) {
            .page => |its| if (plain != .page or plain.page == its) one else null,
            .installed => |its| if (plain != .page and hasOne(its.face, one)) one else null,
        };
    }
    return if (hasOne(face.base orelse face, one)) one else null;
}

/// Whether `face`, an installed one, or the machine has a letter for `cp`, as far as that is known without asking.
fn hasOne(face: *const Face, cp: u21) bool {
    return isWide(cp) or hasCharacter(face, cp);
}

/// Whether `face`, an installed one, has a glyph of its own for `cp`.
pub fn hasCharacter(face: *const Face, cp: u21) bool {
    return cp >= 0x20 and cp <= 0xFF or face.square or font_advances.of(face.past, &.{}, cp) != null;
}

noinline fn unitsPast(face: *const Face, cp: u21) u16 {
    if (face.base) |base| return Face.unitsShown(base, face.how, cp);
    if (face.page) |page| return page.unitsOf(cp);
    // An emoji that is a picture where nothing says otherwise is one of the machine's, whether a font here has a letter for it or not ([ruling sel667-137]).
    if (emoji.isPictureAlone(cp) and !face.square) if (machine_fonts.unitsOfPicture(cp)) |units| return units;
    return unitsAsText(face, cp);
}

/// The same for one that is a letter of the text, an emoji too.
fn unitsAsText(face: *const Face, cp: u21) u16 {
    // Ideographs and kana: no table has one, and each is an em wide.
    if (cp >= 0x2E80 and cp <= 0xA4CF and !isKorean(cp)) return 2048;
    if (face.square) return if (isZeroWidth(cp)) 0 else 2048;
    if (font_advances.of(face.past, face.instead, cp)) |units| return units;
    if (isZeroWidth(cp)) return 0;
    if (cp >= 0x20 and cp <= 0xFF) return face.advances[cp - 0x20];
    if (math_letters.of(cp)) |letter| {
        const plain = faceOfPlain(face, &letter);
        if (!letter.is_alike) if (machine_fonts.unitsOf(face, cp)) |units| return units;
        return unitsOf(plain, letter.letter);
    }
    // (What is an em wide in all fonts, nobody asks of the machine's; the syllables and the letters of Korean are a little less in most, and the signs of emoji more.)
    const is_wide = isWide(cp);
    if (!is_wide or isKorean(cp) or cp >= 0x1F000 and cp <= 0x1FFFF) if (machine_fonts.unitsOf(face, cp)) |units| return units;
    if (is_wide) return 2048;
    // Anything else: the face's lowercase 'n', a typical letter.
    return face.advances['n' - 0x20];
}

/// The built-in face that has `letter` of a formula for a text in `face` (math_letters.zig).
pub fn faceOfPlain(face: *const Face, letter: *const math_letters.Plain) *const Face {
    const is_sans = for ([_]*const Face{ &liberation_sans, &liberation_sans_bold, &liberation_sans_italic, &liberation_sans_bold_italic, &dejavu_sans, &dejavu_sans_bold, &dejavu_sans_mono }) |own| {
        if (face == own) break true;
    } else false;
    const family = switch (letter.family) {
        .sans => sans,
        .mono => mono,
        .as_the_text => if (is_sans) sans else serif,
    };
    return family.face(.{ .bold = letter.bold, .italic = letter.italic });
}

/// How wide the one letter is that a text in `face` has for the characters `all` of an emoji (emoji.zig); null where they are not one there.
noinline fn unitsOfEmoji(face: *const Face, all: []const u21) ?u16 {
    if (face.base) |base| {
        var room: [3]u21 = undefined;
        if (face.how == .upright) return 2048;
        // (Its first character alone is not as wide here as there: what the style says of that, the text takes back.)
        return unitsOfEmoji(base, emoji.said(face.how.emojis(), all, &room)) orelse if (face.how.emojis() != .normal and all.len == 2 and emoji.isSelector(all[1])) unitsOf(base, all[0]) else null;
    }
    if (face.page) |page| {
        // (APPROXIMATION: that a page's own font which has each of them has a letter for all, as wide as that for the first.)
        return switch (page.ofEmoji(all)) {
            .alone => null,
            .page => |own| PageFonts.unitsIn(own, all[0]),
            .none => unitsOfEmoji(page.ending(), all),
        };
    }
    if (face.square) return null;
    return if (emoji.isInColours(all)) machine_fonts.unitsOfEmoji(all) else unitsAsText(face, all[0]);
}

/// How wide the letters are together that a text in `face` has for parts of `all`, an emoji that it has no one letter for, and how many they are: from the left the longest part each time that it has one for
/// (text_writer.zig `emojiAt` draws the same). A font may well have none for the first two of a family of three.
noinline fn unitsOfParts(face: *const Face, all: []const u21) struct { i32, u32 } {
    var units: i32 = 0;
    var letters: u32 = 0;
    var at: usize = 0;
    while (at < all.len) {
        // (A selector and a joiner are nothing by themselves, nor is the frame around a digit.)
        if (isZeroWidth(all[at])) {
            at += 1;
            continue;
        }
        var end = all.len;
        units += while (end > at + 1) : (end -= 1) {
            if (unitsOfEmoji(face, all[at..end])) |own| break own;
        } else unitsOf(face, all[at]);
        letters += 1;
        at = end;
    }
    return .{ units, letters };
}

/// Combining marks advance nothing: they stand over the letter before them. (Those of Latin, Greek and Cyrillic, Hebrew, Arabic, Thai and Hindi;
/// the ones of other scripts are as wide as a letter, APPROXIMATION.) Nor does what nobody sees, Unicode's default ignorable characters:
/// joiners, the marks of a direction, variation selectors, and a soft hyphen: where a line ends at one there is a hyphen behind it (`hyphen`).
pub fn isZeroWidth(cp: u21) bool {
    return switch (cp) {
        0x0300...0x036F, 0x0483...0x0489, 0x1AB0...0x1AFF, 0x1DC0...0x1DFF, 0x20D0...0x20F0, 0xFE20...0xFE2F => true,
        0x0591...0x05BD, 0x05BF, 0x05C1...0x05C2, 0x05C4...0x05C5, 0x05C7 => true,
        0x0610...0x061A, 0x064B...0x065F, 0x0670, 0x06D6...0x06DC, 0x06DF...0x06E4, 0x06E7...0x06E8, 0x06EA...0x06ED => true,
        0x0E31, 0x0E34...0x0E3A, 0x0E47...0x0E4E => true,
        0x0900...0x0902, 0x093A, 0x093C, 0x0941...0x0948, 0x094D, 0x0951...0x0957, 0x0962...0x0963 => true,
        else => isIgnorable(cp),
    };
}

/// What nobody sees, whatever font it is in.
pub fn isIgnorable(cp: u21) bool {
    return switch (cp) {
        0x00AD, 0x034F, 0x061C, 0x180B...0x180F, 0x200B...0x200F, 0x202A...0x202E, 0x2060...0x206F, 0xFE00...0xFE0F, 0xFEFF, 0xFFF0...0xFFF8, 0xFFFC, 0xE0000...0xE0FFF => true,
        else => false,
    };
}

/// What the letter `cp` covers, from its origin on the baseline to the right and up, in 1/2048 em: its left, its lowest, its right and its highest edge
/// (font_ink.zig). Null for a space. A character past the tables is as wide as its advance and as high as a capital, and an ideograph, a kana or a syllable of
/// Korean fills nine tenths of its em, as most do (APPROXIMATION).
pub fn coveredBy(face: *const Face, cp: u21) ?[4]f64 {
    if (face.base) |base| if (capitals.shownAs(face.how.capitals(), cp)) |capital| if (base.page == null or !base.page.?.hasSmallCapitals(cp)) {
        var own = coveredBy(base, capital) orelse return null;
        for (&own) |*edge| edge.* *= capitals.scale;
        return own;
    };
    switch (cp) {
        ' ', 0xA0, 0x1680, 0x2000...0x200A, 0x202F, 0x205F, 0x3000 => return null,
        else => {},
    }
    if (face.square) return switch (cp) {
        // Two of Ahem's letters are a part of the square.
        'p' => .{ 0, -0.2 * units_per_em, units_per_em, 0 },
        0xC9 => .{ 0, 0, units_per_em, 0.8 * units_per_em },
        else => .{ 0, -0.2 * units_per_em, units_per_em, 0.8 * units_per_em },
    };
    if (face.ink) |known| if (known.of(cp)) |box| {
        if (box[0] == box[2]) return null;
        return .{ @floatFromInt(box[0]), @floatFromInt(box[1]), @floatFromInt(box[2]), @floatFromInt(box[3]) };
    };
    if (math_letters.of(cp)) |letter| if (letter.is_alike) return coveredBy(faceOfPlain(face, &letter), letter.letter);
    const own: f64 = @floatFromInt(unitsOf(face, cp));
    return if (isWide(cp)) .{ 0.05 * own, -0.08 * own, 0.95 * own, 0.84 * own } else .{ 0, 0, own, face.cap_height };
}

/// A syllable of Korean, or one of its letters by itself.
fn isKorean(cp: u21) bool {
    return cp >= 0xAC00 and cp <= 0xD7A3 or cp >= 0x3131 and cp <= 0x318E or cp >= 0x1100 and cp <= 0x115F;
}

/// CJK and full-width forms (East Asian Wide/Fullwidth's main blocks): 1 em.
fn isWide(cp: u21) bool {
    return (cp >= 0x1100 and cp <= 0x115F) or (cp >= 0x2E80 and cp <= 0xA4CF) or (cp >= 0xAC00 and cp <= 0xD7A3) or
        (cp >= 0xF900 and cp <= 0xFAFF) or (cp >= 0xFE30 and cp <= 0xFE4F) or (cp >= 0xFF00 and cp <= 0xFF60) or
        (cp >= 0xFFE0 and cp <= 0xFFE6) or (cp >= 0x1F300 and cp <= 0x1FAFF) or (cp >= 0x20000 and cp <= 0x3FFFD);
}

/// Which of the faces of a family a text has.
pub const Cut = packed struct(u2) {
    bold: bool = false,
    italic: bool = false,

    pub fn of(style: *const platform.LayoutStyle) Cut {
        return .{ .bold = isBold(style.font_weight), .italic = style.font_italic };
    }

    /// Whether the nearest of 400 and 700 to `weight` is the bold one, for a family that has these two: CSS Fonts 4 5.2 step 4.3, "If the desired weight is greater than 500,
    /// weights greater than or equal to the desired weight are checked in ascending order until a match is found". So Firefox has it; Chrome begins somewhere between 501 and
    /// 550 on Linux; Safari: not asked.
    pub fn isBold(weight: f64) bool {
        return weight > 500;
    }
};

/// The face Chrome on Linux would use: the first family in `families` a
/// table knows, else `generic`'s default, else Times New Roman's.
pub fn faceFor(families: []const u8, generic: platform.LayoutGenericFamily, cut: Cut) *const Face {
    if (families.len != 0) if (firstNamed(families)) |known| return known.face(cut);
    return ofGeneric(generic, cut) orelse serif.face(cut);
}

/// The style that a source gave just now, `style`, with a list of families that is taken apart here, once for as long as it stands: the number in `names` of the first family
/// that a table knows, or nothing, and whether the list begins with one that has no average (`characterWidths`). Nearly every page's list begins with names that none does, and each text, line and strut asked for its face by all of them
/// (GitHub #1367). Blink keeps the font with the computed style (Font, FontFallbackList), Gecko its gfxFontGroup and WebKit its FontCascade; read for the design.
///
/// (Beside fonts of the page's own the list stands as it is: page_fonts.zig goes by the places of its names.)
pub fn settleFamilies(style: *platform.LayoutStyle) void {
    if (style.font_family_len == 0 or style.fonts != null) return;
    const known = firstNamed(style.family());
    const by_zeros = countsZeros(style.family());
    const is_math = asksForMath(style);
    style.font_family = @splat(0);
    style.font_family_len = 0;
    if (known == null and !by_zeros and !is_math) return;
    style.font_family[0] = if (known) |one| @intCast(one - &names[0] + 1) else no_name;
    if (by_zeros or is_math) style.font_family[1] = if (!is_math) zeros else if (by_zeros) zeros_and_math else math_first;
    style.font_family_len = if (by_zeros or is_math) 2 else 1;
}

/// Whether `math` is the first family of `style` that there is something for: Crane's own font for formulas (glyphs/builtin.zig). The source says it as a name like any other, for not every
/// system has a font for it (src/dom/layout_source.zig `fontFamilies`), and a list that is settled by a mark. The text is in the next one of the list.
pub fn asksForMath(style: *const platform.LayoutStyle) bool {
    const families = style.family();
    if (families.len == 2 and (families[1] == math_first or families[1] == zeros_and_math)) return true;
    var it = std.mem.splitScalar(u8, families, ',');
    while (it.next()) |raw| {
        const name = std.mem.trim(u8, raw, " \"'");
        if (std.ascii.eqlIgnoreCase(name, "math")) return true;
        if (named(name) != null) return false;
    }
    return style.font_generic == .math;
}

/// Where a settled list has no name of `names`, but `zeros` behind it.
const no_name = 0x1f;
/// The second byte of a settled list that began with a family of `without_average`.
const zeros = 0x1e;
/// ... of one in which `math` comes before any that there is a face for (`asksForMath`), and of one that is both.
const math_first = 0x1d;
const zeros_and_math = 0x1c;

fn countsZeros(families: []const u8) bool {
    if (families.len == 2 and (families[1] == zeros or families[1] == zeros_and_math)) return true;
    var all = std.mem.splitScalar(u8, families, ',');
    return without_average.has(all.first());
}

fn firstNamed(families: []const u8) ?*const Name {
    var it = std.mem.splitScalar(u8, families, ',');
    while (it.next()) |raw| if (named(std.mem.trim(u8, raw, " \"'"))) |known| return known;
    return null;
}

/// The face of `generic`, null where Chrome has none on Linux: such a family "must be treated as not matching anything" (CSS Fonts 4 2.1.3). (Not a fault on
/// another system: this kit measures as on Linux on each. A browser on a Mac has `system-ui` and `ui-*` in San Francisco, and one on Windows the first in Segoe
/// UI. On Linux `system-ui` is what the system falls back to for a font that it has not, DejaVu Sans, in Chrome and in Firefox.)
fn ofGeneric(generic: platform.LayoutGenericFamily, cut: Cut) ?*const Face {
    return switch (generic) {
        .none, .serif => serif.face(cut),
        .sans_serif => sans.face(cut),
        .monospace => &dejavu_sans_mono,
        .system_ui => if (cut.bold) &dejavu_sans_bold else &dejavu_sans,
        .cursive, .fantasy, .emoji, .fangsong, .math, .ui_serif, .ui_sans_serif, .ui_monospace, .ui_rounded => null,
    };
}

/// The metrics of the face for `family`, or of `generic`'s where it is empty (platform.textMetrics): null for one that there is no face for.
pub fn metricsOf(family: []const u8, generic: platform.LayoutGenericFamily, bold: bool) ?platform.FontMetrics {
    // (A face that leans has the same figures.)
    const face = if (family.len != 0) (named(family) orelse return null).face(.{ .bold = bold }) else ofGeneric(generic, .{ .bold = bold }) orelse return null;
    return .{
        .units_per_em = 2048,
        .ascent = @floatCast(face.ascent),
        .descent = @floatCast(face.descent),
        .line_gap = @floatCast(face.line_gap),
        .x_height = .of(@floatCast(face.x_height)),
        .cap_height = .of(@floatCast(face.cap_height)),
        .zero_advance = .of(@floatFromInt(face.advances['0' - 0x20])),
        .zero_vertical_advance = .{},
        .ideographic_advance = if (face.square) .of(2048) else .{},
        .ideographic_vertical_advance = .{},
    };
}

/// The faces of a family, by `Cut`.
const Family = struct {
    faces: [4]*const Face,

    /// One that has none that lean: they lean as they are drawn, and are as wide as the upright ones.
    fn of(regular: *const Face, bold: *const Face) Family {
        return .{ .faces = .{ regular, bold, regular, bold } };
    }

    fn face(self: *const Family, cut: Cut) *const Face {
        return self.faces[@as(u2, @bitCast(cut))];
    }
};

const serif: Family = .{ .faces = .{ &liberation_serif, &liberation_serif_bold, &liberation_serif_italic, &liberation_serif_bold_italic } };
const sans: Family = .{ .faces = .{ &liberation_sans, &liberation_sans_bold, &liberation_sans_italic, &liberation_sans_bold_italic } };
/// (All four of it are as wide.)
const mono: Family = .of(&liberation_mono, &liberation_mono);

/// A family that a table knows.
const Name = struct {
    name: []const u8,
    family: Family,

    pub fn face(self: *const Name, cut: Cut) *const Face {
        return self.family.face(cut);
    }
};

const names = [_]Name{
    .{ .name = "ahem", .family = .of(&ahem, &ahem) },
    .{ .name = "times new roman", .family = serif },
    .{ .name = "times", .family = serif },
    .{ .name = "liberation serif", .family = serif },
    // (These three are as wide as Liberation's, which fontconfig has for them.)
    .{ .name = "tinos", .family = serif },
    .{ .name = "arimo", .family = sans },
    .{ .name = "cousine", .family = mono },
    .{ .name = "arial", .family = sans },
    .{ .name = "helvetica", .family = sans },
    .{ .name = "liberation sans", .family = sans },
    .{ .name = "courier new", .family = mono },
    .{ .name = "courier", .family = mono },
    .{ .name = "liberation mono", .family = mono },
    .{ .name = "dejavu serif", .family = .of(&dejavu_serif, &dejavu_serif_bold) },
    .{ .name = "dejavu sans", .family = .of(&dejavu_sans, &dejavu_sans_bold) },
    .{ .name = "dejavu sans mono", .family = .of(&dejavu_sans_mono, &dejavu_sans_mono) },
};

// A settled list is a byte or two: a number of `names`, and none that a name could begin with.
comptime {
    if (names.len >= zeros_and_math) @compileError("the number of a name in a settled list of families could be a letter");
}

pub fn named(name: []const u8) ?*const Name {
    for (&names) |*known| if (std.ascii.eqlIgnoreCase(known.name, name)) return known;
    return null;
}

/// The face that is called so by itself, and not by its family, as a rule's `local()` has it; null for none of these.
pub fn faceCalled(name: []const u8) ?*const Face {
    return switch (glyphs.builtin.named(name) orelse return null) {
        .serif => &liberation_serif,
        .serif_bold => &liberation_serif_bold,
        .serif_italic => &liberation_serif_italic,
        .serif_bold_italic => &liberation_serif_bold_italic,
        .sans => &liberation_sans,
        .sans_bold => &liberation_sans_bold,
        .sans_italic => &liberation_sans_italic,
        .sans_bold_italic => &liberation_sans_bold_italic,
        .mono => &liberation_mono,
        .dejavu_serif => &dejavu_serif,
        .dejavu_serif_bold => &dejavu_serif_bold,
        .dejavu_sans => &dejavu_sans,
        .dejavu_sans_bold => &dejavu_sans_bold,
        .dejavu_sans_mono => &dejavu_sans_mono,
        .math => null,
    };
}

/// WPT's Ahem (tests/wpt/fonts/Ahem.ttf): every glyph a 1 em square,
/// ascent 0.8 em, descent 0.2 em, no line gap.
pub const ahem: Face = .of(.{
    .ascent = 1638.4,
    .descent = 409.6,
    .line_gap = 0,
    .x_height = 1638.4,
    .cap_height = 1638.4,
    .average = 2048,
    .widest = 2048,
    .advances = square: {
        var advances: [224]u16 = @splat(2048);
        // (A soft hyphen: `isZeroWidth`.)
        advances[0xAD - 0x20] = 0;
        break :square advances;
    },
    .square = true,
});

pub const liberation_serif: Face = .of(.{
    .has_serifs = true,
    .ink = &font_ink.liberation_serif,
    .ascent = 1825,
    .descent = 443,
    .line_gap = 87,
    .x_height = 940,
    .cap_height = 1341,
    .average = 1124,
    .widest = 3732,
    .advances = .{
        512,  682,  836,  1024, 1024, 1706, 1593, 369,  682,  682,  1024, 1155, 512,  682,  512,  569,
        1024, 1024, 1024, 1024, 1024, 1024, 1024, 1024, 1024, 1024, 569,  569,  1155, 1155, 1155, 909,
        1886, 1479, 1366, 1366, 1479, 1251, 1139, 1479, 1479, 682,  797,  1479, 1251, 1821, 1479, 1479,
        1139, 1479, 1366, 1139, 1251, 1479, 1479, 1933, 1479, 1479, 1251, 682,  569,  682,  961,  1024,
        682,  909,  1024, 909,  1024, 909,  682,  1024, 1024, 569,  569,  1024, 569,  1593, 1024, 1024,
        1024, 1024, 682,  797,  569,  1024, 1024, 1479, 1024, 1024, 909,  983,  410,  983,  1108, 0,
        0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,
        0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,
        512,  682,  1024, 1024, 1024, 1024, 410,  1024, 682,  1556, 565,  1024, 1155, 0,    1556, 1024,
        819,  1124, 614,  614,  682,  1180, 928,  682,  682,  614,  635,  1024, 1536, 1536, 1536, 909,
        1479, 1479, 1479, 1479, 1479, 1479, 1821, 1366, 1251, 1251, 1251, 1251, 682,  682,  682,  682,
        1479, 1479, 1479, 1479, 1479, 1479, 1479, 1155, 1479, 1479, 1479, 1479, 1479, 1479, 1139, 1024,
        909,  909,  909,  909,  909,  909,  1366, 909,  909,  909,  909,  909,  569,  569,  569,  569,
        1024, 1024, 1024, 1024, 1024, 1024, 1024, 1124, 1024, 1024, 1024, 1024, 1024, 1024, 1024, 1024,
    },
    .past = &font_advances.liberation_serif,
    .instead = &font_advances.dejavu_sans,
    .kerning = &font_kerning.liberation_serif,
});

pub const liberation_serif_bold: Face = .of(.{
    .has_serifs = true,
    .is_bold = true,
    .ink = &font_ink.liberation_serif_bold,
    .ascent = 1825,
    .descent = 443,
    .line_gap = 87,
    .x_height = 940,
    .cap_height = 1341,
    .average = 1180,
    .widest = 3867,
    .advances = .{
        512,  682,  1137, 1024, 1024, 2048, 1706, 569,  682,  682,  1024, 1167, 512,  682,  512,  569,
        1024, 1024, 1024, 1024, 1024, 1024, 1024, 1024, 1024, 1024, 682,  682,  1167, 1167, 1167, 1024,
        1905, 1479, 1366, 1479, 1479, 1366, 1251, 1593, 1593, 797,  1024, 1593, 1366, 1933, 1479, 1593,
        1251, 1593, 1479, 1139, 1366, 1479, 1479, 2048, 1479, 1479, 1366, 682,  569,  682,  1190, 1024,
        682,  1024, 1139, 909,  1139, 909,  682,  1024, 1139, 569,  682,  1139, 569,  1706, 1139, 1024,
        1139, 1139, 909,  797,  682,  1139, 1024, 1479, 1024, 1024, 909,  807,  451,  807,  1065, 0,
        0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,
        0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,
        512,  682,  1024, 1024, 1024, 1024, 451,  1024, 682,  1530, 614,  1024, 1167, 0,    1530, 1024,
        819,  1124, 614,  614,  682,  1180, 1106, 683,  682,  614,  676,  1024, 1536, 1536, 1536, 1024,
        1479, 1479, 1479, 1479, 1479, 1479, 2048, 1479, 1366, 1366, 1366, 1366, 797,  797,  797,  797,
        1479, 1479, 1593, 1593, 1593, 1593, 1593, 1167, 1593, 1479, 1479, 1479, 1479, 1479, 1251, 1139,
        1024, 1024, 1024, 1024, 1024, 1024, 1479, 909,  909,  909,  909,  909,  569,  569,  569,  569,
        1024, 1139, 1024, 1024, 1024, 1024, 1024, 1124, 1024, 1139, 1139, 1139, 1139, 1024, 1139, 1024,
    },
    .past = &font_advances.liberation_serif_bold,
    .instead = &font_advances.dejavu_sans_bold,
    .kerning = &font_kerning.liberation_serif_bold,
});

pub const liberation_serif_italic: Face = .of(.{
    .has_serifs = true,
    .ink = &font_ink.liberation_serif_italic,
    .ascent = 1825,
    .descent = 443,
    .line_gap = 87,
    .x_height = 940,
    .cap_height = 1341,
    .average = 1098,
    .widest = 3749,
    .advances = .{
        512,  682,  860,  1024, 1024, 1706, 1593, 438,  682,  682,  1024, 1382, 512,  682,  512,  569,
        1024, 1024, 1024, 1024, 1024, 1024, 1024, 1024, 1024, 1024, 682,  682,  1382, 1382, 1382, 1024,
        1884, 1251, 1251, 1366, 1479, 1251, 1251, 1479, 1479, 682,  909,  1366, 1139, 1706, 1366, 1479,
        1251, 1479, 1251, 1024, 1139, 1479, 1251, 1706, 1251, 1139, 1139, 797,  569,  797,  864,  1024,
        682,  1024, 1024, 909,  1024, 909,  569,  1024, 1024, 569,  569,  909,  569,  1479, 1024, 1024,
        1024, 1024, 797,  797,  569,  1024, 909,  1366, 909,  909,  797,  819,  563,  819,  1108, 0,
        0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,
        0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,
        512,  797,  1024, 1024, 1024, 1024, 563,  1024, 682,  1556, 565,  1024, 1382, 0,    1556, 1024,
        819,  1124, 614,  614,  682,  1180, 1071, 512,  682,  614,  635,  1024, 1536, 1536, 1536, 1024,
        1251, 1251, 1251, 1251, 1251, 1251, 1821, 1366, 1251, 1251, 1251, 1251, 682,  682,  682,  682,
        1479, 1366, 1479, 1479, 1479, 1479, 1479, 1382, 1479, 1479, 1479, 1479, 1479, 1139, 1251, 1024,
        1024, 1024, 1024, 1024, 1024, 1024, 1366, 909,  909,  909,  909,  909,  569,  569,  569,  569,
        1024, 1024, 1024, 1024, 1024, 1024, 1024, 1124, 1024, 1024, 1024, 1024, 1024, 909,  1024, 909,
    },
    .past = &font_advances.liberation_serif_italic,
    .instead = &font_advances.dejavu_sans,
    .kerning = &font_kerning.liberation_serif_italic,
});

pub const liberation_serif_bold_italic: Face = .of(.{
    .has_serifs = true,
    .is_bold = true,
    .ink = &font_ink.liberation_serif_bold_italic,
    .ascent = 1825,
    .descent = 443,
    .line_gap = 87,
    .x_height = 940,
    .cap_height = 1341,
    .average = 1141,
    .widest = 3792,
    .advances = .{
        512,  797,  1137, 1024, 1024, 1706, 1593, 569,  682,  682,  1024, 1167, 512,  682,  512,  569,
        1024, 1024, 1024, 1024, 1024, 1024, 1024, 1024, 1024, 1024, 682,  682,  1167, 1167, 1167, 1024,
        1704, 1366, 1366, 1366, 1479, 1366, 1366, 1479, 1593, 797,  1024, 1366, 1251, 1821, 1479, 1479,
        1251, 1479, 1366, 1139, 1251, 1479, 1366, 1821, 1366, 1251, 1251, 682,  569,  682,  1167, 1024,
        682,  1024, 1024, 909,  1024, 909,  682,  1024, 1139, 569,  569,  1024, 569,  1593, 1139, 1024,
        1024, 1024, 797,  797,  569,  1139, 909,  1366, 1024, 909,  797,  713,  451,  713,  1167, 0,
        0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,
        0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,
        512,  797,  1024, 1024, 1024, 1024, 451,  1024, 682,  1530, 545,  1024, 1241, 0,    1530, 1024,
        819,  1124, 614,  614,  682,  1180, 1024, 512,  682,  614,  614,  1024, 1536, 1536, 1536, 1024,
        1366, 1366, 1366, 1366, 1366, 1366, 1933, 1366, 1366, 1366, 1366, 1366, 797,  797,  797,  797,
        1479, 1479, 1479, 1479, 1479, 1479, 1479, 1167, 1479, 1479, 1479, 1479, 1479, 1251, 1251, 1024,
        1024, 1024, 1024, 1024, 1024, 1024, 1479, 909,  909,  909,  909,  909,  569,  569,  569,  569,
        1024, 1139, 1024, 1024, 1024, 1024, 1024, 1124, 1024, 1139, 1139, 1139, 1139, 909,  1024, 909,
    },
    .past = &font_advances.liberation_serif_bold_italic,
    .instead = &font_advances.dejavu_sans_bold,
    .kerning = &font_kerning.liberation_serif_bold_italic,
});

pub const liberation_sans: Face = .of(.{
    .ink = &font_ink.liberation_sans,
    .ascent = 1854,
    .descent = 434,
    .line_gap = 67,
    .x_height = 1082,
    .cap_height = 1409,
    .average = 1187,
    .widest = 3780,
    .advances = .{
        569,  569,  727,  1139, 1139, 1821, 1366, 391,  682,  682,  797,  1196, 569,  682,  569,  569,
        1139, 1139, 1139, 1139, 1139, 1139, 1139, 1139, 1139, 1139, 569,  569,  1196, 1196, 1196, 1139,
        2079, 1366, 1366, 1479, 1479, 1366, 1251, 1593, 1479, 569,  1024, 1366, 1139, 1706, 1479, 1593,
        1366, 1593, 1479, 1366, 1251, 1479, 1366, 1933, 1366, 1366, 1251, 569,  569,  569,  961,  1139,
        682,  1139, 1139, 1024, 1139, 1139, 569,  1139, 1139, 455,  455,  1024, 455,  1706, 1139, 1139,
        1139, 1139, 682,  1024, 569,  1139, 1024, 1479, 1024, 1024, 1024, 684,  532,  684,  1196, 0,
        0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,
        0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,
        569,  682,  1139, 1139, 1139, 1139, 532,  1139, 682,  1509, 758,  1139, 1196, 0,    1509, 1131,
        819,  1124, 682,  682,  682,  1180, 1100, 682,  682,  682,  748,  1139, 1708, 1708, 1708, 1251,
        1366, 1366, 1366, 1366, 1366, 1366, 2048, 1479, 1366, 1366, 1366, 1366, 569,  569,  569,  569,
        1479, 1479, 1593, 1593, 1593, 1593, 1593, 1196, 1593, 1479, 1479, 1479, 1479, 1366, 1366, 1251,
        1139, 1139, 1139, 1139, 1139, 1139, 1821, 1024, 1139, 1139, 1139, 1139, 569,  569,  569,  569,
        1139, 1139, 1139, 1139, 1139, 1139, 1139, 1124, 1251, 1139, 1139, 1139, 1139, 1024, 1139, 1024,
    },
    .past = &font_advances.liberation_sans,
    .instead = &font_advances.dejavu_sans,
    .kerning = &font_kerning.liberation_sans,
});

pub const liberation_sans_bold: Face = .of(.{
    .is_bold = true,
    .ink = &font_ink.liberation_sans_bold,
    .ascent = 1854,
    .descent = 434,
    .line_gap = 67,
    .x_height = 1082,
    .cap_height = 1409,
    .average = 1248,
    .widest = 3658,
    .advances = .{
        569,  682,  971,  1139, 1139, 1821, 1479, 487,  682,  682,  797,  1196, 569,  682,  569,  569,
        1139, 1139, 1139, 1139, 1139, 1139, 1139, 1139, 1139, 1139, 682,  682,  1196, 1196, 1196, 1251,
        1997, 1479, 1479, 1479, 1479, 1366, 1251, 1593, 1479, 569,  1139, 1479, 1251, 1706, 1479, 1593,
        1366, 1593, 1479, 1366, 1251, 1479, 1366, 1933, 1366, 1366, 1251, 682,  569,  682,  1196, 1139,
        682,  1139, 1251, 1139, 1251, 1139, 682,  1251, 1251, 569,  569,  1139, 569,  1821, 1251, 1251,
        1251, 1251, 797,  1139, 682,  1251, 1139, 1593, 1139, 1139, 1024, 797,  573,  797,  1196, 0,
        0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,
        0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,
        569,  682,  1139, 1139, 1139, 1139, 573,  1139, 682,  1509, 758,  1139, 1196, 0,    1509, 1131,
        819,  1124, 682,  682,  682,  1180, 1139, 682,  682,  682,  748,  1139, 1708, 1708, 1708, 1251,
        1479, 1479, 1479, 1479, 1479, 1479, 2048, 1479, 1366, 1366, 1366, 1366, 569,  569,  569,  569,
        1479, 1479, 1593, 1593, 1593, 1593, 1593, 1196, 1593, 1479, 1479, 1479, 1479, 1366, 1366, 1251,
        1139, 1139, 1139, 1139, 1139, 1139, 1821, 1139, 1139, 1139, 1139, 1139, 569,  569,  569,  569,
        1251, 1251, 1251, 1251, 1251, 1251, 1251, 1124, 1251, 1251, 1251, 1251, 1251, 1139, 1251, 1139,
    },
    .past = &font_advances.liberation_sans_bold,
    .instead = &font_advances.dejavu_sans_bold,
    .kerning = &font_kerning.liberation_sans_bold,
});

pub const liberation_sans_italic: Face = .of(.{
    .ink = &font_ink.liberation_sans_italic,
    .ascent = 1854,
    .descent = 434,
    .line_gap = 67,
    .x_height = 1082,
    .cap_height = 1409,
    .average = 1185,
    .widest = 4147,
    .advances = .{
        569,  569,  727,  1139, 1139, 1821, 1366, 391,  682,  682,  797,  1196, 569,  682,  569,  569,
        1139, 1139, 1139, 1139, 1139, 1139, 1139, 1139, 1139, 1139, 569,  569,  1196, 1196, 1196, 1139,
        2079, 1366, 1366, 1479, 1479, 1366, 1251, 1593, 1479, 569,  1024, 1366, 1139, 1706, 1479, 1593,
        1366, 1593, 1479, 1366, 1251, 1479, 1366, 1933, 1366, 1366, 1251, 569,  569,  569,  961,  1139,
        682,  1139, 1139, 1024, 1139, 1139, 569,  1139, 1139, 455,  455,  1024, 455,  1706, 1139, 1139,
        1139, 1139, 682,  1024, 569,  1139, 1024, 1479, 1024, 1024, 1024, 684,  532,  684,  1196, 0,
        0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,
        0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,
        569,  682,  1139, 1139, 1139, 1139, 532,  1139, 682,  1509, 758,  1139, 1196, 0,    1509, 1131,
        819,  1124, 682,  682,  682,  1180, 1100, 682,  682,  682,  748,  1139, 1708, 1708, 1708, 1251,
        1366, 1366, 1366, 1366, 1366, 1366, 2048, 1479, 1366, 1366, 1366, 1366, 569,  569,  569,  569,
        1479, 1479, 1593, 1593, 1593, 1593, 1593, 1196, 1593, 1479, 1479, 1479, 1479, 1366, 1366, 1251,
        1139, 1139, 1139, 1139, 1139, 1139, 1821, 1024, 1139, 1139, 1139, 1139, 569,  569,  569,  569,
        1139, 1139, 1139, 1139, 1139, 1139, 1139, 1124, 1251, 1139, 1139, 1139, 1139, 1024, 1139, 1024,
    },
    .past = &font_advances.liberation_sans_italic,
    .instead = &font_advances.dejavu_sans,
    .kerning = &font_kerning.liberation_sans_italic,
});

pub const liberation_sans_bold_italic: Face = .of(.{
    .is_bold = true,
    .ink = &font_ink.liberation_sans_bold_italic,
    .ascent = 1854,
    .descent = 434,
    .line_gap = 67,
    .x_height = 1082,
    .cap_height = 1409,
    .average = 1249,
    .widest = 3757,
    .advances = .{
        569,  682,  971,  1139, 1139, 1821, 1479, 487,  682,  682,  797,  1196, 569,  682,  569,  569,
        1139, 1139, 1139, 1139, 1139, 1139, 1139, 1139, 1139, 1139, 682,  682,  1196, 1196, 1196, 1251,
        1997, 1479, 1479, 1479, 1479, 1366, 1251, 1593, 1479, 569,  1139, 1479, 1251, 1706, 1479, 1593,
        1366, 1593, 1479, 1366, 1251, 1479, 1366, 1933, 1366, 1366, 1251, 682,  569,  682,  1196, 1139,
        682,  1139, 1251, 1139, 1251, 1139, 682,  1251, 1251, 569,  569,  1139, 569,  1821, 1251, 1251,
        1251, 1251, 797,  1139, 682,  1251, 1139, 1593, 1139, 1139, 1024, 797,  573,  797,  1196, 0,
        0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,
        0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,
        569,  682,  1139, 1139, 1139, 1139, 573,  1139, 682,  1509, 758,  1139, 1196, 0,    1509, 1131,
        819,  1124, 682,  682,  682,  1180, 1139, 682,  682,  682,  748,  1139, 1708, 1708, 1708, 1251,
        1479, 1479, 1479, 1479, 1479, 1479, 2048, 1479, 1366, 1366, 1366, 1366, 569,  569,  569,  569,
        1479, 1479, 1593, 1593, 1593, 1593, 1593, 1196, 1593, 1479, 1479, 1479, 1479, 1366, 1366, 1251,
        1139, 1139, 1139, 1139, 1139, 1139, 1821, 1139, 1139, 1139, 1139, 1139, 569,  569,  569,  569,
        1251, 1251, 1251, 1251, 1251, 1251, 1251, 1124, 1251, 1251, 1251, 1251, 1251, 1139, 1251, 1139,
    },
    .past = &font_advances.liberation_sans_bold_italic,
    .instead = &font_advances.dejavu_sans_bold,
    .kerning = &font_kerning.liberation_sans_bold_italic,
});

pub const liberation_mono: Face = .of(.{
    .is_fixed = true,
    .ink = &font_ink.liberation_mono,
    .ascent = 1705,
    .descent = 615,
    .line_gap = 0,
    .x_height = 1082,
    .cap_height = 1349,
    .average = 1229,
    .widest = 2508,
    .advances = .{
        1229, 1229, 1229, 1229, 1229, 1229, 1229, 1229, 1229, 1229, 1229, 1229, 1229, 1229, 1229, 1229,
        1229, 1229, 1229, 1229, 1229, 1229, 1229, 1229, 1229, 1229, 1229, 1229, 1229, 1229, 1229, 1229,
        1229, 1229, 1229, 1229, 1229, 1229, 1229, 1229, 1229, 1229, 1229, 1229, 1229, 1229, 1229, 1229,
        1229, 1229, 1229, 1229, 1229, 1229, 1229, 1229, 1229, 1229, 1229, 1229, 1229, 1229, 1229, 1229,
        1229, 1229, 1229, 1229, 1229, 1229, 1229, 1229, 1229, 1229, 1229, 1229, 1229, 1229, 1229, 1229,
        1229, 1229, 1229, 1229, 1229, 1229, 1229, 1229, 1229, 1229, 1229, 1229, 1229, 1229, 1229, 0,
        0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,
        0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,
        1229, 1229, 1229, 1229, 1229, 1229, 1229, 1229, 1229, 1229, 1229, 1229, 1229, 0,    1229, 1229,
        1229, 1229, 1229, 1229, 1229, 1229, 1229, 1229, 1229, 1229, 1229, 1229, 1229, 1229, 1229, 1229,
        1229, 1229, 1229, 1229, 1229, 1229, 1229, 1229, 1229, 1229, 1229, 1229, 1229, 1229, 1229, 1229,
        1229, 1229, 1229, 1229, 1229, 1229, 1229, 1229, 1229, 1229, 1229, 1229, 1229, 1229, 1229, 1229,
        1229, 1229, 1229, 1229, 1229, 1229, 1229, 1229, 1229, 1229, 1229, 1229, 1229, 1229, 1229, 1229,
        1229, 1229, 1229, 1229, 1229, 1229, 1229, 1229, 1229, 1229, 1229, 1229, 1229, 1229, 1229, 1229,
    },
    .past = &font_advances.liberation_mono,
    .instead = &font_advances.dejavu_sans,
});

pub const dejavu_serif: Face = .of(.{
    .has_serifs = true,
    .ink = &font_ink.dejavu_serif,
    .ascent = 1901,
    .descent = 483,
    .line_gap = 0,
    .x_height = 1063,
    .cap_height = 1493,
    .average = 1050,
    .widest = 5888,
    .advances = .{
        651,  823,  942,  1716, 1303, 1946, 1823, 563,  799,  799,  1024, 1716, 651,  692,  651,  690,
        1303, 1303, 1303, 1303, 1303, 1303, 1303, 1303, 1303, 1303, 690,  690,  1716, 1716, 1716, 1098,
        2048, 1479, 1505, 1567, 1642, 1495, 1421, 1636, 1786, 809,  821,  1530, 1360, 2097, 1792, 1679,
        1378, 1679, 1542, 1403, 1366, 1726, 1479, 2105, 1458, 1352, 1423, 799,  690,  799,  1716, 1024,
        1024, 1221, 1311, 1147, 1311, 1212, 758,  1311, 1319, 655,  635,  1241, 655,  1942, 1319, 1233,
        1311, 1311, 979,  1051, 823,  1319, 1157, 1753, 1155, 1157, 1079, 1303, 690,  1303, 1716, 0,
        0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,
        0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,
        651,  823,  1303, 1303, 1303, 1303, 690,  1024, 1024, 2048, 973,  1253, 1716, 0,    2048, 1024,
        1024, 1716, 821,  821,  1024, 1331, 1303, 651,  1024, 821,  963,  1253, 1985, 1985, 1985, 1098,
        1479, 1479, 1479, 1479, 1479, 1479, 2050, 1567, 1495, 1495, 1495, 1495, 809,  809,  809,  809,
        1653, 1792, 1679, 1679, 1679, 1679, 1679, 1716, 1679, 1726, 1726, 1726, 1726, 1352, 1384, 1368,
        1221, 1221, 1221, 1221, 1221, 1221, 1925, 1147, 1212, 1212, 1212, 1212, 655,  655,  655,  655,
        1233, 1319, 1233, 1233, 1233, 1233, 1233, 1716, 1233, 1319, 1319, 1319, 1319, 1157, 1311, 1157,
    },
    .past = &font_advances.dejavu_serif,
    .instead = &font_advances.dejavu_sans,
    .kerning = &font_kerning.dejavu_serif,
});

pub const dejavu_serif_bold: Face = .of(.{
    .has_serifs = true,
    .is_bold = true,
    .ink = &font_ink.dejavu_serif_bold,
    .ascent = 1923,
    .descent = 483,
    .line_gap = 0,
    .x_height = 1063,
    .cap_height = 1493,
    .average = 1159,
    .widest = 5509,
    .advances = .{
        713,  899,  1067, 1716, 1425, 1946, 1849, 627,  969,  969,  1071, 1716, 713,  850,  713,  748,
        1425, 1425, 1425, 1425, 1425, 1425, 1425, 1425, 1425, 1425, 756,  756,  1716, 1716, 1716, 1200,
        2048, 1589, 1731, 1630, 1776, 1561, 1454, 1749, 1935, 958,  969,  1780, 1440, 2267, 1872, 1784,
        1540, 1784, 1702, 1479, 1524, 1786, 1589, 2300, 1589, 1462, 1495, 969,  748,  969,  1716, 1024,
        1024, 1327, 1432, 1247, 1432, 1303, 881,  1432, 1489, 778,  741,  1419, 778,  2167, 1489, 1366,
        1432, 1432, 1079, 1153, 946,  1489, 1190, 1763, 1221, 1190, 1163, 1317, 745,  1317, 1716, 0,
        0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,
        0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,
        713,  899,  1425, 1425, 1303, 1425, 745,  1071, 1024, 2048, 997,  1280, 1716, 0,    2048, 1024,
        1024, 1716, 897,  897,  1024, 1499, 1303, 713,  1024, 897,  1024, 1280, 2136, 2136, 2136, 1200,
        1589, 1589, 1589, 1589, 1589, 1589, 2118, 1630, 1561, 1561, 1561, 1561, 958,  958,  958,  958,
        1790, 1872, 1784, 1784, 1784, 1784, 1784, 1716, 1784, 1786, 1786, 1786, 1786, 1462, 1550, 1556,
        1327, 1327, 1327, 1327, 1327, 1327, 1997, 1247, 1303, 1303, 1303, 1303, 778,  778,  778,  778,
        1366, 1489, 1366, 1366, 1366, 1366, 1366, 1716, 1366, 1489, 1489, 1489, 1489, 1190, 1432, 1190,
    },
    .past = &font_advances.dejavu_serif_bold,
    .instead = &font_advances.dejavu_sans_bold,
    .kerning = &font_kerning.dejavu_serif_bold,
});

pub const dejavu_sans: Face = .of(.{
    .ink = &font_ink.dejavu_sans,
    .ascent = 1901,
    .descent = 483,
    .line_gap = 0,
    .x_height = 1120,
    .cap_height = 1493,
    .average = 1038,
    .widest = 5763,
    .advances = .{
        651,  821,  942,  1716, 1303, 1946, 1597, 563,  799,  799,  1024, 1716, 651,  739,  651,  690,
        1303, 1303, 1303, 1303, 1303, 1303, 1303, 1303, 1303, 1303, 690,  690,  1716, 1716, 1716, 1087,
        2048, 1401, 1405, 1430, 1577, 1294, 1178, 1587, 1540, 604,  604,  1343, 1141, 1767, 1532, 1612,
        1235, 1612, 1423, 1300, 1251, 1499, 1401, 2025, 1403, 1251, 1403, 799,  690,  799,  1716, 1024,
        1024, 1255, 1300, 1126, 1300, 1260, 721,  1300, 1298, 569,  569,  1186, 569,  1995, 1298, 1253,
        1300, 1300, 842,  1067, 803,  1298, 1212, 1675, 1212, 1212, 1075, 1303, 690,  1303, 1716, 0,
        0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,
        0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,
        651,  821,  1303, 1303, 1303, 1303, 690,  1024, 1024, 2048, 965,  1253, 1716, 0,    2048, 1024,
        1024, 1716, 821,  821,  1024, 1303, 1303, 651,  1024, 821,  965,  1253, 1985, 1985, 1985, 1087,
        1401, 1401, 1401, 1401, 1401, 1401, 1995, 1430, 1294, 1294, 1294, 1294, 604,  604,  604,  604,
        1587, 1532, 1612, 1612, 1612, 1612, 1612, 1716, 1612, 1499, 1499, 1499, 1499, 1251, 1239, 1290,
        1255, 1255, 1255, 1255, 1255, 1255, 2011, 1126, 1260, 1260, 1260, 1260, 569,  569,  569,  569,
        1253, 1298, 1253, 1253, 1253, 1253, 1253, 1716, 1253, 1298, 1298, 1298, 1298, 1212, 1300, 1212,
    },
    .past = &font_advances.dejavu_sans,
    .instead = &font_advances.dejavu_sans,
    .kerning = &font_kerning.dejavu_sans,
});

pub const dejavu_sans_bold: Face = .of(.{
    .is_bold = true,
    .ink = &font_ink.dejavu_sans_bold,
    .ascent = 1901,
    .descent = 483,
    .line_gap = 0,
    .x_height = 1120,
    .cap_height = 1493,
    .average = 1173,
    .widest = 6235,
    .advances = .{
        713,  934,  1067, 1716, 1425, 2052, 1786, 627,  936,  936,  1071, 1716, 778,  850,  778,  748,
        1425, 1425, 1425, 1425, 1425, 1425, 1425, 1425, 1425, 1425, 819,  819,  1716, 1716, 1716, 1188,
        2048, 1585, 1561, 1503, 1700, 1399, 1399, 1681, 1714, 762,  762,  1587, 1305, 2038, 1714, 1741,
        1501, 1741, 1577, 1475, 1397, 1663, 1585, 2259, 1579, 1483, 1485, 936,  748,  936,  1716, 1024,
        1024, 1382, 1466, 1214, 1466, 1389, 891,  1466, 1458, 702,  702,  1362, 702,  2134, 1458, 1407,
        1466, 1466, 1010, 1219, 979,  1458, 1335, 1892, 1321, 1335, 1192, 1458, 748,  1458, 1716, 0,
        0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,
        0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,
        713,  934,  1425, 1425, 1303, 1425, 748,  1024, 1024, 2048, 1155, 1323, 1716, 0,    2048, 1024,
        1024, 1716, 897,  897,  1024, 1507, 1303, 778,  1024, 897,  1155, 1323, 2120, 2120, 2120, 1188,
        1585, 1585, 1585, 1585, 1585, 1585, 2222, 1503, 1399, 1399, 1399, 1399, 762,  762,  762,  762,
        1716, 1714, 1741, 1741, 1741, 1741, 1741, 1716, 1741, 1663, 1663, 1663, 1663, 1483, 1511, 1473,
        1382, 1382, 1382, 1382, 1382, 1382, 2146, 1214, 1389, 1389, 1389, 1389, 702,  702,  702,  702,
        1407, 1458, 1407, 1407, 1407, 1407, 1407, 1716, 1407, 1458, 1458, 1458, 1458, 1335, 1466, 1335,
    },
    .past = &font_advances.dejavu_sans_bold,
    .instead = &font_advances.dejavu_sans_bold,
    .kerning = &font_kerning.dejavu_sans_bold,
});

pub const dejavu_sans_mono: Face = .of(.{
    .is_fixed = true,
    .ink = &font_ink.dejavu_sans_mono,
    .ascent = 1901,
    .descent = 483,
    .line_gap = 0,
    .x_height = 1120,
    .cap_height = 1493,
    .average = 1233,
    .widest = 2614,
    .advances = .{
        1233, 1233, 1233, 1233, 1233, 1233, 1233, 1233, 1233, 1233, 1233, 1233, 1233, 1233, 1233, 1233,
        1233, 1233, 1233, 1233, 1233, 1233, 1233, 1233, 1233, 1233, 1233, 1233, 1233, 1233, 1233, 1233,
        1233, 1233, 1233, 1233, 1233, 1233, 1233, 1233, 1233, 1233, 1233, 1233, 1233, 1233, 1233, 1233,
        1233, 1233, 1233, 1233, 1233, 1233, 1233, 1233, 1233, 1233, 1233, 1233, 1233, 1233, 1233, 1233,
        1233, 1233, 1233, 1233, 1233, 1233, 1233, 1233, 1233, 1233, 1233, 1233, 1233, 1233, 1233, 1233,
        1233, 1233, 1233, 1233, 1233, 1233, 1233, 1233, 1233, 1233, 1233, 1233, 1233, 1233, 1233, 0,
        0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,
        0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,
        1233, 1233, 1233, 1233, 1233, 1233, 1233, 1233, 1233, 1233, 1233, 1233, 1233, 0,    1233, 1233,
        1233, 1233, 1233, 1233, 1233, 1233, 1233, 1233, 1233, 1233, 1233, 1233, 1233, 1233, 1233, 1233,
        1233, 1233, 1233, 1233, 1233, 1233, 1233, 1233, 1233, 1233, 1233, 1233, 1233, 1233, 1233, 1233,
        1233, 1233, 1233, 1233, 1233, 1233, 1233, 1233, 1233, 1233, 1233, 1233, 1233, 1233, 1233, 1233,
        1233, 1233, 1233, 1233, 1233, 1233, 1233, 1233, 1233, 1233, 1233, 1233, 1233, 1233, 1233, 1233,
        1233, 1233, 1233, 1233, 1233, 1233, 1233, 1233, 1233, 1233, 1233, 1233, 1233, 1233, 1233, 1233,
    },
    .past = &font_advances.dejavu_sans_mono,
    .instead = &font_advances.dejavu_sans,
});

const testing = std.testing;

test "a 16px paragraph of the default face is 18px of line, 14 + 3 + 1, and its letters are as high as the font says" {
    const font: Font = .{ .face = &liberation_serif, .size = 16 };
    try testing.expectEqual(1825.0 / 128.0, font.ascent());
    try testing.expectEqual(443.0 / 128.0, font.descent());
    try testing.expectEqual(18, font.normalLineHeight());
    try testing.expectEqual([2]f64{ 14, 3 }, [2]f64{ font.wholeAscent(), font.wholeDescent() });
    // A font of 1,000 units an em has tenths, of which no sum is exact: those here are.
    for ([_]f64{ 13, 13.3333, 16, 17, 21.7 }) |size| {
        const tenths: Font = .{ .face = &ahem, .size = size };
        const leading = 40 - tenths.ascent() - tenths.descent();
        try testing.expectApproxEqAbs(0.8 * size, tenths.ascent(), 1.0 / 8192.0);
        try testing.expectEqual(40, (tenths.ascent() + leading / 2) + (tenths.descent() + leading / 2));
    }
}

test "Ahem is exact: every glyph 1 em, ascent 0.8 em, descent 0.2 em" {
    const font: Font = .{ .face = &ahem, .size = 20 };
    try testing.expectEqual(@as(f64, 100), font.width("XpX x"));
    try testing.expectEqual(@as(f64, 16), font.ascent());
    try testing.expectEqual(@as(f64, 4), font.descent());
    try testing.expectEqual(@as(f64, 20), font.normalLineHeight());
}

test "a run's width sums its advances, then letter- and word-spacing" {
    const font: Font = .{ .face = &liberation_sans, .size = 2048 };
    // Arial's 'a' is 1139 units, space 569.
    try testing.expectEqual(@as(f64, 1139 + 569 + 1139), font.width("a a"));
    const spaced: Font = .{ .face = &liberation_sans, .size = 2048, .letter_spacing = 1, .word_spacing = 10 };
    try testing.expectEqual(@as(f64, 1139 + 569 + 1139 + 3 + 10), spaced.width("a a"));
    // A vowel that has room of its own, in Thai and in Khmer, is a part of its letter: one spacing behind the two.
    for ([_][]const u8{ "\u{E19}\u{E33}", "\u{179F}\u{17B6}" }) |syllable| try testing.expectEqual(font.width(syllable) + 1, spaced.width(syllable));
    // CJK is 1 em; a combining mark advances nothing.
    try testing.expectEqual(@as(f64, 2048), font.width("\u{4E2D}"));
    try testing.expectEqual(@as(f64, 1139), font.width("a\u{0301}"));
}

test "a character past U+00FF is as wide as its own glyph, or as DejaVu Sans's where the face has none" {
    // Chrome 160 on Linux, which lands on the same faces: measureText() at 2048 px.
    const faces = [_]*const Face{ &liberation_serif, &liberation_serif_bold, &liberation_sans, &liberation_sans_bold, &dejavu_serif, &dejavu_sans, &dejavu_sans_bold, &liberation_mono, &dejavu_sans_mono };
    const rows = [_]struct { u21, [faces.len]u16 }{
        .{ 0x2010, .{ 682, 682, 682, 682, 692, 739, 850, 1229, 1233 } }, // hyphen
        .{ 0x2011, .{ 682, 682, 682, 682, 692, 739, 850, 1229, 1233 } }, // the one that no line ends at
        .{ 0x2013, .{ 1024, 1024, 1139, 1139, 1024, 1024, 1024, 1229, 1233 } }, // en dash
        .{ 0x2014, .{ 2048, 2048, 2048, 2048, 2048, 2048, 2048, 1229, 1233 } }, // em dash
        .{ 0x2019, .{ 682, 682, 455, 569, 651, 651, 778, 1229, 1233 } }, // apostrophe
        .{ 0x201C, .{ 909, 1024, 682, 1024, 1047, 1061, 1346, 1229, 1233 } }, // opening quotation mark
        .{ 0x2022, .{ 717, 717, 717, 717, 1208, 1208, 1309, 1229, 1233 } }, // bullet
        .{ 0x2026, .{ 2048, 2048, 2048, 2048, 2048, 2048, 2048, 1229, 1233 } }, // ellipsis
        .{ 0x2009, .{ 410, 410, 410, 410, 409, 409, 409, 410, 1233 } }, // thin space
        .{ 0x202F, .{ 410, 410, 410, 410, 409, 409, 409, 615, 1233 } }, // narrow no-break space
        .{ 0x20AC, .{ 1024, 1024, 1139, 1139, 1303, 1303, 1425, 1229, 1233 } }, // euro
        .{ 0x2122, .{ 2007, 2048, 2048, 2048, 2048, 2048, 2048, 1229, 1233 } }, // trade mark
        .{ 0x2192, .{ 2048, 2048, 2048, 2048, 1716, 1716, 1716, 1229, 1233 } }, // arrow
        .{ 0x2212, .{ 1155, 1167, 1196, 1196, 1716, 1716, 1716, 1229, 1233 } }, // minus
        .{ 0x2605, .{ 1836, 1836, 1836, 1836, 1836, 1836, 1836, 1836, 1233 } }, // star
        .{ 0x0159, .{ 682, 909, 682, 797, 979, 842, 1010, 1229, 1233 } }, // r with a caron
        .{ 0x03AF, .{ 551, 635, 455, 569, 803, 693, 798, 1229, 1233 } }, // iota with a tonos
        .{ 0x044E, .{ 1530, 1565, 1536, 1749, 1783, 1724, 1991, 1229, 1233 } }, // yu
        .{ 0x1EC3, .{ 909, 909, 1139, 1139, 1260, 1260, 1389, 1229, 1233 } }, // e with a circumflex and a hook
        // What nobody sees: a soft hyphen where no line ends, joiners, the marks of a direction, points and accents over the letter before.
        .{ 0x00AD, @splat(0) },
        .{ 0x200B, @splat(0) },
        .{ 0x200D, @splat(0) },
        .{ 0x200E, @splat(0) },
        .{ 0x202A, @splat(0) },
        .{ 0x2060, @splat(0) },
        .{ 0x2069, @splat(0) },
        .{ 0xFEFF, @splat(0) },
        .{ 0x0301, @splat(0) },
        .{ 0x0483, @splat(0) },
        .{ 0x05B0, @splat(0) },
        .{ 0x064B, @splat(0) },
        .{ 0x20D0, @splat(0) },
    };
    for (rows) |row| for (faces, row[1]) |face, want| {
        const font: Font = .{ .face = face, .size = 2048 };
        testing.expectEqual(@as(f64, @floatFromInt(want)), font.advance(row[0])) catch |failed| {
            std.debug.print("U+{X:0>4}\n", .{row[0]});
            return failed;
        };
    };
}

test "two letters beside one another stand as their face has them" {
    // Chrome 160 on Linux: the width of an element with the text at 2048 px, to a unit.
    const rows = [_]struct { []const u8, [4]f64 }{
        .{ "AV", .{ 2694, 2580, 2671, 2458 } },
        .{ "To", .{ 2132, 2163, 2156, 2458 } },
        .{ "A V", .{ 3320, 3188, 3453, 3687 } },
        .{ "a A", .{ 2787, 2961, 3307, 3687 } },
        .{ "a b", .{ 2445, 2847, 3206, 3687 } },
        .{ "1 1", .{ 2560, 2847, 3257, 3687 } },
        .{ "r.", .{ 1081, 1138, 1305, 2458 } },
        .{ "\u{2019}s", .{ 1366, 1442, 1718, 2458 } },
        .{ "Yé", .{ 2388, 2505, 2239, 2458 } },
        .{ "Ты", .{ 2525, 2633, 2868, 2458 } },
        .{ "ΑΥ", .{ 2647, 2580, 2652, 2458 } },
        // What nobody sees does not come between two letters.
        .{ "T\u{AD}o", .{ 2132, 2163, 2156, 2458 } },
        // (As with a space: Chrome has 3470 and 3301 in the first two faces, `Kerning.asSpace`.)
        .{ "A\u{A0}V", .{ 3320, 3188, 3453, 3687 } },
    };
    for (rows) |row| for ([_]*const Face{ &liberation_serif, &liberation_sans, &dejavu_sans, &liberation_mono }, row[1]) |face, want| {
        const font: Font = .{ .face = face, .size = 2048 };
        testing.expectEqual(want, font.width(row[0])) catch |failed| {
            std.debug.print("{s}\n", .{row[0]});
            return failed;
        };
    };
}

test "a text that leans is as wide as in the face that leans" {
    // `measureText()` in Chrome 160 on Linux at 100 px: `italic` and `italic bold`, in `serif` and in `sans-serif`. (With the upright faces' numbers the first is 1409.)
    const cases = [_]struct { []const u8, [4]f64 }{
        .{ "The quick brown fox — “Yes”, 42!", .{ 1378.809, 1430.615, 1478.418, 1602.148 } },
        .{ "AVATAR Tolkien fjord", .{ 869.043, 926.172, 937.500, 1011.035 } },
        .{ "Съешь же ещё этих", .{ 868.701, 901.709, 967.725, 1024.951 } },
        .{ "Γρήγορη αλεπού", .{ 647.705, 682.666, 742.383, 805.615 } },
        .{ "Ǽž ẞ", .{ 221.240, 232.520, 245.068, 249.316 } },
    };
    for (cases) |case| for (case[1], 0..) |want, i| {
        const style: platform.LayoutStyle = .{ .font_size = 100, .font_generic = if (i < 2) .serif else .sans_serif, .font_italic = true, .font_weight = if (i % 2 == 0) 400 else 700 };
        testing.expectApproxEqAbs(want, Font.of(&style).width(case[0]), 0.001) catch |err| {
            std.debug.print("{s}, {d}\n", .{ case[0], i });
            return err;
        };
    };
}

test "what stands between two letters is what their face's table has, and nothing where it has no such pair" {
    for ([_]*const Face{ &ahem, &liberation_serif, &liberation_serif_bold, &liberation_sans, &liberation_sans_bold, &liberation_mono, &dejavu_serif, &dejavu_serif_bold, &dejavu_sans, &dejavu_sans_bold }) |face| {
        const kerning = face.kerning;
        var in_ascii: usize = 0;
        for (kerning.firsts, kerning.rows) |first, row| {
            const from = kerning.starts[row];
            const to = kerning.starts[row + 1];
            for (kerning.seconds[from..to], kerning.units[from..to]) |second, units| {
                try testing.expectEqual(units, kerning.between(first, second));
                in_ascii += @intFromBool(first < 0x80 and second < 0x80);
            }
        }
        const font: Font = .{ .face = face, .size = units_per_em, .letter_spacing = 3 };
        for (0x20..0x7F) |first| for (0x20..0x7F) |second| {
            const pair = [_]u8{ @intCast(first), @intCast(second) };
            const between = font.between(pair[0], pair[1]);
            in_ascii -= @intFromBool(between != 0);
            // A letter or a digit behind another is read in `Reading.addWord`, any other alone.
            try testing.expectEqual(font.advance(pair[0]) + between + font.advance(pair[1]) + 2 * 3, font.width(&pair));
        };
        try testing.expectEqual(@as(usize, 0), in_ascii);
    }
}

test "the options of a drop-down select are measured word by word" {
    const font: Font = .{ .face = &liberation_sans, .size = 2048 };
    // Chrome 160 on Linux: a select with the option is as wide as this and its own 22 px.
    try testing.expectEqual(@as(f64, 5 * (1366 + 1366) + 9 * 569), font.widthInWords("A V A V A V A V A V"));
    try testing.expectEqual(@as(f64, 5 * (1366 + 1366) - 9 * 152), font.widthInWords("AVAVAVAVAV"));
}

test "the metrics of a family's face are its font's, and there are none of a family that no table knows" {
    // Chrome 160 on Linux: 1ex, 1cap and 1ch at 2048 px.
    for ([_]struct { []const u8, platform.LayoutGenericFamily, bool, [3]f32 }{
        .{ "Times New Roman", .none, false, .{ 940, 1341, 1024 } },
        .{ "arial", .none, false, .{ 1082, 1409, 1139 } },
        .{ "Arial", .none, true, .{ 1082, 1409, 1139 } },
        .{ "Courier New", .none, false, .{ 1082, 1349, 1229 } },
        .{ "DejaVu Serif", .none, true, .{ 1063, 1493, 1425 } },
        .{ "DejaVu Sans", .none, false, .{ 1120, 1493, 1303 } },
        .{ "", .monospace, false, .{ 1120, 1493, 1233 } },
        .{ "", .sans_serif, false, .{ 1082, 1409, 1139 } },
        .{ "", .none, false, .{ 940, 1341, 1024 } },
        .{ "Ahem", .none, false, .{ 1638.4, 1638.4, 2048 } },
    }) |case| {
        const metrics = metricsOf(case[0], case[1], case[2]) orelse return error.NoMetrics;
        try testing.expectEqual(case[3], [_]f32{ metrics.x_height.value, metrics.cap_height.value, metrics.zero_advance.value });
        try testing.expectEqual(@as(u16, 2048), metrics.units_per_em);
    }
    try testing.expectEqual(null, metricsOf("no such family", .serif, false));
}

test "the family list picks the first face a table knows, else the generic family" {
    try testing.expectEqual(&liberation_sans, faceFor("helvetica neue,helvetica,arial", .sans_serif, .{}));
    try testing.expectEqual(&liberation_sans, faceFor("segoe ui,roboto", .sans_serif, .{}));
    try testing.expectEqual(&dejavu_sans_mono, faceFor("", .monospace, .{}));
    try testing.expectEqual(&liberation_serif_bold, faceFor("", .none, .{ .bold = true }));
    try testing.expectEqual(&ahem, faceFor("ahem", .none, .{}));
}

test "a style whose families are settled has the face that its list means" {
    const lists = [_][]const u8{ "", "arial", "nobody", "nobody,arial", "helvetica neue,\"dejavu sans\",arial", "x", "x,verdana", "\x01", "\x05,courier", "ahem", "times,arial", ",,", "nobody, times new roman", "helvetica,arial", "lucida grande,nobody", "geneva", "geneva,tahoma,arial" };
    for (lists) |list| for (std.enums.values(platform.LayoutGenericFamily)) |generic| for ([_]f32{ 400, 500, 501, 600, 900 }) |weight| {
        var style: platform.LayoutStyle = .{ .font_generic = generic, .font_weight = weight };
        @memcpy(style.font_family[0..list.len], list);
        style.font_family_len = @intCast(list.len);
        const want = faceFor(list, generic, .{ .bold = weight > 500 });
        const widths = (Font{ .face = want, .size = style.font_size }).characterWidths(&style);
        settleFamilies(&style);
        try testing.expectEqual(want, Font.of(&style).face);
        // A text field is as wide as before: its list may begin with a font that says no average.
        try testing.expectEqual(widths, Font.of(&style).characterWidths(&style));
        try testing.expect(style.font_family_len <= 2);
        // A copy of another weight has that family's.
        style.font_weight = 700;
        try testing.expectEqual(faceFor(list, generic, .{ .bold = true }), Font.of(&style).face);
    };
}

test "a letter and its mark, and the parts of a Korean syllable, are as wide as the one letter for them" {
    const style: platform.LayoutStyle = .{ .font_size = 20, .font_generic = .sans_serif };
    const font: Font = .of(&style);
    for ([_][2][]const u8{
        .{ "e\u{301}a", "\u{E9}a" },
        .{ "\u{304B}\u{3099}", "\u{304C}" },
        .{ "\u{1112}\u{1161}\u{11AB}\u{1100}\u{1173}\u{11AF}", "\u{D55C}\u{AE00}" },
        .{ "\u{399}\u{308}\u{301}", "\u{3AA}\u{301}" },
    }) |pair| try std.testing.expectEqual(font.width(pair[1]), font.width(pair[0]));
}
