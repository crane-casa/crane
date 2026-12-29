//! Words of the scripts of India in a text, and of Khmer, Burmese, Thai and Lao, which are meant too where the layout says "of India" (GitHub #2061; glyphs/syllables.zig): which characters are shaped together, and how wide each of their syllables is in a face. What a line counts with
//! (text_metrics.zig, letters.zig) and what is drawn (text_writer.zig) are asked of the same ones, so that the two agree.

const std = @import("std");
const syllables = @import("glyphs").syllables;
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

/// Those that the character at `at` in `text` is shaped with, which is one of them.
pub fn runAround(text: []const u8, at: usize) Run {
    var from = at;
    var before = at;
    while (before != 0) {
        before -= 1;
        while (before != 0 and text[before] & 0xC0 == 0x80) before -= 1;
        var end = before;
        const character = text_metrics.decoded(text, &end);
        // (A joiner before the first one is not read.)
        if (isOne(character)) from = before else if (!isJoiner(character)) break;
    }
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

/// The width of what stands from `from` to `end` in `text`, a letter or more, whose first one is of these: that of the syllables which begin there. Null where they are not shaped.
pub noinline fn unitsIn(face: *const Face, text: []const u8, from: usize, end: usize) ?i64 {
    var at = from;
    var all: i64 = 0;
    while (at < end) {
        var next = at;
        // (The joiners behind it, and what else is of the letter.)
        if (!isOne(text_metrics.decoded(text, &next))) {
            at = next;
            continue;
        }
        const run = runAround(text, at);
        var widths: Widths = .{ .each = undefined };
        if (!widthsOf(face, &run, &widths)) return null;
        var each = run.each();
        while (each.next()) |own| if (own.from >= from and own.from < end and own.number < widths.count) {
            all += widths.each[own.number];
        };
        if (run.end <= at) return null;
        at = run.end;
    }
    return all;
}

/// How many letters `run` has for who puts room behind each (CSS Text 3 8.2).
pub fn lettersOf(text: []const u8, run: *const Run) u32 {
    var count: u32 = 0;
    var at = run.from;
    while (at < run.end) : (count += 1) at += text_metrics.letterLength(text[at..run.end]);
    return count;
}

test "a run is of one script, and is cut where a syllable ends" {
    const testing = std.testing;
    const text = "a \u{915}\u{94D}\u{937}\u{93F}\u{924} \u{995}\u{915}\u{964}";
    const first = runAt(text, 2);
    try testing.expectEqual([2]usize{ 5, 2 + 15 }, .{ first.count, first.end });
    try testing.expectEqual([2]usize{ 2, 2 + 15 }, .{ runAround(text, 8).from, runAround(text, 8).end });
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
    while (at < long.len) {
        const run = runAt(long, at);
        try testing.expect(run.count > 0 and run.count % 4 == 0 and run.count <= most);
        try testing.expectEqual(at, runAround(long, at + 3).from);
        at = run.end;
    }
    try testing.expectEqual(40, lettersOf(long, &.{ .characters = undefined, .count = 0, .from = 0, .end = long.len }));
}
