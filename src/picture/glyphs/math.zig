//! What a font says of formulas: its MATH table (OpenType 1.9.1, https://learn.microsoft.com/typography/opentype/spec/math), and how a sign is made larger with it (MathML
//! Core 5.3, specs/w3c/mathml-core.md).
//!
//! The table is a stranger's. Whatever it does not say, or says wrongly, is null here, and who lays the formula out has what MathML Core has for a font without it.

const std = @import("std");
const bytes = @import("bytes.zig");
const Font = @import("font.zig").Font;

/// The layout constants that are lengths, in the order that the table has them in from its fifth field on (`MathValueRecord`s, but for the first two).
pub const Constant = enum(u8) {
    delimitedSubFormulaMinHeight,
    displayOperatorMinHeight,
    mathLeading,
    axisHeight,
    accentBaseHeight,
    flattenedAccentBaseHeight,
    subscriptShiftDown,
    subscriptTopMax,
    subscriptBaselineDropMin,
    superscriptShiftUp,
    superscriptShiftUpCramped,
    superscriptBottomMin,
    superscriptBaselineDropMax,
    subSuperscriptGapMin,
    superscriptBottomMaxWithSubscript,
    spaceAfterScript,
    upperLimitGapMin,
    upperLimitBaselineRiseMin,
    lowerLimitGapMin,
    lowerLimitBaselineDropMin,
    stackTopShiftUp,
    stackTopDisplayStyleShiftUp,
    stackBottomShiftDown,
    stackBottomDisplayStyleShiftDown,
    stackGapMin,
    stackDisplayStyleGapMin,
    stretchStackTopShiftUp,
    stretchStackBottomShiftDown,
    stretchStackGapAboveMin,
    stretchStackGapBelowMin,
    fractionNumeratorShiftUp,
    fractionNumeratorDisplayStyleShiftUp,
    fractionDenominatorShiftDown,
    fractionDenominatorDisplayStyleShiftDown,
    fractionNumeratorGapMin,
    fractionNumDisplayStyleGapMin,
    fractionRuleThickness,
    fractionDenominatorGapMin,
    fractionDenomDisplayStyleGapMin,
    skewedFractionHorizontalGap,
    skewedFractionVerticalGap,
    overbarVerticalGap,
    overbarRuleThickness,
    overbarExtraAscender,
    underbarVerticalGap,
    underbarRuleThickness,
    underbarExtraDescender,
    radicalVerticalGap,
    radicalDisplayStyleVerticalGap,
    radicalRuleThickness,
    radicalExtraAscender,
    radicalKernBeforeDegree,
    radicalKernAfterDegree,

    const count = @typeInfo(Constant).@"enum".field_names.len;

    /// Where it is in MathConstants: behind two percentages, the first two as numbers and the others as records of four bytes, of which the last two are of a device.
    fn place(self: Constant) usize {
        const at: usize = @backingInt(self);
        return if (at < 2) 4 + 2 * at else 8 + 4 * (at - 2);
    }
};

/// Which way a sign grows.
pub const Axis = enum { inline_, block };

pub const Math = struct {
    /// The table, borrowed.
    data: []const u8,

    /// That of `font`; null for a font without one.
    pub fn of(font: *const Font) ?Math {
        const data = font.table("MATH") catch return null;
        // (1.0 and what comes after it in the same way.)
        if ((bytes.u16At(data, 0) catch return null) != 1) return null;
        return .{ .data = data };
    }

    /// Subtable `at` of the header: 0 the constants, 1 what there is of single glyphs, 2 the variants.
    fn part(self: *const Math, at: usize) ?[]const u8 {
        return behind(self.data, bytes.u16At(self.data, 4 + 2 * at) catch return null);
    }

    fn behind(data: []const u8, offset: usize) ?[]const u8 {
        return if (offset == 0) null else bytes.from(data, offset) catch null;
    }

    /// In the font's units; null where the table has none.
    pub fn constant(self: *const Math, which: Constant) ?f32 {
        const own = self.part(0) orelse return null;
        const at = which.place();
        return if (@backingInt(which) < 2) @floatFromInt(bytes.u16At(own, at) catch return null) else @floatFromInt(bytes.i16At(own, at) catch return null);
    }

    /// `radicalDegreeBottomRaisePercent`, as a part of 1.
    pub fn degreeRaise(self: *const Math) ?f32 {
        const own = self.part(0) orelse return null;
        return @as(f32, @floatFromInt(bytes.i16At(own, 8 + 4 * (Constant.count - 2)) catch return null)) / 100;
    }

    /// How far the slanted top of `glyph` goes over the end of its advance (MathItalicsCorrectionInfo); null where the table does not say it.
    pub fn italicCorrection(self: *const Math, glyph: u16) ?f32 {
        return self.valueOf(0, glyph);
    }

    /// Where an accent over `glyph` is centred, from its origin (MathTopAccentAttachment).
    pub fn topAccent(self: *const Math, glyph: u16) ?f32 {
        return self.valueOf(1, glyph);
    }

    fn valueOf(self: *const Math, which: usize, glyph: u16) ?f32 {
        const info = self.part(1) orelse return null;
        const own = behind(info, bytes.u16At(info, 2 * which) catch return null) orelse return null;
        const index = covered(own, bytes.u16At(own, 0) catch return null, glyph) orelse return null;
        if (index >= bytes.u16At(own, 2) catch return null) return null;
        return @floatFromInt(bytes.i16At(own, 4 + 4 * @as(usize, index)) catch return null);
    }

    /// What `glyph` is made larger with along `axis`; null for one that is not to be.
    pub fn construction(self: *const Math, glyph: u16, axis: Axis) ?Construction {
        const variants = self.part(2) orelse return null;
        const vertical = bytes.u16At(variants, 6) catch return null;
        const is_block = axis == .block;
        const count = if (is_block) vertical else bytes.u16At(variants, 8) catch return null;
        const first: usize = if (is_block) 0 else vertical;
        const index = covered(variants, bytes.u16At(variants, if (is_block) 2 else 4) catch return null, glyph) orelse return null;
        if (index >= count) return null;
        const own = behind(variants, bytes.u16At(variants, 10 + 2 * (first + index)) catch return null) orelse return null;
        return .{
            .data = own,
            .variant_count = bytes.u16At(own, 2) catch return null,
            .least_overlap = @floatFromInt(bytes.u16At(variants, 0) catch return null),
        };
    }
};

/// Which of the glyphs of coverage table `offset` in `data` is `glyph` (OpenType, "Coverage Table"); null for none.
fn covered(data: []const u8, offset: usize, glyph: u16) ?u16 {
    const table = Math.behind(data, offset) orelse return null;
    const format = bytes.u16At(table, 0) catch return null;
    if (format != 1 and format != 2) return null;
    var from: usize = 0;
    var to: usize = bytes.u16At(table, 2) catch return null;
    while (from < to) {
        const middle = from + (to - from) / 2;
        const at = 4 + (if (format == 1) @as(usize, 2) else 6) * middle;
        const first = bytes.u16At(table, at) catch return null;
        const last = if (format == 1) first else bytes.u16At(table, at + 2) catch return null;
        if (glyph < first) {
            to = middle;
        } else if (glyph > last) {
            from = middle + 1;
        } else {
            if (format == 1) return @intCast(middle);
            const index = (bytes.u16At(table, at + 4) catch return null) +| (glyph - first);
            return index;
        }
    }
    return null;
}

/// A MathGlyphConstruction table.
pub const Construction = struct {
    data: []const u8,
    variant_count: u16,
    least_overlap: f32,

    pub const Variant = struct { glyph: u16, size: f32 };

    /// The `at`th of the larger ones that the font has whole, the smallest first; null behind the last one.
    pub fn variant(self: *const Construction, at: usize) ?Variant {
        if (at >= self.variant_count) return null;
        return .{ .glyph = bytes.u16At(self.data, 4 + 4 * at) catch return null, .size = @floatFromInt(bytes.u16At(self.data, 6 + 4 * at) catch return null) };
    }

    /// The parts that one of any size is made of; null where there are none, or none that it can grow with (MathML Core 5.3.1).
    ///
    /// The text has an assembly as invalid too where a connector of any part is shorter than the least overlap. But nothing is joined to the first part's start and to the last one's end, for which fonts say
    /// 0 (STIX Two Math does, of an arrow): every sign of theirs would stop growing. HarfBuzz, which Chrome and Firefox ask, looks at no such thing, and neither does this.
    pub fn assembly(self: *const Construction) ?Assembly {
        const own = Math.behind(self.data, bytes.u16At(self.data, 0) catch return null) orelse return null;
        const correction = bytes.i16At(own, 0) catch return null;
        const count = bytes.u16At(own, 4) catch return null;
        var made: Assembly = .{ .parts = bytes.some(own, 6, 10 * @as(usize, count)) catch return null, .italic_correction = @floatFromInt(correction), .least_overlap = self.least_overlap };
        for (0..count) |i| {
            const one = made.part(i);
            if (one.is_extender) {
                made.extenders += 1;
                made.extender_size += one.size;
            } else {
                made.others += 1;
                made.other_size += one.size;
            }
        }
        // "NExt > 0", "SExt,NonOverlapping > 0".
        return if (made.extenders > 0 and made.growth() > 0) made else null;
    }
};

/// A GlyphAssembly table that is good, with the sums that MathML Core 5.3.1 has of it.
pub const Assembly = struct {
    parts: []const u8,
    italic_correction: f32,
    least_overlap: f32,
    /// N~Ext~ and N~NonExt~, S~Ext~ and S~NonExt~.
    extenders: u32 = 0,
    others: u32 = 0,
    extender_size: f32 = 0,
    other_size: f32 = 0,

    pub const Part = struct { glyph: u16, start: f32, end: f32, size: f32, is_extender: bool };

    /// More pieces than any formula has, of a font whose parts are next to nothing: one that is to be larger is as large as so many.
    pub const most_pieces = 4096;

    pub fn count(self: *const Assembly) usize {
        return self.parts.len / 10;
    }

    /// (It has been gone over: `Construction.assembly`.)
    pub fn part(self: *const Assembly, at: usize) Part {
        const own = self.parts[10 * at ..][0..10];
        const number = struct {
            fn number(record: *const [10]u8, comptime place: usize) f32 {
                return @floatFromInt(std.mem.readInt(u16, record[place..][0..2], .big));
            }
        }.number;
        return .{ .glyph = std.mem.readInt(u16, own[0..2], .big), .start = number(own, 2), .end = number(own, 4), .size = number(own, 6), .is_extender = own[9] & 1 != 0 };
    }

    /// S~Ext,NonOverlapping~.
    fn growth(self: *const Assembly) f32 {
        return self.extender_size - self.least_overlap * @as(f32, @floatFromInt(self.extenders));
    }

    /// How often each extender is there, and by how much two pieces that stand beside one another overlap.
    pub const Fit = struct {
        repeats: u32,
        overlap: f32,
        /// "The glyph assembly stretch size".
        size: f32,
        pieces: u32,
    };

    /// The smallest one that is `target` large at the least (`r~min~` and `o~max~`).
    pub fn fit(self: *const Assembly, target: f32) Fit {
        const others: f32 = @floatFromInt(self.others);
        const extenders: f32 = @floatFromInt(self.extenders);
        // "the maximum between 0 and the ceiling of ((T − SNonExt + omin (NNonExt − 1)) / SExt,NonOverlapping)"
        const wanted = @max(0, @ceil((target - self.other_size + self.least_overlap * (others - 1)) / self.growth()));
        const most = @max(1, @floor((most_pieces - others) / extenders));
        const repeats = if (wanted < most) wanted else most;
        // AssemblyGlyphCount.
        const pieces = others + repeats * extenders;
        const whole = self.other_size + repeats * self.extender_size;
        var overlap: f32 = 0;
        if (pieces > 1) {
            // "omax,theorical = (AssembySize(0, rmin) − T) / (AssemblyGlyphCount(rmin) − 1)"
            // (Nothing stands at the start of the first one and at the end of the last one. The text leaves out the other two, the end of the first and the start of the last, which
            // do stand at something.)
            overlap = @max(self.least_overlap, (whole - target) / (pieces - 1));
            for (0..self.count()) |i| {
                const one = self.part(i);
                // (One that is shorter than what the font itself has two overlap by at the least says nothing: STIX Two Math has those of its arrows at the other end.)
                if ((i + 1 != self.count() or one.is_extender) and one.end >= self.least_overlap) overlap = @min(overlap, one.end);
                if ((i != 0 or one.is_extender) and one.start >= self.least_overlap) overlap = @min(overlap, one.start);
            }
        }
        return .{ .repeats = @intFromFloat(repeats), .overlap = overlap, .size = whole - overlap * @max(0, pieces - 1), .pieces = @intFromFloat(pieces) };
    }

    /// The pieces of `how` one after the other, from the left or from the bottom.
    pub const Pieces = struct {
        assembly: *const Assembly,
        how: Fit,
        next_part: usize = 0,
        /// How often the part before that one is to come still.
        left: u32 = 0,
        at: f32 = 0,

        pub const Piece = struct { glyph: u16, at: f32, size: f32 };

        pub fn next(self: *Pieces) ?Piece {
            while (self.left == 0) {
                if (self.next_part == self.assembly.count()) return null;
                self.left = if (self.assembly.part(self.next_part).is_extender) self.how.repeats else 1;
                self.next_part += 1;
            }
            const one = self.assembly.part(self.next_part - 1);
            self.left -= 1;
            defer self.at += one.size - self.how.overlap;
            return .{ .glyph = one.glyph, .at = self.at, .size = one.size };
        }
    };

    pub fn piecesOf(self: *const Assembly, how: Fit) Pieces {
        return .{ .assembly = self, .how = how };
    }
};

// ---------------------------------------------------------------------------

const testing = std.testing;
const made_fonts = @import("made_fonts.zig");

/// A MATH table whose constants are 1000, 1001 and on (the percentages 80 and 60), with a correction of 70 and an accent at 250 for glyph 3; glyph 2 grows downwards with
/// two variants and with parts, and glyph 3 along the line with one variant.
fn madeTable(arena: std.mem.Allocator) ![]const u8 {
    var out: made_fonts.Bytes = .{ .arena = arena };
    const constants = 8 + 4 * (Constant.count - 2) + 2;
    try out.int(u16, &.{ 1, 0, 10, @intCast(10 + constants), @intCast(10 + constants + 36) });
    // MathConstants.
    try out.int(u16, &.{ 80, 60, 1000, 1001 });
    for (2..Constant.count) |i| try out.int(u16, &.{ @intCast(1000 + i), 0 });
    try out.int(u16, &.{65});
    // MathGlyphInfo, two tables of one glyph each, and their coverages: glyph 3, once in each format.
    try out.int(u16, &.{ 8, 16, 0, 0 });
    try out.int(u16, &.{ 16, 1, 70, 0 });
    try out.int(u16, &.{ 14, 1, 250, 0 });
    try out.int(u16, &.{ 1, 1, 3 });
    try out.int(u16, &.{ 1, 1, 3 });
    // MathVariants.
    try out.int(u16, &.{ 20, 14, 20, 1, 1, 30, 78 });
    try out.int(u16, &.{ 1, 1, 2 });
    try out.int(u16, &.{ 2, 1, 3, 3, 0 });
    // Of glyph 2: two variants, and three parts, of which the middle one repeats.
    try out.int(u16, &.{ 12, 2, 4, 1500, 5, 2500 });
    try out.int(u16, &.{ 33, 0, 3 });
    try out.int(u16, &.{ 6, 100, 100, 500, 0 });
    try out.int(u16, &.{ 7, 200, 200, 400, 1 });
    try out.int(u16, &.{ 8, 100, 100, 500, 0 });
    // Of glyph 3.
    try out.int(u16, &.{ 0, 1, 9, 1800 });
    return out.all.items;
}

test "a font's constants and what it says of a glyph are read where they are" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const data = try made_fonts.with(arena.allocator(), &.{.{ "MATH", try madeTable(arena.allocator()) }});
    const font = try Font.open(arena.allocator(), data, 0, &.{});
    const math = Math.of(&font).?;
    for (std.enums.values(Constant), 1000..) |which, value| try testing.expectEqual(@as(f32, @floatFromInt(value)), math.constant(which).?);
    try testing.expectEqual(@as(f32, 1003), math.constant(.axisHeight).?);
    try testing.expectEqual(@as(f32, 0.65), math.degreeRaise().?);
    try testing.expectEqual(@as(f32, 70), math.italicCorrection(3).?);
    try testing.expectEqual(null, math.italicCorrection(2));
    try testing.expectEqual(@as(f32, 250), math.topAccent(3).?);
    const none = try Font.open(arena.allocator(), try made_fonts.with(arena.allocator(), &.{}), 0, &.{});
    try testing.expectEqual(null, Math.of(&none));
}

test "a sign grows by the variants that the font has, and by its parts past them" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const math: Math = .{ .data = try madeTable(arena.allocator()) };
    try testing.expectEqual(null, math.construction(3, .block));
    try testing.expectEqual(null, math.construction(2, .inline_));
    const along = math.construction(3, .inline_).?;
    try testing.expectEqual(Construction.Variant{ .glyph = 9, .size = 1800 }, along.variant(0).?);
    try testing.expectEqual(null, along.variant(1));
    try testing.expectEqual(null, along.assembly());
    const down = math.construction(2, .block).?;
    try testing.expectEqual(Construction.Variant{ .glyph = 5, .size = 2500 }, down.variant(1).?);
    const assembly = down.assembly().?;
    try testing.expectEqual(@as(f32, 33), assembly.italic_correction);
    // The two ends alone are 980 with the least overlap.
    try testing.expectEqual(Assembly.Fit{ .repeats = 0, .overlap = 100, .size = 900, .pieces = 2 }, assembly.fit(0));
    try testing.expectEqual(@as(u32, 0), assembly.fit(980).repeats);
    const one = assembly.fit(1000);
    try testing.expectEqual(@as(u32, 1), one.repeats);
    // (1,400 less 1,000 by two, which is more than an end has to overlap with.)
    try testing.expectEqual(@as(f32, 100), one.overlap);
    try testing.expectEqual(@as(f32, 1200), one.size);
    const large = assembly.fit(5000);
    try testing.expectEqual(@as(u32, 11), large.repeats);
    try testing.expectApproxEqAbs(@as(f32, 5000), large.size, 0.01);
    var pieces = assembly.piecesOf(large);
    var last: Assembly.Pieces.Piece = undefined;
    var count: usize = 0;
    while (pieces.next()) |piece| : (count += 1) last = piece;
    try testing.expectEqual(@as(usize, 13), count);
    try testing.expectEqual(@as(u16, 8), last.glyph);
    try testing.expectApproxEqAbs(large.size, last.at + last.size, 0.01);
    // One that nobody could draw stops.
    try testing.expect(assembly.fit(1e30).pieces <= Assembly.most_pieces);
}

test "a table that is cut off anywhere, or says anything, ends nothing" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const whole = try madeTable(arena.allocator());
    const ask = struct {
        fn ask(data: []const u8) void {
            const math: Math = .{ .data = data };
            for (std.enums.values(Constant)) |which| _ = math.constant(which);
            _ = math.degreeRaise();
            for (0..5) |glyph| {
                _ = math.italicCorrection(@intCast(glyph));
                _ = math.topAccent(@intCast(glyph));
                for ([_]Axis{ .inline_, .block }) |axis| {
                    const its = math.construction(@intCast(glyph), axis) orelse continue;
                    for (0..4) |i| _ = its.variant(i);
                    const assembly = its.assembly() orelse continue;
                    for ([_]f32{ -1, 0, 3000, 1e30 }) |target| {
                        const how = assembly.fit(target);
                        var pieces = assembly.piecesOf(how);
                        var count: usize = 0;
                        while (pieces.next()) |_| count += 1;
                        std.debug.assert(count == how.pieces);
                    }
                }
            }
        }
    }.ask;
    for (0..whole.len) |end| ask(whole[0..end]);
    var prng: std.Random.DefaultPrng = .init(testing.random_seed);
    const other = try arena.allocator().dupe(u8, whole);
    for (0..2000) |_| {
        const at = prng.random().uintLessThan(usize, other.len);
        const was = other[at];
        other[at] = prng.random().int(u8);
        ask(other);
        if (prng.random().boolean()) other[at] = was;
    }
}
