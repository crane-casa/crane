//! The letters of a line of text, one after the other, with the edges between
//! them: where a caret stands, and which letter a point is nearest to. What a
//! layout adds up word by word (inline.zig `Collector.text`) is gone over letter
//! by letter here, for who asks (control_text.zig, page_text.zig).

const std = @import("std");
const platform = @import("platform");
const text_metrics = @import("text_metrics.zig");

const LayoutStyle = platform.LayoutStyle;

/// From `at` to `end` in `text`.
pub const Letters = struct {
    font: text_metrics.Font,
    transform: LayoutStyle.TextTransform,
    collapses: bool,
    text: []const u8,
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
    /// What stands before the next one is a space, or the start of a line: of several
    /// spaces that collapse, the first one stands there.
    after_space: bool = true,

    pub fn of(style: *const LayoutStyle, text: []const u8, from: usize, to: usize, x: f64) Letters {
        return .{ .font = .of(style), .transform = style.text_transform, .collapses = collapsesSpaces(style), .text = text, .at = from, .end = to, .x = x };
    }

    pub const Letter = struct { from: usize, left: f64, right: f64 };

    pub fn next(self: *Letters) ?Letter {
        if (self.at >= self.end) return null;
        const from = self.at;
        const len = text_metrics.letterLength(self.text[from..self.end]);
        self.at += len;
        const before = self.x;
        self.x = @min(@max(self.most, before), before + self.widthOf(from, len));
        self.after_space = isSpace(self.text[from]);
        return .{ .from = from, .left = before, .right = self.x };
    }

    /// The width of the letter at `from`, with what its face has between it and the next one of the text (inline.zig `Collector.joins`).
    fn widthOf(self: *const Letters, from: usize, len: usize) f64 {
        const letter = self.text[from..][0..len];
        var after = from + len;
        if (isSpace(letter[0])) {
            if (self.collapses and self.after_space) return 0;
            if (letter[0] == '\t' and !self.collapses) return 8 * self.font.width(" ");
            if (self.collapses) while (after < self.text.len and isSpace(self.text[after])) : (after += 1) {};
            return self.font.width(" ") + self.font.between(' ', self.letterAt(after));
        }
        const own = self.letterAt(from);
        // (Marks on it take no room.)
        var changed: [1]u8 = undefined;
        const width = if (own < 0x80) one: {
            changed[0] = @intCast(own);
            break :one self.font.width(&changed);
        } else self.font.width(letter);
        return width + self.font.between(own, self.letterAt(after));
    }

    /// The letter that the layout has at `at` in the text; 0 where there is none, or a break.
    fn letterAt(self: *const Letters, at: usize) u21 {
        if (at >= self.text.len) return 0;
        const byte = self.text[at];
        if (isSpace(byte)) return if (self.collapses or byte == ' ') ' ' else 0;
        if (byte >= 0x80) return text_metrics.ends(self.text[at..][0..text_metrics.letterLength(self.text[at..])])[0];
        return switch (self.transform) {
            .uppercase => std.ascii.toUpper(byte),
            .lowercase => std.ascii.toLower(byte),
            .capitalize => if (at == 0 or isSpace(self.text[at - 1])) std.ascii.toUpper(byte) else byte,
            .none => byte,
        };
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

/// Protocol 6.9 measureText: `text` on a line of its own, with the spaces that it has.
pub fn measure(style: *const LayoutStyle, text: []const u8, advances: []f64) platform.TextMeasure {
    var letters: Letters = .of(style, text, 0, text.len, 0);
    letters.collapses = false;
    // Once behind a letter, however many marks stand on it (CSS Text 3 8.2).
    const spacing = letters.font.letter_spacing;
    letters.font.letter_spacing = 0;
    @memset(advances[0..text.len], std.math.nan(f64));
    var width: f64 = 0;
    var at: usize = 0;
    while (at < text.len) {
        const len = text_metrics.letterLength(text[at..]);
        advances[at] = letters.widthOf(at, len) + spacing;
        width += advances[at];
        at += len;
    }
    return .{ .ascent = letters.font.ascent(), .descent = letters.font.descent(), .x_height = letters.font.xHeight(), .width = width };
}

/// Protocol 6.9 textInk. (The width is `Font.width`'s, to the last digit: that of a box around the same text.)
pub fn ink(style: *const LayoutStyle, text: []const u8) platform.TextInk {
    const font: text_metrics.Font = .of(style);
    const scale = font.size / text_metrics.units_per_em;
    var read: text_metrics.Reading = .{};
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
        if (read.letters == before.letters) continue;
        const covered = text_metrics.coveredBy(font.face, letter) orelse continue;
        const x = before.width(font) + font.between(before.before, letter);
        left = @min(left, x + covered[0] * scale);
        lowest = @min(lowest, covered[1] * scale);
        right = @max(right, x + covered[2] * scale);
        highest = @max(highest, covered[3] * scale);
    }
    return .{
        .width = read.width(font),
        .ascent = font.ascent(),
        .descent = font.descent(),
        .em_ascent = font.emAscent(),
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

test "a text is measured letter by letter, with its marks, its spacings and its capitals" {
    var style: LayoutStyle = .{ .font_size = 20, .letter_spacing = 1, .word_spacing = 5, .text_transform = .uppercase };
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
    // In a face whose letters differ, by the capitals that are shown, and closer together where the face has a pair of them: a space and an A.
    style = .{ .font_size = 2048, .font_generic = .serif, .text_transform = .capitalize };
    var few: [4]f64 = undefined;
    _ = measure(&style, "a ab", &few);
    try std.testing.expectEqual([4]f64{ 1366, 399, 1479, 1024 }, few);
    // What shows nothing takes no room and is no letter: a soft hyphen, a mark that says which way the text goes.
    var hidden: [7]f64 = undefined;
    try std.testing.expectEqual(1479 + 1024, measure(&style, "a\u{ad}\u{200e}b", &hidden).width);
    for ([_]bool{ true, false, false, false, false, false, true }, hidden) |begins, advance| try std.testing.expectEqual(begins, !std.math.isNan(advance));
    // No text has the height of its font.
    try std.testing.expectEqual(1825, measure(&style, "", &.{}).ascent);
}
