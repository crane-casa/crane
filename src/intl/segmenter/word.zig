//! The words of a text (UAX #29, "Unicode Text Segmentation", 4), for the keys of a word and the double click. `Intl.Segmenter` is the JavaScript engine's own.
//!
//! The rules are the annex's, and the classes Unicode 18.0.0's (word_break_classes.zig), but for what CLDR and ICU's word.txt say otherwise, as Chrome 160,
//! Firefox 162 and Safari 27.3 have it (GitHub #1730): the colon is no part of a word; Korean syllables are chained apart from other letters.
//!
//! Chinese, Japanese and the scripts of South East Asia are written without spaces, and those browsers ask a dictionary where a word ends in them. Crane has none
//! here: ideographs, Hiragana and Katakana are each a word as far as they go, which is where most words end that a dictionary finds, and a run of Thai is one.

const std = @import("std");
const hot = @import("invariant").hot;
const classes = @import("word_break_classes.zig");

/// The Word_Break property, with the three classes that ICU chains by themselves.
pub const WordBreakProperty = classes.Class;

pub const getWordBreakProperty = classes.of;

/// Whether a word segment has a letter or a digit in it.
pub fn isWordLike(segment: []const u8) bool {
    var pos: usize = 0;
    while (pos < segment.len) {
        const character = Character.at(segment, pos);
        switch (character.class) {
            .ALetter, .Hebrew_Letter, .Katakana, .Numeric, .Hangul_Syllable, .Han, .Hiragana => return true,
            else => pos += character.len,
        }
    }
    return false;
}

/// A character of a text. What is no UTF-8 is a character of its own, byte by byte, but for half of a surrogate pair, which is three bytes (WTF-8).
const Character = struct {
    cp: u21,
    class: WordBreakProperty,
    len: u3,

    fn at(text: []const u8, pos: usize) callconv(hot) Character {
        const byte = text[pos];
        if (byte < 0x80) return .{ .cp = byte, .class = classes.of(byte), .len = 1 };
        return wide(text, pos);
    }

    fn wide(text: []const u8, pos: usize) Character {
        const none: Character = .{ .cp = 0xFFFD, .class = .Other, .len = 1 };
        const len = std.unicode.utf8ByteSequenceLength(text[pos]) catch return none;
        if (pos + len > text.len) return none;
        const cp = std.unicode.wtf8Decode(text[pos..][0..len]) catch return none;
        return .{ .cp = cp, .class = classes.of(cp), .len = len };
    }

    /// WB4: "X (Extend | Format | ZWJ)* → X": it counts as nothing between the ones around it.
    fn isIgnored(self: Character) callconv(hot) bool {
        return self.class == .Extend or self.class == .Format or self.class == .ZWJ;
    }
};

/// The class of the first character from `from` on that WB4 does not pass over: `Other` at the end.
fn following(text: []const u8, from: usize) WordBreakProperty {
    var pos = from;
    while (pos < text.len) {
        const character = Character.at(text, pos);
        if (!character.isIgnored()) return character.class;
        pos += character.len;
    }
    return .Other;
}

fn isAHLetter(class: WordBreakProperty) bool {
    return class == .ALetter or class == .Hebrew_Letter;
}

/// MidNumLetQ of the annex.
fn isMidNumLetQ(class: WordBreakProperty) bool {
    return class == .MidNumLet or class == .Single_Quote;
}

/// WB5 to WB999: whether a word ends between `last` and `character`, which stands at `pos` of `text`. `before` stands before `last`; neither is one that WB4 passes
/// over. `flags`: how many regional indicators there are up to `last`, since the word began.
fn endsBetween(text: []const u8, pos: usize, character: Character, before: WordBreakProperty, last: WordBreakProperty, flags: usize) bool {
    const class = character.class;
    const joins = switch (class) {
        // WB5: AHLetter × AHLetter. WB7: AHLetter (MidLetter | MidNumLetQ) × AHLetter. WB10: Numeric × AHLetter. WB13b: ExtendNumLet × (AHLetter | Numeric | Katakana).
        // WB7c: Hebrew_Letter Double_Quote × Hebrew_Letter.
        .ALetter, .Hebrew_Letter => isAHLetter(last) or last == .Numeric or last == .ExtendNumLet or
            (isAHLetter(before) and (last == .MidLetter or isMidNumLetQ(last))) or
            (class == .Hebrew_Letter and before == .Hebrew_Letter and last == .Double_Quote),
        // WB8: Numeric × Numeric. WB9: AHLetter × Numeric. WB11: Numeric (MidNum | MidNumLetQ) × Numeric. WB13b.
        .Numeric => last == .Numeric or isAHLetter(last) or last == .ExtendNumLet or (before == .Numeric and (last == .MidNum or isMidNumLetQ(last))),
        // WB6: AHLetter × (MidLetter | MidNumLetQ) AHLetter.
        .MidLetter => isAHLetter(last) and isAHLetter(following(text, pos + character.len)),
        // WB12: Numeric × (MidNum | MidNumLetQ) Numeric.
        .MidNum => last == .Numeric and following(text, pos + character.len) == .Numeric,
        // Both; and WB7a: Hebrew_Letter × Single_Quote.
        .MidNumLet, .Single_Quote => (class == .Single_Quote and last == .Hebrew_Letter) or
            (isAHLetter(last) and isAHLetter(following(text, pos + character.len))) or
            (last == .Numeric and following(text, pos + character.len) == .Numeric),
        // WB7b: Hebrew_Letter × Double_Quote Hebrew_Letter.
        .Double_Quote => last == .Hebrew_Letter and following(text, pos + character.len) == .Hebrew_Letter,
        // WB13: Katakana × Katakana. WB13b.
        .Katakana => last == .Katakana or last == .ExtendNumLet,
        // WB13a: (AHLetter | Numeric | Katakana | ExtendNumLet) × ExtendNumLet.
        .ExtendNumLet => isAHLetter(last) or last == .Numeric or last == .Katakana or last == .ExtendNumLet,
        // WB15, WB16: regional indicators go in pairs.
        .Regional_Indicator => last == .Regional_Indicator and flags % 2 == 1,
        // ICU's word.txt.
        .Hangul_Syllable, .Han, .Hiragana => last == class,
        // WB999: "Otherwise, break everywhere (including around ideographs)."
        else => false,
    };
    return !joins;
}

/// Goes over the word segments of a text.
pub const WordIterator = struct {
    text: []const u8,
    pos: usize,

    pub fn init(text: []const u8) WordIterator {
        return .{ .text = text, .pos = 0 };
    }

    /// The next one, or null at the end.
    pub fn next(self: *WordIterator) ?[]const u8 {
        const text = self.text;
        // WB1, WB2.
        if (self.pos >= text.len) return null;
        const start = self.pos;
        var previous = Character.at(text, start);
        var before: WordBreakProperty = .Other;
        var last = previous.class;
        var flags: usize = @intFromBool(last == .Regional_Indicator);
        var pos = start + previous.len;
        while (pos < text.len) {
            const character = Character.at(text, pos);
            // Most of a text: a letter behind a letter (WB5).
            if (character.class == .ALetter and last == .ALetter) {
                pos += character.len;
                previous = character;
                before = .ALetter;
                continue;
            }
            // WB3: CR × LF. WB3a, WB3b: a word ends before and after any other line break.
            switch (previous.class) {
                .CR => if (character.class != .LF) break,
                .LF, .Newline => break,
                else => switch (character.class) {
                    .CR, .LF, .Newline => break,
                    else => {},
                },
            }
            // WB3c: ZWJ × \p{Extended_Pictographic}. WB3d: WSegSpace × WSegSpace. (Of the two that stand side by side.) WB4.
            const joins = (previous.class == .ZWJ and character.cp > 0x7F and classes.isPictographic(character.cp)) or
                (previous.class == .WSegSpace and character.class == .WSegSpace) or character.isIgnored() or character.class == .LF;
            if (!joins and endsBetween(text, pos, character, before, last, flags)) break;
            pos += character.len;
            previous = character;
            if (character.isIgnored()) continue;
            before = last;
            last = character.class;
            flags += @intFromBool(last == .Regional_Indicator);
        }
        self.pos = pos;
        return text[start..pos];
    }

    /// Back to the text's beginning.
    pub fn reset(self: *WordIterator) void {
        self.pos = 0;
    }
};

// ============================================================================
// Tests
// ============================================================================

test "word iterator: simple words" {
    var iter = WordIterator.init("Hello World");
    try std.testing.expectEqualStrings("Hello", iter.next().?);
    try std.testing.expectEqualStrings(" ", iter.next().?);
    try std.testing.expectEqualStrings("World", iter.next().?);
    try std.testing.expect(iter.next() == null);
}

test "word iterator: punctuation" {
    var iter = WordIterator.init("Hello, world!");
    try std.testing.expectEqualStrings("Hello", iter.next().?);
    try std.testing.expectEqualStrings(",", iter.next().?);
    try std.testing.expectEqualStrings(" ", iter.next().?);
    try std.testing.expectEqualStrings("world", iter.next().?);
    try std.testing.expectEqualStrings("!", iter.next().?);
    try std.testing.expect(iter.next() == null);
}

test "word iterator: numbers" {
    var iter = WordIterator.init("test123");
    // Letters followed by numbers should stay together
    try std.testing.expectEqualStrings("test123", iter.next().?);
    try std.testing.expect(iter.next() == null);
}

/// `parts`, one after the other, are the words of the text that they make.
fn expectWords(parts: []const []const u8) !void {
    const text = try std.mem.concat(std.testing.allocator, u8, parts);
    defer std.testing.allocator.free(text);
    errdefer std.debug.print("{s}\n", .{text});
    var iterator = WordIterator.init(text);
    for (parts) |part| try std.testing.expectEqualStrings(part, iterator.next() orelse return error.MissingSegment);
    try std.testing.expect(iterator.next() == null);
}

test "a mark is a part of a word between two letters or two digits, and at its end none (WB6, WB7, WB11, WB12; GitHub #1730)" {
    try expectWords(&.{ "Hello", " ", "world", ".", " ", "Next" });
    try expectWords(&.{ "world", ":", " ", "next" });
    try expectWords(&.{ "a", ":", "b" });
    try expectWords(&.{ "the", " ", "dogs", "'", " ", "tail" });
    try expectWords(&.{ "in", " ", "2026", ".", " ", "Next" });
    try expectWords(&.{ "costs", " ", "1,234.50", ",", " ", "or" });
    try expectWords(&.{ "Mr", ".", " ", "X" });
    try expectWords(&.{ "can't", " ", "don\u{2019}t", " ", "it's" });
    try expectWords(&.{ "x", " ", "a.b.c", ".", " ", "y" });
    try expectWords(&.{ "one", ".", ".", "two" });
    try expectWords(&.{ "1", ".", ",", "2" });
    try expectWords(&.{ "a", ",", "b" });
}

test "an accent, a vowel sign or a soft hyphen is nothing between the letters around it (WB4)" {
    try expectWords(&.{ "e\u{301}te\u{301}", " ", "x" });
    try expectWords(&.{ "nai\u{308}ve", " ", "x" });
    try expectWords(&.{ "can\u{301}'\u{301}t", ".", "\u{A0}", "x" });
    try expectWords(&.{ "नमस्ते", " ", "दुनिया" });
    try expectWords(&.{ "שָׁלוֹם", ".", " ", "עולם" });
    try expectWords(&.{ "مُحَمَّد", " ", "كتاب" });
    try expectWords(&.{ "so\u{AD}lar", " ", "x" });
    try expectWords(&.{ " \u{301}", " ", "x" });
}

test "letters of every script, a run of ideographs, of each kana and of the scripts that want a dictionary are words" {
    try expectWords(&.{ "ﬁnd", " ", "nº", " ", "ＡＢＣ", " ", "ქართული", " ", "አማርኛ", " ", "ᏣᎳᎩ", " ", "தமிழ்" });
    try expectWords(&.{ "漢字", "かな", "カナ", " ", "日本語", "テキスト", "2026", "年" });
    try expectWords(&.{ "สวัสดีครับ", " ", "x" });
}

test "what is no text is passed over byte by byte, and half of a pair is one character" {
    try expectWords(&.{ "a", "\xFF", "\xC3", "b" });
    try expectWords(&.{ "a", "\xED\xA0\x80", "b" });
    try expectWords(&.{ "a", "\xE2", "\x82" });
}

test "the words of a text are those of Unicode's own test, but for its rows with a colon" {
    var rows = std.mem.tokenizeScalar(u8, @import("word_break_rows.zig").rows, '\n');
    var count: usize = 0;
    var wrong: usize = 0;
    while (rows.next()) |row| : (count += 1) {
        // (A row has ten characters at the most.)
        var text: [64]u8 = undefined;
        var length: usize = 0;
        var ends: [16]usize = undefined;
        var end_count: usize = 0;
        var characters = std.mem.tokenizeScalar(u8, row, ' ');
        while (characters.next()) |character| {
            const joins = character[0] == '+';
            if (!joins and length != 0) {
                ends[end_count] = length;
                end_count += 1;
            }
            const cp = try std.fmt.parseInt(u21, character[@intFromBool(joins)..], 16);
            length += try std.unicode.wtf8Encode(cp, text[length..]);
        }
        ends[end_count] = length;
        end_count += 1;
        var iterator = WordIterator.init(text[0..length]);
        for (ends[0..end_count]) |end| {
            _ = iterator.next();
            if (iterator.pos == end) continue;
            wrong += 1;
            std.debug.print("{s}: a word ends at byte {d}, and not at {d}\n", .{ row, iterator.pos, end });
            break;
        }
    }
    try std.testing.expectEqual(@as(usize, 0), wrong);
    try std.testing.expect(count > 1500);
}

test "is_word_like: true for letters" {
    try std.testing.expect(isWordLike("Hello"));
    try std.testing.expect(isWordLike("世界"));
    try std.testing.expect(isWordLike("123"));
    try std.testing.expect(isWordLike("test123"));
}

test "is_word_like: false for non-words" {
    try std.testing.expect(!isWordLike(" "));
    try std.testing.expect(!isWordLike(","));
    try std.testing.expect(!isWordLike("!?"));
    try std.testing.expect(!isWordLike("..."));
}

test "word property: basic categories" {
    try std.testing.expectEqual(WordBreakProperty.CR, getWordBreakProperty('\r'));
    try std.testing.expectEqual(WordBreakProperty.LF, getWordBreakProperty('\n'));
    try std.testing.expectEqual(WordBreakProperty.ALetter, getWordBreakProperty('A'));
    try std.testing.expectEqual(WordBreakProperty.ALetter, getWordBreakProperty('z'));
    try std.testing.expectEqual(WordBreakProperty.Numeric, getWordBreakProperty('5'));
    try std.testing.expectEqual(WordBreakProperty.Single_Quote, getWordBreakProperty('\''));
    try std.testing.expectEqual(WordBreakProperty.WSegSpace, getWordBreakProperty(' '));
    try std.testing.expectEqual(WordBreakProperty.Katakana, getWordBreakProperty(0x30A2)); // ア
    try std.testing.expectEqual(WordBreakProperty.Hebrew_Letter, getWordBreakProperty(0x05D0)); // א
}

test "sd1 word iterator keeps Hangul syllables together and separates Latin" {
    for ([_][]const u8{ "희진DJ", "DJ희진" }, [_][2][]const u8{ .{ "희진", "DJ" }, .{ "DJ", "희진" } }) |text, expected| {
        var iter = WordIterator.init(text);
        for (expected) |segment| {
            try std.testing.expectEqualStrings(segment, iter.next().?);
            try std.testing.expect(isWordLike(segment));
        }
        try std.testing.expect(iter.next() == null);
    }
}

// UAX #29 WB3d/WB13a/WB13b and WordBreakProperty-18.0.0.txt.
// Row129 Q31: Chrome156, Firefox158 and Safari27 agreed on all ten
// q31seg.html probe strings on 2026-10-27 (tmp/probe-q31/RULING.md).
fn expectSd1WordSegments(text: []const u8, expected: []const []const u8) !void {
    var iter = WordIterator.init(text);
    for (expected) |segment| {
        try std.testing.expectEqualStrings(segment, iter.next() orelse return error.MissingSegment);
    }
    try std.testing.expect(iter.next() == null);
}

test "sd1 word property NNBSP is ExtendNumLet" {
    try std.testing.expectEqual(WordBreakProperty.ExtendNumLet, getWordBreakProperty(0x202F));
}

test "sd1 word property NBSP is Other" {
    try std.testing.expectEqual(WordBreakProperty.Other, getWordBreakProperty(0x00A0));
}

test "sd1 word property figure space is Other" {
    try std.testing.expectEqual(WordBreakProperty.Other, getWordBreakProperty(0x2007));
}

test "sd1 NNBSP joins adjacent words" {
    try expectSd1WordSegments("ab\u{202F}cd", &.{"ab\u{202F}cd"});
}

test "sd1 NBSP separates adjacent words" {
    try expectSd1WordSegments("ab\u{00A0}cd", &.{ "ab", "\u{00A0}", "cd" });
}

test "sd1 figure space separates adjacent words" {
    try expectSd1WordSegments("ab\u{2007}cd", &.{ "ab", "\u{2007}", "cd" });
}

test "sd1 WB3d does not join ASCII space with NBSP" {
    try expectSd1WordSegments("a \u{00A0}b", &.{ "a", " ", "\u{00A0}", "b" });
}

test "sd1 WB3d does not join ASCII space with figure space" {
    try expectSd1WordSegments("a \u{2007}b", &.{ "a", " ", "\u{2007}", "b" });
}

test "sd1 WB13b joins NNBSP to a following letter after ASCII space" {
    try expectSd1WordSegments("a \u{202F}b", &.{ "a", " ", "\u{202F}b" });
}

test "sd1 WB3d joins adjacent ASCII spaces" {
    try expectSd1WordSegments("a  b", &.{ "a", "  ", "b" });
}

test "sd1 WB3d joins adjacent EM spaces" {
    try expectSd1WordSegments("a\u{2003}\u{2003}b", &.{ "a", "\u{2003}\u{2003}", "b" });
}

test "sd1 WB999 separates adjacent NBSPs" {
    try expectSd1WordSegments("a\u{00A0}\u{00A0}b", &.{ "a", "\u{00A0}", "\u{00A0}", "b" });
}

test "sd1 WB3d joins ASCII space with EM space" {
    try expectSd1WordSegments("a \u{2003}b", &.{ "a", " \u{2003}", "b" });
}
