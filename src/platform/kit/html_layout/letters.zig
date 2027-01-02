//! The letters of a line of text, one after the other, with the edges between
//! them: where a caret stands, and which letter a point is nearest to. What a
//! layout adds up word by word (inline.zig `Collector.text`) is gone over letter
//! by letter here, for who asks (control_text.zig, page_text.zig).

const std = @import("std");
const platform = @import("platform");
const joining = @import("glyphs").joining;
const justified = @import("justified.zig");
const segment_breaks = @import("segment_breaks.zig");
const syllabic = @import("syllabic.zig");
const fractions = @import("fractions.zig");
const text_metrics = @import("text_metrics.zig");
const trims = @import("trims.zig");

const LayoutStyle = platform.LayoutStyle;
const Text = text_metrics.Text;

/// From `at` to `end` in `text`, its own offsets, each letter as wide as what is shown for it.
pub const Letters = struct {
    font: text_metrics.Font,
    collapses: bool,
    text: Text,
    at: usize,
    end: usize,
    /// Where the next one begins.
    x: f64,
    /// Where the line has no more room: the spaces that hang there have none
    /// (inline.zig `hang`).
    most: f64 = std.math.inf(f64),
    /// How wide the hyphen is that the line ends with, behind its last letter: a
    /// soft one, which is of the letter before it and has no width itself.
    hyphen: f64 = 0,
    /// How much more room is behind each space than in the font, and where else there is a place for that (justified.zig), on a line that is justified (inline.zig `Line.spread`); and whether the last
    /// letter has it (box_tree.TextRun).
    spread: f64 = 0,
    spreads_last: bool = false,
    justifies: justified.How = .auto,
    /// How wide a tab is: as in `measure`, where nothing says it.
    tab: union(enum) {
        spaces,
        /// It is the one letter of what is asked, and so wide.
        wide: f64,
        /// To the next stop of a block whose lines begin at `from`.
        stops: struct { from: f64, tabs: text_metrics.Tabs },
    } = .spaces,
    /// What stands before the next one is a space, or the start of a line: of several
    /// spaces that collapse, the first one stands there.
    after_space: bool = true,
    /// The end of a source line may be none (segment_breaks.zig); `ideographic`: the text is in Chinese or Japanese. `in_none`: what stands before the next one is such a line's end, or white space
    /// beside it, and takes no room.
    joins_lines: bool = false,
    ideographic: bool = false,
    in_none: bool = false,
    /// The letters of other elements right before the text and right behind it that those at its ends are joined to (paint.zig `lettersBeside`), and the one before the first of those, where that is a lam; 0 for none.
    beside: [3]u21 = .{ 0, 0, 0 },
    /// Where the letters of a line begin, if they are those: what is before that and behind `end` is on others.
    line: ?usize = null,
    /// What is known of the marks that its run on the line begins and ends with (trims.zig); the others go by their neighbours.
    halves: Halves = .{},
    /// The letters of a script of India that the last one was shaped with.
    syllables: syllabic.Known = .{},

    /// The run is from `first` to `last` in the text, whose language is `han` where that matters to its marks: whether the mark that opens there has lost its empty half, and the one that closes at its end.
    pub const Halves = struct { first: u32 = 0, last: u32 = 0, opens: bool = false, closes: bool = false, han: platform.LayoutHan = .unsaid };

    pub fn of(style: *const LayoutStyle, text: Text, from: usize, to: usize, x: f64) Letters {
        return .{ .font = .of(style), .collapses = collapsesSpaces(style), .joins_lines = style.white_space_collapse == .collapse, .text = text, .at = from, .end = to, .x = x, .justifies = style.text_justify };
    }

    /// `is_none`: white space that is none and has none before it, the end of a source line.
    /// `is_halved`: it is a mark without its empty half, and its glyph is so much wider and begins before it, where that half was the first one (text_metrics.zig `Font.halfIn`).
    pub const Letter = struct { from: usize, left: f64, right: f64, is_none: bool = false, is_halved: bool = false };

    pub fn next(self: *Letters) ?Letter {
        if (self.at >= self.end) return null;
        if (self.at >= self.end) return null;
        const from = self.at;
        const len = text_metrics.letterLength(self.text.own[from..self.end]);
        self.at += len;
        const before = self.x;
        if (!isSpace(self.text.own[from])) self.in_none = false else if (self.collapses and !self.after_space) self.in_none = self.isNone(from);
        self.x = @min(@max(self.most, before), before + (self.partOfOne(from) orelse self.widthOf(from, len)));
        // (What shows nothing stands nowhere: the space before it is before the next one. But one with something behind it that has no width and is of the same letter - a zero
        // width space, a word joiner - is behind a space no more: `text_metrics.letterLength`.)
        if (isSpace(self.text.own[from])) self.after_space = len == 1 or self.text.shownFor(from + 1, len - 1).len == 0 else if (self.text.shownFor(from, len).len != 0) self.after_space = false;
        return .{ .from = from, .left = before, .right = self.x, .is_none = self.in_none, .is_halved = self.font.trim != .space_all and self.lostAt(from, len) != 0 };
    }

    /// Whether the white space that begins at `at`, behind a letter of this text, has the end of a source line in it that is none, as the layout has it (inline.zig `isNoSpace`). (What begins or ends
    /// the text is on no line then.)
    fn isNone(self: *const Letters, at: usize) bool {
        const own = self.text.own;
        if (!self.joins_lines or at == 0) return false;
        // (A letter that is not shown may stand between the space and the line's end.)
        const behind = self.text.shownFor(at, own.len - at);
        if (behind.len == 0 or behind[0] != '\n' and behind[0] != '\r' and (behind.len == 1 or behind[1] > ' ')) return false;
        var ends_line = false;
        const next_one: segment_breaks.Next = .of(behind, &ends_line);
        if (!ends_line or next_one != .letter) return false;
        return switch (segment_breaks.between(segment_breaks.lastOf(self.text.shownFor(0, at)), next_one.letter)) {
            .space => false,
            .none => true,
            .by_language => self.ideographic,
        };
    }

    /// The width of the letter at `from` where its font shows the whole word as one glyph: the first one of it has that, and the others none. Null for any other.
    fn partOfOne(self: *const Letters, from: usize) ?f64 {
        const page = self.font.face.page orelse return null;
        const own = self.text.own;
        if (!page.has_words or isSpace(own[from])) return null;
        // (Each letter looks for the ends of its word, no farther than a word of the font can go.)
        const most = platform.FontLigatures.most_letters;
        var start = from;
        while (start != 0 and !isSpace(own[start - 1])) : (start -= 1) if (from - start == most) return null;
        var end = from;
        while (end < own.len and !isSpace(own[end])) : (end += 1) if (end - start == most) return null;
        const width = self.font.widthAsOne(self.text.shownFor(start, end - start)) orelse return null;
        return if (start == from) width else 0;
    }

    /// The width of the letter at `from`, with what its face has between it and the next one of the text (inline.zig `Collector.joins`).
    fn widthOf(self: *Letters, from: usize, len: usize) f64 {
        const own = self.text.own;
        var after = from + len;
        if (isSpace(own[from])) {
            if (self.collapses and (self.after_space or self.in_none)) return 0;
            if (own[from] == '\t' and !self.collapses) return switch (self.tab) {
                .spaces => 8 * self.font.width(" "),
                .wide => |wide| wide,
                .stops => |stops| stops.tabs.widthAt(self.x - stops.from),
            };
            if (self.collapses) while (after < own.len and isSpace(own[after])) : (after += 1) {};
            return self.font.width(" ") + self.font.besides(' ', self.letterAt(after)) + if (self.justifies == .none) 0 else self.spread;
        }
        // (Marks on it take no room.)
        const shown = self.text.shownFor(from, len);
        const last = text_metrics.lastLetter(shown);
        const next_letter = self.letterAt(after);
        const joined_width = if (own[from] >= 0xD8 and joining.isJoining(last)) self.widthOfJoined(from, len, next_letter) else null;
        var width = joined_width orelse (if (fractions.isIn(self.font.face, last)) self.widthInFraction(from, len, last, next_letter) else if (own[from] >= 0xE0) self.widthInWord(from, len, next_letter) else null) orelse self.font.width(shown) + self.font.besides(last, next_letter);
        if (joined_width == null and joining.isJoining(last)) {
            const face = self.font.face;
            const own_before = self.letterBefore(from);
            const before = own_before orelse self.beside[0];
            const is_joined = joining.joins(before, last);
            // Each is as wide as the shape that it has. But a lam and an alef are one letter, which the lam has less what the alef is by itself; and over the edge of an element or the end of a line
            // all of it (inline.zig `widerAt`).
            var units: i32 = 0;
            if (is_joined and before != joining.joiner and (face.areOne(false, before, last) or face.areOne(true, before, last))) {
                if (own_before == null or self.line == from) return 0;
            } else if (is_joined) units += face.widerBy(false, joining.joiner, last);
            const behind = if (after >= own.len) self.beside[1] else next_letter;
            switch (saidBehind(shown)) {
                joining.non_joiner => {},
                joining.joiner => units += face.widerBy(is_joined, last, joining.joiner),
                else => if (joining.joins(last, behind)) {
                    if (face.areOne(is_joined, last, behind)) {
                        units += face.widerBy(is_joined, last, behind);
                        if (after >= own.len or self.line != null and after >= self.end) units += text_metrics.unitsOf(face, behind);
                    } else units += face.widerBy(is_joined, last, joining.joiner);
                },
            }
            width += @as(f64, @floatFromInt(units)) * self.font.size / text_metrics.units_per_em;
        }
        if (self.font.trim != .space_all and own[from] >= 0xE2) width += self.lostAt(from, len);
        if (self.spread == 0 or shown.len == 0) return width;
        return if (if (after >= self.end) self.spreads_last else justified.isPlace(self.justifies, last, next_letter)) width + self.spread else width;
    }

    /// How much wider the letter at `from` is without its empty half, which is less than nothing, where it has lost that on its line; 0 for any other. (With `trim-all` it has never had it.)
    noinline fn lostAt(self: *const Letters, from: usize, len: usize) f64 {
        if (self.font.trim == .trim_all) return 0;
        const letter = self.letterAt(from);
        const half = self.font.halfIn(letter) orelse return 0;
        const mark: trims.Mark = .of(self.font.face, letter, self.font.line());
        const known = &self.halves;
        const is_lost = switch (mark.class) {
            .open => if (known.last != 0 and from == known.first) known.opens else if (self.letterBefore(from)) |before| self.font.lostBetween(before, letter)[1] != 0 else false,
            .close => if (known.last != 0 and from + len == known.last) known.closes else self.font.lostBetween(letter, self.letterAt(from + len))[0] != 0,
            else => false,
        };
        return if (is_lost) half[1] else 0;
    }

    /// The width of the letter at `from` where it is of a script of India: its syllable's in its word (syllabic.zig). Null for any other.
    noinline fn widthInWord(self: *Letters, from: usize, len: usize, next_letter: u21) ?f64 {
        const own = self.text.own;
        var at = from;
        const first = text_metrics.decoded(own, &at);
        if (!syllabic.isOne(first)) return null;
        const units = self.syllables.unitsIn(self.font.face, own, from, from + len) orelse return null;
        const width = @as(f64, @floatFromInt(units)) * self.font.size / text_metrics.units_per_em + self.font.letter_spacing;
        return if (syllabic.isOne(next_letter)) width else width + self.font.besides(text_metrics.lastLetter(own[from..][0..len]), next_letter);
    }

    /// The width of the letter at `from`, which is `letter`, in the number that it is a part of (fractions.zig). Null where that is none.
    noinline fn widthInFraction(self: *const Letters, from: usize, len: usize, letter: u21, next_letter: u21) ?f64 {
        const run = fractions.runAround(self.font.face, self.text.own, from) orelse return null;
        const width = @as(f64, @floatFromInt(run.unitsIn(from, from + len))) * self.font.size / text_metrics.units_per_em + self.font.letter_spacing;
        return if (fractions.isOne(next_letter)) width else width + self.font.besides(letter, next_letter);
    }

    /// The width of the letter at `from`, which is joined by the rules of its font (syllabic.zig `Joined`): its part of the word that it is in, as far as that is on its line. Null for any other.
    noinline fn widthOfJoined(self: *const Letters, from: usize, len: usize, next_letter: u21) ?f64 {
        const face = self.font.face;
        if (face.page == null and face.base == null) return null;
        const own = self.text.own;
        const least = self.line orelse 0;
        const most = if (self.line != null) @max(self.end, from + len) else own.len;
        var start = from;
        while (start > least) {
            var before = start - 1;
            while (before > least and own[before] & 0xC0 == 0x80) before -= 1;
            var end = before;
            if (!syllabic.Joined.isAmong(text_metrics.decoded(own, &end))) break;
            start = before;
        }
        var beyond = self.letterBefore(start) orelse self.beside[0];
        while (true) {
            const run = syllabic.Joined.at(face, own, start, most, self.beside[2], beyond, if (most >= own.len) self.beside[1] else self.letterAt(most)) orelse return null;
            if (from >= run.end) {
                beyond = run.last()[0];
                start = run.end;
                continue;
            }
            const width = @as(f64, @floatFromInt(run.unitsIn(from, from + len))) * self.font.size / text_metrics.units_per_em;
            return if (joining.isJoining(next_letter)) width else width + self.font.besides(text_metrics.lastLetter(own[from..][0..len]), next_letter);
        }
    }

    /// The joiner or the non-joiner that a letter ends with, which are of the letter before them (UAX #29); 0 for one with neither.
    fn saidBehind(shown: []const u8) u21 {
        const last = text_metrics.ends(shown)[1];
        return if (last == joining.joiner or last == joining.non_joiner) last else 0;
    }

    /// The last letter that is shown for what is before `at` in the text, marks aside, or what says of that how it is joined; 0 for a space, and null where there is none.
    fn letterBefore(self: *const Letters, at: usize) ?u21 {
        const own = self.text.own;
        var end = at;
        while (end != 0) {
            var from = end - 1;
            while (from != 0 and own[from] & 0xC0 == 0x80) from -= 1;
            if (isSpace(own[from])) return 0;
            const shown = self.text.shownFor(from, end - from);
            const said = saidBehind(shown);
            if (said != 0) return said;
            const last = text_metrics.lastLetter(shown);
            if (last != 0) return last;
            end = from;
        }
        return null;
    }

    /// The first letter that is shown for what is at `at` in the text; 0 where there is none, or a break.
    fn letterAt(self: *const Letters, at: usize) u21 {
        const own = self.text.own;
        var from = at;
        while (from < own.len) {
            if (isSpace(own[from])) {
                if (!self.collapses) return if (own[from] == ' ') ' ' else 0;
                if (!self.isNone(from)) return ' ';
                while (from < own.len and isSpace(own[from])) from += 1;
                continue;
            }
            const len = text_metrics.letterLength(own[from..]);
            const shown = self.text.shownFor(from, len);
            if (shown.len != 0) return text_metrics.ends(shown)[0];
            from += len;
        }
        return 0;
    }

    /// Where the edge before the letter at `offset` is; behind the last one for what is
    /// after it.
    pub fn edgeAt(self: Letters, offset: usize) f64 {
        var letters = self;
        while (letters.next()) |letter| if (letter.from >= offset) return letter.left;
        return if (offset >= self.end) letters.x + self.hyphen else letters.x;
    }

    /// The edge of a letter that is nearest to `x`: before which one, or the end,
    /// for what is over the hyphen there too.
    pub fn nearestTo(self: Letters, x: f64) usize {
        var letters = self;
        while (letters.next()) |letter| if (x < (letter.left + letter.right) / 2) return letter.from;
        return self.end;
    }
};

/// Protocol 6.9 measureText: `text`, as it is shown, on a line of its own, with the spaces that it has.
pub fn measure(style: *const LayoutStyle, text: []const u8, advances: []f64) platform.TextMeasure {
    var letters: Letters = .of(style, .same(text), 0, text.len, 0);
    letters.collapses = false;
    // Once behind a letter, however many marks stand on it (CSS Text 3 8.2).
    const spacing = letters.font.letter_spacing;
    letters.font.letter_spacing = 0;
    @memset(advances[0..text.len], std.math.nan(f64));
    var width: f64 = 0;
    var at: usize = 0;
    while (at < text.len) {
        const len = text_metrics.letterLength(text[at..]);
        advances[at] = if (letters.partOfOne(at)) |own| (if (own == 0) 0 else own + spacing) else letters.widthOf(at, len) + spacing;
        width += advances[at];
        at += len;
    }
    return .{ .ascent = letters.font.ascent(), .descent = letters.font.descent(), .x_height = letters.font.xHeight(), .width = width };
}

/// Protocol 6.9 textInk. (The width is `Font.width`'s, to the last digit: that of a box around the same text.)
pub fn ink(style: *const LayoutStyle, text: []const u8) platform.TextInk {
    const font: text_metrics.Font = .of(style);
    const scale = font.size / text_metrics.units_per_em;
    var read: text_metrics.Reading = .{ .autospace = font.autospace, .trim = font.trim, .on = font.line() };
    var left = std.math.inf(f64);
    var right = -std.math.inf(f64);
    var highest = -std.math.inf(f64);
    var lowest = std.math.inf(f64);
    var at: usize = 0;
    while (at < text.len) {
        const letter = text_metrics.decoded(text, &at);
        const before = read;
        read.add(font.face, letter);
        // (A mark on the letter before it is as good as within that.)
        if (read.letters == before.letters and read.units == before.units) continue;
        const covered = text_metrics.coveredBy(font.face, letter) orelse continue;
        const x = before.width(font) + font.between(before.before, letter);
        left = @min(left, x + covered[0] * scale);
        lowest = @min(lowest, covered[1] * scale);
        right = @max(right, x + covered[2] * scale);
        highest = @max(highest, covered[3] * scale);
    }
    return .{
        .width = if (read.rules == .others) font.width(text) else read.width(font),
        // (HTML 4.12.5.1.12 has no rounding of `fontBoundingBoxAscent`; Chrome 160, Firefox 162 and Safari 27.3 all have whole px, Firefox larger ones.)
        .ascent = font.wholeAscent(),
        .descent = font.wholeDescent(),
        .em_ascent = font.emAscent(),
        .hanging = font.hanging(),
        .ideographic = font.ideographic(),
        .ink = if (right < left) .{} else .{ .x = left, .y = -highest, .width = right - left, .height = highest - lowest },
    };
}

test "a text covers what its letters do, wherever the spaces and the pairs in it move them" {
    var style: LayoutStyle = .{ .font_size = 2048, .font_generic = .sans_serif };
    const Rect = platform.Rect;
    // Liberation Sans: an X is 46 to 1323 wide and 1409 high, and 1366 from the next letter; a space is 569.
    const one = ink(&style, "X");
    try std.testing.expectEqual(Rect{ .x = 46, .y = -1409, .width = 1277, .height = 1409 }, one.ink);
    try std.testing.expectEqual([4]f64{ 1366, 1854, 434, 2048.0 * 1854.0 / 2288.0 }, [4]f64{ one.width, one.ascent, one.descent, one.em_ascent });
    try std.testing.expectEqual([2]f64{ 0.6 * 2048.0, -434 }, [2]f64{ one.hanging, one.ideographic });
    try std.testing.expectEqual(Rect{ .x = 569 + 46, .y = -1409, .width = 1277, .height = 1409 }, ink(&style, " X ").ink);
    // An A begins its pair with a V 152 nearer to it than their advances say. A "g" goes under the baseline.
    try std.testing.expectEqual(1366 + 1366 - 152, ink(&style, "AV").width);
    try std.testing.expectEqual(425, ink(&style, "g").ink.y + ink(&style, "g").ink.height);
    // Of no size: nothing, a space of any kind, and a mark that nothing stands under.
    for ([_][]const u8{ "", " ", "\u{a0}", "\u{3000}", "\u{301}" }) |blank| try std.testing.expectEqual(Rect{}, ink(&style, blank).ink);
    // Both spacings, behind the letter that they are behind.
    style.letter_spacing = 100;
    style.word_spacing = 1000;
    const spaced = ink(&style, "X X");
    try std.testing.expectEqual(1366 + 100 + 569 + 1100 + 1366 + 100, spaced.width);
    try std.testing.expectEqual(1366 + 100 + 569 + 1100 + 1323, spaced.ink.x + spaced.ink.width);
}

pub fn isSpace(byte: u8) bool {
    return switch (byte) {
        ' ', '\t', '\n', '\r', 0x0c => true,
        else => false,
    };
}

/// Whether several spaces are one in a text of `style` (CSS Text 3 4.1.1).
pub fn collapsesSpaces(style: *const LayoutStyle) bool {
    return style.white_space_collapse == .collapse or style.white_space_collapse == .preserve_breaks;
}

test "a text is measured letter by letter, with its marks and its spacings" {
    var style: LayoutStyle = .{ .font_size = 20, .letter_spacing = 1, .word_spacing = 5 };
    const family = "ahem";
    @memcpy(style.font_family[0..family.len], family);
    style.font_family_len = family.len;
    const text = " e\u{301}\u{65e5}b ";
    var advances: [text.len]f64 = undefined;
    const measured = measure(&style, text, &advances);
    // A space, the e and its accent, a letter of three bytes, b, and the last space.
    const wanted = [_]?f64{ 26, 21, null, null, 21, null, null, 21, 26 };
    for (wanted, advances) |want, got| {
        if (want) |far| try std.testing.expectEqual(far, got) else try std.testing.expect(std.math.isNan(got));
    }
    try std.testing.expectEqual(115, measured.width);
    try std.testing.expectEqual([3]f64{ 16, 4, 16 }, [3]f64{ measured.ascent, measured.descent, measured.x_height });
    // In a face whose letters differ, and closer together where the face has a pair of them: a space and an A.
    style = .{ .font_size = 2048, .font_generic = .serif };
    var few: [4]f64 = undefined;
    _ = measure(&style, "A Ab", &few);
    try std.testing.expectEqual([4]f64{ 1366, 399, 1479, 1024 }, few);
    // What shows nothing takes no room and is no letter: a soft hyphen, a mark that says which way the text goes.
    var hidden: [7]f64 = undefined;
    try std.testing.expectEqual(1479 + 1024, measure(&style, "A\u{ad}\u{200e}b", &hidden).width);
    for ([_]bool{ true, false, false, false, false, false, true }, hidden) |begins, advance| try std.testing.expectEqual(begins, !std.math.isNan(advance));
    // No text has the height of its font.
    try std.testing.expectEqual(1825, measure(&style, "", &.{}).ascent);
}

test "a letter is as wide as what is shown for it, and is where it is in its own text" {
    // Two bytes for a letter that is shown as two of one byte, two for one that is shown as three, and one letter that shows nothing.
    const starts = [_]u32{ 0, 1, 1, 3, 3, 6, 6, 7 };
    const text: Text = .{ .own = "a\u{DF}\u{149}-b", .shown = "ASS\u{2BC}NB", .starts = &starts };
    const style: LayoutStyle = .{ .font_size = 2048, .font_generic = .monospace };
    var letters: Letters = .of(&style, text, 0, text.own.len, 0);
    const wide = letters.font.width("N");
    for ([_][3]f64{ .{ 0, 0, 1 }, .{ 1, 1, 3 }, .{ 3, 3, 5 }, .{ 5, 5, 5 }, .{ 6, 5, 6 } }) |row| {
        const letter = letters.next().?;
        try std.testing.expectEqual(row, .{ @as(f64, @floatFromInt(letter.from)), letter.left / wide, letter.right / wide });
    }
    try std.testing.expectEqual(null, letters.next());
    const all: Letters = .of(&style, text, 0, text.own.len, 0);
    try std.testing.expectEqual(@as(usize, 1), all.nearestTo(1.2 * wide));
    try std.testing.expectEqual(@as(usize, 3), all.nearestTo(2.2 * wide));
    try std.testing.expectEqual(3 * wide, all.edgeAt(3));
}
