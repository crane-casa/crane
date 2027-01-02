//! `text-spacing-trim` (CSS Text 4, 8.5): the marks of Chinese and Japanese are as wide as an ideograph, and one half of most is empty. Two such halves beside one another are one too many, and so may be one at the
//! edge of a line. What is taken away is what the font says (glyphs/halves.zig), and nothing where it says nothing.
//!
//! The initial value, `normal`, does it between two marks, and at the end of a line for one that has no room there otherwise. So does Chrome 160; Firefox 162 and Safari 27.3 do not know the property and never
//! do it. The width of 国）（国 at 100 px in a font with `halt` is 350 px in the first and 400 px in the two others. ([ruling sel667-160])
//!
//! Who measures a text (text_metrics.zig), makes its lines (inline.zig) and looks for its letters on them (letters.zig) asks here which mark it is.

const std = @import("std");
const platform = @import("platform");
const halves = @import("glyphs").halves;
const text_metrics = @import("text_metrics.zig");

const Face = text_metrics.Face;
const Half = platform.FontHalf;
pub const How = platform.LayoutSpacingTrim;

/// What a character is for the one beside it (8.5.2). The narrow ones are brackets and quotation marks that are as wide as they are.
pub const Class = enum { none, open, close, middle, space, narrow_open, narrow_close };

/// On which line a mark is, and in which language.
pub const On = struct { down: bool = false, han: platform.LayoutHan = .unsaid };

pub const Mark = struct {
    class: Class = .none,
    /// What its font takes away of it.
    half: ?Half = null,

    /// That of `character` in `face`.
    pub noinline fn of(face: *const Face, character: u21, on: On) Mark {
        const half = if (halves.mayBe(character)) text_metrics.halfOf(face, character, on) else null;
        // By the side on which it is empty the font says what it is.
        if (half) |its| {
            const moved, const lost = .{ @as(i32, its.moves) * 4, @as(i32, its.narrows) };
            return .{ .half = its, .class = if (moved <= 3 * lost) .open else if (moved >= lost) .close else .middle };
        }
        return .{ .class = classOf(character) };
    }

    pub fn narrows(self: *const Mark) i16 {
        return if (self.half) |its| its.narrows else 0;
    }
};

/// By the character alone.
pub fn classOf(character: u21) Class {
    return switch (character) {
        0x3000 => .space,
        0x3008, 0x300A, 0x300C, 0x300E, 0x3010, 0x3014, 0x3016, 0x3018, 0x301A, 0x301D, 0xFF08, 0xFF3B, 0xFF5B, 0xFF5F => .open,
        // (A stop or a colon is what its font says: one that says nothing of it, as Noto Sans CJK of "；" on a line that goes down, has it for none of these. Chrome 160 and WPT text-spacing-trim-colon-001.html.)
        0x3009, 0x300B, 0x300D, 0x300F, 0x3011, 0x3015, 0x3017, 0x3019, 0x301B, 0x301E, 0x301F, 0xFF09, 0xFF3D, 0xFF5D, 0xFF60 => .close,
        0xB7, 0x2027, 0x30FB => .middle,
        '(', '[', '{', 0x2018, 0x201C, 0x201A, 0x201E, 0x2045, 0x207D, 0x208D, 0x2329 => .narrow_open,
        ')', ']', '}', 0x2019, 0x201D, 0x2046, 0x207E, 0x208E, 0x232A => .narrow_close,
        else => .none,
    };
}

pub const isOne = halves.mayBe;

/// Whether `character`, one from U+2018 on, may matter to this at all: no kana, no ideograph and no syllable of Korean does, which nearly all of a text in these languages is.
// inline: once for each letter of a text that is not in ASCII, and it is three comparisons.
pub inline fn mayMatter(character: u21) bool {
    return character < 0x3020 or character >= 0xFF00 and character <= 0xFF60 or character == 0x30FB;
}

/// Whether there may be a character in `text` whose neighbours matter to it: a mark as wide as an ideograph, or with `quotes` a quotation mark too. Never no where there is one. (All of it is looked at, 64 bytes at a time,
/// before its letters are read one by one: a text that has none asks nothing for each.)
pub fn mayBeIn(text: []const u8, quotes: bool) bool {
    // (A short one, all in ASCII.)
    if (text.len >= 4 and text.len <= 8) {
        const first: u32 = @bitCast(text[0..4].*);
        const last: u32 = @bitCast(text[text.len - 4 ..][0..4].*);
        if ((first | last) & 0x80808080 == 0) return false;
    } else if (text.len > 8 and text.len <= 16) {
        const first: u64 = @bitCast(text[0..8].*);
        const last: u64 = @bitCast(text[text.len - 8 ..][0..8].*);
        if ((first | last) & 0x8080808080808080 == 0) return false;
    }
    const Bytes = @Vector(16, u8);
    var highest: Bytes = @splat(0);
    var at: usize = 0;
    while (at + 64 <= text.len) : (at += 64) for (0..4) |i| {
        highest = @max(highest, @as(Bytes, text[at + 16 * i ..][0..16].*));
    };
    while (at + 16 <= text.len) : (at += 16) highest = @max(highest, @as(Bytes, text[at..][0..16].*));
    // (What is left is looked at with some that was, if there is that much.)
    if (text.len >= 16) highest = @max(highest, @as(Bytes, text[text.len - 16 ..][0..16].*));
    var top = @reduce(.Max, highest);
    if (text.len < 16) for (text) |byte| {
        top = @max(top, byte);
    };
    // (None of a script with them, as nearly each text is: they are from U+3000 on, and the quotation marks from U+2018.)
    if (top < @as(u8, if (quotes) 0xE2 else 0xE3)) return false;
    at = 0;
    while (at + 18 <= text.len) : (at += 16) {
        const first: Bytes = text[at..][0..16].*;
        const second: Bytes = text[at + 1 ..][0..16].*;
        const third: Bytes = text[at + 2 ..][0..16].*;
        if (@reduce(.Or, beginsMark(Bytes, first, second, third))) return true;
    }
    while (at + 3 <= text.len) : (at += 1) if (beginsMark(@Vector(1, u8), .{text[at]}, .{text[at + 1]}, .{text[at + 2]})[0]) return true;
    return false;
}

/// Where three bytes are one of U+2000 to U+203F or of U+3000 to U+303F, U+30FB, or one of U+FF00 to U+FF7F.
fn beginsMark(comptime Bytes: type, first: Bytes, second: Bytes, third: Bytes) @Vector(@typeInfo(Bytes).vector.len, bool) {
    const is = struct {
        fn is(bytes: Bytes, comptime what: u8) Bytes {
            return @select(u8, bytes == @as(Bytes, @splat(what)), @as(Bytes, @splat(0xFF)), @as(Bytes, @splat(0)));
        }
    }.is;
    const low = (is(first, 0xE2) | is(first, 0xE3)) & is(second, 0x80);
    const dot = is(first, 0xE3) & is(second, 0x83) & is(third, 0xBB);
    const wide = is(first, 0xEF) & (is(second, 0xBC) | is(second, 0xBD));
    return (low | dot | wide) != @as(Bytes, @splat(0));
}

test "a text that may have a mark is told from one that has none" {
    // Each character by itself, and behind as many letters as there are places in a pass.
    var room: [90]u8 = undefined;
    for (0..0x10000) |n| {
        const character: u21 = @intCast(n);
        if (character >= 0xD800 and character < 0xE000) continue;
        const is_wide = character >= 0x3000 and character != 0xFFFF and (isOne(character) or classOf(character) != .none);
        const is_quote = character >= 0x2018 and character <= 0x201F;
        if (!is_wide and !is_quote and character % 61 != 0) continue;
        for (0..80) |before| {
            @memset(&room, 'a');
            const len = try std.unicode.utf8Encode(character, room[before..]);
            for ([_]usize{ before + len, room.len }) |end| {
                if (is_wide) try std.testing.expect(mayBeIn(room[0..end], false));
                if (is_quote or is_wide) try std.testing.expect(mayBeIn(room[0..end], true));
                if (!is_wide and !mayMatter(character)) try std.testing.expect(!mayBeIn(room[0..end], false) or character >= 0xFF00 or character >= 0x3020 and character < 0x3040);
            }
        }
    }
    try std.testing.expect(!mayBeIn("", true));
    try std.testing.expect(!mayBeIn("a text in letters of ASCII, which is longer than one pass: \u{2019} is no mark that is as wide as an ideograph", false));
    try std.testing.expect(!mayBeIn("\u{65E5}\u{672C}\u{8A9E}\u{306E}\u{30AB}\u{30CA}", true));
}

/// Whether `character` is a full-width colon or dot (8.5.2).
pub fn isStop(character: u21) bool {
    return switch (character) {
        0x3001, 0x3002, 0xFF0C, 0xFF0E, 0xFF1A, 0xFF1B => true,
        else => false,
    };
}

pub const Side = enum { none, first, second };

/// Which of two characters that stand beside one another on a line loses its empty half (8.5.1); `is_larger`: the second one is in a larger size than the first.
pub fn between(first: Class, second: Class, is_larger: bool) Side {
    if (second == .open) switch (first) {
        .open, .middle, .space, .narrow_open => return .second,
        .close => return if (is_larger) .first else .second,
        else => {},
    };
    return if (first == .close) switch (second) {
        .close, .middle, .space, .narrow_close => .first,
        else => .none,
    } else .none;
}

/// Whether an opening mark that begins a line loses its half there; `is_first`: that line is the first one, or comes behind a line break.
pub fn atStart(how: How, is_first: bool) bool {
    return switch (how) {
        .space_all, .normal => false,
        .space_first => !is_first,
        .trim_start, .trim_both, .trim_all => true,
    };
}

test "which of two marks loses its empty half" {
    const Row = struct { Class, Class, bool, Side };
    for ([_]Row{
        .{ .open, .open, false, .second },        .{ .middle, .open, false, .second },       .{ .space, .open, false, .second },      .{ .close, .open, false, .second },
        .{ .close, .open, true, .first },         .{ .close, .close, false, .first },        .{ .close, .middle, false, .first },     .{ .close, .space, false, .first },
        .{ .narrow_open, .open, false, .second }, .{ .close, .narrow_close, false, .first }, .{ .close, .narrow_open, false, .none }, .{ .narrow_close, .open, false, .none },
        .{ .open, .close, false, .none },         .{ .open, .middle, false, .none },         .{ .middle, .close, false, .none },      .{ .none, .open, false, .none },
        .{ .close, .none, false, .none },         .{ .middle, .middle, false, .none },
    }) |row| try std.testing.expectEqual(row[3], between(row[0], row[1], row[2]));
}

pub const no_edges: Edges = .{};

/// The marks at the ends of the pieces of a formatting context, which lose their empty half by where a line begins and ends, by box and place in the text. Only pieces with `Piece.Rare.marks` have any.
pub const Edges = struct {
    opens: Map = .empty,
    closes: Map = .empty,
    /// The language of each text that has such marks in an installed font.
    hans: std.AutoHashMapUnmanaged(u32, platform.LayoutHan) = .empty,

    const Map = std.AutoHashMapUnmanaged(u64, Edge);

    pub const Edge = struct {
        /// How much wider it is without its half, in px: less than nothing.
        half: f64,
        how: How,
        /// What is beside it takes the half away, where that is on its line; and whether the piece is as wide as without it now.
        pair: bool = false,
        now: bool = false,
        /// It is a full stop, a comma or a colon, which the end of a line alone takes no half of: where the last "。" of a line lacks half a letter the line is broken before the letter that it stands behind. By 8.5.2 they are closing marks there
        /// too; Chrome 160 has it so, and WPT css/css-text/word-break/word-break-normal-ja-004.html (docs/deviations.md).
        is_stop: bool = false,

        /// It has lost its half, or not: `width` is the piece's.
        fn set(self: *Edge, width: *f64, is_lost: bool) void {
            if (self.now == is_lost) return;
            width.* += if (is_lost) self.half else -self.half;
            self.now = is_lost;
        }
    };

    fn key(box: u32, at: usize) u64 {
        return @as(u64, box) << 32 | @as(u32, @intCast(at));
    }

    pub fn any(self: *const Edges) bool {
        return self.opens.count() + self.closes.count() + self.hans.count() != 0;
    }

    pub fn hanOf(self: *const Edges, box: u32) platform.LayoutHan {
        return self.hans.get(box) orelse .unsaid;
    }

    pub fn open(self: *const Edges, box: u32, from: usize) ?*Edge {
        return self.opens.getPtr(key(box, from));
    }

    pub fn close(self: *const Edges, box: u32, behind: usize) ?*Edge {
        return self.closes.getPtr(key(box, behind));
    }

    /// The mark that piece `from` to `end` of `box`'s text begins with, and the one that it ends with, as they are in `width` now.
    pub fn put(self: *Edges, allocator: std.mem.Allocator, box: u32, place: usize, is_open: bool, edge: Edge) error{OutOfMemory}!void {
        try (if (is_open) &self.opens else &self.closes).put(allocator, key(box, place), edge);
    }

    /// Has the marks of `piece` as `other` has them.
    pub fn take(self: *Edges, allocator: std.mem.Allocator, other: *const Edges, piece: anytype) error{OutOfMemory}!void {
        if (other.hans.get(piece.box)) |han| try self.hans.put(allocator, piece.box, han);
        if (other.open(piece.box, piece.from)) |edge| try self.put(allocator, piece.box, piece.from, true, edge.*);
        if (other.close(piece.box, piece.from + piece.len)) |edge| try self.put(allocator, piece.box, piece.from + piece.len, false, edge.*);
    }

    /// `piece` comes onto a line: behind something, or as the first thing of it (`starts`; `is_first`: as `atStart` has it).
    pub fn stand(self: *const Edges, piece: anytype, starts: bool, is_first: bool) void {
        if (self.open(piece.box, piece.from)) |edge| edge.set(&piece.width, if (starts) atStart(edge.how, is_first) else edge.pair);
        if (self.close(piece.box, piece.from + piece.len)) |edge| edge.set(&piece.width, edge.pair);
    }

    /// How much less room `piece` may have at the end of a line than it has now: nothing or more.
    pub fn givesAtEnd(self: *const Edges, piece: anytype) f64 {
        const edge = self.close(piece.box, piece.from + piece.len) orelse return 0;
        return if (edge.now or edge.is_stop and edge.how != .trim_both) 0 else -edge.half;
    }

    /// `piece` ends its line, on which there is `room` beside all that is there now. "Half-width glyphs (flush) at the end of each line if it does not otherwise fit"; `trim-both` has them always.
    pub fn end(self: *const Edges, piece: anytype, room: f64) void {
        const edge = self.close(piece.box, piece.from + piece.len) orelse return;
        const more = if (edge.now) -edge.half else 0;
        edge.set(&piece.width, edge.how == .trim_both or room < more and !edge.is_stop);
    }

    /// How much wider `piece` is as the first thing of a line than it is now.
    pub fn moreAtStart(self: *const Edges, piece: anytype, is_first: bool) f64 {
        const edge = self.open(piece.box, piece.from) orelse return 0;
        const is_lost = atStart(edge.how, is_first);
        return if (is_lost == edge.now) 0 else if (is_lost) edge.half else -edge.half;
    }

    /// And as the last thing of one that is as wide as it likes.
    pub fn moreAtEnd(self: *const Edges, piece: anytype) f64 {
        const edge = self.close(piece.box, piece.from + piece.len) orelse return 0;
        const is_lost = edge.how == .trim_both;
        return if (is_lost == edge.now) 0 else if (is_lost) edge.half else -edge.half;
    }

    /// Whether the mark at either end of `piece` has lost its half.
    pub fn lost(self: *const Edges, piece: anytype) [2]bool {
        return .{
            if (self.open(piece.box, piece.from)) |edge| edge.now else false,
            if (self.close(piece.box, piece.from + piece.len)) |edge| edge.now else false,
        };
    }
};
