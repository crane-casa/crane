//! Which legacy encoding a text is written in, guessed from the text and the top-level domain that it comes from: for a page that does not say it (HTML
//! 13.2.3.2, "determining the character encoding", step 8, which lets a browser look).
//!
//! It follows chardetng 1.0.0 (https://github.com/hsivonen/chardetng at 4a53a99e07e418ceb91e0049580e6bbcb2df0591), copyright Mozilla Foundation, Apache-2.0 or
//! MIT (taken here under MIT; THIRD_PARTY_NOTICES.md), step by step: src/lib.rs, `EncodingDetector` and its candidates, and src/tld.rs, which is in the public
//! domain, as the statistics in guess_data.zig are. Each function names the one that it follows.
//!
//! Every encoding is a candidate and reads the same bytes. A byte or a pair that it cannot have ends the candidate; every pair of letters gives points by how
//! common it is in the languages written in that encoding, and what no text has (Latin letters inside a Greek word, one small letter before capitals) takes
//! some away. Pairs of ASCII count nothing. The candidate with the most points is the guess.
//!
//! Why this one and not compact_enc_det (Apache-2.0), measured on December 30, 2026: of the 75 pages of the web tests' encoding-detection/ it has 75 right and
//! the other 57; of 3,928 pieces of the Universal Declaration of Human Rights in 37 languages, 3,781 and 3,657; its tables are 28 KB and 137 KB. It is weaker
//! at Lithuanian, Croatian and Hungarian where the top-level domain says nothing.
//!
//! Where this departs from chardetng, all four for a browser that never loads a page a second time:
//! - It reads `window` bytes and no more. A KB of text costs up to a million instructions, and beyond the first KB the answer hardly changes (4 of those 3,928
//!   pieces).
//! - UTF-8 is never the answer, nor another encoding for what is valid UTF-8: null. A page that says nothing and is read right would be one that its author
//!   sees right in this browser alone. (chardetng leaves that to its caller, `Utf8Detection`, and answers with the top-level domain's encoding.)
//! - ISO-2022-JP is never the answer: its escapes turn ASCII, the letters of a script too, into other characters, and back. (`Iso2022JpDetection::Deny`, which
//!   chardetng advises for browsers.)
//! - Text without a byte above 0x7F has no answer: null, not the top-level domain's encoding.

const std = @import("std");
const encodings = @import("encoding.zig");
const data = @import("guess_data.zig");
pub const countAsciiPrefix = @import("utf8/ascii.zig").countAsciiPrefix;
const utf8Prefix = @import("utf8/simd_validation.zig").utf8PrefixLength;
const gb18030 = @import("chinese/gb18030.zig");
const big5 = @import("chinese/big5.zig");
const shift_jis = @import("japanese/shift_jis.zig");
const euc_jp = @import("japanese/euc_jp.zig");
const euc_kr = @import("korean/euc_kr.zig");

const Encoding = encodings.Encoding;

/// How many bytes are read, from the first one that is not ASCII on.
pub const window = 1024;

/// The encoding that `bytes`, a text from its start, are most likely in, or null: they are ASCII, or UTF-8. `complete`: nothing comes after them. `tld`: the
/// last label of the host that they come from, in lower case and ASCII ("ru", "xn--p1ai"); null where there is none.
///
/// `EncodingDetector::feed` and `guess`.
pub fn guess(bytes: []const u8, complete: bool, tld: ?[]const u8) ?*const Encoding {
    const first = countAsciiPrefix(bytes);
    if (first == bytes.len) return null;
    const end = @min(bytes.len, first + window);
    const last = complete and end == bytes.len;
    if (startsAsUtf8(bytes[first..end], last)) return null;
    // Two bytes of what is before: "n.º" is said by its "n.".
    const text = bytes[first -| 2..end];

    var results: std.EnumArray(Candidate, ?Result) = undefined;
    // Punctuation in the order of reading, up to the byte that windows-1255 does not have where there is one.
    var in_reading_order: u32 = 0;
    for (std.enums.values(Candidate)) |candidate| {
        const read = candidate.read(text, last);
        if (candidate == .logical) in_reading_order = read.?.plausible_punctuation;
        results.set(candidate, if (read) |result| if (result.broken) null else result else null);
    }

    var domain: Domain = if (tld) |label| domainOf(label) else .generic;
    // Whether the text can be in one of the encodings of its domain; the others lose most of their points then.
    var expected = false;
    if (domain != .generic) {
        for (ordinary) |candidate| {
            if (results.get(candidate) != null and domain.native().contains(candidate)) expected = true;
        }
    }
    if (!expected) {
        const other: ?struct { Candidate, Domain } = switch (domain) {
            .simplified => .{ .big5, .traditional },
            .traditional => .{ .gbk, .simplified },
            .central_windows => .{ .central_iso, .central_iso },
            .central_iso => .{ .central_windows, .central_windows },
            else => null,
        };
        if (other) |flipped| if (results.get(flipped[0]) != null) {
            domain = flipped[1];
            expected = true;
        };
    }

    // (The domain's own before a flip.)
    var best = (if (tld) |label| domainOf(label) else Domain.generic).default();
    var most: i64 = 0;
    for (ordinary) |candidate| {
        const points = scoreIn(candidate, results.get(candidate), domain, expected) orelse continue;
        if (points > most) {
            most = points;
            best = candidate;
        }
    }
    // Hebrew in the order of the page, not of reading: the punctuation is on the other side of the words.
    if (scoreIn(.visual, results.get(.visual), domain, expected)) |points| {
        if ((points > most or best == .logical) and results.get(.visual).?.plausible_punctuation > in_reading_order) best = .visual;
    }
    return best.encoding();
}

/// Whether `bytes` are UTF-8 so far: valid, but for a character that is cut off at the end where more comes (not `complete`).
pub fn startsAsUtf8(bytes: []const u8, complete: bool) bool {
    const valid = utf8Prefix(bytes);
    if (valid == bytes.len) return true;
    if (complete) return false;
    const rest = bytes[valid..];
    if (rest.len >= 4) return false;
    // The rest is the start of a character if some end makes it one.
    var whole: [4]u8 = undefined;
    @memcpy(whole[0..rest.len], rest);
    for ([_]u8{ 0x80, 0x90, 0xA0 }) |second| {
        @memset(whole[rest.len..], 0x80);
        if (rest.len == 1) whole[1] = second;
        if (utf8Prefix(&whole) > rest.len) return true;
    }
    return false;
}

// =============================================================================
// The candidates
// =============================================================================

/// What a candidate makes of a text that it can be the encoding of.
const Result = struct {
    score: i64 = 0,
    /// The longest run of its own letters.
    longest_word: u32 = 0,
    /// Hebrew: how many marks of punctuation are where the order of the letters has them.
    plausible_punctuation: u32 = 0,
    /// The encoding does not have one of the bytes; the rest is as far as it came.
    broken: bool = false,
};

/// In chardetng's order: of two with the same points the first is taken.
const Candidate = enum {
    visual,
    gbk,
    euc_jp,
    euc_kr,
    shift_jis,
    big5,
    western,
    cyrillic_windows,
    central_windows,
    central_iso,
    arabic_windows,
    icelandic,
    turkish,
    thai,
    logical,
    greek_windows,
    greek_iso,
    baltic_windows,
    baltic_iso13,
    cyrillic_koi,
    cyrillic_ibm,
    arabic_iso,
    vietnamese,
    baltic_iso4,
    cyrillic_iso,

    fn encoding(self: Candidate) *const Encoding {
        return switch (self) {
            .visual => &encodings.ISO_8859_8,
            .gbk => &encodings.GBK,
            .euc_jp => &encodings.EUC_JP,
            .euc_kr => &encodings.EUC_KR,
            .shift_jis => &encodings.SHIFT_JIS,
            .big5 => &encodings.BIG5,
            .western, .icelandic => &encodings.WINDOWS_1252,
            .cyrillic_windows => &encodings.WINDOWS_1251,
            .central_windows => &encodings.WINDOWS_1250,
            .central_iso => &encodings.ISO_8859_2,
            .arabic_windows => &encodings.WINDOWS_1256,
            .turkish => &encodings.WINDOWS_1254,
            .thai => &encodings.WINDOWS_874,
            .logical => &encodings.WINDOWS_1255,
            .greek_windows => &encodings.WINDOWS_1253,
            .greek_iso => &encodings.ISO_8859_7,
            .baltic_windows => &encodings.WINDOWS_1257,
            .baltic_iso13 => &encodings.ISO_8859_13,
            .cyrillic_koi => &encodings.KOI8_U,
            .cyrillic_ibm => &encodings.IBM866,
            .arabic_iso => &encodings.ISO_8859_6,
            .vietnamese => &encodings.WINDOWS_1258,
            .baltic_iso4 => &encodings.ISO_8859_4,
            .cyrillic_iso => &encodings.ISO_8859_5,
        };
    }

    /// The points of `text`, or null: it cannot be in this encoding. (`EncodingDetector::new` has what each candidate is read as.)
    fn read(self: Candidate, text: []const u8, last: bool) ?Result {
        return switch (self) {
            .visual => readWords(.visual, &.{ .upper = data.iso_8859_8, .language = .hebrew }, text, last),
            .gbk => readGbk(text, last),
            .euc_jp => readEucJp(text, last),
            .euc_kr => readEucKr(text, last),
            .shift_jis => readShiftJis(text, last),
            .big5 => readBig5(text, last),
            .western => readLatin(true, &.{ .upper = data.windows_1252, .language = .western }, text, last),
            .cyrillic_windows => readCased(.other, &.{ .upper = data.windows_1251, .language = .cyrillic }, text, last),
            .central_windows => readLatin(false, &.{ .upper = data.windows_1250, .language = .central }, text, last),
            .central_iso => readLatin(false, &.{ .upper = data.iso_8859_2, .language = .central }, text, last),
            .arabic_windows => readWords(.arabic_french, &.{ .upper = data.windows_1256, .language = .arabic }, text, last),
            .icelandic => readLatin(false, &.{ .upper = data.windows_1252_icelandic, .language = .icelandic }, text, last),
            .turkish => readLatin(false, &.{ .upper = data.windows_1254, .language = .turkish }, text, last),
            .thai => readWords(.caseless, &.{ .upper = data.windows_874, .language = .thai }, text, last),
            .logical => readWords(.logical, &.{ .upper = data.windows_1255, .language = .hebrew }, text, last),
            .greek_windows => readCased(.other, &.{ .upper = data.windows_1253, .language = .greek }, text, last),
            .greek_iso => readCased(.other, &.{ .upper = data.iso_8859_7, .language = .greek }, text, last),
            .baltic_windows => readLatin(false, &.{ .upper = data.windows_1257, .language = .baltic }, text, last),
            .baltic_iso13 => readLatin(false, &.{ .upper = data.iso_8859_13, .language = .baltic }, text, last),
            .cyrillic_koi => readCased(.koi8_u, &.{ .upper = data.koi8_u, .language = .cyrillic }, text, last),
            .cyrillic_ibm => readCased(.ibm866, &.{ .upper = data.ibm866, .language = .cyrillic }, text, last),
            .arabic_iso => readWords(.caseless, &.{ .upper = data.iso_8859_6, .language = .arabic }, text, last),
            .vietnamese => readLatin(false, &.{ .upper = data.windows_1258, .language = .vietnamese }, text, last),
            .baltic_iso4 => readLatin(false, &.{ .upper = data.iso_8859_4, .language = .baltic }, text, last),
            .cyrillic_iso => readCased(.other, &.{ .upper = data.iso_8859_5, .language = .cyrillic }, text, last),
        };
    }
};

const Candidates = std.EnumSet(Candidate);

/// All but `visual`, which is asked for by its punctuation alone.
const ordinary = std.enums.values(Candidate)[1..];

/// `Candidate::score`.
fn scoreIn(candidate: Candidate, result: ?Result, domain: Domain, expected: bool) ?i64 {
    const read = result orelse return null;
    // One letter is no word.
    switch (candidate) {
        .cyrillic_windows, .cyrillic_koi, .cyrillic_ibm, .cyrillic_iso, .greek_windows, .greek_iso => if (read.longest_word < 2) return null,
        .thai, .arabic_iso, .arabic_windows, .logical, .visual => if (read.longest_word < 2 and !domain.native().contains(candidate)) return null,
        else => {},
    }
    if (domain == .generic) return read.score;
    if (candidate == domain.default()) return read.score + 1;
    if (domain.native().contains(candidate) or !expected) return read.score;
    // `score_adjustment`: where the text can be in the domain's own encoding, another has to be better by a margin, or is out.
    if (read.score < 1) return read.score;
    if (domain.excluded().contains(candidate)) return 0;
    return read.score - (@divTrunc(read.score, 50) + 60);
}

// =============================================================================
// The encodings of one byte a character
// =============================================================================

const latin_adjacency_penalty = -50;
const implausibility_penalty = -220;
const ordinal_bonus = 300;
/// (That of " Š " in ISO-8859-2.)
const copyright_bonus = 222;
const implausible_latin_case_transition_penalty = -180;
const non_latin_capitalization_bonus = 40;
const non_latin_all_caps_penalty = -40;
const non_latin_mixed_case_penalty = -20;

/// The class of an ASCII letter in a script that is not Latin.
const latin_letter = 1;
/// The class of ASCII's digits.
const ascii_digit = 100;
/// In windows-1256: U+200C ZERO WIDTH NON-JOINER, which is space-like.
const zwnj = 2;

/// The languages of an encoding: how likely one class of byte is after another, and how many classes of letters are ASCII's and not.
const Language = enum {
    vietnamese,
    central,
    cyrillic,
    western,
    icelandic,
    greek,
    turkish,
    hebrew,
    arabic,
    baltic,
    thai,

    fn classes(self: Language) struct { u8, u8 } {
        return switch (self) {
            .vietnamese => .{ 27, 25 },
            .central => .{ 27, 41 },
            .cyrillic => .{ 2, 44 },
            .western => .{ 27, 32 },
            .icelandic => .{ 27, 13 },
            .greek => .{ 2, 35 },
            .turkish => .{ 26, 13 },
            .hebrew => .{ 2, 34 },
            .arabic => .{ 2, 51 },
            .baltic => .{ 27, 19 },
            .thai => .{ 2, 70 },
        };
    }

    fn lower(self: Language) *const [128]u8 {
        return switch (self) {
            .vietnamese, .central, .western, .icelandic, .baltic => data.latin_ascii,
            .turkish => data.turkish_ascii,
            .cyrillic, .greek, .hebrew, .arabic, .thai => data.non_latin_ascii,
        };
    }

    fn probabilities(self: Language) []const u8 {
        return switch (self) {
            inline else => |language| @field(data, @tagName(language)),
        };
    }

    /// The points of a byte of class `current` behind one of class `previous`. (`SingleByteData::score`; `arabic`: windows-1256.)
    fn score(comptime self: Language, comptime arabic: bool, current: u8, previous: u8) i32 {
        const ascii, const non_ascii = comptime self.classes();
        const stored = ascii + non_ascii;
        if (current < stored and previous < stored) {
            // `compute_index`: pairs of ASCII are not in the table.
            const index: usize = if (current >= ascii)
                @as(usize, ascii) * non_ascii + @as(usize, stored) * (current - ascii) + previous
            else if (previous >= ascii)
                @as(usize, current) * non_ascii + previous - ascii
            else
                return 0;
            const points = (comptime self.probabilities())[index];
            return if (points == 255) implausibility_penalty else points;
        }
        if (current >= stored and previous >= stored) return if (current == ascii_digit or previous == ascii_digit) 0 else implausibility_penalty;
        // One is a letter or a space, the other a sign with a rule: beside which letters it can be.
        const letter = @min(current, previous);
        const sign = @max(current, previous) - stored;
        if (letter == 0 or (arabic and letter == zwnj)) return 0;
        const plausible = switch (sign) {
            0 => true,
            1 => false,
            2 => previous < stored, // not before a letter
            3 => current < stored, // not after one
            4 => letter >= ascii, // beside letters that are not ASCII
            5 => letter < ascii, // beside those that are
            else => true, // a digit
        };
        return if (plausible) 0 else implausibility_penalty;
    }

    fn isLetter(comptime self: Language, class: u8, comptime above: u8) bool {
        const ascii, const non_ascii = comptime self.classes();
        return class > above and class < ascii + non_ascii;
    }
};

/// `SingleByteData`: an encoding of one byte a character, by the classes of its bytes above 0x7F.
const SingleByte = struct {
    upper: *const [128]u8,
    language: Language,
};

/// The bytes of a text and, where it is whole, a space behind it.
const Bytes = struct {
    text: []const u8,
    last: bool,
    at: usize = 0,

    fn next(self: *Bytes) ?u8 {
        defer self.at += 1;
        if (self.at < self.text.len) return self.text[self.at];
        return if (self.at == self.text.len and self.last) ' ' else null;
    }
};

const LatinCase = enum { space, upper, lower, all_caps };

/// `LatinCandidate`: an alphabet that shares ASCII's letters.
fn readLatin(comptime windows_1252: bool, comptime encoding: *const SingleByte, text: []const u8, last: bool) ?Result {
    const language = comptime encoding.language;
    const lower = comptime language.lower();
    var score: i32 = 0;
    var previous: u8 = 0;
    var case: LatinCase = .space;
    // How many bytes before this one are not ASCII.
    var non_ascii_before: u32 = 0;
    var ordinal: Ordinal = .space;
    var bytes: Bytes = .{ .text = text, .last = last };
    while (bytes.next()) |byte| {
        const ascii = byte < 0x80;
        const class = if (ascii) lower[byte] else encoding.upper[byte - 0x80];
        if (class == 255) return null;
        const caseless = class & 0x7F;
        const ascii_pair = non_ascii_before == 0 and ascii;

        score += switch (non_ascii_before) {
            0, 1, 2 => 0,
            3 => -5,
            4 => -20,
            else => -200,
        };

        if (!language.isLetter(caseless, 0)) {
            case = .space;
        } else if (class >> 7 == 0) {
            // A small letter behind two capitals: keeps windows-1250 from being taken for windows-1252 (byte 0x9F).
            if (case == .all_caps and !ascii_pair) score += implausible_latin_case_transition_penalty;
            case = .lower;
        } else switch (case) {
            .space => case = .upper,
            .upper, .all_caps => case = .all_caps,
            .lower => {
                if (!ascii_pair) score += implausible_latin_case_transition_penalty;
                case = .upper;
            },
        }

        // What is space-like need not be ASCII. Beside ASCII it counts nothing either: else an English "I’" would be Turkish.
        const as_good_as_ascii = ascii_pair or (ascii and previous == 0) or (caseless == 0 and non_ascii_before == 0);
        if (!as_good_as_ascii) score += language.score(false, caseless, previous);

        if (windows_1252) score += ordinal.next(byte, caseless);

        non_ascii_before = if (ascii) 0 else non_ascii_before + 1;
        previous = caseless;
    }
    return .{ .score = score };
}

/// `OrdinalState`: the signs º and ª of Spanish and Italian, and ©, which pairs of letters do not tell apart from the letters of other alphabets. It gives points
/// for " º ", " ª ", ".º ", "n.º1", " Mª ", " Dª ", " Nª ", " Sª ", " 3º ", " Xº ", " Nº1", " Nº " and " © ".
const Ordinal = enum {
    other,
    space,
    period_after_n,
    expecting_space,
    expecting_space_undo,
    expecting_space_or_digit,
    expecting_space_or_digit_undo,
    upper_n,
    lower_n,
    feminine_start,
    digit,
    roman,
    copyright,

    fn next(self: *Ordinal, byte: u8, class: u8) i32 {
        const space = class == 0;
        const digit = class == ascii_digit;
        const roman = class == 9 or class == 22 or class == 24; // I, V, X
        const feminine = byte == 0xAA;
        const masculine = byte == 0xBA;
        var points: i32 = 0;
        // (Undone: the points that the pair of a letter and the sign has cost.)
        const undone = ordinal_bonus - implausibility_penalty;
        const to: Ordinal = switch (self.*) {
            .other => if (space) .space else .other,
            .space => if (space)
                .space
            else if (feminine or masculine)
                .expecting_space
            else switch (byte) {
                'M', 'D', 'S' => .feminine_start,
                'N' => .upper_n,
                'n' => .lower_n,
                else => if (digit) .digit else if (roman) .roman else if (byte == 0xA9) .copyright else .other,
            },
            .expecting_space, .expecting_space_undo => blk: {
                if (!space) break :blk .other;
                points = if (self.* == .expecting_space) ordinal_bonus else undone;
                break :blk .space;
            },
            .expecting_space_or_digit, .expecting_space_or_digit_undo => blk: {
                if (!space and !digit) break :blk .other;
                points = if (self.* == .expecting_space_or_digit) ordinal_bonus else undone;
                break :blk if (space) .space else .other;
            },
            .upper_n => if (feminine) .expecting_space_undo else if (masculine) .expecting_space_or_digit_undo else if (byte == '.') .period_after_n else if (space) .space else .other,
            .lower_n => if (masculine) .expecting_space_or_digit_undo else if (byte == '.') .period_after_n else if (space) .space else .other,
            .feminine_start => if (feminine) .expecting_space_undo else if (space) .space else .other,
            .digit => if (feminine or masculine) .expecting_space else if (space) .space else if (digit) .digit else .other,
            .roman => if (feminine or masculine) .expecting_space_undo else if (space) .space else if (roman) .roman else .other,
            .period_after_n => if (masculine) .expecting_space_or_digit else if (space) .space else .other,
            .copyright => blk: {
                if (!space) break :blk .other;
                points = copyright_bonus;
                break :blk .space;
            },
        };
        self.* = to;
        return points;
    }
};

const WordCase = enum { space, upper, lower, upper_lower, all_caps, mix };

/// `NonLatinCasedCandidate`: Cyrillic and Greek. The case of a whole word gives points or takes them: it keeps Greek from being taken for Cyrillic.
fn readCased(comptime kind: enum { koi8_u, ibm866, other }, comptime encoding: *const SingleByte, text: []const u8, last: bool) ?Result {
    const language = comptime encoding.language;
    const lower = comptime language.lower();
    var score: i32 = 0;
    var previous: u8 = 0;
    var case: WordCase = .space;
    var ascii_before = true;
    var word: u32 = 0;
    var longest: u32 = 0;
    var a0_before = false;
    var bytes: Bytes = .{ .text = text, .last = last };
    while (bytes.next()) |byte| {
        const ascii = byte < 0x80;
        const class = if (ascii) lower[byte] else encoding.upper[byte - 0x80];
        if (class == 255) return null;
        const caseless = class & 0x7F;
        const letter = language.isLetter(caseless, 1);

        if (caseless == latin_letter) {
            case = .mix;
        } else if (!letter) {
            switch (case) {
                .space, .upper, .lower => {},
                .upper_lower => score += non_latin_capitalization_bonus,
                .all_caps => if (kind == .koi8_u) {
                    score += non_latin_all_caps_penalty;
                },
                .mix => score += non_latin_mixed_case_penalty * @as(i32, @intCast(word)),
            }
            case = .space;
        } else if (class >> 7 == 0) {
            case = switch (case) {
                .space => .lower,
                .upper => .upper_lower,
                .all_caps => .mix,
                .lower, .upper_lower, .mix => case,
            };
        } else {
            case = switch (case) {
                .space => .upper,
                .upper => .all_caps,
                .lower, .upper_lower => .mix,
                .all_caps, .mix => case,
            };
        }

        if (letter) word += 1 else {
            longest = @max(longest, word);
            word = 0;
        }

        const a0 = byte == 0xA0;
        if (!(ascii_before and ascii)) {
            // 0xA0 is the space that does not break in most encodings: beside another, or a space, it gives IBM866 nothing.
            const spaces = kind == .ibm866 and ((a0 and (a0_before or previous == 0)) or (caseless == 0 and a0_before));
            if (!spaces) score += language.score(false, caseless, previous);
            if ((previous == latin_letter and letter) or (caseless == latin_letter and language.isLetter(previous, 1))) score += latin_adjacency_penalty;
        }
        ascii_before = ascii;
        previous = caseless;
        a0_before = a0;
    }
    return .{ .score = score, .longest_word = longest };
}

/// `CaselessCandidate`, `ArabicFrenchCandidate` (windows-1256, which has the letters of French too, with their case), and the two orders of Hebrew,
/// `LogicalCandidate` and `VisualCandidate`.
fn readWords(comptime kind: enum { caseless, arabic_french, logical, visual }, comptime encoding: *const SingleByte, text: []const u8, last: bool) ?Result {
    const language = comptime encoding.language;
    const lower = comptime language.lower();
    const arabic = kind == .arabic_french;
    // The classes up to this one are not letters of the script.
    const above: u8 = if (arabic) zwnj else 1;
    var result: Result = .{};
    var score: i32 = 0;
    var previous: u8 = 0;
    var case: LatinCase = .space;
    var ascii_before = true;
    var punctuation_before = false;
    var word: u32 = 0;
    var bytes: Bytes = .{ .text = text, .last = last };
    while (bytes.next()) |byte| {
        const ascii = byte < 0x80;
        const class = if (ascii) lower[byte] else encoding.upper[byte - 0x80];
        if (class == 255) {
            result.broken = true;
            return result;
        }
        const caseless = class & 0x7F;
        const ascii_pair = ascii_before and ascii;

        if (arabic) {
            if (caseless != latin_letter) {
                case = .space;
            } else if (class >> 7 == 0) {
                if (case == .all_caps and !ascii_pair) score += implausible_latin_case_transition_penalty;
                case = .lower;
            } else switch (case) {
                .space => case = .upper,
                .upper, .all_caps => case = .all_caps,
                .lower => {
                    if (!ascii_pair) score += implausible_latin_case_transition_penalty;
                    case = .upper;
                },
            }
        }

        const letter = language.isLetter(caseless, above);
        if (letter) word += 1 else {
            result.longest_word = @max(result.longest_word, word);
            word = 0;
        }

        const punctuation = caseless == 0 and switch (byte) {
            '.', ',', ':', ';', '?', '!' => true,
            else => false,
        };
        if (!ascii_pair) {
            score += language.score(arabic, caseless, previous);
            const letter_before = language.isLetter(previous, above);
            switch (kind) {
                .logical => if (punctuation and letter_before) {
                    result.plausible_punctuation += 1;
                },
                .visual => if (letter and punctuation_before) {
                    result.plausible_punctuation += 1;
                },
                else => {},
            }
            if ((previous == latin_letter and letter) or (caseless == latin_letter and letter_before)) score += latin_adjacency_penalty;
        }
        ascii_before = ascii;
        previous = caseless;
        punctuation_before = punctuation;
    }
    result.score = score;
    return result;
}

// =============================================================================
// The encodings of Chinese, Japanese and Korean
// =============================================================================

const cjk_base = 41;
const cjk_secondary = 20;
const shift_jis_per_kana = 20;
const shift_jis_initial_half_width_penalty = -75;
const half_width_score = 1;
const half_width_voicing_score = 10;
const shift_jis_pua_penalty = -(cjk_base * 10);
const shift_jis_extension_penalty = shift_jis_pua_penalty * 2;
const euc_jp_per_kana = cjk_base + cjk_base / 3;
const euc_jp_per_near_obsolete_kana = cjk_base - 1;
const euc_jp_per_other_kanji = cjk_secondary / 4;
const euc_jp_initial_kana_penalty = -(cjk_base / 3 + 1);
const euc_jp_extension_penalty = -(cjk_base * 50);
const big5_pua_penalty = -(cjk_base * 30);
const big5_single_byte_extension_penalty = -(cjk_base * 40);
const euc_kr_per_euc_hangul = cjk_base + 1;
const euc_kr_per_non_euc_hangul = cjk_secondary / 5;
const euc_kr_per_hanja = cjk_secondary / 2;
const euc_kr_hanja_after_hangul_penalty = -(cjk_base * 10);
const euc_kr_long_word_penalty = -6;
const euc_kr_pua_penalty = gbk_pua_penalty - 1;
const euc_kr_mac_korean_penalty = euc_kr_pua_penalty * 2;
const gbk_per_non_euc = cjk_secondary / 4;
const gbk_pua_penalty = -(cjk_base * 10);
const gbk_single_byte_extension_penalty = gbk_pua_penalty * 4;
const cjk_latin_adjacency_penalty = -cjk_base;
const cj_punctuation = cjk_base / 2;
const cjk_other = cjk_secondary / 4;

/// What stands before a character.
const Before = enum { ascii_letter, cj, hangul, hanja, other };

fn isAsciiLetter(point: u21) bool {
    return switch (point) {
        'a'...'z', 'A'...'Z' => true,
        else => false,
    };
}

/// `cjk_extra_score`: the commonest characters give up to eight points more.
fn commonness(point: u21, table: *const [128]u16) i32 {
    const at = std.mem.indexOfScalar(u16, table, @intCast(point)) orelse return 0;
    return @intCast((128 - at) / 16);
}

/// A lead byte that is a letter or a quote in windows-125x too (Shift_JIS and Big5; `problematic_lead`).
fn problematicLead(byte: u8) bool {
    return switch (byte) {
        0x91...0x97, 0x9A, 0x8A, 0x9B, 0x8B, 0x9E, 0x8E, 0xB0 => true,
        else => false,
    };
}

/// The same for GBK and EUC-KR. (`more_problematic_lead`)
fn moreProblematicLead(byte: u8) bool {
    return problematicLead(byte) or switch (byte) {
        0x82, 0x84, 0x85, 0xA0 => true,
        else => false,
    };
}

/// Points, and those of a first character whose lead byte is doubtful: they count when one more character of the script comes, not when ASCII does.
const Points = struct {
    sum: i32 = 0,
    pending: ?i32 = null,

    fn take(self: *Points) void {
        if (self.pending) |points| self.sum += points;
        self.pending = null;
    }

    fn drop(self: *Points) void {
        self.pending = null;
    }

    /// `maybe_set_as_pending`
    fn add(self: *Points, points: i32, doubtful: bool) void {
        if (doubtful) self.pending = points else self.sum += points;
    }
};

/// U+3000, U+3001, U+3002 and the parentheses, which Korean text has not. With `chinese`: the signs that Japanese has not.
fn isCjPunctuation(point: u21, chinese: bool) bool {
    return switch (point) {
        0x3000, 0x3001, 0x3002, 0xFF08, 0xFF09 => true,
        0xFF01, 0xFF0C, 0xFF1B, 0xFF1F => chinese,
        else => false,
    };
}

/// `GbkCandidate`
fn readGbk(text: []const u8, last: bool) ?Result {
    var points: Points = .{};
    var before: Before = .other;
    var byte_before: u8 = 0;
    var decoder: gb18030.Decoder = .{ .is_gbk = true };
    for (text) |byte| {
        const alone = decoder.gb18030_first == 0 or decoder.gb18030_second != 0;
        if (decoder.decode(byte)) |decoded| {
            if (decoded) |point| {
                const adjacency: i32 = if (before == .ascii_letter) cjk_latin_adjacency_penalty else 0;
                if (isAsciiLetter(point)) {
                    points.drop();
                    if (before == .cj) points.sum += cjk_latin_adjacency_penalty;
                    before = .ascii_letter;
                } else if (point < 0x80) {
                    points.drop();
                    before = .other;
                } else if (point == 0x20AC) {
                    points.drop();
                    before = .other;
                } else if (point >= 0x4E00 and point <= 0x9FA5) {
                    points.take();
                    if (byte >= 0xA1 and byte <= 0xFE) {
                        points.sum += switch (byte_before) {
                            0xA1...0xD7 => cjk_base + commonness(point, &data.frequent_simplified),
                            0xD8...0xFE => cjk_secondary,
                            else => gbk_per_non_euc,
                        };
                    } else points.add(gbk_per_non_euc, before != .cj and moreProblematicLead(byte_before));
                    points.sum += adjacency;
                    before = .cj;
                } else if ((point >= 0x3400 and point < 0xA000) or (point >= 0xF900 and point < 0xFB00)) {
                    points.take();
                    points.sum += adjacency;
                    before = .cj;
                } else if (point >= 0xE000 and point < 0xF900) {
                    points.take();
                    switch (point) {
                        // Those that GB18030 has in the private use area for ideographs.
                        0xE78D...0xE796, 0xE816...0xE818, 0xE81E, 0xE826, 0xE82B, 0xE82C, 0xE831, 0xE832, 0xE83B, 0xE843, 0xE854, 0xE855, 0xE864 => {
                            points.sum += gbk_per_non_euc + adjacency;
                            before = .cj;
                        },
                        else => {
                            points.sum += gbk_pua_penalty;
                            before = .other;
                        },
                    }
                } else if (point >= 0x10000) {
                    points.take();
                    if (point >= 0xF0000) {
                        points.sum += gbk_pua_penalty;
                        before = .other;
                    } else if (point < 0x30000) {
                        points.sum += gbk_per_non_euc + adjacency;
                        before = .cj;
                    } else {
                        points.sum += cjk_other;
                        before = .other;
                    }
                } else {
                    points.take();
                    points.sum += if (isCjPunctuation(point, true)) cj_punctuation else cjk_other;
                    before = .other;
                }
            }
        } else |_| {
            decoder = .{ .is_gbk = true };
            points.drop();
            if ((byte_before == 0xA0 or byte_before == 0xFE or byte_before == 0xFD) and (byte < 0x80 or byte == 0xFF)) {
                // A sign of one byte that Mac OS has where GBK has a lead byte.
                points.sum += gbk_single_byte_extension_penalty;
                if (byte == 0xFF) points.sum += gbk_single_byte_extension_penalty;
                before = if (isAsciiLetter(byte)) .ascii_letter else .other;
            } else if (alone and byte == 0xFF) {
                points.sum += gbk_single_byte_extension_penalty;
                before = .other;
            } else return null;
        }
        byte_before = byte;
    }
    if (last) _ = decoder.decode(null) catch return null;
    return .{ .score = points.sum };
}

/// `HalfWidthKatakana`: which of the marks that change its sound the character before can have.
const Voicing = enum {
    none,
    dakuten,
    both,

    /// The points of the half-width katakana `point` behind a character with `self`, which becomes that of `point`.
    fn next(self: *Voicing, point: u21) i32 {
        const had = self.*;
        self.* = switch (point) {
            0xFF76...0xFF84, 0xFF73 => .dakuten,
            0xFF8A...0xFF8E => .both,
            else => .none,
        };
        return half_width_score + @as(i32, switch (point) {
            0xFF9E => if (had == .none) implausibility_penalty else half_width_voicing_score,
            0xFF9F => if (had == .both) half_width_voicing_score else implausibility_penalty,
            else => 0,
        });
    }
};

/// `ShiftJisCandidate`
fn readShiftJis(text: []const u8, last: bool) ?Result {
    var points: Points = .{};
    var before: Before = .other;
    var byte_before: u8 = 0;
    var half_width_seen = false;
    var voicing: Voicing = .none;
    var decoder: shift_jis.Decoder = .{};
    for (text) |byte| {
        const alone = decoder.shift_jis_lead == 0;
        if (decoder.decode(byte)) |decoded| {
            if (decoded) |point| {
                const adjacency: i32 = if (before == .ascii_letter) cjk_latin_adjacency_penalty else 0;
                const half_width = point >= 0xFF61 and point <= 0xFF9F;
                if (!half_width) voicing = .none;
                if (isAsciiLetter(point)) {
                    points.drop();
                    if (before == .cj) points.sum += cjk_latin_adjacency_penalty;
                    before = .ascii_letter;
                } else if (point < 0x80) {
                    points.drop();
                    before = .other;
                } else if (half_width) {
                    // Keeps a short text, as a title, from being taken for it.
                    if (!half_width_seen) points.sum += shift_jis_initial_half_width_penalty;
                    half_width_seen = true;
                    points.drop();
                    points.sum += voicing.next(point) + adjacency;
                    before = .cj;
                } else if (point >= 0x3040 and point < 0x3100) {
                    points.take();
                    points.sum += shift_jis_per_kana + adjacency;
                    before = .cj;
                } else if ((point >= 0x3400 and point < 0xA000) or (point >= 0xF900 and point < 0xFB00)) {
                    points.take();
                    const level_1 = byte_before < 0x98 or (byte_before == 0x98 and byte < 0x73);
                    points.add(if (level_1) cjk_base + commonness(point, &data.frequent_kanji) else cjk_secondary, before != .cj and problematicLead(byte_before));
                    points.sum += adjacency;
                    before = .cj;
                } else if (point >= 0xE000 and point < 0xF900) {
                    points.take();
                    points.sum += shift_jis_pua_penalty;
                    before = .other;
                } else if (point == 0x80) {
                    // A control character, where windows-1252 has the euro.
                    points.drop();
                    points.sum += implausibility_penalty;
                    before = .other;
                } else {
                    points.take();
                    points.sum += if (isCjPunctuation(point, false)) cj_punctuation else cjk_other;
                    before = .other;
                }
            }
        } else |_| {
            const lead = (byte_before >= 0x81 and byte_before <= 0x9F) or (byte_before >= 0xE0 and byte_before <= 0xFC);
            const trail = (byte >= 0x40 and byte <= 0x7E) or (byte >= 0x80 and byte <= 0xFC);
            const nowhere = switch (byte_before) {
                0x82 => byte >= 0xFA,
                0x84 => (byte >= 0xDD and byte <= 0xE4) or byte >= 0xFB,
                0x86 => byte >= 0xF2 and byte <= 0xFA,
                0x87 => byte >= 0x77 and byte <= 0x7D,
                0xFC => byte >= 0xF5,
                else => false,
            };
            if (lead and trail and !nowhere) {
                // Shift_JIS-2004, or that of Mac OS.
                points.take();
                points.sum += shift_jis_extension_penalty;
                if (byte_before < 0x87) {
                    before = .other;
                } else {
                    if (before == .ascii_letter) points.sum += cjk_latin_adjacency_penalty;
                    before = .cj;
                }
            } else if (alone and (byte == 0xA0 or byte >= 0xFD)) {
                points.drop();
                points.sum += shift_jis_extension_penalty;
                before = .other;
            } else return null;
        }
        byte_before = byte;
    }
    if (last) _ = decoder.decode(null) catch return null;
    return .{ .score = points.sum };
}

/// `EucJpCandidate`
fn readEucJp(text: []const u8, last: bool) ?Result {
    var score: i32 = 0;
    var before: Before = .other;
    var byte_before: u8 = 0;
    var byte_before_that: u8 = 0;
    var non_ascii_seen = false;
    var voicing: Voicing = .none;
    var decoder: euc_jp.Decoder = .{};
    for (text) |byte| {
        if (decoder.decode(byte)) |decoded| {
            if (decoded) |point| {
                const adjacency: i32 = if (before == .ascii_letter) cjk_latin_adjacency_penalty else 0;
                const half_width = point >= 0xFF61 and point <= 0xFF9F;
                if (!half_width) voicing = .none;
                if (!non_ascii_seen and point >= 0x80) {
                    non_ascii_seen = true;
                    // Kana have no advantage over Big5's characters at the start.
                    if (point >= 0x3040 and point < 0x3100) score += euc_jp_initial_kana_penalty;
                }
                if (isAsciiLetter(point)) {
                    if (before == .cj) score += cjk_latin_adjacency_penalty;
                    before = .ascii_letter;
                } else if (point < 0x80) {
                    before = .other;
                } else if (half_width) {
                    score += voicing.next(point) + adjacency;
                    before = .other;
                } else if ((point >= 0x3041 and point <= 0x3093) or (point >= 0x30A1 and point <= 0x30F6)) {
                    score += adjacency + @as(i32, switch (point) {
                        // wi and we, which nobody writes any more.
                        0x3090, 0x3091, 0x30F0, 0x30F1 => euc_jp_per_near_obsolete_kana,
                        else => euc_jp_per_kana,
                    });
                    before = .cj;
                } else if ((point >= 0x3400 and point < 0xA000) or (point >= 0xF900 and point < 0xFB00)) {
                    score += adjacency + @as(i32, if (byte_before_that == 0x8F)
                        euc_jp_per_other_kanji
                    else if (byte_before < 0xD0)
                        cjk_base + commonness(point, &data.frequent_kanji)
                    else
                        cjk_secondary);
                    before = .cj;
                } else {
                    score += if (isCjPunctuation(point, false)) cj_punctuation else cjk_other;
                    before = .other;
                }
            }
        } else |_| {
            if (byte < 0xA1 or byte == 0xFF or byte_before < 0xA1 or byte_before == 0xFF) return null;
            const nowhere = if (byte_before_that != 0x8F) switch (byte_before) {
                0xA8 => byte >= 0xDF and byte <= 0xE6,
                0xAC => byte >= 0xF4 and byte <= 0xFC,
                0xAD => byte >= 0xD8 and byte <= 0xDE,
                else => false,
            } else switch (byte_before) {
                0xA2, 0xA6, 0xA7, 0xA9, 0xAA, 0xAB, 0xED => true,
                0xFE => byte >= 0xF7,
                else => false,
            };
            if (nowhere) return null;
            score += euc_jp_extension_penalty;
            if (before == .ascii_letter) score += cjk_latin_adjacency_penalty;
            before = .cj;
        }
        byte_before_that = byte_before;
        byte_before = byte;
    }
    if (last) _ = decoder.decode(null) catch return null;
    return .{ .score = score };
}

/// `Big5Candidate`
fn readBig5(text: []const u8, last: bool) ?Result {
    var points: Points = .{};
    var before: Before = .other;
    var byte_before: u8 = 0;
    var decoder: big5.Decoder = .{};
    for (text) |byte| {
        const alone = decoder.big5_lead == 0;
        if (decoder.decode(byte)) |decoded| {
            if (decoded) |point| {
                const adjacency: i32 = if (before == .ascii_letter) cjk_latin_adjacency_penalty else 0;
                if (isAsciiLetter(point)) {
                    points.drop();
                    if (before == .cj) points.sum += cjk_latin_adjacency_penalty;
                    before = .ascii_letter;
                } else if (point < 0x80) {
                    points.drop();
                    before = .other;
                } else if (decoder.pending_code_point != null) {
                    // Two characters in one pair of bytes.
                    decoder.pending_code_point = null;
                    points.take();
                    points.sum += cjk_other;
                    before = .other;
                } else if ((point >= 0x3400 and point < 0xA000) or (point >= 0xF900 and point < 0xFB00) or point >= 0x10000) {
                    points.take();
                    const level_1 = point < 0x10000 and byte_before >= 0xA4 and byte_before <= 0xC6;
                    points.add(if (level_1) cjk_base else cjk_secondary, before != .cj and problematicLead(byte_before));
                    points.sum += adjacency;
                    before = .cj;
                } else {
                    points.take();
                    points.sum += if (isCjPunctuation(point, true)) cj_punctuation else cjk_other;
                    before = .other;
                }
            }
        } else |_| {
            if (byte_before >= 0x81 and byte_before <= 0xFE and ((byte >= 0x40 and byte <= 0x7E) or (byte >= 0xA1 and byte <= 0xFE))) {
                // A pair of Big5's that is nothing in the index: Big5-UAO and others have characters there.
                points.take();
                points.sum += big5_pua_penalty;
                if (before == .ascii_letter) points.sum += cjk_latin_adjacency_penalty;
                before = .cj;
            } else if ((byte_before == 0xA0 or byte_before == 0xFD or byte_before == 0xFE) and (byte < 0x80 or byte == 0xFF)) {
                // A sign of one byte that Mac OS has where Big5 has a lead byte.
                points.drop();
                points.sum += big5_single_byte_extension_penalty;
                if (byte == 0xFF) points.sum += big5_single_byte_extension_penalty;
                before = if (isAsciiLetter(byte)) .ascii_letter else .other;
            } else if (alone and byte == 0xFF) {
                points.drop();
                points.sum += big5_single_byte_extension_penalty;
                before = .other;
            } else return null;
        }
        byte_before = byte;
    }
    if (last) _ = decoder.decode(null) catch return null;
    return .{ .score = points.sum };
}

/// `EucKrCandidate`
fn readEucKr(text: []const u8, last: bool) ?Result {
    var points: Points = .{};
    var before: Before = .other;
    var byte_before: u8 = 0;
    var euc_before = false;
    var word: u32 = 0;
    var decoder: euc_kr.Decoder = .{};
    for (text) |byte| {
        const alone = decoder.euc_kr_lead == 0;
        const euc = byte >= 0xA1 and byte <= 0xFE;
        if (decoder.decode(byte)) |decoded| {
            if (decoded) |point| {
                const adjacency: i32 = if (before == .ascii_letter) cjk_latin_adjacency_penalty else 0;
                if (isAsciiLetter(point)) {
                    points.drop();
                    if (before == .hangul or before == .hanja) points.sum += cjk_latin_adjacency_penalty;
                    before = .ascii_letter;
                    word = 0;
                } else if (point >= 0xAC00 and point <= 0xD7A3) {
                    points.take();
                    if (euc_before and euc)
                        points.sum += euc_kr_per_euc_hangul + commonness(point, &data.frequent_hangul)
                    else
                        points.add(euc_kr_per_non_euc_hangul, before != .hangul and moreProblematicLead(byte_before));
                    points.sum += adjacency;
                    before = .hangul;
                    word += 1;
                    if (word > 5) points.sum += euc_kr_long_word_penalty;
                } else if ((point >= 0x4E00 and point < 0xAC00) or (point >= 0xF900 and point <= 0xFA0B)) {
                    points.take();
                    points.sum += euc_kr_per_hanja + adjacency;
                    if (before == .hangul) points.sum += euc_kr_hanja_after_hangul_penalty;
                    before = .hanja;
                    word += 1;
                    if (word > 5) points.sum += euc_kr_long_word_penalty;
                } else {
                    if (point >= 0x80) {
                        points.take();
                        points.sum += cjk_other;
                    } else points.drop();
                    before = .other;
                    word = 0;
                }
            }
        } else |_| {
            if ((byte_before == 0xC9 or byte_before == 0xFE) and euc) {
                // Code page 949 has these for characters of one's own.
                points.take();
                points.sum += euc_kr_pua_penalty;
                if (before == .ascii_letter) points.sum += cjk_latin_adjacency_penalty;
                if (before == .hangul) points.sum += euc_kr_hanja_after_hangul_penalty;
                before = .hanja;
                word += 1;
                if (word > 5) points.sum += euc_kr_long_word_penalty;
            } else if ((byte_before == 0xA1 or (byte_before >= 0xA3 and byte_before <= 0xA8) or (byte_before >= 0xAA and byte_before <= 0xAD)) and byte >= 0x7B and byte <= 0x7D) {
                // Signs of Mac OS that code page 949 has not.
                points.take();
                points.sum += euc_kr_mac_korean_penalty;
                before = .other;
                word = 0;
            } else if (byte_before >= 0x81 and byte_before <= 0x84 and (byte <= 0x80 or byte == 0xFF)) {
                // A sign of one byte that Mac OS has where code page 949 has a lead byte.
                points.drop();
                points.sum += euc_kr_mac_korean_penalty;
                if (byte == 0x80 or byte == 0xFF) points.sum += euc_kr_mac_korean_penalty;
                before = if (isAsciiLetter(byte)) .ascii_letter else .other;
                word = 0;
            } else if (alone and (byte == 0x80 or byte == 0xFF)) {
                points.drop();
                points.sum += euc_kr_mac_korean_penalty;
                before = .other;
                word = 0;
            } else return null;
        }
        euc_before = euc;
        byte_before = byte;
    }
    if (last) _ = decoder.decode(null) catch return null;
    return .{ .score = points.sum };
}

// =============================================================================
// The top-level domains (src/tld.rs)
// =============================================================================

/// `Tld`: the languages of the pages below a top-level domain.
const Domain = enum {
    central_windows,
    cyrillic,
    western,
    greek,
    turkish_azeri,
    hebrew,
    arabic,
    baltic,
    vietnamese,
    thai,
    simplified,
    traditional,
    japanese,
    korean,
    simplified_traditional,
    traditional_simplified,
    central_iso,
    icelandic_faroese,
    western_cyrillic,
    central_cyrillic,
    western_arabic,
    generic,
    eu,

    /// `encoding_for_tld`
    fn default(self: Domain) Candidate {
        return switch (self) {
            .central_windows, .central_cyrillic => .central_windows,
            .cyrillic => .cyrillic_windows,
            .generic, .western, .western_cyrillic, .western_arabic, .eu => .western,
            .icelandic_faroese => .icelandic,
            .greek => .greek_iso,
            .turkish_azeri => .turkish,
            .hebrew => .logical,
            .arabic => .arabic_windows,
            .baltic => .baltic_windows,
            .vietnamese => .vietnamese,
            .thai => .thai,
            .simplified, .simplified_traditional => .gbk,
            .traditional, .traditional_simplified => .big5,
            .japanese => .shift_jis,
            .korean => .euc_kr,
            .central_iso => .central_iso,
        };
    }

    /// `encoding_is_native_to_tld`
    fn native(self: Domain) Candidates {
        return switch (self) {
            .central_windows => .initOne(.central_windows),
            .cyrillic => cyrillic_ones,
            .western => .initOne(.western),
            .greek => greek_ones,
            .turkish_azeri => .initOne(.turkish),
            .hebrew => .initOne(.logical),
            .arabic => arabic_ones,
            .baltic => baltic_ones,
            .vietnamese => .initOne(.vietnamese),
            .thai => .initOne(.thai),
            .simplified => .initOne(.gbk),
            .traditional => .initOne(.big5),
            .japanese => .initMany(&.{ .shift_jis, .euc_jp }),
            .korean => .initOne(.euc_kr),
            .simplified_traditional, .traditional_simplified => .initMany(&.{ .gbk, .big5 }),
            .central_iso => .initOne(.central_iso),
            .icelandic_faroese => .initOne(.icelandic),
            .western_cyrillic => cyrillic_ones.unionWith(.initOne(.western)),
            .central_cyrillic => cyrillic_ones.unionWith(central_ones),
            .western_arabic => arabic_ones.unionWith(.initOne(.western)),
            .eu => cyrillic_ones.unionWith(central_ones).unionWith(greek_ones).unionWith(baltic_ones).unionWith(.initMany(&.{ .western, .icelandic })),
            .generic => .empty,
        };
    }

    /// The candidates that are out where the text can be in the domain's own encoding. (The lists of `score_adjustment`.)
    fn excluded(self: Domain) Candidates {
        const chinese_or_euc_jp: Candidates = .initMany(&.{ .big5, .gbk, .euc_jp });
        const hebrew: Candidates = .initMany(&.{ .visual, .logical });
        const turkish: Candidates = .initOne(.turkish);
        const vietnamese: Candidates = .initOne(.vietnamese);
        const icelandic: Candidates = .initOne(.icelandic);
        return switch (self) {
            .generic => .empty,
            .central_windows, .central_iso => baltic_ones.unionWith(.initMany(&.{ .western, .icelandic, .vietnamese, .turkish })),
            .cyrillic => chinese_or_euc_jp.unionWith(central_ones).unionWith(greek_ones).unionWith(hebrew).unionWith(baltic_ones).unionWith(turkish),
            .western, .western_cyrillic, .western_arabic, .icelandic_faroese => central_ones.unionWith(baltic_ones).unionWith(turkish).unionWith(vietnamese),
            .greek => chinese_or_euc_jp.unionWith(central_ones).unionWith(cyrillic_ones).unionWith(hebrew).unionWith(baltic_ones).unionWith(turkish),
            .turkish_azeri => central_ones.unionWith(baltic_ones).unionWith(vietnamese).unionWith(icelandic),
            .hebrew => central_ones.unionWith(cyrillic_ones).unionWith(greek_ones).unionWith(baltic_ones).unionWith(vietnamese).unionWith(turkish),
            .arabic => chinese_or_euc_jp.unionWith(.initOne(.euc_kr)).unionWith(central_ones).unionWith(cyrillic_ones).unionWith(greek_ones).unionWith(hebrew).unionWith(baltic_ones).unionWith(vietnamese).unionWith(turkish),
            .baltic => central_ones.unionWith(icelandic).unionWith(turkish).unionWith(vietnamese),
            .vietnamese => central_ones.unionWith(baltic_ones).unionWith(turkish).unionWith(icelandic),
            .thai => chinese_or_euc_jp.unionWith(.initMany(&.{ .euc_kr, .shift_jis })).unionWith(central_ones).unionWith(cyrillic_ones).unionWith(greek_ones).unionWith(arabic_ones).unionWith(hebrew).unionWith(baltic_ones).unionWith(turkish),
            // Where the domain's own is possible it is the answer.
            .simplified, .traditional, .traditional_simplified, .simplified_traditional, .japanese, .korean => .full,
            .central_cyrillic => chinese_or_euc_jp.unionWith(greek_ones).unionWith(hebrew).unionWith(baltic_ones).unionWith(turkish),
            .eu => chinese_or_euc_jp.unionWith(turkish).unionWith(vietnamese),
        };
    }

    const cyrillic_ones: Candidates = .initMany(&.{ .cyrillic_windows, .cyrillic_koi, .cyrillic_ibm, .cyrillic_iso });
    const central_ones: Candidates = .initMany(&.{ .central_windows, .central_iso });
    const greek_ones: Candidates = .initMany(&.{ .greek_windows, .greek_iso });
    const arabic_ones: Candidates = .initMany(&.{ .arabic_windows, .arabic_iso });
    const baltic_ones: Candidates = .initMany(&.{ .baltic_windows, .baltic_iso13, .baltic_iso4 });
};

/// `classify_tld`
fn domainOf(label: []const u8) Domain {
    if (label.len == 2) return two_letters.get(label) orelse .western;
    if (label.len == 3) return if (std.mem.eql(u8, label, "edu") or std.mem.eql(u8, label, "gov") or std.mem.eql(u8, label, "mil")) .western else .generic;
    // (Such a name is often one more for a server of the country's domain of two letters.)
    if (std.mem.startsWith(u8, label, "xn--")) return punycode.get(label[4..]) orelse .generic;
    return .generic;
}

const two_letters = std.StaticStringMap(Domain).initComptime(.{
    .{ "ac", .generic },
    .{ "ai", .generic },
    .{ "bz", .generic },
    .{ "cb", .generic },
    .{ "cc", .generic },
    .{ "cd", .generic },
    .{ "cx", .generic },
    .{ "dj", .generic },
    .{ "fm", .generic },
    .{ "in", .generic },
    .{ "la", .generic },
    .{ "me", .generic },
    .{ "ms", .generic },
    .{ "nu", .generic },
    .{ "st", .generic },
    .{ "tk", .generic },
    .{ "to", .generic },
    .{ "tv", .generic },
    .{ "vc", .generic },
    .{ "vu", .generic },
    .{ "ae", .arabic },
    .{ "af", .arabic },
    .{ "bh", .arabic },
    .{ "dz", .arabic },
    .{ "eg", .arabic },
    .{ "iq", .arabic },
    .{ "ir", .arabic },
    .{ "jo", .arabic },
    .{ "kw", .arabic },
    .{ "lb", .arabic },
    .{ "ly", .arabic },
    .{ "ma", .arabic },
    .{ "mr", .arabic },
    .{ "om", .arabic },
    .{ "pk", .arabic },
    .{ "ps", .arabic },
    .{ "qa", .arabic },
    .{ "sa", .arabic },
    .{ "sd", .arabic },
    .{ "sy", .arabic },
    .{ "tn", .arabic },
    .{ "ye", .arabic },
    .{ "am", .western_cyrillic },
    .{ "ge", .western_cyrillic },
    .{ "az", .turkish_azeri },
    .{ "tr", .turkish_azeri },
    .{ "ba", .central_cyrillic },
    .{ "bg", .cyrillic },
    .{ "by", .cyrillic },
    .{ "kg", .cyrillic },
    .{ "kz", .cyrillic },
    .{ "md", .cyrillic },
    .{ "mk", .cyrillic },
    .{ "mn", .cyrillic },
    .{ "rs", .cyrillic },
    .{ "ru", .cyrillic },
    .{ "su", .cyrillic },
    .{ "tj", .cyrillic },
    .{ "tm", .cyrillic },
    .{ "ua", .cyrillic },
    .{ "uz", .cyrillic },
    .{ "cn", .simplified },
    .{ "cy", .greek },
    .{ "gr", .greek },
    .{ "cz", .central_windows },
    .{ "hr", .central_windows },
    .{ "ro", .central_windows },
    .{ "sk", .central_windows },
    .{ "eu", .eu },
    .{ "fo", .icelandic_faroese },
    .{ "is", .icelandic_faroese },
    .{ "hk", .traditional_simplified },
    .{ "mo", .traditional_simplified },
    .{ "hu", .central_iso },
    .{ "pl", .central_iso },
    .{ "si", .central_iso },
    .{ "il", .hebrew },
    .{ "jp", .japanese },
    .{ "kp", .korean },
    .{ "kr", .korean },
    .{ "lt", .baltic },
    .{ "lv", .baltic },
    .{ "my", .western_arabic },
    .{ "sg", .simplified_traditional },
    .{ "th", .thai },
    .{ "tw", .traditional },
    .{ "vn", .vietnamese },
});

const punycode = std.StaticStringMap(Domain).initComptime(.{
    .{ "3e0b707e", .korean },
    .{ "54b7fta0cc", .western },
    .{ "fzc2c9e2c", .western },
    .{ "xkc2al3hye2a", .western },
    .{ "80ao21a", .cyrillic },
    .{ "90a3ac", .cyrillic },
    .{ "90ae", .cyrillic },
    .{ "90ais", .cyrillic },
    .{ "d1alf", .cyrillic },
    .{ "j1amh", .cyrillic },
    .{ "l1acc", .cyrillic },
    .{ "p1ai", .cyrillic },
    .{ "clchc0ea0b2g2a9gcd", .simplified_traditional },
    .{ "yfro4i67o", .simplified_traditional },
    .{ "e1a4c", .eu },
    .{ "qxa6a", .eu },
    .{ "fiqs8s", .simplified },
    .{ "fiqz9s", .simplified },
    .{ "j6w193g", .traditional_simplified },
    .{ "mix891f", .traditional_simplified },
    .{ "kprw13d", .traditional },
    .{ "kpry57d", .traditional },
    .{ "lgbbat1ad8j", .arabic },
    .{ "mgb2ddes", .arabic },
    .{ "mgb9awbf", .arabic },
    .{ "mgba3a4f16a", .arabic },
    .{ "mgbaam7a8h", .arabic },
    .{ "mgbah1a3hjkrd", .arabic },
    .{ "mgbai9azgqp6j", .arabic },
    .{ "mgbayh7gpa", .arabic },
    .{ "mgbc0a9azcg", .arabic },
    .{ "mgbcpq6gpa1a", .arabic },
    .{ "mgberp4a5d4ar", .arabic },
    .{ "mgbpl2fh", .arabic },
    .{ "mgbtx2b", .arabic },
    .{ "ogbpf8fl", .arabic },
    .{ "pgbs0dh", .arabic },
    .{ "q7ce6a", .arabic },
    .{ "wgbh1c", .arabic },
    .{ "wgbl6a", .arabic },
    .{ "ygbi2ammx", .arabic },
    .{ "mgbx4cd0ab", .western_arabic },
    .{ "node", .western_cyrillic },
    .{ "y9a3aq", .western_cyrillic },
    .{ "o3cw4h", .thai },
    .{ "qxam", .greek },
});
