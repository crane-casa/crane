//! Where the end of a source line is no space: between two characters of a script that has none between its words. Written from CSS Text 3, 4.1.3
//! "Segment Break Transformation Rules", which leaves the rule to the browser and asks it to be careful, UAX #11 for the widths, and the reference
//! tests css/css-text/line-breaking/segment-break-transformation-*.
//!
//! Between two ideographs, kana or their marks it goes, and in Chinese and Japanese beside a wide mark whatever is on the other side. Firefox 162 has the
//! same, but only where both characters are in one text: before a link that begins a source line it makes a space. Here the line's end goes there too
//! (docs/deviations.md). Chrome 160 takes it out beside a zero-width space alone, and Safari 27.3 never. A space there is a hole that nobody typed.

const std = @import("std");
const classes = @import("line_break_classes.zig");
const text_metrics = @import("text_metrics.zig");
const hot = @import("invariant").hot;

/// The nearest character on a side that is not `isPassed`, or null where the text or the line ends or a box stands.
pub const Side = ?u21;

pub const End = enum {
    space,
    none,
    /// None in Chinese and Japanese, and a space in any other language.
    by_language,
};

/// What the line's end between `before` and `after` is.
pub fn between(before: Side, after: Side) End {
    // Whoever writes a zero-width space says where a line may end, and that there is no gap.
    if (before == zero_width_space or after == zero_width_space) return .none;
    const a = before orelse return .space;
    const b = after orelse return .space;
    if (isIdeographic(a) and isIdeographic(b)) return .none;
    // Beside a full stop or a bracket that is as wide as an ideograph the gap is in the character, also where a Latin word is on the other side. In a
    // language that has spaces the word has one.
    return if (isWideMark(a) or isWideMark(b)) .by_language else .space;
}

/// What a text, or a part of one, begins with behind its white space.
pub const Next = union(enum) {
    letter: u21,
    /// Nothing but what `isPassed`, or white space behind that.
    nothing_shown,
    /// It has nothing else: what comes next is in another text.
    white_space,

    /// `ends_line`: whether there was the end of a source line in the white space; set to true, and to nothing else.
    pub fn of(text: []const u8, ends_line: *bool) Next {
        var i: usize = 0;
        while (i < text.len) switch (text[i]) {
            ' ', '\t', 0x0c => i += 1,
            '\n', '\r' => {
                ends_line.* = true;
                i += 1;
            },
            else => break,
        };
        if (i == text.len) return .white_space;
        while (i < text.len) {
            const cp = text_metrics.decoded(text, &i);
            if (!isPassed(cp)) return if (cp <= ' ') .nothing_shown else .{ .letter = cp };
        }
        return .nothing_shown;
    }
};

/// Whether a line of the source ends in `text`, between two of its letters, where the language says what that is.
pub fn asksLanguage(text: []const u8) bool {
    var i: usize = 0;
    while (std.mem.indexOfAnyPos(u8, text, i, "\n\r")) |end| {
        var from = end;
        while (from != 0 and text[from - 1] <= ' ') from -= 1;
        i = end + 1;
        while (i < text.len and text[i] <= ' ') i += 1;
        if (i == text.len or from == 0 or text[i] < 0x80 and text[from - 1] < 0x80) continue;
        var ends_line = false;
        const next: Next = .of(text[end..], &ends_line);
        if (next == .letter and between(lastOf(text[0..from]), next.letter) == .by_language) return true;
    }
    return false;
}

/// The last character of `text` that is not `isPassed`.
pub fn lastOf(text: []const u8) callconv(hot) ?u21 {
    if (text.len == 0) return null;
    const last = text[text.len - 1];
    // (None of ASCII is passed but the controls.)
    return if (last >= ' ' and last < 0x7F) last else lastBefore(text);
}

noinline fn lastBefore(text: []const u8) ?u21 {
    var end = text.len;
    while (end != 0) {
        var from = end - 1;
        while (from != 0 and text[from] & 0xC0 == 0x80) from -= 1;
        end = from;
        const cp = text_metrics.decoded(text, &from);
        if (!isPassed(cp)) return cp;
    }
    return null;
}

/// What stands on a character or shows nothing, and so is not the neighbour of a line's end: marks, variation selectors, soft hyphens and the
/// signs of direction and of joining.
pub fn isPassed(cp: u21) bool {
    if (cp == zero_width_space) return false;
    return switch (cp) {
        0xAD, 0x200E, 0x200F, 0x2060...0x206F, 0xFEFF => true,
        else => switch (classes.of(cp).class) {
            .cm, .zwj, .wj => true,
            else => false,
        },
    };
}

pub const zero_width_space = 0x200B;

/// East Asian Fullwidth, Wide or Halfwidth, and neither Hangul, which has spaces between words, nor what only a font makes wide: emoji and the
/// won sign, which stand below the first block of ideographs or in the plane of pictures.
pub fn isIdeographic(cp: u21) bool {
    return cp >= first_radical and (cp < 0x1F000 or cp > 0x1FFFF) and classes.of(cp).east and !isHangul(cp);
}
const first_radical = 0x2E80;

fn isHangul(cp: u21) bool {
    return switch (cp) {
        0x1100...0x11FF, 0x302E...0x302F, 0x3130...0x318F, 0x3200...0x321E, 0x3260...0x327E, 0xA960...0xA97F, 0xAC00...0xD7FF, 0xFFA0...0xFFDC => true,
        else => false,
    };
}

/// Punctuation (general category P) that is Fullwidth, Wide or Halfwidth, the ideographic space, and the wave that Japanese writes for "to".
fn isWideMark(cp: u21) bool {
    return switch (cp) {
        0x3000...0x3003, 0x3008...0x3011, 0x3014...0x301F, 0x3030, 0x303D, 0x30A0, 0x30FB => true,
        0xFE10...0xFE19, 0xFE30...0xFE52, 0xFE54...0xFE61, 0xFE63, 0xFE68, 0xFE6A...0xFE6B => true,
        0xFF01...0xFF03, 0xFF05...0xFF0A, 0xFF0C...0xFF0F, 0xFF1A...0xFF1B, 0xFF1F...0xFF20, 0xFF3B...0xFF3D, 0xFF3F, 0xFF5B, 0xFF5D...0xFF65 => true,
        else => false,
    };
}

test "between two ideographs, kana or their marks a line's end is no space, in any language" {
    const han = '中';
    for ([_]u21{ han, 'は', 'ｶ', 'Ａ', 'ꀀ', 'ㄅ', '。', '，', '・', '･', '｢', '（', '～', '〜', 0x3000, '￥', '＄', '＋', '〒', '々', 'ー', '㈱' }) |cp| {
        try std.testing.expectEqual(End.none, between(cp, han));
        try std.testing.expectEqual(End.none, between(han, cp));
    }
    // Ambiguous and Narrow ones, the currencies' signs, emoji, and Hangul, wide or half as wide.
    for ([_]Side{ 'E', '5', 'α', 'а', 'א', '“', '…', '—', '·', '×', '→', '★', '①', '$', '¥', '₩', '€', '😀', '⌚', '한', 'ﾡ', 'ㄱ', '(', null }) |cp| {
        try std.testing.expectEqual(End.space, between(cp, han));
        try std.testing.expectEqual(End.space, between(han, cp));
    }
}

test "beside a wide mark the language says it, whatever is on the other side" {
    for ([_]u21{ '。', '，', '・', '･', '｢', '「', '（', '！', '～', '〜', 0x3000 }) |mark| for ([_]u21{ 'E', '한', '(', '$', '“' }) |other| {
        try std.testing.expectEqual(End.by_language, between(mark, other));
        try std.testing.expectEqual(End.by_language, between(other, mark));
    };
    for ([_]u21{ 'は', '々', 'ー', '￥', '＋', 'Ａ' }) |letter| try std.testing.expectEqual(End.space, between(letter, 'E'));
}

test "a zero-width space says that there is none" {
    for ([_]Side{ 'E', '한', '中', null }) |other| {
        try std.testing.expectEqual(End.none, between(zero_width_space, other));
        try std.testing.expectEqual(End.none, between(other, zero_width_space));
    }
}

test "what shows nothing of its own is no neighbour" {
    for ([_]u21{ 0xFE00, 0xE0100, 0xAD, 0x200E, 0x200D, 0x200C, 0x2060, 0xFEFF, 0x3099, 0x301, 0x2066 }) |cp| try std.testing.expect(isPassed(cp));
    for ([_]u21{ 0x200B, ' ', 'E', '中', 0xFFFC, 0x3000 }) |cp| try std.testing.expect(!isPassed(cp));
}

test "each wide mark is a character of ideographs' width" {
    for (0x2000..0x10000) |cp| if (isWideMark(@intCast(cp))) {
        try std.testing.expect(isIdeographic(@intCast(cp)));
    };
}

test "the characters on both sides of a line's end, past what is no neighbour" {
    var ends_line = false;
    try std.testing.expectEqual(Next{ .letter = '中' }, Next.of(" \t\u{200E}中文", &ends_line));
    try std.testing.expect(!ends_line);
    try std.testing.expectEqual(Next.white_space, Next.of(" \n ", &ends_line));
    try std.testing.expect(ends_line);
    try std.testing.expectEqual(Next.nothing_shown, Next.of("\u{200E} 中", &ends_line));
    try std.testing.expectEqual(Next.nothing_shown, Next.of(" \u{200E}", &ends_line));
    try std.testing.expectEqual(Next{ .letter = zero_width_space }, Next.of("\u{200B}中", &ends_line));
    try std.testing.expectEqual('葛', lastOf("E葛\u{E0100}\u{AD}"));
    try std.testing.expectEqual('E', lastOf("E"));
    try std.testing.expectEqual(null, lastOf("\u{200E}"));
    try std.testing.expectEqual(null, lastOf(""));
}

test "a text whose language has to be asked" {
    for ([_][]const u8{ "終わり。\nEdge", "a b \n「c", "a\nb\n。c", "Edge \n \u{200E}、" }) |text| try std.testing.expect(asksLanguage(text));
    for ([_][]const u8{ "", "\n", "a\nb", "。 a", "一\n。", "。\n", "\n。", "一\na" }) |text| try std.testing.expect(!asksLanguage(text));
}
