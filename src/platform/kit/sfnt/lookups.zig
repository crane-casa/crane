//! What `GPOS` and `GSUB` have in common (OpenType 1.9.1, "OpenType Layout common table formats"): which lookups a text of a script has for a feature, the
//! subtables of a lookup, which glyphs a subtable is for, and into which classes it puts them.
//!
//! The file is a stranger's, and letters.zig says how it is read: each number within its table or not at all.

const std = @import("std");
const sorting = @import("sorting");
const bytes = @import("bytes.zig");

const Allocator = std.mem.Allocator;
const tag = bytes.tag;
const u16At = bytes.u16At;
const u32At = bytes.u32At;
const from = bytes.from;

const Error = bytes.Error || Allocator.Error;

/// The languages that the scripts of `table` have rules of their own for, onto `out`, each once.
pub fn languagesOf(allocator: Allocator, table: []const u8, out: *std.ArrayList(u32)) Error!void {
    const scripts = try from(table, try u16At(table, 4));
    for (0..try u16At(scripts, 0)) |i| {
        const script = try from(scripts, try u16At(scripts, 6 + 6 * i));
        for (0..try u16At(script, 2)) |j| {
            const language = try u32At(script, 4 + 6 * j);
            // (No font has a hundred.)
            if (language == 0 or out.items.len == 256) continue;
            if (std.mem.indexOfScalar(u32, out.items, language) == null) try out.append(allocator, language);
        }
    }
}

/// The lookups that a text in `script` has for the feature `feature`, onto `out`, each once and in their order. `of_language`: its language's tag; where the script has no rules for that, and for 0, it
/// is those for any.
pub fn ofFeature(allocator: Allocator, table: []const u8, script: u32, of_language: u32, feature: u32, out: *std.ArrayList(u16)) Error!void {
    const scripts = try from(table, try u16At(table, 4));
    const features = try from(table, try u16At(table, 6));
    var found: ?usize = null;
    var other: ?usize = null;
    for (0..try u16At(scripts, 0)) |i| {
        const name = try u32At(scripts, 2 + 6 * i);
        const at = try u16At(scripts, 6 + 6 * i);
        if (name == script) found = at;
        // HarfBuzz: `DFLT`, `dflt`, and Latin's for want of anything else.
        if (name == tag("DFLT")) other = at else if (other == null and (name == tag("dflt") or name == tag("latn"))) other = at;
    }
    const own = try from(scripts, found orelse other orelse return);
    var language_at = try u16At(own, 0);
    if (of_language != 0) for (0..try u16At(own, 2)) |i| {
        if (try u32At(own, 4 + 6 * i) == of_language) language_at = try u16At(own, 8 + 6 * i);
    };
    if (language_at == 0) return;
    const language = try from(own, language_at);
    const required = try u16At(language, 2);
    const count = try u16At(language, 4);
    const had = out.items.len;
    for (0..@as(usize, count) + 1) |i| {
        const index = if (i == count) required else try u16At(language, 6 + 2 * i);
        if (index == 0xFFFF) continue;
        if (index >= try u16At(features, 0)) return error.Corrupt;
        if (try u32At(features, 2 + 6 * @as(usize, index)) != feature) continue;
        const its = try from(features, try u16At(features, 6 + 6 * @as(usize, index)));
        const lookups = try u16At(its, 2);
        // (No font has a thousand of them; a list that is looked through for each has an end.)
        if (out.items.len + lookups > 1024) return error.Corrupt;
        for (0..lookups) |j| {
            const lookup = try u16At(its, 4 + 2 * j);
            if (std.mem.indexOfScalar(u16, out.items, lookup) == null) try out.append(allocator, lookup);
        }
    }
    sorting.stable(u16, out.items[had..], {}, std.sort.asc(u16));
}

/// The subtables of a lookup, one after the other.
pub const Subtables = struct {
    lookup: []const u8,
    kind: u16,
    count: u16,
    /// The kind that says no more than where the subtable is: farther away than 16 bits say.
    extension: u16,
    next_: u16 = 0,

    pub fn of(table: []const u8, number: u16, extension: u16) bytes.Error!Subtables {
        const list = try from(table, try u16At(table, 8));
        if (number >= try u16At(list, 0)) return error.Corrupt;
        const lookup = try from(list, try u16At(list, 2 + 2 * @as(usize, number)));
        return .{ .lookup = lookup, .kind = try u16At(lookup, 0), .count = try u16At(lookup, 4), .extension = extension };
    }

    pub fn next(self: *Subtables) bytes.Error!?struct { kind: u16, data: []const u8 } {
        if (self.next_ == self.count) return null;
        const data = try from(self.lookup, try u16At(self.lookup, 6 + 2 * @as(usize, self.next_)));
        self.next_ += 1;
        if (self.kind != self.extension) return .{ .kind = self.kind, .data = data };
        return .{ .kind = try u16At(data, 2), .data = try from(data, try u32At(data, 4)) };
    }
};

/// The glyphs of a coverage table or of a class definition, run by run, as the table has them. A sound table has each glyph once.
pub const Runs = struct {
    table: []const u8,
    kind: enum { glyphs, ranges, classes },
    count: u16,
    /// Of `classes`, the glyph of the first.
    first: u16 = 0,
    next_: u16 = 0,

    /// The glyphs from `first` to `last`. In a coverage table `value` is the place of the first one, and each has the next; in a class definition it is the
    /// class of them all.
    pub const Run = struct { first: u16, last: u16, value: u16 };

    /// Those that the subtable `data` is for: all of its kinds say behind their format where that is.
    pub fn ofCoverage(data: []const u8) bytes.Error!Runs {
        const table = try from(data, try u16At(data, 2));
        return .{ .table = table, .count = try u16At(table, 2), .kind = switch (try u16At(table, 0)) {
            1 => .glyphs,
            2 => .ranges,
            else => return error.Corrupt,
        } };
    }

    /// Those that the class definition `table` gives a class; the others have 0.
    pub fn ofClasses(table: []const u8) bytes.Error!Runs {
        return switch (try u16At(table, 0)) {
            1 => .{ .table = table, .count = try u16At(table, 4), .first = try u16At(table, 2), .kind = .classes },
            2 => .{ .table = table, .count = try u16At(table, 2), .kind = .ranges },
            else => error.Corrupt,
        };
    }

    pub fn next(self: *Runs) bytes.Error!?Run {
        if (self.next_ == self.count) return null;
        const i: usize = self.next_;
        self.next_ += 1;
        switch (self.kind) {
            .glyphs => {
                const glyph = try u16At(self.table, 4 + 2 * i);
                return .{ .first = glyph, .last = glyph, .value = @intCast(i) };
            },
            .ranges => return .{ .first = try u16At(self.table, 4 + 6 * i), .last = try u16At(self.table, 6 + 6 * i), .value = try u16At(self.table, 8 + 6 * i) },
            .classes => {
                const glyph = std.math.add(u16, self.first, self.next_ - 1) catch return null;
                return .{ .first = glyph, .last = glyph, .value = try u16At(self.table, 6 + 2 * i) };
            },
        }
    }
};
