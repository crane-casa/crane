//! Where a line may end between two characters: CSS Text 3 5, on the rules of UAX #14, the Unicode Line Breaking Algorithm (Unicode 18.0,
//! https://www.unicode.org/reports/tr14/tr14-57.html). GitHub #1209, #1208.
//!
//! The rules are the annex's, one after the other and by their names, in one pass that remembers what a later one asks (`Context`) and looks one or
//! two characters ahead where one asks for that. Two things are otherwise:
//!
//!   - A line may end behind a space, whatever follows it, as in every browser: Blink asks its iterator for the end of a run of spaces
//!     (LazyLineBreakIterator, kAfterSpaceRun), Gecko cuts a text at its spaces before it asks (nsLineBreaker::AppendText), and WebKit does as
//!     Blink. So the rules that look past a space (LB14 to LB17) are for what stands beside one another.
//!   - Between the signs of ASCII a line ends in fewer places (`ascii`): CSS Text 3 5.2 has four of these as "desirable for maximum
//!     interoperability", for "!important", for "23/Jan/2024", for a vertical line and for a minus sign; the others are of the same kind and keep
//!     a path, a tag, an operator or "C++" whole. Blink and WebKit have a table for these characters, in which a line ends behind a hyphen or a
//!     question mark and before some opening brackets; Gecko has the annex's rules alone.
//!
//! `line-break: auto` is `strict` here, as in Gecko: no line begins with a small kana or the sign for a long vowel. Blink's and WebKit's `auto`
//! is ICU's `normal`, where one may; and one may in `normal` itself, in the three of them and here (docs/deviations.md).
//!
//! How the three do it: Gecko has ICU4X's segmenter with its options for `line-break` and `word-break` (intl/lwbrk/LineBreaker.cpp), Blink ICU's
//! break iterator with the locale's `lb` and `lw` keywords and a table of its own for ASCII and for `break-all` (platform/text/
//! text_break_iterator.cc), WebKit the same (wtf/text/TextBreakIterator). Here it is the rules themselves, for a layout that no engine is linked to.

const std = @import("std");
const classes = @import("line_break_classes.zig");

const Class = classes.Class;
const Unit = classes.Unit;

/// U+00AD. Where a line ends behind it, it shows a hyphen: who asks makes room for that (inline.zig `Collector.softHyphen`).
pub const soft_hyphen = 0xAD;

/// How a style has its text broken: `word-break` (CSS Text 3 5.1) and `line-break` (5.2).
pub const Rules = struct {
    words: enum { normal, keep_all, break_all } = .normal,
    strictness: enum { loose, normal, strict, anywhere } = .strict,
    /// The text's language is written in Chinese or Japanese (CSS Text 3 Appendix F): `loose` and `normal` allow more then.
    ideographic: bool = false,

    /// What `cp` is for the rules: LB1, and what CSS makes of the character.
    fn unitOf(rules: Rules, cp: u21) Unit {
        var unit = classes.of(cp);
        const loose = rules.strictness == .loose;
        const all = rules.words == .break_all;
        if (unit.class == .cj) unit.class = if (rules.strictness == .strict and !all) .ns else .id;
        switch (unit.loosens) {
            .no => {},
            .iteration => if (loose) {
                unit.class = .id;
            },
            .hyphen => if (rules.ideographic and (loose or rules.strictness == .normal)) {
                unit.class = .id;
            },
            // (`loosened` has the suffixes and the prefixes.)
            .centred => if (rules.ideographic and loose and unit.class != .po and unit.class != .pr) {
                unit.class = .id;
            },
        }
        // "any typographic letter units (and any typographic character units resolving to the NU, AL, or SA line breaking classes) are instead
        // treated as ID". Those of Korean and of the Brahmic scripts have rules that keep a syllable whole, and break between two; and no line
        // begins with an iteration mark, a letter too, in Chrome, Firefox and Safari either (docs/deviations.md).
        if (all and (isLetter(unit.class) or unit.class == .nu)) unit.class = .id;
        return unit;
    }

    /// The next character of `rest` that is no mark of the one before it (LB9), which `rest` begins behind then; null at the end of the text.
    fn next(rules: Rules, rest: *[]const u8) ?Unit {
        while (rest.len > 0) {
            const len = @min(std.unicode.utf8ByteSequenceLength(rest.*[0]) catch 1, rest.len);
            const unit = rules.unitOf(std.unicode.utf8Decode(rest.*[0..len]) catch 0xFFFD);
            rest.* = rest.*[len..];
            if (unit.class != .cm and unit.class != .zwj) return unit;
        }
        return null;
    }
};

/// What is before a place in a text, or in the texts of the elements that a line goes through.
pub const Before = struct {
    /// The character, without its marks.
    unit: Unit = .{ .class = .start },
    cp: u21 = 0,
    /// A zero width joiner is behind it.
    joined: bool = false,
    context: Context = .{},

    /// What a rule asks of the characters before `unit`, each of one class of that.
    const Context = packed struct(u8) {
        /// A quotation mark behind a start, a space, an opening bracket or another such mark (LB15a).
        opens: bool = false,
        /// A quotation mark with no East Asian character before it (LB19a).
        plain: bool = false,
        /// A hyphen that begins a word, or one more behind that (LB20a). A soft one too.
        begins: bool = false,
        /// A hyphen behind a letter of Hebrew (LB21a).
        hebrew: bool = false,
        /// A hyphen behind a letter or a digit of a word, which an ideograph is not: no minus sign (CSS Text 3 5.2).
        counts: bool = false,
        /// A digit, a sign within a number, or the closing bracket behind one (LB25).
        number: bool = false,
        /// A virama behind a letter of its script (LB28a).
        stacked: bool = false,
        /// A regional indicator that is not the second of a flag (LB30a).
        odd: bool = false,
    };

    /// Behind an atomic inline, or a space.
    pub const object: Before = .{ .unit = .{ .class = .object } };
    pub const space: Before = .{ .unit = .{ .class = .sp }, .cp = ' ' };
    /// Behind a `<wbr>`, which is as a zero width space.
    pub const word_break: Before = .{ .unit = .{ .class = .zw }, .cp = 0x200B };

    /// Behind `last`, a letter or a digit of ASCII. (No rule asks what was before that.)
    pub fn alphanumeric(last: u8) Before {
        return .{ .unit = classes.of(last), .cp = last, .context = .{ .number = std.ascii.isDigit(last) } };
    }

    /// Whether a line may end before an atomic inline that comes next: "even when adjacent to a character that would normally suppress them,
    /// including U+00A0 NO-BREAK SPACE", but beside "the Unicode GL, WJ, or ZWJ line breaking classes" otherwise (CSS Text 3 5.5).
    pub fn takesObject(self: *Before) bool {
        const may = !self.joined and self.unit.class != .wj and (self.unit.class != .gl or self.cp == 0xA0);
        self.* = object;
        return may;
    }

    /// `cp` comes next, and `rest` behind it: whether a line may end before it.
    pub fn takes(self: *Before, rules: Rules, cp: u21, rest: []const u8) bool {
        return self.takesBy(true, rules, cp, rest);
    }

    /// The same; not `own`: by the annex alone, as its test file has it.
    fn takesBy(self: *Before, comptime own: bool, rules: Rules, cp: u21, rest: []const u8) bool {
        var unit = rules.unitOf(cp);
        const joiner = unit.class == .zwj;
        if (unit.class == .cm or joiner) {
            // LB9: a mark is of the character before it.
            if (!in(self.unit.class, &.{ .start, .object, .sp, .zw, .bk, .cr, .lf, .nl })) {
                self.joined = joiner;
                return false;
            }
            // LB10.
            unit = .{ .class = .al, .letter = true };
        }
        const may = self.unit.class != .start and if (rules.strictness == .anywhere) self.ends(unit, cp) else self.mayEnd(own, rules, unit, cp, rest);
        // (By itself: a field that is written here is one that `contextOf` reads.)
        var context = self.contextOf(unit);
        if (own and cp == soft_hyphen) context.begins = in(self.unit.class, &.{ .start, .bk, .cr, .lf, .nl, .sp }) or self.cp == soft_hyphen and self.context.begins;
        self.* = .{ .unit = unit, .cp = cp, .joined = joiner, .context = context };
        return may;
    }

    fn contextOf(self: *const Before, unit: Unit) Context {
        const a = self.unit.class;
        return switch (unit.class) {
            .pi, .pf, .qu => .{
                .opens = unit.class == .pi and in(a, &.{ .start, .object, .bk, .cr, .lf, .nl, .op, .pi, .pf, .qu, .gl, .sp, .zw }),
                .plain = a == .start or !self.unit.east,
            },
            .hy, .hh => .{
                // ("--save-dev" begins with two.)
                .begins = in(a, &.{ .start, .object, .bk, .cr, .lf, .nl, .sp, .zw, .cb, .gl }) or a == .hy and self.context.begins,
                .hebrew = a == .hl,
                .counts = if (self.cp < 0x80) std.ascii.isAlphanumeric(@intCast(self.cp)) else self.unit.letter and (isLetter(a) or a == .nu),
            },
            .nu => .{ .number = true },
            .sy, .is, .cl, .cp => .{ .number = self.context.number and in(a, &.{ .nu, .sy, .is }) },
            .vi => .{ .stacked = in(a, &.{ .ak, .as, .dc }) },
            .ri => .{ .odd = !(a == .ri and self.context.odd) },
            else => .{},
        };
    }

    /// Whether `cp`, which comes next, is another character for a reader than the one before it, and not a mark or a part of that: a word that no
    /// line has room for may be taken apart between the two.
    pub fn parts(self: *const Before, cp: u21) bool {
        const next = classes.of(cp);
        return self.unit.class != .start and next.class != .cm and next.class != .zwj and self.ends(next, cp);
    }

    /// `line-break: anywhere`: "a soft wrap opportunity around every typographic character unit", which is what is one character for a reader
    /// (UAX #29's clusters: a syllable of Korean letters, a flag, an emoji of several).
    fn ends(self: *const Before, next: Unit, cp: u21) bool {
        const a = self.unit.class;
        const b = next.class;
        if (a == .cr and b == .lf) return false;
        // (GB11: a joiner makes one emoji of two pictures. Behind a letter, or before one, it says how those look.)
        if (self.joined and isPicture(self.cp) and isPicture(cp)) return false;
        return !(syllable(a, b) or a == .ri and b == .ri and self.context.odd or b == .em and (a == .eb or a == .pl));
    }

    /// Whether `cp` is among the characters that an emoji is made of (Unicode's Extended_Pictographic, and the skin tones): the arrows, the signs and
    /// the pictures. (The few that it has before those, as the copyright sign, are in no emoji of several.)
    fn isPicture(cp: u21) bool {
        return (cp >= 0x2190 and cp < 0x2C00) or (cp >= 0x1F000 and cp < 0x20000);
    }

    fn mayEnd(self: *const Before, comptime own: bool, rules: Rules, next: Unit, cp: u21, rest: []const u8) bool {
        const a = self.unit.class;
        const b = next.class;
        // Two ideographs, or a kana and another: most of a text of them.
        if (a == .id and b == .id and !self.joined) return rules.words != .keep_all;
        // LB4, LB5, LB6.
        if (a == .cr and b == .lf) return false;
        if (in(a, &.{ .bk, .cr, .lf, .nl })) return true;
        if (in(b, &.{ .bk, .cr, .lf, .nl })) return false;
        // LB7, LB8.
        if (b == .sp or b == .zw) return false;
        if (a == .zw) return true;
        // CSS Text 3 5.5, beside an atomic inline (`takesObject`).
        if (a == .object) return b != .wj and (b != .gl or cp == 0xA0);
        // LB8a.
        if (self.joined) return false;
        if (own and self.cp == soft_hyphen) {
            // Behind one that begins a word there is nothing that a hyphen would be of: the annex has a line end there, and Chrome a line with a
            // hyphen alone (Firefox none).
            if (self.context.begins) return false;
            // LB12a has this of the hyphens that are seen, and both browsers of this one.
            if (b == .gl) return true;
        }
        // LB11, LB12, LB12a.
        if (a == .wj or b == .wj or a == .gl) return false;
        if (b == .gl) return in(a, &.{ .sp, .hy, .hh });
        // LB18: before the rules that look past a space (see above).
        if (a == .sp) return true;
        if (own) {
            // CSS Text 3 5.1: "breaks are prohibited between pairs of such characters (regardless of line-break settings other than anywhere)".
            if (rules.words == .keep_all and self.unit.letter and next.letter) return false;
            // 5.2, for `loose`: "breaks before hyphens: ‐ U+2010, – U+2013" behind an ideograph, and "breaks between inseparable characters", such
            // as the dots of an ellipsis: before them too, behind an ideograph, as WPT's css-text/i18n has it and Gecko does. (A Japanese line
            // may begin with them: JLREQ 3.1.7 names the characters that none begins with, and they are not among those.)
            if (rules.strictness == .loose and (a == .id and (cp == 0x2010 or cp == 0x2013 or b == .in) or a == .in and b == .in)) return true;
            if (self.cp < 0x80 and cp < 0x80) if (self.ascii(rules, b, cp)) |may| return may;
        }
        // LB13.
        if (in(b, &.{ .cl, .cp, .ex, .sy })) return false;
        // LB14.
        if (a == .op) return false;
        // LB15a, LB15b.
        if (a == .pi and self.context.opens) return false;
        if (b == .pf) {
            var ahead = rest;
            const behind = rules.next(&ahead) orelse return false;
            if (in(behind.class, &.{ .sp, .gl, .wj, .cl, .pi, .pf, .qu, .cp, .ex, .is, .sy, .bk, .cr, .lf, .nl, .zw })) return false;
        }
        // LB15d.
        if (b == .is) return false;
        // LB16, LB17.
        if (in(a, &.{ .cl, .cp }) and b == .ns) return false;
        if (a == .b2 and b == .b2) return false;
        // LB19, LB19a.
        if (b == .qu or b == .pf or a == .qu or a == .pi) return false;
        if (b == .pi) {
            if (!self.unit.east) return false;
            var ahead = rest;
            const behind = rules.next(&ahead) orelse return false;
            if (!behind.east) return false;
        }
        if (a == .pf and (!next.east or self.context.plain)) return false;
        // LB20, LB20a.
        if (a == .cb or b == .cb) return true;
        const hyphen = a == .hy or a == .hh;
        if (hyphen and self.context.begins and isLetter(b)) return false;
        // LB21, LB21a, LB21b.
        if (in(b, &.{ .ba, .hh, .hy, .ns }) or a == .bb) return false;
        if (hyphen and self.context.hebrew and b != .hl) return false;
        if (a == .sy and b == .hl) return false;
        // LB22.
        if (b == .in) return false;
        // CSS Text 3 5.2, for `loose` in Chinese and Japanese: "breaks before suffixes" and "breaks after prefixes", those that are as wide as an
        // ideograph there. What is on their other side stays with them.
        if (own and rules.strictness == .loose and rules.ideographic and (next.loosens == .centred and b == .po or self.unit.loosens == .centred and a == .pr)) return true;
        // LB23, LB23a, LB24.
        if (isLetter(a) and b == .nu or a == .nu and isLetter(b)) return false;
        const affix = b == .po or b == .pr;
        if (a == .pr and in(b, &.{ .id, .eb, .em }) or in(a, &.{ .id, .eb, .em }) and b == .po) return false;
        if (in(a, &.{ .pr, .po }) and isLetter(b) or isLetter(a) and affix) return false;
        // LB25.
        if (affix and self.context.number) return false;
        if (in(a, &.{ .pr, .po }) and b == .op) {
            var ahead = rest;
            if (rules.next(&ahead)) |inside| {
                if (inside.class == .nu) return false;
                if (inside.class == .is) if (rules.next(&ahead)) |second| if (second.class == .nu) return false;
            }
        }
        if (b == .nu) {
            // CSS Text 3 5.2: no line ends behind "a minus sign before a number", and one may in "ABCD-1234".
            if (a == .hy) return own and self.context.counts;
            if (in(a, &.{ .po, .pr, .is }) or in(a, &.{ .nu, .sy }) and self.context.number) return false;
        }
        // LB26, LB27.
        if (syllable(a, b)) return false;
        const korean: []const Class = &.{ .jl, .jv, .jt, .h2, .h3 };
        if (in(a, korean) and b == .po or a == .pr and in(b, korean)) return false;
        // LB28, LB28a.
        if (isLetter(a) and isLetter(b)) return false;
        if (in(a, &.{ .ak, .as, .ap, .dc, .vi })) {
            const base: []const Class = &.{ .ak, .as, .dc };
            if (a == .ap and in(b, base)) return false;
            if (in(a, base) and (b == .vf or b == .vi)) return false;
            if (a == .vi and self.context.stacked and (b == .ak or b == .dc)) return false;
            if (in(a, base) and in(b, base)) {
                var ahead = rest;
                if (rules.next(&ahead)) |behind| if (behind.class == .vf) return false;
            }
        }
        // LB29.
        if (a == .is and isLetter(b)) return false;
        // LB30.
        if ((isLetter(a) or a == .nu) and b == .op and !next.east) return false;
        if (a == .cp and !self.unit.east and (isLetter(b) or b == .nu)) return false;
        // LB30a, LB30b.
        if (a == .ri and b == .ri and self.context.odd) return false;
        if (b == .em and (a == .eb or a == .pl)) return false;
        // LB31.
        return true;
    }

    /// Between two signs of ASCII, or a sign and a letter or a digit, where a line ends in fewer places than the annex has: null for its rule.
    /// Under `break-all`, which takes the words apart that this keeps whole, a sign of money or a closing bracket alone keeps what follows.
    fn ascii(self: *const Before, rules: Rules, b: Class, cp: u21) ?bool {
        const a = self.unit.class;
        const affix = b == .pr or b == .po;
        if (rules.words == .break_all) return if ((a == .pr or a == .po) and b == .op or (a == .cp or a == .cl) and affix) false else null;
        switch (self.cp) {
            // "Not introducing a line break opportunity between" one of these "and a letter"; nor a digit or another sign: "/>", "!=", "}%". One
            // that opens something, a tag too, is behind a place for a line's end.
            '/' => return false,
            '!', '|', '}' => return b == .op or cp == '<',
            else => {},
        }
        return switch (a) {
            // "C++", "$(document)", "100%$", "C:\path".
            .pr, .po => if (affix or b == .op) false else null,
            .is, .cp => if (affix) false else null,
            else => null,
        };
    }
};

/// A letter of a word (LB23 and the rules like it): AL and HL, with the two that a rule tells from AL.
fn isLetter(class: Class) bool {
    return in(class, &.{ .al, .hl, .dc, .pl });
}

/// LB26: two parts of one syllable of Korean.
fn syllable(a: Class, b: Class) bool {
    return switch (a) {
        .jl => in(b, &.{ .jl, .jv, .h2, .h3 }),
        .jv, .h2 => b == .jv or b == .jt,
        .jt, .h3 => b == .jt,
        else => false,
    };
}

inline fn in(class: Class, comptime some: []const Class) bool {
    const set: u64 = comptime set: {
        var bits: u64 = 0;
        for (some) |one| bits |= 1 << @as(u6, @backingInt(one));
        break :set bits;
    };
    return set >> @as(u6, @backingInt(class)) & 1 != 0;
}

/// `text` with "÷" where a line may end; a line that ends at a space ends behind it. For tests.
fn marked(allocator: std.mem.Allocator, comptime own: bool, rules: Rules, text: []const u8) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    var before: Before = .{};
    var i: usize = 0;
    while (i < text.len) {
        const len = try std.unicode.utf8ByteSequenceLength(text[i]);
        const cp = try std.unicode.utf8Decode(text[i..][0..len]);
        if (before.takesBy(own, rules, cp, text[i + len ..])) try out.appendSlice(allocator, "÷");
        try out.appendSlice(allocator, text[i..][0..len]);
        i += len;
    }
    return out.toOwnedSlice(allocator);
}

fn expectMarked(comptime own: bool, rules: Rules, expected: []const u8) !void {
    const allocator = std.testing.allocator;
    const text = try std.mem.replaceOwned(u8, allocator, expected, "÷", "");
    defer allocator.free(text);
    const found = try marked(allocator, own, rules, text);
    defer allocator.free(found);
    try std.testing.expectEqualStrings(expected, found);
}

/// Where the white space ends that begins at `at` in `text`, if it has a line feed in it and is nothing where white space collapses, not even a space: null for any other, and where the text begins or
/// ends with it.
///
/// Chinese and Japanese have no space between words, and "'unbreaking' a line requires joining the two lines with no intervening space" (CSS Text 3 4.1.3, which leaves to the browser where that is
/// so). It is so here beside a zero width space, between two characters as wide as an ideograph, neither of which is of Korean, which has spaces, nor an emoji or a sign of money; and beside a sign of
/// punctuation as wide as that, whatever its other side is: it has its own room. Firefox 162 has the same rules, and the last one in a text alone that says that it is in Chinese or Japanese, which many
/// pages leave out. Chrome 160 and Safari 27.3 have a space at the end of each line of the source.
pub noinline fn unbroken(text: []const u8, at: usize) ?usize {
    var end = at;
    var has_line_feed = false;
    while (end < text.len) : (end += 1) switch (text[end]) {
        '\n', '\r' => has_line_feed = true,
        ' ', '\t', 0x0c => {},
        else => break,
    };
    if (!has_line_feed or at == 0 or end == text.len) return null;
    if (beside(text[0..at], true) == 0x200B or beside(text[end..], false) == 0x200B) return end;
    const before = Side.of(shownBeside(text[0..at], true));
    const behind = Side.of(shownBeside(text[end..], false));
    return if (before == .sign or behind == .sign or before == .wide and behind == .wide) end else null;
}

/// What is on a side of a line feed (`unbroken`).
const Side = enum {
    other,
    wide,
    sign,

    fn of(cp: u21) Side {
        const unit = classes.of(cp);
        if (!unit.east or unit.picture) return .other;
        return switch (cp) {
            // Hangul: jamo, compatibility jamo, the letters in circles and brackets, syllables, and the narrow ones.
            0x1100...0x11FF, 0x302E, 0x302F, 0x3131...0x318E, 0x3200...0x321E, 0x3260...0x327E, 0xA960...0xA97C, 0xAC00...0xD7FB, 0xFFA0...0xFFDC => .other,
            // Money.
            0x20A9, 0xFF04, 0xFFE0, 0xFFE1, 0xFFE5, 0xFFE6 => .other,
            0x3005...0x3007, 0x3021...0x3029, 0x3031...0x3035, 0x3038...0x303C, 0x303F => .wide,
            0x3000...0x3004, 0x3008...0x3020, 0x302A...0x302D, 0x3030, 0x3036, 0x3037, 0x303D, 0x303E, 0x30A0, 0x30FB => .sign,
            0xFE10...0xFE19, 0xFE30...0xFE6B => .sign,
            0xFF01...0xFF03, 0xFF05...0xFF0F, 0xFF1A...0xFF20, 0xFF3B...0xFF40, 0xFF5B...0xFF65 => .sign,
            else => .wide,
        };
    }
};

/// The last character of `text`, or the first one.
fn beside(text: []const u8, is_last: bool) u21 {
    var from: usize = 0;
    if (is_last) {
        from = text.len - 1;
        while (from != 0 and text[from] & 0xC0 == 0x80) from -= 1;
    }
    const len = @min(std.unicode.utf8ByteSequenceLength(text[from]) catch 1, text.len - from);
    return std.unicode.utf8Decode(text[from..][0..len]) catch 0xFFFD;
}

/// The last one, or the first one, that is no mark of another, no joiner and no mark of a direction or a hyphen that nobody sees.
fn shownBeside(text: []const u8, is_last: bool) u21 {
    var rest = text;
    while (rest.len != 0) {
        const cp = beside(rest, is_last);
        if (cp != soft_hyphen and !in(classes.of(cp).class, &.{ .cm, .zwj, .wj })) return cp;
        const len = std.unicode.utf8CodepointSequenceLength(cp) catch 1;
        rest = if (is_last) rest[0..rest.len -| len] else rest[@min(len, rest.len)..];
    }
    return 0;
}

test "the end of a line of the source is no space in Chinese and Japanese" {
    for ([_]struct { []const u8, []const u8, bool }{
        .{ "\u{65E5}", "\u{672C}", true },
        .{ "\u{FF26}", "\u{FF83}", true },
        .{ "\u{FF83}", "\u{6E2C}", true },
        // Korean has spaces, and so has what is no wider than a letter.
        .{ "\u{65E5}", "\u{C5B8}", false },
        .{ "\u{FFA1}", "\u{65E5}", false },
        .{ "\u{65E5}", "a", false },
        .{ "\u{65E5}", "\u{20A9}1", false },
        .{ "\u{65E5}", "\u{1F600}", false },
        // A sign has its own room.
        .{ "\u{3001}", "Edge", true },
        .{ "Edge", "\u{30FB}", true },
        .{ "\u{FF01}\u{3000}", "English", true },
        // Beside a zero width space there is none for anybody.
        .{ "\u{65E5}\u{200B}", "\u{C5B8}", true },
        .{ "a", "\u{200B}b", true },
        // What nobody sees does not stand between.
        .{ "\u{793E}\u{FE00}", "\u{845B}\u{E0100}", true },
        .{ "\u{845B}\u{AD}", "\u{200E}\u{845B}", true },
        .{ "a", "b", false },
    }) |row| for ([_][]const u8{ "\n", " \n\t\n ", "\r\n" }) |feed| {
        errdefer std.debug.print("{s} and {s}\n", .{ row[0], row[1] });
        const text = try std.mem.concat(std.testing.allocator, u8, &.{ row[0], feed, row[1] });
        defer std.testing.allocator.free(text);
        try std.testing.expectEqual(if (row[2]) row[0].len + feed.len else null, unbroken(text, row[0].len));
    };
    // Spaces alone are one, and the end of a text says nothing.
    try std.testing.expectEqual(null, unbroken("\u{65E5} \u{672C}", 3));
    try std.testing.expectEqual(null, unbroken("\u{65E5}\n", 3));
    try std.testing.expectEqual(null, unbroken("\n\u{65E5}", 0));
}

test "a line ends where UAX #14 has it" {
    // Lines of LineBreakTest-18.0.0.txt (https://www.unicode.org/Public/18.0.0/ucd/auxiliary/), but for those that ask what stands before a
    // space. (All 19,346 of the file were run once, with the same result: GitHub #1209.)
    for ([_][]const u8{
        "can't",
        "can’t",
        "'can' ÷not",
        "bug(s)     ",
        "..÷ま÷す。÷XML÷の..",
        "1̈b(a)-÷(b)",
        "give ÷book(s).",
        "(s)he",
        "{s}÷he",
        "ˈsIləb(ə)l",
        "ˈsIləb{ə}÷l",
        "code(s.)",
        "code(s!)",
        "code\\÷(s\\)",
        "code{s}!",
        "cod(e)…÷(s)",
        "(cod(e)…)s",
        "(con-)lang",
        "(con)-÷lang",
        "(con)‑lang",
        "{con-}÷lang",
        "cré(é)÷(e)",
        "ambigu(«̈»)÷(ë)",
        "(czerwono)\u{AD}÷\u{2011}niebieska",
        "operator[]÷(0);",
        "本÷(を)÷読÷む",
        "本÷(「を」)÷読÷む",
        "本÷「(を)」÷読÷む",
        "(ニュー・)÷ヨー÷ク",
        "{ニュー}・÷ヨー÷ク",
        "(ᡐᡆᡑᡆ÷᠆)ᠪᠢᠴᠢᠭ᠌",
        "{http://}÷xn--÷a",
        "(0,1)+(2,3)⊕(−4,5)⊖(6,7)",
        "{0,1}+{2,3}÷⊕{−4,5}÷⊖{6,7}",
        "हिन्दी ",
        "없÷어÷요 ÷or ÷못",
        "う　÷え　÷お」",
        "ピュー÷タ÷で÷使÷用÷す÷る",
        "a.2 ÷本",
        "a.2　÷3",
        "봤÷어. ÷A.2 ÷볼",
        "に÷「バ÷(ba)」÷や÷「ス",
        "る÷「UK÷ポ÷ン÷ド」）、÷エ",
        "て÷「봤÷어?」÷と",
        "例：÷「あ　÷い",
        "典÷『ウィ÷キ",
        "る。÷dog÷（犬）÷を",
        "点 ÷[編÷集]",
        "（ザ・÷ク÷イッ÷ク・÷ブ",
        "p÷（ク÷イッ÷ク・÷ブ",
        "ガ÷ワ」。÷こ",
        "쪽÷이÷에÷요?」÷と÷聞",
        "ab\"（ま",
        "は、\"The ",
        "90\" ÷と",
        "しょ÷う。。。",
        "き、!!、!!!÷と",
        "た、⁉÷(!?)÷の",
        "せ！÷100%÷の÷完",
        "ァ÷ベッ÷ト÷26÷字÷を",
        "例：÷£23",
        "ま。÷ab ",
        "🇷🇺\u{200B}÷🇸🇪",
        "𑼦÷𑼂𑼭÷𑼦𑽂𑼦÷𑼱𑽁",
        "ᯗᯬ÷ᯒᯪᯉ᯳÷ᯂᯧᯉ᯳",
        "e◌̂◌̣",
        "◌᭄◌᭄ᬬ",
        "Et ÷vise ÷au ÷front ÷mon ÷père",
        "— ÷Không ÷ai ÷hãm ÷bao ÷giờ",
        "$-5 ÷-.3 ÷£(123.456) ÷123.€ ÷+.25 ÷1/2",
        "Mac ÷Pro ÷-tietokone",
        "子÷曰：÷“学÷而÷时÷习÷之，÷不÷亦÷说÷乎？÷有÷朋÷自÷远÷方÷来，÷不÷亦÷乐÷乎？÷人÷不÷知÷而÷不÷愠，÷不÷亦÷君÷子÷乎？”",
        "哪÷一÷所÷中÷国÷学÷校÷乃÷“为÷各÷省÷派÷往÷日÷本÷游÷学÷之÷首÷倡”？",
        "毕÷士÷悌÷（1901÷年÷—÷1936÷年），÷朝÷鲜÷籍÷红÷军÷将÷领",
        "2000÷年÷获÷得÷了÷《IGN》÷的“Best ÷Game ÷Boy ÷Strategy”奖。",
        "Anmerkung: ÷„White“ ÷bzw. ÷‚白÷人‘ ÷– ÷in ÷der ÷Amtlichen ÷Statistik",
        "the ÷Akkadian ÷suffix ÷-ī",
        "the ÷Hebrew ÷suffix ÷־י",
        "Let ÷ש ÷≔ ÷|÷𝑆|",
    }) |line| try expectMarked(false, .{}, line);
}

test "between the signs of ASCII a line ends in fewer places" {
    for ([_][]const u8{
        "a!important",   "23/Jan/2024", "a|b||c",
        "-13, ÷−13 ÷-moz-÷thing",
        "ABCD-÷1234-÷5678",
        "http://a.b/c?÷d=e&f=g",
        "<b>a</b><br/>",
        "a!=b, ÷{a}b ÷{a}÷<b> ÷a!÷<b",
        "C++ ÷C:\\path ÷$(document).ready()",
        "f(x)÷(y)÷[0]÷(1)",
        "100%$ ÷$5.00 ÷a,$5",
        "rock-'n'-÷roll",
        "\"(a)\" ÷'non-'",
        "a--÷b-÷c ÷--save-÷dev",
        "what?÷no ÷what?! ÷what?)",
        "1/2 ÷10:30",
        "x=(1+2)*(3)",
        // Beside another character the annex's rules are what counts.
        "/÷é",
        "é/÷é",
        "!÷日",
        "日-1 ÷あ-1 ÷é-÷1",
    }) |line| try expectMarked(true, .{}, line);
}

test "a dash, an ellipsis, a space of another width and a zero width space" {
    for ([_][]const u8{
        "aa÷—÷aa",
        "aa–÷aa",
        "aa…÷aa",
        "aa‐÷aa‑aa",
        "aa\u{200B}÷aa",
        "aa\u{2009}÷aa",
        "aa\u{A0}aa",
        "aa\u{202F}aa",
        "aa\u{2060}aa",
        "aa\u{FEFF}aa",
        "aa\u{3000}÷aa",
        "pp. ÷10–÷20",
        "aa\u{2007}aa",
        "“aa”—“aa”",
        "aa÷´aa",
        "a·a",
        "10°",
        "€5 ÷5 ÷€",
        // A joiner keeps what is beside it.
        "a\u{200D}日",
        "👩\u{200D}👩\u{200D}👧÷👍🏽",
        "🇩🇪÷🇫🇷",
    }) |line| try expectMarked(true, .{}, line);
}

test "behind a soft hyphen, but one that begins a word" {
    for ([_][]const u8{
        "ab\u{AD}÷cd",
        "12\u{AD}÷34",
        "ab\u{AD}÷(cd",
        "ab\u{AD})cd",
        "ab\u{AD}.cd",
        "ab\u{AD}-÷cd",
        "ab-\u{AD}÷cd",
        "ab\u{AD}\u{AD}÷cd",
        "ab\u{AD}÷\u{A0}cd",
        "ab\u{AD}\u{2060}cd",
        "ab\u{AD}\u{200B}÷cd",
        "ab\u{200B}÷\u{AD}÷cd",
        "\u{AD}ab\u{AD}÷cd",
        "ab ÷\u{AD}cd ÷\u{AD}\u{AD}ef",
        "日\u{AD}÷本",
    }) |line| try expectMarked(true, .{}, line);
    try expectMarked(true, .{ .words = .keep_all }, "日\u{AD}÷本語");
    try expectMarked(true, .{ .words = .break_all }, "a÷b\u{AD}÷c");
}

test "line-break: loose, normal and strict" {
    const Case = struct { []const u8, []const u8, []const u8 };
    // By default and in `strict`; in `normal`; in `loose`; Japanese all of them.
    for ([_]Case{
        .{ "ニュー÷ス", "ニ÷ュ÷ー÷ス", "ニ÷ュ÷ー÷ス" },
        .{ "あっ÷た", "あ÷っ÷た", "あ÷っ÷た" },
        .{ "時々÷人", "時々÷人", "時÷々÷人" },
        .{ "日〜÷本゠÷日", "日÷〜÷本÷゠÷日", "日÷〜÷本÷゠÷日" },
        .{ "日・÷本：÷日！÷本？", "日・÷本：÷日！÷本？", "日÷・÷本÷：÷日÷！÷本÷？" },
        .{ "日…÷本‥…", "日…÷本‥…", "日÷…÷本÷‥÷…" },
        .{ "日％÷￥日", "日％÷￥日", "日÷％÷￥÷日" },
        .{ "30℃÷日 ÷℃a ÷￥5 ÷a￥5", "30℃÷日 ÷℃a ÷￥5 ÷a￥5", "30÷℃÷日 ÷℃a ÷￥÷5 ÷a￥÷5" },
        .{ "日‐÷本–÷日", "日‐÷本–÷日", "日÷‐÷本÷–÷日" },
        // None of them lets a line begin with one of these, or end with an opening bracket.
        .{ "日。÷本、÷日）÷「本」", "日。÷本、÷日）÷「本」", "日。÷本、÷日）÷「本」" },
    }) |case| {
        try expectMarked(true, .{ .strictness = .strict, .ideographic = true }, case[0]);
        try expectMarked(true, .{ .strictness = .normal, .ideographic = true }, case[1]);
        try expectMarked(true, .{ .strictness = .loose, .ideographic = true }, case[2]);
    }
    // In another language `normal` lets a line begin with a small kana alone, and `loose` has the signs that are Chinese and Japanese alone as they
    // are.
    try expectMarked(true, .{ .strictness = .normal }, "ニ÷ュ÷日〜÷本");
    try expectMarked(true, .{ .strictness = .loose }, "ニ÷ュ÷ー÷ス〜÷本：÷日％÷日÷‐÷本");
}

test "line-break: anywhere ends a line around every character that a reader sees" {
    for ([_][]const u8{ "a÷.÷b÷\u{A0}÷c÷\u{2060}÷d", "日÷。÷「÷本", "é÷e\u{301}÷e", "각÷각", "🇩🇪÷🇫🇷÷👍🏽÷👩\u{200D}👧", "🏃\u{200D}♂\u{FE0F}÷a\u{200D}÷b", "日\u{200D}÷本", "(÷a÷)" }) |line| try expectMarked(true, .{ .strictness = .anywhere }, line);
}

test "word-break: keep-all and break-all" {
    for ([_][]const u8{ "日本語。÷日本語、÷日本", "한국어한국어", "窓ぎわの\u{200B}÷トットちゃん", "日本abc123", "日本-÷日本", "ニュースニュース" }) |line| try expectMarked(true, .{ .words = .keep_all }, line);
    for ([_][]const u8{ "a÷b÷c ÷d÷e", "a÷b,÷c÷d.", "(a÷b)÷c", "1÷2÷3.÷4", "日÷a÷本", "ก÷ข", "e\u{301}÷e", "ب÷ت" }) |line| try expectMarked(true, .{ .words = .break_all }, line);
    // What keeps a path or a tag whole keeps no word whole here; a sign of money and a closing bracket have what follows them. A syllable of
    // Korean letters is one, and no line begins with an iteration mark.
    for ([_][]const u8{ "a!÷b ÷c/÷d ÷{e}÷f ÷g|÷h", "a/÷(b) ÷$(c) ÷(d)%", "人々ゝ÷人÷ッ", "\u{1100}\u{1161}\u{11A8}÷\u{1100}\u{1161}÷각" }) |line| try expectMarked(true, .{ .words = .break_all }, line);
}

test "beside an atomic inline a line may end but where the text is glued to it" {
    const rules: Rules = .{};
    for ([_]struct { u21, bool }{ .{ 'a', true }, .{ ',', true }, .{ 0xA0, true }, .{ 0x202F, false }, .{ 0x2060, false } }) |case| {
        var before: Before = .object;
        try std.testing.expectEqual(case[1], before.takes(rules, case[0], ""));
        try std.testing.expectEqual(case[1], before.takesObject());
    }
}
