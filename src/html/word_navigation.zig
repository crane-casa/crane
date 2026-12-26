//! Where the keys of a word take the caret (Control and an arrow, Backspace or Delete; Option on a Mac), what `Selection.modify` calls a word, and what a double
//! click takes: in a borrowed text, by offsets in UTF-16 units. Where a word ends the annex of Unicode says (intl/segmenter/word.zig); which of those places are
//! stops is said here, and no specification does.
//!
//! Forwards the caret stops at the end of the next word, and backwards at the beginning of the one before, on every system, as in Chrome 160, Firefox 162 and
//! Safari 27.3 on Linux and on a Mac (GitHub #1719). Marks between words are passed over, as in Safari; Chrome stops at each of them too, and Firefox behind
//! them. So Control+Delete leaves the space between two words, and "one two  three, four-five" has its stops at 3, 7, 14, 20 and 25, and at 21, 16, 9, 4 and 0.
const std = @import("std");
const infra = @import("infra");
const word = @import("intl").segmenter.word;

const SegmentKind = enum { word, separator, space, symbols };

/// What a segment is for the caret, which comes to it from before it (`forward`) or from behind it. Both ways have the same stops: a word, a run of symbols and a
/// space that no keyboard makes have one at each side.
fn segmentKind(segment: []const u8, forward: bool) SegmentKind {
    if (word.isWordLike(segment)) return .word;
    const len = std.unicode.utf8ByteSequenceLength(segment[0]) catch return .symbols;
    if (len > segment.len) return .symbols;
    const cp = std.unicode.utf8Decode(segment[0..len]) catch return .symbols;
    if (word.getWordBreakProperty(cp) == .WSegSpace) return if ((if (forward) lastSpaceOf(segment) else cp) == ' ') .separator else .space;
    // Figure space is Zs but Word_Break=Other because it is Glue. Q32's
    // browser probe makes it a stop, while NBSP is skipped.
    if (cp == 0x2007) return .space;
    // Keep the existing ASCII punctuation and line-break movement policy.
    if (cp == 0x00A0 or (cp < 0x80 and (std.ascii.isWhitespace(@intCast(cp)) or
        std.mem.indexOfScalar(u8, ".,!?;:\"'()[]{}-/", @intCast(cp)) != null))) return .separator;
    return .symbols;
}

/// The last space of a segment of spaces: of several the one at the stop says what they are, forwards the last one and backwards the first (Q32/Q33, 62 rows that
/// Chrome 156 and Firefox 158 have the same; 2026-10-27).
fn lastSpaceOf(segment: []const u8) u21 {
    var last: u21 = ' ';
    var at: usize = 0;
    while (at < segment.len) {
        const len = std.unicode.utf8ByteSequenceLength(segment[at]) catch break;
        if (at + len > segment.len) break;
        const cp = std.unicode.utf8Decode(segment[at..][0..len]) catch break;
        if (word.getWordBreakProperty(cp) == .WSegSpace) last = cp;
        at += len;
    }
    return last;
}

/// What a second press takes when it puts the caret at byte `at` of `text`: from where to where, in
/// bytes. That is the word, the punctuation mark or the space behind the caret (UAX 29's, as in Chrome
/// 160), and at the end of a line or of the text the last word before it. `ends_line`: a line wraps
/// there. (Firefox 162 takes the word before a space, "it" of "it's", and at the end of a line what Crane
/// does; Chrome takes the line break there, with which the next letter would join two lines, and where a
/// line wraps the first word of the next one: docs/deviations.md.)
pub fn wordAt(text: []const u8, at: usize, ends_line: bool) [2]usize {
    var iterator = word.WordIterator.init(text);
    // The last segment of the line, and the last one of it that is no space.
    var before: ?[2]usize = null;
    var last: ?[2]usize = null;
    while (iterator.next()) |segment| {
        const found: [2]usize = .{ iterator.pos - segment.len, iterator.pos };
        const is_line_break = segment[0] == '\n' or segment[0] == '\r';
        if (found[1] > at) {
            if (!is_line_break and !(ends_line and found[0] >= at)) return found;
            return last orelse before orelse found;
        }
        before = if (is_line_break) null else found;
        if (is_line_break) last = null else if (!isBlank(segment)) last = found;
    }
    return last orelse before orelse .{ at, at };
}

fn isBlank(segment: []const u8) bool {
    for (segment) |byte| if (!std.ascii.isWhitespace(byte)) return false;
    return true;
}

test "a second press takes the word, the mark or the space that is behind the caret, and at the end of a line its last word" {
    const text = "one two, three \nfour\n\n \nit's 42.5 ";
    for ([_][3]usize{
        .{ 0, 0, 3 },    .{ 2, 0, 3 },    .{ 3, 3, 4 },    .{ 4, 4, 7 },    .{ 7, 7, 8 },    .{ 8, 8, 9 },
        .{ 13, 9, 14 },  .{ 14, 14, 15 }, .{ 15, 9, 14 },  .{ 16, 16, 20 }, .{ 20, 16, 20 }, .{ 21, 21, 22 },
        .{ 22, 22, 23 }, .{ 23, 22, 23 }, .{ 26, 24, 28 }, .{ 29, 29, 33 }, .{ 33, 33, 34 }, .{ 34, 29, 33 },
    }) |row| {
        errdefer std.debug.print("at {d}\n", .{row[0]});
        try std.testing.expectEqual([2]usize{ row[1], row[2] }, wordAt(text, row[0], false));
    }
    try std.testing.expectEqual([2]usize{ 0, 0 }, wordAt("", 0, false));
    // Where a line wraps, before the space or after it.
    try std.testing.expectEqual([2]usize{ 0, 3 }, wordAt("one two", 3, true));
    try std.testing.expectEqual([2]usize{ 0, 3 }, wordAt("one two", 4, true));
    // In the middle of a word that is broken there.
    try std.testing.expectEqual([2]usize{ 0, 7 }, wordAt("onetwo1", 3, true));
}

pub fn move(text: []const u8, offset: u32, forward: bool) u32 {
    const at = infra.wtf8.positionOfCodeUnit(text, offset);
    var iterator = word.WordIterator.init(text);
    if (forward) {
        // The end of the first word behind the caret, or of the first run of symbols: the marks and the spaces before it are passed over.
        var end: ?usize = null;
        while (iterator.next()) |segment| {
            if (iterator.pos <= at.byte) continue;
            switch (segmentKind(segment, true)) {
                // (One may follow another.)
                .symbols => {
                    end = iterator.pos;
                    continue;
                },
                .separator => if (end == null) continue,
                .word, .space => if (end == null) {
                    end = iterator.pos;
                },
            }
            break;
        }
        return @as(u32, @intCast(infra.wtf8.codeUnitLength(text[0 .. end orelse text.len])));
    }
    var preceding: usize = 0;
    var symbols: ?usize = null;
    while (iterator.next()) |segment| {
        const end = iterator.pos;
        const start = end - segment.len;
        // Include the code point containing the high half before a
        // mid-surrogate offset. Its byte position is at.byte, not past it.
        if (start > at.byte or (start == at.byte and !at.mid_pair)) break;
        const kind = segmentKind(segment, false);
        if (kind == .word or kind == .space) {
            preceding = start;
            symbols = null;
        } else if (kind == .separator) {
            symbols = null;
        } else {
            if (symbols == null) symbols = start;
            preceding = symbols.?;
        }
    }
    return @as(u32, @intCast(infra.wtf8.codeUnitLength(text[0..preceding])));
}

test "a word's keys stop at the end of a word forwards and at its beginning backwards, and pass over the marks (GitHub #1719)" {
    const Row = struct { []const u8, []const u32, []const u32 };
    // (Safari 27.3 has the first four forwards, and all of them backwards but for the symbols, which it passes over.)
    for ([_]Row{
        .{ "one two  three, four-five", &.{ 3, 7, 14, 20, 25 }, &.{ 21, 16, 9, 4, 0 } },
        .{ "it's 42.5 a/b (end). Next!", &.{ 4, 9, 11, 13, 18, 25, 26 }, &.{ 21, 15, 12, 10, 5, 0 } },
        .{ "a\nbc  \n\n de, f", &.{ 1, 4, 11, 14 }, &.{ 13, 9, 2, 0 } },
        .{ "Hello world. Next", &.{ 5, 11, 17 }, &.{ 13, 6, 0 } },
        .{ "ab \u{1F600}\u{1F600} end", &.{ 2, 7, 11 }, &.{ 8, 3, 0 } },
        .{ "ab\u{2003}\u{A0}cd", &.{ 2, 3, 6 }, &.{ 4, 2, 0 } },
        .{ "~>>>>>p+++", &.{ 6, 7, 10 }, &.{ 7, 6, 0 } },
        .{ "e\u{301}te\u{301} x", &.{ 5, 7 }, &.{ 6, 0 } },
        .{ "  x  ", &.{ 3, 5 }, &.{ 2, 0 } },
        .{ "", &.{}, &.{} },
    }) |row| {
        const text, const right, const left = row;
        errdefer std.debug.print("{s}\n", .{text});
        const length: u32 = @intCast(infra.wtf8.codeUnitLength(text));
        for ([_][]const u32{ right, left }, [_]bool{ true, false }, [_]u32{ 0, length }) |stops, forward, from| {
            var at = from;
            for (stops) |stop| {
                at = move(text, at, forward);
                try std.testing.expectEqual(stop, at);
            }
            try std.testing.expectEqual(at, move(text, at, forward));
        }
    }
    // From the middle of a word, and of a character of two units.
    try std.testing.expectEqual(@as(u32, 3), move("one two", 1, true));
    try std.testing.expectEqual(@as(u32, 0), move("one two", 1, false));
    try std.testing.expectEqual(@as(u32, 4), move("\u{1F600}\u{1F600} ab", 1, true));
}
