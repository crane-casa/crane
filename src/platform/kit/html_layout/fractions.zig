//! The numbers of a text whose style asks for fractions (`font-variant-numeric: diagonal-fractions`; glyphs/fractions.zig): which characters are shaped together, and how wide each of them is then. What a line counts
//! with (text_metrics.zig, letters.zig) and what is drawn (text_writer.zig) are asked of the same runs, so that the two agree.

const hot = @import("invariant").hot;
const glyphs = @import("glyphs");
const text_metrics = @import("text_metrics.zig");

const Face = text_metrics.Face;

pub const isOne = glyphs.fractions.isOne;
const most = glyphs.fractions.most;

/// Whether `character` is of such a number in `face`.
pub fn isIn(face: *const Face, character: u21) callconv(hot) bool {
    return if (face.page) |page| page.has_fractions and isOne(character) else false;
}

/// Characters of a text that are shaped together.
pub const Run = struct {
    characters: [most]u21 = undefined,
    /// How wide each is, in 1/2048 em.
    each: [most]i32 = undefined,
    count: usize = 0,
    /// Where they are in the text, in bytes.
    from: usize,
    end: usize,

    pub fn all(self: *const Run) []const u21 {
        return self.characters[0..self.count];
    }

    /// How wide what stands from `from` to `end` of the text is.
    pub fn unitsIn(self: *const Run, from: usize, end: usize) i64 {
        var units: i64 = 0;
        var at = self.from;
        for (self.all(), self.each[0..self.count]) |character, own| {
            if (at >= from and at < end) units += own;
            at += lengthOf(character);
        }
        return units;
    }
};

fn lengthOf(character: u21) usize {
    return if (character < 0x80) 1 else 3;
}

/// Those that the character at `at` in `text` is shaped with, which is one of them. Null where its font in `face` has no fractions, or not all of them: they are digits one behind the other then.
pub noinline fn runAround(face: *const Face, text: []const u8, at: usize) ?Run {
    const page = face.page orelse return null;
    if (face.base != null or face.square) return null;
    var from = at;
    while (from != 0) {
        const before = from - @min(from, if (text[from - 1] < 0x80) @as(usize, 1) else 3);
        var end = before;
        if (!isOne(text_metrics.decoded(text, &end)) or end != from) break;
        from = before;
    }
    while (true) {
        var run: Run = .{ .from = from, .end = from };
        while (run.end < text.len and run.count != most) : (run.count += 1) {
            var next = run.end;
            const character = text_metrics.decoded(text, &next);
            if (!isOne(character)) break;
            run.characters[run.count] = character;
            run.end = next;
        }
        if (run.count == 0) return null;
        if (run.end > at) return if (page.syllables(run.all(), &run.each) == run.count) run else null;
        // (A longer one is parted.)
        from = run.end;
    }
}
