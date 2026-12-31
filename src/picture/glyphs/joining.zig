//! Letters that are joined to those beside them: Arabic's, Syriac's, N'Ko's and Mandaic's (Unicode 9.2, "Arabic Cursive Joining"). Each has up to four shapes, by whether it is joined to the letter before it and to
//! the one behind it; a font has them as single substitutions (`GSUB` `isol`, `fina`, `init`, `medi`), and some two letters as one that none may do without (`rlig`: a lam and an alef). The fonts of Arabic
//! that macOS has are Apple's, and have state machines for all of it (morx.zig).
//!
//! The types are those of https://www.unicode.org/Public/18.0.0/ucd/ArabicShaping.txt (SHA256 8ccde4ebd070500a68e8bcb9d5514522fb0bebe57b9ebad3ff925b8e1e669f83), and `T` for each mark that it does
//! not list ("those that are not explicitly listed and that are of General Category Mn, Me, or Cf have joining type T"), read with a script that is kept in no commit.
//! Copyright (c) 2026 Unicode, Inc. Unicode and the Unicode Logo are registered trademarks of Unicode, Inc. in the U.S. and other countries. For terms of use and license, see
//! https://www.unicode.org/terms_of_use.html

const std = @import("std");
const hot = @import("invariant").hot;
const sorting = @import("sorting");
const Font = @import("font.zig").Font;
const morx = @import("morx.zig");
const Ligatures = @import("ligatures.zig").Ligatures;
const Ligature = @import("ligatures.zig").Ligature;
const Substitutes = @import("substitutes.zig").Substitutes;
const Allocator = std.mem.Allocator;

const Row = struct { first: u21, types: []const u8 };

/// A letter for each character: `R` joins the one before it, `L` the one behind it, `D` both, `C` both and looks no other way, `T` is seen through, `U` joins none. (`.`: nobody has said.)
const rows = [_]Row{
    .{ .first = 0x600, .types = "" ++
        "UUUUUU..U..U....TTTTTTTTTTT.T...DURRRRDRDRDDDDDRRRRDDDDDDDDDDDDD" ++
        "CDDDDDDDRDDTTTTTTTTTTTTTTTTTTTTT..............DDTRRRURRRDDDDDDDD" ++
        "DDDDDDDDRRRRRRRRRRRRRRRRRRDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDD" ++
        "RDDRRRRRRRRRDRDRDDRR.RTTTTTTTU.TTTTTT..TT.TTTTRR..........DDD..D" },
    .{ .first = 0x710, .types = "" ++
        "RTDDDRRRRRDDDDRDDDDDDDDDRDRDRDDRTTTTTTTTTTTTTTTTTTTTTTTTTTT..RDD" ++
        "DDDDDDDDDRRRDDDDDDDDDDDDDDDRRDDDDRDRRDDDRRDDDDDD" },
    .{ .first = 0x7C0, .types = "" ++
        "..........DDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDTTTTTTTTT......C..T.." ++
        "......................TTTT.TTTTTTTTT.TTT.TTTTT.................." ++
        "RDDDDDRRDRDDDDDDDDDDRDRRRTTT...." },
    .{ .first = 0x860, .types = "" ++
        "DUDDDDURDRR.....RRRRRRRRRRRRRRRRRRRCCCDUUDDDDDRDUU.....TTTTTTTTT" ++
        "DDDDDDDDDDRRRURDDRRDDDDDDRDDDDDDDDDDDDDDD.TTTTTTTTTTTTTTTTTTTTTT" ++
        "TTUTTTTTTTTTTTTTTTTTTTTTTTTTTTTT" },
};

/// Whether `character` may be joined to another, or stands among such: nearly no text has one, and who asks does so of each letter.
pub fn isJoining(character: u21) callconv(hot) bool {
    return character -% 0x600 < 0x300;
}

/// `character`'s type, by the letters above.
pub fn typeOf(character: u21) u8 {
    if (character == joiner) return 'C';
    for (rows) |row| if (character >= row.first and character - row.first < row.types.len) return row.types[character - row.first];
    return if (character >= 0x300 and character < 0x370) 'T' else 'U';
}

/// ZERO WIDTH JOINER, to which every letter is joined that may be, and ZERO WIDTH NON-JOINER, to which none is: in Persian it is in every other sentence.
pub const joiner = 0x200D;
pub const non_joiner = 0x200C;

/// Whether what is beside `character` is joined, or not, as if it was not there.
pub fn isTransparent(character: u21) bool {
    return typeOf(character) == 'T';
}

/// Whether `before` and `after` are joined, which stand beside one another but for marks.
pub fn joins(before: u21, after: u21) bool {
    return switch (typeOf(before)) {
        'D', 'L', 'C' => switch (typeOf(after)) {
            'D', 'R', 'C' => true,
            else => false,
        },
        else => false,
    };
}

pub const Form = enum(u2) {
    isolated,
    /// It ends a run of joined letters, begins one, or is in the middle.
    final,
    initial,
    medial,

    pub fn of(to_before: bool, to_after: bool) Form {
        return if (to_before) (if (to_after) .medial else .final) else if (to_after) .initial else .isolated;
    }
};

/// The shapes that a font has, which the caller frees.
pub const Forms = struct {
    each: [4]Substitutes = @splat(.{}),
    ligatures: Ligatures = .{},
    /// Of a font that has them in Apple's way alone: its letters that have others, by their numbers, and the one for each lam and alef.
    asked: []const Asked = &.{},
    pairs: [2 * alefs.len]Pair = @splat(.{}),

    const Asked = struct {
        glyph: u16,
        forms: [4]u16,

        fn isBefore(_: void, a: Asked, b: Asked) bool {
            return a.glyph < b.glyph;
        }

        fn compared(glyph: u16, own: Asked) std.math.Order {
            return std.math.order(glyph, own.glyph);
        }
    };
    const Pair = struct { first: u16 = 0, second: u16 = 0, one: u16 = 0 };

    pub fn of(allocator: Allocator, font: *const Font) Allocator.Error!Forms {
        return ofTables(allocator, font.table("GSUB") catch &.{}, font.table("morx") catch &.{}, font);
    }

    /// `reader.glyphOf(character)` is 0 for one that the font has not got.
    pub fn ofTables(allocator: Allocator, gsub: []const u8, machines: []const u8, reader: anytype) Allocator.Error!Forms {
        if (machines.len != 0 and !(Ligatures.hasScript(gsub, scriptOf(gsub)) catch false)) return ofMachines(allocator, machines, reader);
        return ofTable(allocator, gsub);
    }

    /// Each letter is asked for beside a beh, before one, and between two: the machines of Arabic look no farther than that. (APPROXIMATION: those that they make one of beside a lam and an alef, a beh and
    /// a noon at the end for one, stay two joined letters, as wide as they are measured.)
    fn ofMachines(allocator: Allocator, machines: []const u8, reader: anytype) Allocator.Error!Forms {
        const beh = reader.glyphOf(0x628);
        if (beh == 0) return .{};
        var all: std.ArrayList(Asked) = .empty;
        errdefer all.deinit(allocator);
        for (first..first + count) |i| {
            const character: u21 = @intCast(i);
            const to_after = joins(character, tatweel);
            const to_before = joins(tatweel, character);
            if (!to_after and !to_before) continue;
            const glyph = reader.glyphOf(character);
            if (glyph == 0) continue;
            var own: Asked = .{ .glyph = glyph, .forms = @splat(glyph) };
            for (&own.forms, [4]Form{ .isolated, .final, .initial, .medial }) |*shape, form| {
                const is_behind = form == .final or form == .medial;
                const is_before = form == .initial or form == .medial;
                if ((is_behind and !to_before) or (is_before and !to_after)) continue;
                var text = [3]u16{ beh, glyph, beh };
                const letters = text[if (is_behind) 0 else 1..if (is_before) 3 else 2];
                if (morx.applied(machines, letters, true) == letters.len) shape.* = letters[@intFromBool(is_behind)];
            }
            try all.append(allocator, own);
        }
        sorting.stable(Asked, all.items, {}, Asked.isBefore);
        var self: Forms = .{};
        const its_lam = reader.glyphOf(lam);
        self.asked = try all.toOwnedSlice(allocator);
        for (&self.pairs, 0..) |*pair, i| {
            const alef = reader.glyphOf(alefs[i / 2]);
            const is_behind = i % 2 == 1;
            var text = [3]u16{ beh, its_lam, alef };
            const letters = text[if (is_behind) 0 else 1..];
            if (its_lam == 0 or alef == 0 or morx.applied(machines, letters, true) != letters.len - 1) continue;
            pair.* = .{ .first = self.shaped(its_lam, if (is_behind) .medial else .initial), .second = self.shaped(alef, .final), .one = letters[@intFromBool(is_behind)] };
        }
        return self;
    }

    fn ofTable(allocator: Allocator, gsub: []const u8) Allocator.Error!Forms {
        var self: Forms = .{};
        errdefer self.deinit(allocator);
        const script = scriptOf(gsub);
        for (&self.each, [4]*const [4]u8{ "isol", "fina", "init", "medi" }) |*own, tag| own.* = Substitutes.ofScript(allocator, gsub, tag, script) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.BadFont => .{},
        };
        self.ligatures = Ligatures.ofScript(allocator, gsub, &.{}, script) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.BadFont => .{},
        };
        return self;
    }

    /// The script whose letters the font joins. (APPROXIMATION: one with the letters of several, which hardly is, joins those of the first alone.)
    fn scriptOf(gsub: []const u8) *const [4]u8 {
        const all = [_]*const [4]u8{ "arab", "syrc", "nko ", "mand" };
        return for (all) |tag| {
            if (Ligatures.hasScript(gsub, tag) catch false) break tag;
        } else all[0];
    }

    pub fn deinit(self: *Forms, allocator: Allocator) void {
        for (&self.each) |*own| own.deinit(allocator);
        self.ligatures.deinit(allocator);
        allocator.free(self.asked);
        self.* = undefined;
    }

    /// Letter `glyph` in this shape.
    pub fn shaped(self: *const Forms, glyph: u16, form: Form) u16 {
        if (self.asked.len != 0) {
            const place = std.sort.binarySearch(Asked, self.asked, glyph, Asked.compared) orelse return glyph;
            return self.asked[place].forms[@backingInt(form)];
        }
        return self.each[@backingInt(form)].instead(glyph);
    }

    /// The one letter for the first of `letters`, shaped, and those behind it.
    pub fn together(self: *const Forms, letters: []const u16) ?Ligature {
        if (self.asked.len != 0 and letters.len >= 2) for (&self.pairs) |*pair| {
            if (pair.one != 0 and pair.first == letters[0] and pair.second == letters[1]) return .{ .glyph = pair.one, .count = 2 };
        };
        return self.ligatures.begins(letters);
    }
};

/// How many letters `isJoining` has, from the first one on.
pub const count = 0x300;
pub const first = 0x600;

/// A lam (U+0644) and one of these are one letter in every font.
pub const lam = 0x644;
pub const alefs = [_]u21{ 0x622, 0x623, 0x625, 0x627, 0x671 };

/// The glyphs that the letters of a font are where they are joined, which is all that `Widths` needs of its `GSUB`: an instance of a variable font is made when its file is gone.
pub const Shapes = struct {
    /// Of each letter from `first` on, by its `Form`; 0 where the font has none, or nothing is joined to the letter there.
    letters: [count][4]u16 = @splat(@splat(0)),
    /// The one letter for a lam and that alef: where nothing is joined to the lam, and where something is before it. 0 where they stay two.
    lam_alef: [alefs.len][2]u16 = @splat(@splat(0)),

    /// `reader.glyphOf(character)` is 0 for one that the font has not got.
    pub fn of(reader: anytype, forms: *const Forms) Shapes {
        var out: Shapes = .{};
        for (&out.letters, first..) |*own, i| {
            const character: u21 = @intCast(i);
            const to_after = joins(character, tatweel);
            const to_before = joins(tatweel, character);
            if (!to_after and !to_before) continue;
            const glyph = reader.glyphOf(character);
            if (glyph == 0) continue;
            own.* = .{
                forms.shaped(glyph, .isolated),
                if (to_before) forms.shaped(glyph, .final) else 0,
                if (to_after) forms.shaped(glyph, .initial) else 0,
                if (to_before and to_after) forms.shaped(glyph, .medial) else 0,
            };
        }
        for (&out.lam_alef, alefs) |*both, alef| for (both, [2]Form{ .initial, .medial }) |*own, form| {
            const two = [2]u16{ out.shaped(lam, form), out.shaped(alef, .final) };
            if (two[0] == 0 or two[1] == 0) continue;
            own.* = (forms.together(&two) orelse continue).glyph;
        };
        return out;
    }

    /// `taker.take(glyph)` for each of them, some more than once.
    pub fn each(self: *const Shapes, taker: anytype) !void {
        for (&self.letters) |*own| for (own) |glyph| if (glyph != 0) try taker.take(glyph);
        for (&self.lam_alef) |*both| for (both) |glyph| if (glyph != 0) try taker.take(glyph);
    }

    fn shaped(self: *const Shapes, character: u21, form: Form) u16 {
        return self.letters[character - first][@backingInt(form)];
    }
};

/// By how much the letters of a font are wider where they are joined than by themselves, in whole units, of which the caller says how large they are (platform.FontJoins): each has its first shape beside
/// that by itself, its middle one beside its last, and its last beside that by itself.
pub const Widths = struct {
    letters: [count][3]i16 = @splat(@splat(0)),
    /// The one letter beside a lam and that alef: where nothing is joined to the lam, and where something is before it.
    lam_alef: [alefs.len][2]i16 = @splat(@splat(0)),

    /// `reader.unitsOf(glyph)` is how wide it is.
    pub fn of(reader: anytype, shapes: *const Shapes) Widths {
        var out: Widths = .{};
        for (&out.letters, &shapes.letters) |*own, *its| {
            if (its[0] == 0) continue;
            const isolated: i32 = reader.unitsOf(its[@backingInt(Form.isolated)]);
            const last = its[@backingInt(Form.final)];
            const begins, const middle = .{ its[@backingInt(Form.initial)], its[@backingInt(Form.medial)] };
            const final: i32 = if (last != 0) reader.unitsOf(last) else isolated;
            own.* = .{
                if (begins != 0) apart(reader.unitsOf(begins), isolated) else 0,
                if (middle != 0) apart(reader.unitsOf(middle), final) else 0,
                apart(final, isolated),
            };
        }
        for (&out.lam_alef, &shapes.lam_alef, alefs) |*both, *its, alef| {
            const by_itself = shapes.shaped(alef, .isolated);
            for (both, its, [2]Form{ .isolated, .final }, 0..) |*own, one, alone, i| {
                const its_lam = shapes.shaped(lam, alone);
                if (its_lam == 0 or by_itself == 0) continue;
                own.* = if (one != 0) apart(reader.unitsOf(one), reader.unitsOf(its_lam) + reader.unitsOf(by_itself))
                    // Two letters, joined as any.
                    else out.letters[lam - first][i] +| out.letters[alef - first][2];
            }
        }
        return out;
    }

    fn apart(a: i32, b: i32) i16 {
        return @intCast(std.math.clamp(a - b, -0x7FFF, 0x7FFF));
    }
};

/// How much wider a text is where `after` is joined to `before` in it, which is itself joined to the letter before it if `is_joined`: 0 where the two are not. `letters` and `lam_alef` as `Widths` has them,
/// none of a font without such letters.
pub noinline fn wider(letters: []const [3]i16, lam_alef: *const [alefs.len][2]i16, is_joined: bool, before: u21, after: u21) i16 {
    if (letters.len != count or !joins(before, after)) return 0;
    if (after == joiner) return if (isJoining(before)) letters[before - first][@intFromBool(is_joined)] else 0;
    if (before == joiner) return if (isJoining(after)) letters[after - first][2] else 0;
    if (!isJoining(before) or !isJoining(after)) return 0;
    if (before == lam) for (alefs, lam_alef) |alef, *both| if (after == alef) return both[@intFromBool(is_joined)];
    const own = &letters[before - first];
    return (if (is_joined) own[1] else own[0]) +| letters[after - first][2];
}

/// It joins on both sides, and looks no other way.
const tatweel = 0x640;

test "how wide letters are that are joined" {
    const testing = std.testing;
    // Glyph n is n wide; a beh is 10, and 1, 2 and 3 more where it is last, first and in the middle; an alef is 5, and 4 where something is joined to it.
    const Reader = struct {
        pub fn glyphOf(_: @This(), character: u21) u16 {
            return switch (character) {
                0x628 => 10,
                0x627 => 5,
                else => 0,
            };
        }
        pub fn unitsOf(_: @This(), glyph: u16) i32 {
            return glyph;
        }
    };
    const widths: Widths = .of(Reader{}, &.of(Reader{}, &.{}));
    try testing.expectEqual([3]i16{ 0, 0, 0 }, widths.letters[0x28]);
    var own = widths;
    own.letters[0x28] = .{ 2, 2, 1 };
    own.letters[0x27] = .{ 0, 0, -1 };
    own.lam_alef[3] = .{ -7, -6 };
    try testing.expectEqual(3, wider(&own.letters, &own.lam_alef, false, 0x628, 0x628));
    try testing.expectEqual(1, wider(&own.letters, &own.lam_alef, true, 0x628, 0x627));
    try testing.expectEqual(0, wider(&own.letters, &own.lam_alef, false, 0x627, 0x628));
    // By a joiner a letter is as it is beside another one, and the other shape of that counts for nothing.
    try testing.expectEqual(2, wider(&own.letters, &own.lam_alef, false, 0x628, joiner));
    try testing.expectEqual(1, wider(&own.letters, &own.lam_alef, false, joiner, 0x628));
    try testing.expectEqual(0, wider(&own.letters, &own.lam_alef, false, 0x628, non_joiner));
    try testing.expectEqual(0, wider(&own.letters, &own.lam_alef, false, 0x628, 'a'));
    try testing.expectEqual(-7, wider(&own.letters, &own.lam_alef, false, lam, 0x627));
    try testing.expectEqual(-6, wider(&own.letters, &own.lam_alef, true, lam, 0x627));
    try testing.expectEqual(0, wider(&.{}, &own.lam_alef, true, lam, 0x627));
}

test "which letters are joined" {
    const testing = std.testing;
    // Beh and beh; alef joins what is before it alone; a hamza nothing.
    try testing.expect(joins(0x628, 0x628));
    try testing.expect(joins(0x628, 0x627));
    try testing.expect(!joins(0x627, 0x628));
    try testing.expect(!joins(0x628, 0x621));
    // Syriac's beth; a tatweel; a joiner; a letter of Latin.
    try testing.expect(joins(0x712, 0x712));
    try testing.expect(joins(0x628, 0x640) and joins(0x640, 0x628));
    try testing.expect(joins(0x628, 0x200D) and !joins(0x628, 0x200C) and !joins(0x628, 'a'));
    // N'Ko's ka and ka, and Mandaic's halqa, which joins what is before it alone.
    try testing.expect(joins(0x7DE, 0x7DE) and joins(0x841, 0x840) and !joins(0x840, 0x841));
    // A fatha is seen through, and is no letter.
    try testing.expect(isTransparent(0x64E) and !isTransparent(0x628));
    for (rows) |row| for (row.types) |letter| try testing.expect(std.mem.indexOfScalar(u8, "RLDCTU.", letter) != null);
    try testing.expectEqual(.medial, Form.of(true, true));
    try testing.expectEqual(.initial, Form.of(false, true));
}

test "the letters of a font of Apple's are joined, which has no features for it but state machines" {
    const testing = std.testing;
    const made = @import("made_fonts.zig");
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const morx_table = try made.joinedLetters(state.allocator(), 0x40000000);
    var forms: Forms = try .ofTables(testing.allocator, &.{}, morx_table, made.JoinedLetters{});
    defer forms.deinit(testing.allocator);
    for ([_][4]u16{ .{ 20, 23, 21, 22 }, .{ 30, 33, 31, 32 }, .{ 40, 43, 40, 40 }, .{ 7, 7, 7, 7 } }) |own| {
        for (own, 0..) |wanted, form| try testing.expectEqual(wanted, forms.shaped(own[0], @fromBackingInt(@as(u2, @intCast(form)))));
    }
    try testing.expectEqualDeep(Ligature{ .glyph = 50, .count = 2 }, forms.together(&.{ 31, 43, 20 }).?);
    try testing.expectEqualDeep(Ligature{ .glyph = 51, .count = 2 }, forms.together(&.{ 32, 43 }).?);
    try testing.expectEqual(null, forms.together(&.{ 31, 33 }));
    try testing.expectEqual(null, forms.together(&.{31}));
    const shapes: Shapes = .of(made.JoinedLetters{}, &forms);
    try testing.expectEqual([4]u16{ 20, 23, 21, 22 }, shapes.letters[0x28]);
    try testing.expectEqual([2]u16{ 50, 51 }, shapes.lam_alef[3]);
    // One that is damaged anywhere joins nothing, or something else, and that is all.
    var prng: std.Random.DefaultPrng = .init(testing.random_seed);
    for (0..500) |_| {
        const copy = try testing.allocator.dupe(u8, morx_table);
        defer testing.allocator.free(copy);
        var damaged: Forms = try .ofTables(testing.allocator, &.{}, @import("damage_test.zig").damage(copy, prng.random()), made.JoinedLetters{});
        damaged.deinit(testing.allocator);
    }
}
