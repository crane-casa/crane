//! Words of the scripts of India in a text, and of Khmer, Burmese, Thai and Lao, which are meant too where the layout says "of India" (GitHub #2061; glyphs/syllables.zig): which characters are shaped together, and how wide each of their syllables is in a face. What a line counts with
//! (text_metrics.zig, letters.zig) and what is drawn (text_writer.zig) are asked of the same ones, so that the two agree.

const std = @import("std");
const glyphs = @import("glyphs");
const joining = glyphs.joining;
const syllables = glyphs.syllables;
const machine_fonts = @import("machine_fonts.zig");
const text_metrics = @import("text_metrics.zig");

const Face = text_metrics.Face;

pub const isOne = syllables.isOne;

/// So many characters are shaped together at the most: words are shorter.
pub const most = 48;

/// Characters of a text that are shaped together.
pub const Run = struct {
    characters: [most]u21,
    count: usize,
    /// Where they are in the text, in bytes.
    from: usize,
    end: usize,

    pub fn all(self: *const Run) []const u21 {
        return self.characters[0..self.count];
    }

    /// The syllables, one after the other.
    pub fn each(self: *const Run) Syllables {
        return .{ .run = self, .end = self.from };
    }

    pub const Syllables = struct {
        run: *const Run,
        at: usize = 0,
        number: usize = 0,
        /// Where the last one ends in the text.
        end: usize,

        /// Where the next one is in the text, and which one it is.
        pub fn next(self: *Syllables) ?struct { number: usize, from: usize, end: usize } {
            const rest = self.run.all()[self.at..];
            if (rest.len == 0) return null;
            const count = syllables.length(rest);
            const from = self.end;
            for (rest[0..count]) |character| self.end += std.unicode.utf8CodepointSequenceLength(character) catch 1;
            self.at += count;
            self.number += 1;
            return .{ .number = self.number - 1, .from = from, .end = self.end };
        }
    };
};

fn isJoiner(character: u21) bool {
    return character == 0x200C or character == 0x200D;
}

/// Those from `at` on in `text`, where one of them begins.
pub fn runAt(text: []const u8, at: usize) Run {
    var run: Run = .{ .characters = undefined, .count = 0, .from = at, .end = at };
    var ends: [most]usize = undefined;
    var script: ?usize = null;
    while (run.end < text.len) {
        var next = run.end;
        const character = text_metrics.decoded(text, &next);
        if (!isJoiner(character)) {
            const own = syllables.scriptOf(character) orelse break;
            if (script) |its| if (its != own) break;
            script = own;
        }
        if (run.count == most) {
            // As many whole syllables as there is room for.
            var count: usize = 0;
            while (count < most) {
                const more = syllables.length(run.characters[count..]);
                if (count != 0 and count + more >= most) break;
                count += more;
            }
            run.count = @min(count, most);
            run.end = ends[run.count - 1];
            return run;
        }
        run.characters[run.count] = character;
        ends[run.count] = next;
        run.count += 1;
        run.end = next;
    }
    return run;
}

/// Those that the character at `at` in `text` is shaped with, which is one of them. `known`: where one such run begins, or ends, at `at` or before it; or 0. Nobody goes back farther than that for where the
/// first one begins, so who reads a text from run to run reads it once (GitHub #2714).
pub fn runAround(text: []const u8, at: usize, known: usize) Run {
    var from = at;
    var before = at;
    while (before > known) {
        before -= 1;
        while (before != 0 and text[before] & 0xC0 == 0x80) before -= 1;
        var end = before;
        const character = text_metrics.decoded(text, &end);
        // (A joiner before the first one is not read.)
        if (isOne(character)) from = before else if (!isJoiner(character)) break;
    } else if (known != 0) from = known;
    while (true) {
        const run = runAt(text, from);
        if (run.end > at or run.end == from) return run;
        from = run.end;
    }
}

/// How wide each syllable is, in 1/2048 em.
pub const Widths = struct {
    each: [most]i32,
    count: usize = 0,

    pub fn total(self: *const Widths) i64 {
        var all: i64 = 0;
        for (self.each[0..self.count]) |own| all += own;
        return all;
    }
};

/// The syllables of `run` in `face`; false where its font has no rules for them: they are letters one behind the other then.
pub fn widthsOf(face: *const Face, run: *const Run, out: *Widths) bool {
    out.count = 0;
    if (run.count == 0) return false;
    if (face.base) |base| return face.how != .upright and widthsOf(base, run, out);
    if (face.square) return false;
    out.count = if (face.page) |page| page.syllables(run.all(), &out.each) else machine_fonts.syllables(face, run.all(), &out.each);
    return out.count != 0;
}

// ---- Words whose letters are joined ----

/// Letters of Arabic and its kin that stand beside one another, in a font of the page's own that has rules for them (glyphs/arabic.zig; GitHub #1588): the letters of every other font are measured one by one, with what
/// the font has them wider for where they are joined.
pub const Joined = struct {
    /// With a joiner before them, and one behind them, where a letter beyond is joined to them.
    characters: [most]u21 = undefined,
    count: usize = 0,
    begins: bool = false,
    ends: bool = false,
    /// Where they are in the text, in bytes.
    from: usize,
    end: usize,
    /// How wide each of `characters` is, in 1/2048 em.
    each: [most]i32 = undefined,

    /// So many of a text are read together: longer words are parted, whose parts are joined.
    const most_letters = @min(most, glyphs.arabic.most) - 2;

    pub fn isAmong(character: u21) bool {
        return joining.isJoining(character) or isJoiner(character) or character >= 0x300 and character < 0x370;
    }

    /// Those from `from` on in `text`, before `end`. `before`, `after`: the letters beyond the two, which they may be joined to; 0 for none. `farther`: the one before `before`, where that is a lam of another element; 0 for none or where nobody knows.
    /// Null where `face` has no rules for them.
    pub fn at(face: *const Face, text: []const u8, from: usize, end: usize, farther: u21, before: u21, after: u21) ?Joined {
        if (face.base) |base| return if (face.how == .upright) null else at(base, text, from, end, farther, before, after);
        const page = face.page orelse return null;
        if (face.square or !page.joinsByRules()) return null;
        var self: Joined = .{ .from = from, .end = from };
        self.begins = before != 0;
        if (self.begins) self.add(joining.joiner);
        var letter: u21 = 0;
        const least = self.count;
        while (self.end < end and self.count - least < most_letters) {
            var next = self.end;
            const character = text_metrics.decoded(text[0..end], &next);
            if (!isAmong(character)) break;
            if (!joining.isTransparent(character)) {
                if (self.begins and letter == 0 and !joining.joins(before, character)) {
                    // (It is joined to nothing before it after all.)
                    self.begins = false;
                    std.mem.copyForwards(u21, self.characters[0 .. self.count - 1], self.characters[1..self.count]);
                    self.count -= 1;
                }
                letter = character;
            }
            self.add(character);
            self.end = next;
        }
        if (letter == 0) return null;
        // What comes behind: the rest of a long word, or the letter beyond the text.
        var behind = after;
        var next = self.end;
        while (next < end) {
            const character = text_metrics.decoded(text[0..end], &next);
            if (joining.isTransparent(character)) continue;
            behind = character;
            break;
        }
        self.ends = behind != 0 and joining.joins(letter, behind);
        const count = self.count;
        if (self.ends) self.add(joining.joiner);
        if (page.syllables(self.characters[0..self.count], &self.each) != self.count) return null;
        self.count = count;
        // (An alef behind the lam of another element has there what its box has: inline.zig `Collector.widerAt`.)
        if (self.begins and before == joining.lam and from == 0) if (page.alefBehind(joining.joins(farther, before), before, self.characters[1])) |its| {
            if (std.mem.indexOfScalar(u21, &joining.alefs, self.characters[1]) != null) self.each[1] = its.behind;
        };
        return self;
    }

    fn add(self: *Joined, character: u21) void {
        self.characters[self.count] = character;
        self.count += 1;
    }

    /// What the font was asked for: `characters` with the joiner behind them.
    pub fn asked(self: *const Joined) []const u21 {
        return self.characters[0 .. self.count + @intFromBool(self.ends)];
    }

    /// How wide what stands from `from` to `end` of the text is.
    pub fn unitsIn(self: *const Joined, from: usize, end: usize) i64 {
        var all: i64 = 0;
        var place = self.from;
        const first: usize = @intFromBool(self.begins);
        // (The joiners at the two ends are none of the text, and as wide as nothing.)
        for (self.characters[first..self.count], self.each[first..self.count]) |character, own| {
            if (place >= from and place < end) all += own;
            place += std.unicode.utf8CodepointSequenceLength(character) catch 1;
        }
        return all;
    }

    /// The letter that ends them, or what a joiner behind it says, for who reads on (text_metrics.zig `Reading.before`); and whether that is joined to the one before it.
    pub fn last(self: *const Joined) struct { u21, bool } {
        var i = self.count;
        while (i != 0) {
            i -= 1;
            const character = self.characters[i];
            if (character == joining.non_joiner) return .{ 0, false };
            if (joining.isTransparent(character)) continue;
            if (character == joining.joiner) return .{ character, false };
            var j = i;
            while (j != 0) {
                j -= 1;
                if (!joining.isTransparent(self.characters[j])) return .{ character, joining.joins(self.characters[j], character) };
            }
            return .{ character, false };
        }
        return .{ 0, false };
    }
};

/// The run that was asked for last by somebody who goes over a text letter by letter, and how wide each of its syllables is: the next letter is in it, or in the one behind it. Of one text and one face.
pub const Known = struct {
    /// Where it is in the text; nothing is known yet where `end` is 0.
    from: usize = 0,
    end: usize = 0,
    /// How many syllables it has; null: they are not shaped.
    count: ?usize = null,
    /// Where each of them ends, in bytes from `from` on, and how wide it is, in 1/2048 em.
    ends: [most]u8 = undefined,
    each: [most]i32 = undefined,

    /// The one that the character at `at` is in.
    fn find(self: *Known, face: *const Face, text: []const u8, at: usize) void {
        const run = runAround(text, at, if (self.end <= at) self.end else 0);
        self.from = run.from;
        self.end = run.end;
        self.count = null;
        var widths: Widths = .{ .each = undefined };
        if (!widthsOf(face, &run, &widths)) return;
        var each = run.each();
        while (each.next()) |own| if (own.number < widths.count) {
            self.ends[own.number] = @intCast(own.end - run.from);
            self.each[own.number] = widths.each[own.number];
            self.count = own.number + 1;
        };
    }

    /// The width of what stands from `from` to `end` in `text`, a letter or more, whose first one is of these: that of the syllables which begin there. Null where they are not shaped.
    pub noinline fn unitsIn(self: *Known, face: *const Face, text: []const u8, from: usize, end: usize) ?i64 {
        var at = from;
        var all: i64 = 0;
        while (at < end) {
            var next = at;
            // (The joiners behind it, and what else is of the letter.)
            if (!isOne(text_metrics.decoded(text, &next))) {
                at = next;
                continue;
            }
            if (at < self.from or at >= self.end) self.find(face, text, at);
            const count = self.count orelse return null;
            var begins = self.from;
            for (self.ends[0..count], self.each[0..count]) |ends, own| {
                if (begins >= from and begins < end) all += own;
                begins = self.from + ends;
            }
            if (self.end <= at) return null;
            at = self.end;
        }
        return all;
    }
};

/// How many letters `run` has for who puts room behind each (CSS Text 3 8.2).
pub fn lettersOf(text: []const u8, run: *const Run) u32 {
    var count: u32 = 0;
    var at = run.from;
    while (at < run.end) : (count += 1) at += text_metrics.letterLength(text[at..run.end]);
    return count;
}

test "who goes over a text letter by letter is told of each what somebody is who asks for that one alone" {
    const testing = std.testing;
    const face = text_metrics.Font.of(&.{ .font_size = 100, .font_generic = .sans_serif }).face;
    var text: [2000]u8 = undefined;
    var writer: std.Io.Writer = .fixed(&text);
    // Three scripts, a joiner at a place where a run is cut, and letters of none.
    for ([_]struct { []const u8, usize }{
        .{ "\u{E01}\u{E32}", 60 },                       .{ " a ", 1 },               .{ "\u{915}\u{93F}", 24 },
        .{ "\u{200D}\u{915}\u{94D}\u{200C}\u{937}", 1 }, .{ "\u{1780}\u{17B6}", 30 }, .{ "x\u{200D}\u{E01}", 1 },
        .{ "\u{995}\u{9BF}", 50 },
    }) |part| for (0..part[1]) |_| try writer.writeAll(part[0]);
    const often = writer.buffered();
    var known: Known = .{};
    var at: usize = 0;
    while (at < often.len) {
        const len = text_metrics.letterLength(often[at..]);
        var alone: Known = .{};
        try testing.expectEqual(alone.unitsIn(face, often, at, at + len), known.unitsIn(face, often, at, at + len));
        // And so who goes back.
        try testing.expectEqual(alone.unitsIn(face, often, at / 2, at / 2 + 3), known.unitsIn(face, often, at / 2, at / 2 + 3));
        at += len;
    }
}

test "a run is of one script, and is cut where a syllable ends" {
    const testing = std.testing;
    const text = "a \u{915}\u{94D}\u{937}\u{93F}\u{924} \u{995}\u{915}\u{964}";
    const first = runAt(text, 2);
    try testing.expectEqual([2]usize{ 5, 2 + 15 }, .{ first.count, first.end });
    try testing.expectEqual([2]usize{ 2, 2 + 15 }, .{ runAround(text, 8, 0).from, runAround(text, 8, 0).end });
    var each = first.each();
    try testing.expectEqual([2]usize{ 2, 14 }, .{ each.next().?.from, each.end });
    try testing.expectEqual([2]usize{ 14, 17 }, .{ each.next().?.from, each.end });
    try testing.expectEqual(null, each.next());
    // A letter of Bengali and one of Hindi, whose full stop is a letter by itself.
    try testing.expectEqual(1, runAt(text, 18).count);
    try testing.expectEqual(1, runAt(text, 21).count);
    // A word without end: each part is whole syllables, and they go on where the one before ends.
    const often: [40][12]u8 = @splat("\u{915}\u{94D}\u{937}\u{93F}".*);
    const long: []const u8 = std.mem.sliceAsBytes(&often);
    var at: usize = 0;
    var before: usize = 0;
    while (at < long.len) {
        const run = runAt(long, at);
        try testing.expect(run.count > 0 and run.count % 4 == 0 and run.count <= most);
        try testing.expectEqual(at, runAround(long, at + 3, 0).from);
        // The same where its begin is known, or that of the one before it.
        for ([_]Run{ runAround(long, at + 3, at), runAround(long, at, at), runAround(long, run.end - 3, before) }) |known| try testing.expectEqual([3]usize{ at, run.end, run.count }, .{ known.from, known.end, known.count });
        before = at;
        at = run.end;
    }
    try testing.expectEqual(40, lettersOf(long, &.{ .characters = undefined, .count = 0, .from = 0, .end = long.len }));
}
