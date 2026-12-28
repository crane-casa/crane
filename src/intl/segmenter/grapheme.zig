//! The letters of a text as a person sees them: Unicode's extended grapheme clusters (UAX #29, 3.1), of Unicode 18.0.0.
//! Spec: https://www.unicode.org/reports/tr29/tr29-49.html (specs/unicode/tr29.md)
//!
//! What a character is to its neighbors is in grapheme_classes.zig, which tools/unicode/generate_grapheme_tables.zig makes from Unicode's files; the rules
//! are here. Chrome, Firefox and Safari go by ICU's and ICU4X's tables of the same files; Safari's caret stops inside Thai's "\u{E01}\u{E33}" all the same
//! (GitHub #2088).

const std = @import("std");
const infra = @import("infra");
const classes = @import("grapheme_classes.zig");
const Class = classes.Class;

/// What the rules have to know of the text so far. It goes on over the end of a letter: a flag is told by how many there are, and a sign that links the
/// consonant behind it may be behind an end.
const State = struct {
    last: Class = .Control,
    /// Of the regional indicators right before, whether one has no partner (GB12, GB13).
    half_flag: bool = false,
    /// A linker is before, with nothing but `Extend`s behind it (GB9c).
    links: bool = false,
    /// A pictograph is before, with nothing but `Extend`s behind it; and a ZWJ behind those (GB11).
    pictograph: enum { none, extended, joined } = .none,

    /// Whether a letter ends before a character of the class `now`, which is part of the text from here on.
    fn ends(self: *State, now: Class) bool {
        const does = self.isEnd(now);
        self.half_flag = now == .Regional_Indicator and !self.half_flag;
        self.links = switch (now) {
            .Linker, .Lone_Linker => true,
            .Extend, .ZWJ => self.links,
            else => false,
        };
        self.pictograph = switch (now) {
            .Extended_Pictographic => .extended,
            .Extend, .Linker, .Aside => if (self.pictograph == .extended) .extended else .none,
            .ZWJ => if (self.pictograph == .extended) .joined else .none,
            else => .none,
        };
        self.last = now;
        return does;
    }

    fn isEnd(self: *const State, now: Class) bool {
        const last = self.last;
        // GB3: CR x LF. GB4, GB5: otherwise an end after a control and before it.
        if (last == .CR and now == .LF) return false;
        switch (last) {
            .Control, .CR, .LF => return true,
            else => {},
        }
        switch (now) {
            .Control, .CR, .LF => return true,
            // GB9, GB9a: x (Extend | ZWJ | SpacingMark).
            .Extend, .Linker, .Aside, .ZWJ, .SpacingMark => return false,
            // GB6: L x (L | V | LV | LVT). GB7: (LV | V) x (V | T). GB8: (LVT | T) x T.
            .L, .LV, .LVT => if (last == .L) return false,
            .V => if (last == .L or last == .LV or last == .V) return false,
            .T => if (last == .LV or last == .V or last == .LVT or last == .T) return false,
            // GB9c: Linker Extend* x Consonant.
            .Consonant => if (self.links) return false,
            // GB11: Extended_Pictographic Extend* ZWJ x Extended_Pictographic.
            .Extended_Pictographic => if (self.pictograph == .joined) return false,
            // GB12, GB13: two regional indicators, and two more.
            .Regional_Indicator => if (self.half_flag) return false,
            .Other, .Lone_Linker, .Prepend => {},
        }
        // GB9b: Prepend x. GB999: otherwise everywhere.
        return last != .Prepend;
    }
};

/// The letters of a string, one after the other. Half of a surrogate pair is a letter by itself, and so is a byte that is no character's.
pub const GraphemeIterator = struct {
    text: []const u8,
    /// Where the next letter begins.
    pos: usize,
    state: State,

    pub fn init(text: []const u8) GraphemeIterator {
        return .{ .text = text, .pos = 0, .state = .{} };
    }

    /// Returns the next grapheme cluster, or null if at end
    pub fn next(self: *GraphemeIterator) ?[]const u8 {
        const start = self.pos;
        var points: infra.wtf8.CodePoints = .{ .bytes = self.text, .at = start };
        const first = points.next() orelse return null;
        // (That it ends the letter before it was asked then.)
        if (start == 0) _ = self.state.ends(classes.of(first));
        while (true) {
            self.pos = points.at;
            const cp = points.next() orelse break;
            if (self.state.ends(classes.of(cp))) break;
        }
        return self.text[start..self.pos];
    }

    /// Reset iterator to beginning
    pub fn reset(self: *GraphemeIterator) void {
        self.* = .init(self.text);
    }
};

// ============================================================================
// Tests
// ============================================================================

test "grapheme iterator: ASCII text" {
    var iter = GraphemeIterator.init("Hello");
    try std.testing.expectEqualStrings("H", iter.next().?);
    try std.testing.expectEqualStrings("e", iter.next().?);
    try std.testing.expectEqualStrings("l", iter.next().?);
    try std.testing.expectEqualStrings("l", iter.next().?);
    try std.testing.expectEqualStrings("o", iter.next().?);
    try std.testing.expect(iter.next() == null);
}

test "grapheme iterator: combining characters" {
    // e + combining acute accent = one grapheme
    var iter = GraphemeIterator.init("e\u{0301}");
    const cluster = iter.next().?;
    try std.testing.expectEqualStrings("e\u{0301}", cluster);
    try std.testing.expect(iter.next() == null);
}

test "grapheme iterator: CRLF" {
    var iter = GraphemeIterator.init("\r\n");
    // CR + LF should be one grapheme (GB3)
    try std.testing.expectEqualStrings("\r\n", iter.next().?);
    try std.testing.expect(iter.next() == null);
}

test "grapheme iterator: emoji with modifier" {
    // Thumbs up + skin tone modifier
    var iter = GraphemeIterator.init("\u{1F44D}\u{1F3FB}");
    const cluster = iter.next().?;
    try std.testing.expectEqualStrings("\u{1F44D}\u{1F3FB}", cluster);
    try std.testing.expect(iter.next() == null);
}

test "grapheme iterator: flag emoji pair" {
    // US flag = U+1F1FA U+1F1F8 (Regional Indicator pair)
    var iter = GraphemeIterator.init("\u{1F1FA}\u{1F1F8}");
    const cluster = iter.next().?;
    try std.testing.expectEqualStrings("\u{1F1FA}\u{1F1F8}", cluster);
    try std.testing.expect(iter.next() == null);
}

test "grapheme iterator: Hangul syllable" {
    // 한 (composed) - single grapheme
    var iter = GraphemeIterator.init("한");
    const cluster = iter.next().?;
    try std.testing.expectEqualStrings("한", cluster);
    try std.testing.expect(iter.next() == null);
}

test "Unicode's own test: each letter ends where it has it" {
    const rows = @import("grapheme_rows.zig").rows;
    var lines = std.mem.splitScalar(u8, rows, '\n');
    var count: usize = 0;
    while (lines.next()) |row| {
        errdefer std.debug.print("{s}\n", .{row});
        var text: std.ArrayList(u8) = .empty;
        defer text.deinit(std.testing.allocator);
        var ends: std.ArrayList(usize) = .empty;
        defer ends.deinit(std.testing.allocator);
        var words = std.mem.tokenizeScalar(u8, row, ' ');
        while (words.next()) |word| {
            if (word[0] != '+' and text.items.len != 0) try ends.append(std.testing.allocator, text.items.len);
            var bytes: [4]u8 = undefined;
            const length = try std.unicode.wtf8Encode(try std.fmt.parseInt(u21, std.mem.trimStart(u8, word, "+"), 16), &bytes);
            try text.appendSlice(std.testing.allocator, bytes[0..length]);
        }
        try ends.append(std.testing.allocator, text.items.len);
        var letters: GraphemeIterator = .init(text.items);
        var at: usize = 0;
        for (ends.items) |end| {
            at += letters.next().?.len;
            try std.testing.expectEqual(end, at);
        }
        try std.testing.expectEqual(null, letters.next());
        count += 1;
    }
    try std.testing.expectEqual(853, count);
}

test "one letter of each script is one, and the next is another" {
    for ([_][]const u8{ "\u{BA8}\u{BBF}", "\u{C15}\u{C3F}", "\u{C95}\u{CC0}", "\u{D15}\u{D3F}", "\u{A95}\u{ABF}", "\u{1780}\u{17B6}", "\u{1000}\u{1031}", "\u{E01}\u{E33}", "\u{915}\u{94D}\u{937}", "\u{915}\u{93F}", "e\u{301}", "\u{1F468}\u{1F3FD}\u{200D}\u{1F680}" }) |letter| {
        const text = try std.mem.concat(std.testing.allocator, u8, &.{ letter, "a", letter, letter });
        defer std.testing.allocator.free(text);
        var letters: GraphemeIterator = .init(text);
        for ([_][]const u8{ letter, "a", letter, letter }) |want| try std.testing.expectEqualStrings(want, letters.next().?);
        try std.testing.expectEqual(null, letters.next());
        // From the start again.
        letters.reset();
        try std.testing.expectEqualStrings(letter, letters.next().?);
    }
}

test "a byte that is no character's is a letter by itself, and so is half of a surrogate pair" {
    var letters: GraphemeIterator = .init("a\xFFe\u{301}\xE0\xAEb\xED\xA0\x80c");
    for ([_][]const u8{ "a", "\xFF", "e\u{301}", "\xE0", "\xAE", "b", "\xED\xA0\x80", "c" }) |want| try std.testing.expectEqualStrings(want, letters.next().?);
    try std.testing.expectEqual(null, letters.next());
}
