//! What a face shows for several letters at once: "fi" as one glyph, and in a font of symbols "arrow_forward", which is what a page writes to have an arrow
//! (`GSUB`, lookup type 4; OpenType 1.9.1; GitHub #514). Each letter of such a font is as wide as a symbol, so the word is thirteen times as wide without this.
//!
//! Read are the features that a text has without asking for them, of Latin's script: `rlig`, `liga` and `clig` (CSS Fonts 4 7.1). What a font does by what
//! stands around (`calt`, and the contextual lookups) is left out.
//!
//! The file is a stranger's, and letters.zig says how it is read: each number within its table or not at all.

const std = @import("std");
const platform = @import("platform");
const sorting = @import("sorting");
const bytes = @import("bytes.zig");
const sfnt = @import("sfnt.zig");
const lookups = @import("lookups.zig");
const isOff = @import("letters.zig").isOff;

const Character = @import("pairs.zig").Character;

const Allocator = std.mem.Allocator;
const Ligatures = platform.FontLigatures;
const tag = bytes.tag;
const u16At = bytes.u16At;
const from = bytes.from;

/// Of a face. (Google's symbols are some 3,800, most text faces have five.)
pub const most_words = 8192;
pub const most_pairs = 1024;
/// What it may take to read them, in looks at a letter; 16 for each subtable.
const most_steps = 2_000_000;

/// The ligatures of `face` between `characters`, which are in their order. `advances`: by glyph, in 1/2048 em.
pub fn read(arena: Allocator, gpa: Allocator, face: sfnt.Face, num_glyphs: u16, characters: []const Character, advances: anytype, features: []const platform.FontFeature) error{OutOfMemory}!Ligatures {
    const table = face.find(tag("GSUB")) orelse return .{};
    const of_glyphs = try gpa.alloc(u16, num_glyphs);
    defer gpa.free(of_glyphs);
    @memset(of_glyphs, 0);
    for (characters) |one| if (one.glyph < num_glyphs and of_glyphs[one.glyph] == 0) {
        of_glyphs[one.glyph] = one.character;
    };
    var reader: Reader = .{ .gpa = gpa, .characters = of_glyphs };
    defer reader.deinit();
    reader.readTable(table, advances, features) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.Corrupt, error.TooMuch => return .{},
    };
    return reader.finish(arena);
}

const Reader = struct {
    gpa: Allocator,
    /// By glyph, the first character that is shown by it; 0 for none.
    characters: []const u16,
    pairs: std.AutoHashMapUnmanaged(u32, i16) = .empty,
    words: std.AutoHashMapUnmanaged(u64, u16) = .empty,
    are_required: bool = false,
    /// One of the words has four letters or more.
    are_names: bool = false,
    steps: usize = most_steps,

    fn deinit(self: *Reader) void {
        self.pairs.deinit(self.gpa);
        self.words.deinit(self.gpa);
    }

    fn readTable(self: *Reader, table: []const u8, advances: anytype, features: []const platform.FontFeature) (bytes.Error || error{ OutOfMemory, TooMuch })!void {
        if (try u16At(table, 0) != 1) return;
        const language = platform.FontFeature.languageIn(features);
        var required: std.ArrayList(u16) = .empty;
        defer required.deinit(self.gpa);
        try lookups.ofFeature(self.gpa, table, tag("latn"), language, tag("rlig"), &required);
        var all: std.ArrayList(u16) = .empty;
        defer all.deinit(self.gpa);
        try all.appendSlice(self.gpa, required.items);
        for ([_]u32{ tag("liga"), tag("clig") }) |feature| if (!isOff(features, feature)) try lookups.ofFeature(self.gpa, table, tag("latn"), language, feature, &all);
        // (`dlig`, `hlig`: "discretionary-ligatures", "historical-ligatures"; and whatever else one asks for by its name.)
        for (features) |feature| if (feature.value != 0 and !isOff(features, feature.tag) and feature.tag != tag("rlig") and feature.tag != tag("liga") and feature.tag != tag("clig")) try lookups.ofFeature(self.gpa, table, tag("latn"), language, feature.tag, &all);
        // (They are applied by their numbers, whichever feature each is of.)
        sorting.stable(u16, all.items, {}, std.sort.asc(u16));
        for (all.items) |number| {
            var subtables: lookups.Subtables = try .of(table, number, 7);
            while (try subtables.next()) |subtable| {
                try self.spend(16);
                if (subtable.kind != 4 or try u16At(subtable.data, 0) != 1) continue;
                const had = self.words.count();
                try self.readSubtable(subtable.data, advances);
                if (self.words.count() != had and std.mem.indexOfScalar(u16, required.items, number) != null) self.are_required = true;
            }
        }
    }

    fn readSubtable(self: *Reader, data: []const u8, advances: anytype) (bytes.Error || error{ OutOfMemory, TooMuch })!void {
        var covered: lookups.Runs = try .ofCoverage(data);
        const sets = try u16At(data, 4);
        while (try covered.next()) |run| {
            if (run.last < run.first) continue;
            try self.spend(1 + @as(usize, run.last - run.first));
            for (run.first..@as(usize, run.last) + 1) |glyph| {
                const first = self.characterOf(@intCast(glyph)) orelse continue;
                const place = @as(usize, run.value) + (glyph - run.first);
                if (place >= sets) continue;
                const set = try from(data, try u16At(data, 6 + 2 * place));
                for (0..try u16At(set, 0)) |i| {
                    const ligature = try from(set, try u16At(set, 2 + 2 * i));
                    try self.add(ligature, first, @intCast(glyph), advances);
                }
            }
        }
    }

    /// The first one of the same letters counts, as in a lookup.
    fn add(self: *Reader, ligature: []const u8, first: u16, first_glyph: u16, advances: anytype) (bytes.Error || error{ OutOfMemory, TooMuch })!void {
        const count = try u16At(ligature, 2);
        try self.spend(@as(usize, count) + 1);
        const glyph = try u16At(ligature, 0);
        if (count < 2 or count > Ligatures.most_letters) return;
        const own = advances.of(glyph) orelse return;
        if (count == 2) {
            const other = try u16At(ligature, 4);
            const second = self.characterOf(other) orelse return;
            // (A mark has no width of its own, whatever its letter comes to with it.)
            if (second >= 0x300 and second < 0x370 or self.pairs.count() == most_pairs) return;
            const known = try self.pairs.getOrPut(self.gpa, @as(u32, first) << 16 | second);
            const units = @as(i32, own) - (advances.of(first_glyph) orelse 0) - (advances.of(other) orelse 0);
            if (!known.found_existing) known.value_ptr.* = std.math.lossyCast(i16, units);
            return;
        }
        var word: [Ligatures.most_letters]u8 = undefined;
        word[0] = std.math.cast(u8, first) orelse return;
        for (word[1..count], 0..) |*letter, i| letter.* = std.math.cast(u8, self.characterOf(try u16At(ligature, 4 + 2 * i)) orelse return) orelse return;
        for (word[0..count]) |letter| if (letter <= ' ' or letter >= 0x7F) return;
        if (self.words.count() == most_words) return;
        const known = try self.words.getOrPut(self.gpa, Ligatures.nameOf(word[0..count]));
        if (!known.found_existing) known.value_ptr.* = own;
        self.are_names = self.are_names or count > 3;
    }

    fn characterOf(self: *const Reader, glyph: u16) ?u16 {
        if (glyph >= self.characters.len or self.characters[glyph] == 0) return null;
        return self.characters[glyph];
    }

    fn spend(self: *Reader, steps: usize) error{TooMuch}!void {
        if (self.steps < steps) return error.TooMuch;
        self.steps -= steps;
    }

    /// (The three letters of a face for text - "ffi", "fft" - are no words of a page: they stand inside of one, and its pairs say how wide that is.)
    fn finish(self: *Reader, arena: Allocator) error{OutOfMemory}!Ligatures {
        if (!self.are_names) self.words.clearRetainingCapacity();
        const pairs = try arena.alloc(Ligatures.Pair, self.pairs.count());
        var of_pairs = self.pairs.iterator();
        for (pairs) |*pair| {
            const entry = of_pairs.next().?;
            pair.* = .{ .letters = entry.key_ptr.*, .units = entry.value_ptr.* };
        }
        sorting.stable(Ligatures.Pair, pairs, {}, struct {
            fn before(_: void, a: Ligatures.Pair, b: Ligatures.Pair) bool {
                return a.letters < b.letters;
            }
        }.before);
        const words = try arena.alloc(u64, self.words.count());
        var of_words = self.words.keyIterator();
        for (words) |*name| name.* = of_words.next().?.*;
        sorting.stable(u64, words, {}, std.sort.asc(u64));
        const advances = try arena.alloc(u16, words.len);
        for (advances, words) |*advance, name| advance.* = self.words.get(name).?;
        return .{ .pairs = pairs, .words = words, .advances = advances, .are_required = self.are_required };
    }
};
