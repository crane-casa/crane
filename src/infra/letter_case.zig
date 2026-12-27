//! The letters that a text shows under `text-transform` (CSS Text 4 2.1), one after the other, for each who reads a text as it is shown: innerText,
//! the accessibility tree and the layout (GitHub #1512, #1513).
//!
//! The mappings are Unicode's full ones, with those of SpecialCasing.txt for the language of the text (unicode_case.zig). Two languages have rules
//! beside them ("these minimally include, but are not limited to", 2.1.1): Greek capitals have no accents, and a Dutch word that begins with "ij"
//! begins with two capitals.
//!
//! What a word is, is the browser's choice, and "[UAX29] is suggested (but not required) for determining such word boundaries" (2.1.1). Blink and
//! WebKit take ICU's words, which are UAX 29's (ComputedStyle::ApplyTextTransform; RenderText.cpp `capitalize`). Gecko takes the next letter after a
//! space or a punctuation mark, "Special-case: exclude ASCII apostrophe, for "Lowe's" etc." (nsLineBreaker::ShouldCapitalize). `WordState` is UAX 29
//! as ICU tailors it, as far as a letter with a case goes by it.

const std = @import("std");
const hot = @import("invariant").hot;
const unicode_case = @import("unicode_case.zig");

pub const Mapping = unicode_case.Mapping;

/// `text-transform`'s values that change the case.
pub const Case = enum(u8) { none, capitalize, uppercase, lowercase };

/// Where the words of a text begin: moved over it from its first letter on.
pub const WordState = struct {
    /// The last letter or number of the word that goes on.
    last: enum { none, letter, number, apart } = .none,
    /// Behind that letter came a mark that stands between two letters of a word, as in "don't".
    joined: bool = false,
    /// The word is an "i" until now (`isSecondCapital`).
    is_i: bool = false,

    const Class = @FieldType(WordState, "last");

    /// The word ends here, whatever comes.
    pub fn boundary(self: *WordState) void {
        self.* = .{};
    }

    /// Whether the letter `cp`, which comes next, is the first of a word.
    pub fn startsAt(self: WordState, cp: u21) bool {
        const class = classOf(cp);
        if (class == .none) return false;
        return switch (self.last) {
            .none => true,
            .apart => class != .apart,
            .letter, .number => class == .apart or self.joined and (self.last != .letter or class != .letter),
        };
    }

    /// Dutch: `cp`, which comes next, is the "j" of a word that begins with "ij", one letter of the language in two of the alphabet.
    fn isSecondCapital(self: WordState, cp: u21) bool {
        return self.is_i and cp == 'j';
    }

    pub fn step(self: *WordState, cp: u21) void {
        const class = classOf(cp);
        if (class != .none) {
            const is_i = (cp == 'i' or cp == 'I') and self.startsAt(cp);
            self.* = .{ .last = class, .is_i = is_i };
        } else if (joins(cp) and self.last == .letter and !self.joined) {
            self.joined = true;
            self.is_i = false;
        } else if (!goesOnOver(cp)) self.* = .{} else self.is_i = false;
    }

    /// `step` over each code point of `bytes` (WTF-8), read from its end: the last letter or number decides, or what ends a word behind it. One code
    /// point for nearly every text.
    pub fn advance(self: *WordState, bytes: []const u8) callconv(hot) void {
        if (bytes.len == 0) return;
        const byte = bytes[bytes.len - 1];
        // (A word that is one "i" is found by going over it.)
        if (byte < 0x80 and byte != '\'' and byte != '_' and byte != 'i' and byte != 'I') {
            self.* = .{ .last = classOf(byte) };
            return;
        }
        self.advanceBack(bytes);
    }

    noinline fn advanceBack(self: *WordState, bytes: []const u8) void {
        var end = bytes.len;
        var at = end;
        // Back to a place where a word begins or a letter stands that is not the first, and from there on.
        while (at > 0) {
            var start = at - 1;
            while (start > 0 and bytes[start] & 0xc0 == 0x80) start -= 1;
            // utf-8: read backwards, a character at a time; half of a surrogate pair is one, and what is none ends the walk
            const cp = std.unicode.wtf8Decode(bytes[start..at]) catch return;
            at = start;
            if (classOf(cp) != .none and cp != 'i' and cp != 'I') {
                self.* = .{ .last = classOf(cp) };
                break;
            }
            if (!joins(cp) and !goesOnOver(cp) and classOf(cp) == .none) {
                self.* = .{};
                break;
            }
            end = start;
        }
        while (end < bytes.len) {
            const length = std.unicode.utf8ByteSequenceLength(bytes[end]) catch return;
            // utf-8: the characters that the walk back stood at, forwards again
            self.step(std.unicode.wtf8Decode(bytes[end..][0..length]) catch return);
            end += length;
        }
    }

    /// What `cp` is in a word: `.none` for what is no letter and no number (CSS Text 4 1.4, "typographic letter unit"), and for a letter that only
    /// modifies the next one and has no case. Chrome 160 passes over those too, and `ʻokina` has a capital there; Firefox 162 and Safari 27.3 leave it small (docs/deviations.md).
    fn classOf(cp: u21) Class {
        if (cp < 0x80) return if (std.ascii.isDigit(@intCast(cp))) .number else if (std.ascii.isAlphabetic(@intCast(cp))) .letter else .none;
        if (!unicode_case.isLetterOrNumber(cp)) return .none;
        return switch (cp) {
            // No letter of an alphabet is in a word with these: the numbers that are signs of their own ("½ cup" written as one),
            0xB2, 0xB3, 0xB9, 0xBC...0xBE, 0x2070, 0x2074...0x2079, 0x2080...0x2089, 0x2150...0x215F, 0x2189, 0x2460...0x249B, 0x24EA...0x24FF, 0x2776...0x2793 => .apart,
            // ideographs, kana and the syllables of Korean.
            0x3005...0x3007, 0x3021...0x3029, 0x3031...0x3035, 0x3038...0x303B, 0x3041...0x3096, 0x309D...0x309F, 0x30A1...0x30FA, 0x30FC...0x30FF => .apart,
            0x3192...0x3195, 0x31F0...0x31FF, 0x3220...0x3229, 0x3248...0x324F, 0x3251...0x325F, 0x3280...0x3289, 0x32B1...0x32BF, 0x3400...0x4DBF => .apart,
            0x4E00...0x9FFF, 0xAC00...0xD7A3, 0xF900...0xFAD9, 0xFF66...0xFF9D, 0x20000...0x3FFFF => .apart,
            else => if (unicode_case.isCaseIgnorable(cp) and !unicode_case.isCased(cp)) .none else .letter,
        };
    }

    /// UAX 29's MidLetter, MidNumLet and Single_Quote: one of them between two letters ends no word (WB6, WB7). As ICU has them, which leaves out the
    /// full stop and the colon ("e.g." has two words).
    fn joins(cp: u21) bool {
        return switch (cp) {
            '\'', 0xB7, 0x387, 0x55F, 0x5F3, 0x5F4, 0x2018, 0x2019, 0x2024, 0x2027, 0xFE13, 0xFE52, 0xFF07 => true,
            else => false,
        };
    }

    /// Whether a word goes on over `cp`, which is no letter that has a capital: marks, format characters (WB4), connectors (WB13a, WB13b) and letters
    /// that modify. A zero width space ends a word: it is no format character there.
    fn goesOnOver(cp: u21) bool {
        if (cp < 0x80) return cp == '_';
        return cp != 0x200B and unicode_case.isWordCharacter(cp);
    }
};

/// What is shown for `points[index]` in a text in `language` (a BCP 47 tag, or ""). `word` is what came before it, and is moved over it.
pub fn shown(points: []const u21, index: usize, case: Case, language: []const u8, word: *WordState) Mapping {
    const cp = points[index];
    const before = word.*;
    word.step(cp);
    const mode: unicode_case.CaseMode = switch (case) {
        .none => return .identity(cp),
        .lowercase => .lower,
        .uppercase => if (isIn(language, "el")) return greekUpper(points, index) else .upper,
        .capitalize => if (before.startsAt(cp)) .title else {
            return .identity(if (before.isSecondCapital(cp) and isIn(language, "nl")) 'J' else cp);
        },
    };
    const mapping = unicode_case.map(points, index, mode, language);
    // "If lowercase, in titlecase": a letter that is a capital stays one, and the capital DZ is not made Dz.
    if (mode == .title and isUpper(points, index, language)) return .identity(cp);
    return mapping;
}

/// Whether `points[index]` is its own capital.
fn isUpper(points: []const u21, index: usize, language: []const u8) bool {
    const upper = unicode_case.map(points, index, .upper, language);
    return upper.len == 1 and upper.points[0] == points[index];
}

/// Whether `tag` is of the language whose subtag is `primary`.
fn isIn(tag: []const u8, primary: []const u8) bool {
    if (tag.len < primary.len or !std.ascii.eqlIgnoreCase(tag[0..primary.len], primary)) return false;
    return tag.len == primary.len or tag[primary.len] == '-' or tag[primary.len] == '_';
}

// ============================================================================
// Greek capitals (CSS Text 4 2.1.1: the language's own rules). As in ICU's GreekUpper::toUpper (common/ucasemap.cpp, Unicode License V3), which Blink
// and WebKit call, and in Gecko's GreekCasing:
// - a capital has neither an accent nor a breathing: ελλάδα is ΕΛΛΑΔΑ;
// - an iota or an upsilon keeps its dialytika, and has one where the accent before it said that the two are two sounds: μάιος is ΜΑΪΟΣ;
// - an iota that is written below comes after the letter: ᾳ is ΑΙ;
// - the word ή, "or", keeps its accent, for η is another word: Ή.
// ============================================================================

const Greek = struct {
    /// The capital, without anything on it.
    base: u21,
    accent: bool = false,
    dialytika: bool = false,
    iota: bool = false,
};

fn greekUpper(points: []const u21, index: usize) Mapping {
    const cp = points[index];
    if (isGreekMark(cp)) {
        // What stands on a letter went with it (below).
        const letter = letterUnder(points, index) orelse return .identity(cp);
        if (cp == 0x345) return .identity(0x399);
        if (cp == 0x308 and greekLetter(points[letter]).?.base != 0x399 and greekLetter(points[letter]).?.base != 0x3A5) return .identity(cp);
        return .{};
    }
    const letter = withMarks(points, index) orelse return unicode_case.map(points, index, .upper, "el");
    var out: Mapping = .identity(letter.base);
    if (letter.base == 0x397 and letter.accent and !letter.iota and isAlone(points, index)) {
        out.points[0] = 0x389;
    } else if (letter.base == 0x399 or letter.base == 0x3A5) {
        if (letter.dialytika or isAfterAccent(points, index)) out.points[0] = if (letter.base == 0x399) 0x3AA else 0x3AB;
    }
    // (One that is a combining mark is mapped where it stands.)
    if (greekLetter(cp).?.iota) {
        out.points[1] = 0x399;
        out.len = 2;
    }
    return out;
}

/// The Greek letter at `index` with the marks behind it. Null: it is none.
fn withMarks(points: []const u21, index: usize) ?Greek {
    var letter = greekLetter(points[index]) orelse return null;
    for (points[index + 1 ..]) |cp| {
        if (!isGreekMark(cp)) break;
        switch (cp) {
            0x300, 0x301, 0x342 => letter.accent = true,
            0x308 => letter.dialytika = true,
            0x345 => letter.iota = true,
            else => {},
        }
    }
    return letter;
}

/// Where the Greek letter is that the mark at `index` stands on.
fn letterUnder(points: []const u21, index: usize) ?usize {
    var at = index;
    while (at > 0) {
        at -= 1;
        if (isGreekMark(points[at])) continue;
        return if (greekLetter(points[at]) != null) at else null;
    }
    return null;
}

/// Whether the letter before the one at `index` is a vowel with an accent and no dialytika.
fn isAfterAccent(points: []const u21, index: usize) bool {
    if (index == 0) return false;
    const before = if (isGreekMark(points[index - 1])) letterUnder(points, index - 1) orelse return false else index - 1;
    const letter = withMarks(points, before) orelse return false;
    return letter.accent and !letter.dialytika;
}

/// Whether the letter at `index` is a word by itself.
fn isAlone(points: []const u21, index: usize) bool {
    var at = index;
    while (at > 0) {
        at -= 1;
        if (unicode_case.isCased(points[at])) return false;
        if (!unicode_case.isCaseIgnorable(points[at])) break;
    }
    for (points[index + 1 ..]) |cp| {
        if (unicode_case.isCaseIgnorable(cp)) continue;
        return !unicode_case.isCased(cp);
    }
    return true;
}

/// The combining marks of Greek: the accents, the breathings, the two lengths, the dialytika and the iota below.
fn isGreekMark(cp: u21) bool {
    return switch (cp) {
        0x300, 0x301, 0x304, 0x306, 0x308, 0x313, 0x314, 0x342, 0x343, 0x344, 0x345 => true,
        else => false,
    };
}

/// The letters of Greek and what is on them, by their canonical decompositions.
fn greekLetter(cp: u21) ?Greek {
    const vowels = [_]u21{ 0x391, 0x395, 0x397, 0x399, 0x39F, 0x3A5, 0x3A9 };
    return switch (cp) {
        0x391...0x3A1, 0x3A3...0x3A9 => .{ .base = cp },
        0x3B1...0x3C1, 0x3C3...0x3C9 => .{ .base = cp - 0x20 },
        0x3C2 => .{ .base = 0x3A3 },
        0x386, 0x3AC => .{ .base = 0x391, .accent = true },
        0x388...0x38A => .{ .base = vowels[cp - 0x388 + 1], .accent = true },
        0x3AD...0x3AF => .{ .base = vowels[cp - 0x3AD + 1], .accent = true },
        0x38C, 0x3CC => .{ .base = 0x39F, .accent = true },
        0x38E, 0x3CD => .{ .base = 0x3A5, .accent = true },
        0x38F, 0x3CE => .{ .base = 0x3A9, .accent = true },
        0x390 => .{ .base = 0x399, .accent = true, .dialytika = true },
        0x3B0 => .{ .base = 0x3A5, .accent = true, .dialytika = true },
        0x3AA, 0x3CA => .{ .base = 0x399, .dialytika = true },
        0x3AB, 0x3CB => .{ .base = 0x3A5, .dialytika = true },
        // With a breathing, and from the third of each eight on with an accent.
        0x1F00...0x1F15, 0x1F18...0x1F1D, 0x1F20...0x1F45, 0x1F48...0x1F4D, 0x1F50...0x1F57, 0x1F59, 0x1F5B, 0x1F5D, 0x1F5F...0x1F6F => .{ .base = vowels[(cp - 0x1F00) >> 4], .accent = cp & 7 >= 2 },
        0x1F70...0x1F7D => .{ .base = vowels[(cp - 0x1F70) >> 1], .accent = true },
        0x1F80...0x1FAF => .{ .base = vowels[([_]u8{ 0, 2, 6 })[(cp - 0x1F80) >> 4]], .accent = cp & 7 >= 2, .iota = true },
        0x1FB0, 0x1FB1, 0x1FB8, 0x1FB9 => .{ .base = 0x391 },
        0x1FB2, 0x1FB4, 0x1FB7 => .{ .base = 0x391, .accent = true, .iota = true },
        0x1FB3, 0x1FBC => .{ .base = 0x391, .iota = true },
        0x1FB6, 0x1FBA, 0x1FBB => .{ .base = 0x391, .accent = true },
        0x1FBE => .{ .base = 0x399 },
        0x1FC2, 0x1FC4, 0x1FC7 => .{ .base = 0x397, .accent = true, .iota = true },
        0x1FC3, 0x1FCC => .{ .base = 0x397, .iota = true },
        0x1FC6, 0x1FCA, 0x1FCB => .{ .base = 0x397, .accent = true },
        0x1FC8, 0x1FC9 => .{ .base = 0x395, .accent = true },
        0x1FD0, 0x1FD1, 0x1FD8, 0x1FD9 => .{ .base = 0x399 },
        0x1FD2, 0x1FD3, 0x1FD7 => .{ .base = 0x399, .accent = true, .dialytika = true },
        0x1FD6, 0x1FDA, 0x1FDB => .{ .base = 0x399, .accent = true },
        0x1FE0, 0x1FE1, 0x1FE8, 0x1FE9 => .{ .base = 0x3A5 },
        0x1FE2, 0x1FE3, 0x1FE7 => .{ .base = 0x3A5, .accent = true, .dialytika = true },
        0x1FE4, 0x1FE5, 0x1FEC => .{ .base = 0x3A1 },
        0x1FE6, 0x1FEA, 0x1FEB => .{ .base = 0x3A5, .accent = true },
        0x1FF2, 0x1FF4, 0x1FF7 => .{ .base = 0x3A9, .accent = true, .iota = true },
        0x1FF3, 0x1FFC => .{ .base = 0x3A9, .iota = true },
        0x1FF6, 0x1FFA, 0x1FFB => .{ .base = 0x3A9, .accent = true },
        0x1FF8, 0x1FF9 => .{ .base = 0x39F, .accent = true },
        else => null,
    };
}

const testing = std.testing;

fn expectShown(case: Case, language: []const u8, text: []const u8, expected: []const u8) !void {
    var points: std.ArrayList(u21) = .empty;
    defer points.deinit(testing.allocator);
    // utf-8: a test's own text
    var codepoints = (try std.unicode.Wtf8View.init(text)).iterator();
    while (codepoints.nextCodepoint()) |cp| try points.append(testing.allocator, cp);
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(testing.allocator);
    var word: WordState = .{};
    for (0..points.items.len) |i| {
        const mapping = shown(points.items, i, case, language, &word);
        for (mapping.points[0..mapping.len]) |cp| {
            var encoded: [4]u8 = undefined;
            try out.appendSlice(testing.allocator, encoded[0..try std.unicode.wtf8Encode(cp, &encoded)]);
        }
    }
    try testing.expectEqualStrings(expected, out.items);
}

test "a word goes on over an apostrophe between two letters, as in every browser" {
    // `innerText` was asked in Chrome 160, Firefox 162 and Safari 27.3's WebKit. What a word is differs, and the rows are UAX 29's words as ICU has them: Chrome's,
    // and WebKit's but for "e.g." and "a.b", whose second letter is small there. Firefox makes a word of no letter behind another sign than a space or a
    // punctuation mark (`mixed中文word`, `½cup`). The modifier letters of `ʻokina` are Chrome's alone: docs/deviations.md. A digraph that is a capital already
    // (`Ǆ`) stays so in Firefox and here: "if lowercase" (2.1); Chrome and WebKit have `ǅ`.
    const rows = [_][2][]const u8{
        .{ "don't stop", "Don't Stop" },
        .{ "o'neill d’or l'été", "O'neill D’or L'été" },
        .{ "state-of-the-art e.g. a.b", "State-Of-The-Art E.G. A.B" },
        .{ "x_y z user@example.com", "X_y Z User@Example.Com" },
        .{ "3d 1st 10:30am 3'b a'3b", "3d 1st 10:30am 3'B A'3b" },
        .{ "“quoted” 'tis (word) dogs' bone", "“Quoted” 'Tis (Word) Dogs' Bone" },
        .{ "a''b a'", "A''B A'" },
        .{ "foo·bar", "Foo·bar" },
        .{ "mixed中文word カナ한글x", "Mixed中文Word カナ한글X" },
        .{ "½cup x²y", "½Cup X²Y" },
        .{ "hello\u{200B}world soft\u{AD}hyphen a\u{A0}b", "Hello\u{200B}World Soft\u{AD}hyphen A\u{A0}B" },
        .{ "ʻokina ʼn", "ʻOkina ʼN" },
        .{ "ǆungla ßeta ﬁne Ǆ", "ǅungla Sseta Fine Ǆ" },
        .{ "e\u{301}a \u{308}b", "E\u{301}a \u{308}B" },
        // Its first letter, wherever in the word: "puts the first typographic letter unit of each word ... in titlecase" (2.1). WebKit leaves this one small.
        .{ "_foo", "_Foo" },
    };
    for (rows) |row| try expectShown(.capitalize, "", row[0], row[1]);
}

test "a text's place in its word read from its end is the one stepped through it" {
    const texts = [_][]const u8{ "", "ab", "ab ", "a_", "_", "i", " i", "ai", "i'", "ij", "a'", "'", "3'", "a''", "a'i", "\u{345}", "a\u{345}", "a'\u{301}", " \u{345}", "x 12", "\u{3b1}\u{3b2}", "a.", "中", "中'", "\xed\xa0\xbd", "\u{2170}", "ʻ", "a\u{200B}" };
    for ([_][]const u8{ "", "x", "x'", "3", "中", "i" }) |before| for (texts) |text| {
        errdefer std.debug.print("'{s}' after '{s}'\n", .{ text, before });
        var stepped: WordState = .{};
        for ([_][]const u8{ before, text }) |part| {
            // utf-8: a test's own text
            var points = (try std.unicode.Wtf8View.init(part)).iterator();
            while (points.nextCodepoint()) |cp| stepped.step(cp);
        }
        var read: WordState = .{};
        read.advance(before);
        read.advance(text);
        try testing.expectEqual(stepped, read);
    };
}

test "each language has its own capitals" {
    try expectShown(.uppercase, "", "straße ŉ ﬃ ᾳ ελλάδα", "STRASSE ʼN FFI ΑΙ ΕΛΛΆΔΑ");
    try expectShown(.uppercase, "tr", "istanbul ılık", "İSTANBUL ILIK");
    try expectShown(.lowercase, "tr", "ISPARTA İZMİR", "ısparta izmir");
    try expectShown(.lowercase, "lt", "Ì Į́ J́ Ĩ", "i̇̀ į̇́ j̇́ i̇̃");
    try expectShown(.capitalize, "nl", "ijsland ijzer íjs Ijs bijna ij jij", "IJsland IJzer Íjs IJs Bijna IJ Jij");
    try expectShown(.capitalize, "de", "ijsland", "Ijsland");
    try expectShown(.uppercase, "el-GR", "ελλάδα μάιος ή ἡ ἀρχή μαΐου ρωμαϊκός ᾳ", "ΕΛΛΑΔΑ ΜΑΪΟΣ Ή Η ΑΡΧΗ ΜΑΪΟΥ ΡΩΜΑΪΚΟΣ ΑΙ");
    // The same with combining marks.
    try expectShown(.uppercase, "el", "ελλα\u{301}δα μα\u{301}ιος η\u{301} α\u{345} ι\u{308}\u{301}", "ΕΛΛΑΔΑ ΜΑΪΟΣ Ή ΑΙ Ϊ");
    try expectShown(.uppercase, "el", "άι αί ήτοι ᾧ abc é", "ΑΪ ΑΙ ΗΤΟΙ ΩΙ ABC É");
    try expectShown(.lowercase, "el", "ΟΔΟΣ Σ", "οδος σ");
    try expectShown(.capitalize, "el", "άνθρωπος", "Άνθρωπος");
}
