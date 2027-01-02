//! A font file that is open: which letter it has for a character, how wide that is, and its outline: TrueType's (glyf.zig) and PostScript's (cff.zig), of a
//! variable font as it is at a place on its axes (variations.zig).
//!
//! The file is anybody's. What `open` answers may be asked for any letter then: one whose data are broken has no outline, and nothing else happens.

const std = @import("std");
const bytes = @import("bytes.zig");
const outlines = @import("outline.zig");
const Glyf = @import("glyf.zig").Table;
const Cff = @import("cff.zig").Table;
const variations = @import("variations.zig");
const ligatures = @import("ligatures.zig");
const marks = @import("marks.zig");
const morx = @import("morx.zig");
const substitutes = @import("substitutes.zig");
const Adjustments = @import("adjustments.zig").Adjustments;
pub const Feature = substitutes.Feature;
const Map = @import("characters.zig").Map;
const list = @import("display_list");
const Allocator = std.mem.Allocator;

pub const Font = struct {
    /// The file, borrowed.
    data: []const u8,
    /// Where its list of tables begins.
    face: usize,
    units_per_em: f32,
    glyph_count: u32,
    /// How far lines go above the baseline and below it, in em (`hhea`).
    ascent: f32 = 0,
    descent: f32 = 0,
    characters: Map = .{},
    hmtx: []const u8 = &.{},
    metrics: u32 = 0,
    shapes: Shapes,
    ligatures: ligatures.Ligatures = .{},
    substitutes: substitutes.Substitutes = .{},
    /// How far a style's features move a letter by itself.
    adjustments: Adjustments = .{},
    /// Where a variable font stands on its axes.
    place: variations.Place = .{},
    /// Its letters are in colours: small pictures, or layers of others.
    has_colours: bool = false,
    /// How far below where the font says it the pictures of its letters stand, in em: macOS has its emoji an eighth lower (measured at 160 and 320 px in Safari 27.3), of which no table says a word.
    sinks: f32 = 0,
    /// What that does to the widths, where a table says it.
    widths: ?struct { store: variations.Store, map: variations.Map } = null,

    /// (A font of pictures may be without any outline.)
    const Shapes = union(enum) { glyf: Glyf, cff: Cff, none };

    /// What a font has its letters in colours in (OpenType 1.9.1 5.6): small pictures (`CBDT`, `sbix`), or layers of its other letters.
    pub const colour_tables = [_]*const [4]u8{ "CBDT", "sbix", "COLR" };

    /// An emoji of several characters is one letter by this feature, which "should not be ... turned off" (`ccmp`).
    const composes = [_]Feature{.{ .tag = "ccmp".*, .value = 1 }};

    /// The face `which` of `data`, a file or a collection of them; of a variable font as it is at `settings`.
    pub fn open(allocator: Allocator, data: []const u8, which: u32, settings: []const list.Axis) (error{BadFont} || Allocator.Error)!Font {
        const face = try faceOf(data, which);
        const head = try tableOf(data, face, "head");
        const units = try bytes.u16At(head, 18);
        if (units == 0) return error.BadFont;
        const count = try bytes.u16At(try tableOf(data, face, "maxp"), 4);
        var self: Font = .{ .data = data, .face = face, .units_per_em = @floatFromInt(units), .glyph_count = count, .shapes = undefined };
        if (tableOf(data, face, "hhea")) |hhea| {
            self.ascent = @as(f32, @floatFromInt(bytes.i16At(hhea, 4) catch 0)) / self.units_per_em;
            self.descent = -@as(f32, @floatFromInt(bytes.i16At(hhea, 6) catch 0)) / self.units_per_em;
            if (tableOf(data, face, "hmtx")) |hmtx| {
                self.hmtx = hmtx;
                self.metrics = bytes.u16At(hhea, 34) catch 0;
            } else |_| {}
        } else |_| {}
        if (tableOf(data, face, "cmap")) |cmap| self.characters = .of(cmap) else |_| {}
        const none: []const u8 = &.{};
        if (tableOf(data, face, "fvar")) |fvar| {
            self.place = .of(fvar, tableOf(data, face, "avar") catch none, settings);
            if (self.place.isOwn()) {} else if (tableOf(data, face, "HVAR")) |hvar| {
                self.widths = widthsOf(hvar, self.place.count) catch null;
            } else |_| {}
        } else |_| {}
        for (colour_tables) |tag| if (tableOf(data, face, tag)) |_| {
            self.has_colours = true;
        } else |_| {};
        if (self.has_colours and (@import("facts.zig").isNamed(data, which, "AppleColorEmoji") or @import("facts.zig").isNamed(data, which, ".AppleColorEmojiUI"))) self.sinks = 0.125;
        self.shapes = if (tableOf(data, face, "glyf")) |glyf| .{ .glyf = .{
            .glyf = glyf,
            .loca = try tableOf(data, face, "loca"),
            .is_long = try bytes.i16At(head, 50) != 0,
            .count = count,
            .hmtx = self.hmtx,
            .metrics = self.metrics,
            .gvar = tableOf(data, face, "gvar") catch none,
        } } else |_| if (tableOf(data, face, "CFF2") catch tableOf(data, face, "CFF ")) |cff| .{ .cff = try .of(cff, self.units_per_em, self.place.count) } else |err| if (self.has_colours) .none else return err;
        if (tableOf(data, face, "GSUB")) |gsub| {
            self.ligatures = ligatures.Ligatures.of(allocator, gsub, if (self.has_colours) &composes else &.{}) catch |err| switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                error.BadFont => .{},
            };
        } else |_| {}
        return self;
    }

    fn widthsOf(hvar: []const u8, axes: usize) bytes.Error!@typeInfo(@FieldType(Font, "widths")).optional.child {
        const map = try bytes.u32At(hvar, 8);
        // (Without a map the rows are those of the letters' numbers.)
        return .{ .store = try .of(hvar, try bytes.u32At(hvar, 4), axes), .map = if (map == 0) .{} else .{ .data = try bytes.from(hvar, map) } };
    }

    /// Has the letters from here on that `features` ask for.
    pub fn ask(self: *Font, allocator: Allocator, features: []const Feature) Allocator.Error!void {
        const none: []const u8 = &.{};
        self.adjustments.deinit(allocator);
        self.adjustments = .{};
        self.adjustments = try .of(allocator, self.table("GPOS") catch none, self.table("GDEF") catch none, features);
        const gsub = tableOf(self.data, self.face, "GSUB") catch return;
        const all = if (self.has_colours) try std.mem.concat(allocator, Feature, &.{ &composes, features }) else features;
        defer if (self.has_colours) allocator.free(all);
        const joined = ligatures.Ligatures.of(allocator, gsub, all) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.BadFont => return,
        };
        self.ligatures.deinit(allocator);
        self.ligatures = joined;
        self.substitutes.deinit(allocator);
        self.substitutes = .{};
        self.substitutes = substitutes.Substitutes.of(allocator, gsub, features) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.BadFont => .{},
        };
    }

    /// The letters that stand in the place of others on a line that goes down (`GSUB` `vert`: a bracket that lies, a full stop in the corner on the right), which the caller frees.
    pub fn standing(self: *const Font, allocator: Allocator, asked: []const Feature) Allocator.Error!substitutes.Substitutes {
        const gsub = tableOf(self.data, self.face, "GSUB") catch return .{};
        return substitutes.Substitutes.standingIn(allocator, gsub, asked) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.BadFont => .{},
        };
    }

    /// The glyph that `glyph` is seen as on a line that runs from right to left, where its character has no pair (`GSUB` `rtlm`: a root sign); `glyph` itself where the font has none.
    pub fn mirrored(self: *const Font, allocator: Allocator, glyph: u16) Allocator.Error!u16 {
        const gsub = tableOf(self.data, self.face, "GSUB") catch return glyph;
        var found = substitutes.Substitutes.ofFeature(allocator, gsub, "rtlm") catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.BadFont => return glyph,
        };
        defer found.deinit(allocator);
        return found.instead(glyph);
    }

    pub fn deinit(self: *Font, allocator: Allocator) void {
        self.ligatures.deinit(allocator);
        self.substitutes.deinit(allocator);
        self.adjustments.deinit(allocator);
        self.* = undefined;
    }

    /// The letter for `character`: 0, the one for what a font has not got, for one of those.
    pub fn glyphOf(self: *const Font, character: u21) u16 {
        const glyph = self.substitutes.instead(self.characters.glyphOf(character));
        return if (glyph < self.glyph_count) glyph else 0;
    }

    /// The one that it has without what a style's features have in its place.
    pub fn ownGlyphOf(self: *const Font, character: u21) u16 {
        const glyph = self.characters.glyphOf(character);
        return if (glyph < self.glyph_count) glyph else 0;
    }

    /// The one letter that the text of `letters` begins with instead of the first two of them or more: "fi", or a symbol for its name. Null for most.
    pub fn ligatureOf(self: *const Font, letters: []const u16) ?ligatures.Ligature {
        const found = self.ligatures.begins(letters) orelse return null;
        return if (found.glyph < self.glyph_count) found else null;
    }

    /// The letters that `letters` are shown by in a font of Apple's (morx.zig), into the front of them: how many they are. All of them in another font.
    pub fn shownAs(self: *const Font, letters: []u16) usize {
        return if (self.table("morx")) |table_| morx.applied(table_, letters, false) else |_| letters.len;
    }

    /// Whether it is a variable font with this axis.
    pub fn hasAxis(self: *const Font, tag: *const [4]u8) bool {
        const fvar = self.table("fvar") catch return false;
        const start: usize = bytes.u16At(fvar, 4) catch return false;
        const size: usize = bytes.u16At(fvar, 10) catch return false;
        for (0..self.place.count) |i| if (std.mem.eql(u8, bytes.some(fvar, start + i * size, 4) catch return false, tag)) return true;
        return false;
    }

    /// How wide letter `glyph` is, in em.
    pub fn advanceOf(self: *const Font, glyph: u16) f32 {
        if (self.metrics == 0) return 0;
        const units = bytes.u16At(self.hmtx, 4 * @as(usize, @min(glyph, self.metrics - 1))) catch return 0;
        // (What an axis adds may be 32 bits wide, and there are several: no letter is wider than its table can say.)
        return std.math.clamp(@as(f32, @floatFromInt(units)) + @round(self.widthDelta(glyph) catch 0), 0, 0xFFFF) / self.units_per_em;
    }

    fn widthDelta(self: *const Font, glyph: u16) !f32 {
        if (self.place.isOwn()) return 0;
        if (self.widths) |widths| {
            const row = try widths.map.rowOf(glyph);
            return widths.store.delta(&self.place, row[0], row[1]);
        }
        if (self.shapes != .glyf or self.shapes.glyf.gvar.len == 0) return 0;
        // (Where nothing says how wide the letters are, their outlines do.)
        var room: [16 * 1024]u8 align(8) = undefined;
        var few: std.heap.FixedBufferAllocator = .init(&room);
        return self.shapes.glyf.widthDelta(few.allocator(), glyph, &self.place);
    }

    /// The two in units of the font: how wide a letter is, and where its outline begins.
    pub fn metricsOf(self: *const Font, glyph: u16) bytes.Error!struct { advance: u16, bearing: i16 } {
        if (self.metrics == 0) return error.BadFont;
        const others = @as(usize, glyph) -| self.metrics;
        return .{
            .advance = try bytes.u16At(self.hmtx, 4 * @as(usize, @min(glyph, self.metrics - 1))),
            .bearing = try bytes.i16At(self.hmtx, if (glyph < self.metrics) 4 * @as(usize, glyph) + 2 else 4 * @as(usize, self.metrics) + 2 * others),
        };
    }

    /// What its axes add to a number that it has once for all letters, one of `MVAR` ("undo": how far below the baseline the line under them is), in its units.
    pub fn metricDelta(self: *const Font, tag: *const [4]u8) f32 {
        return if (self.place.isOwn()) 0 else self.metricDeltaIn(tag) catch 0;
    }

    fn metricDeltaIn(self: *const Font, tag: *const [4]u8) bytes.Error!f32 {
        const mvar = try self.table("MVAR");
        const size: usize = try bytes.u16At(mvar, 6);
        if (size < 8) return error.BadFont;
        for (0..try bytes.u16At(mvar, 8)) |i| {
            const row = try bytes.some(mvar, 12 + size * i, 8);
            if (!std.mem.eql(u8, row[0..4], tag)) continue;
            const store: variations.Store = try .of(mvar, try bytes.u16At(mvar, 10), self.place.count);
            return @round(try store.delta(&self.place, try bytes.u16At(row, 4), try bytes.u16At(row, 6)));
        }
        return 0;
    }

    /// Where the points move that marks stand on; null where they do not.
    pub fn movedMarks(self: *const Font) ?marks.Moved {
        return .of(self.table("GDEF") catch return null, &self.place);
    }

    /// The bytes of a table, for who puts the font into another file.
    pub fn table(self: *const Font, tag: *const [4]u8) bytes.Error![]const u8 {
        return tableOf(self.data, self.face, tag);
    }

    /// The rectangle that `letter` is, which is the outline of `glyph` at `size`, where it is nothing else and goes from the one side of its advance to the other, so that two of them
    /// are one box (U+2588, every letter of Ahem). (A line that does so is none: a dash is as thin as the letters around it.)
    pub fn blockOf(self: *const Font, glyph: u16, size: f32, letter: *const outlines.Outline) ?list.Rect {
        const own = letter.box() orelse return null;
        const near = size / 1000;
        return if (own.x <= near and own.x + own.width >= self.advanceOf(glyph) * size - near and own.height >= size / 8) own else null;
    }

    /// Adds letter `glyph` to `out`, `size` to the em, with its origin at 0, 0 and y down. One that the file has no good outline of adds nothing.
    pub fn outline(self: *const Font, allocator: Allocator, glyph: u16, size: f32, look: outlines.Look, out: *outlines.Outline) Allocator.Error!void {
        const placing: outlines.Placing = .{ .scale = size / self.units_per_em, .slant = look.slant };
        const verbs = out.verbs.items.len;
        const points = out.points.items.len;
        // Most letters have no more points than this has room for.
        var few: [4096]u8 align(8) = undefined;
        var first: std.heap.BufferFirstAllocator = .init(&few, allocator);
        (switch (self.shapes) {
            .glyf => |*shapes| shapes.outline(first.allocator(), allocator, glyph, &self.place, &placing, out),
            .cff => |*shapes| shapes.outline(allocator, glyph, self.units_per_em, &self.place, &placing, out),
            .none => {},
        }) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.BadFont => {
                out.verbs.shrinkRetainingCapacity(verbs);
                out.points.shrinkRetainingCapacity(points);
                return;
            },
        };
        if (look.embolden == 0) return;
        var own: outlines.Outline = .{ .verbs = .fromOwnedSlice(out.verbs.items[verbs..]), .points = .fromOwnedSlice(out.points.items[points..]) };
        own.embolden(look.embolden * size);
    }
};

/// Where the table directory of a face begins.
pub fn faceOf(data: []const u8, which: u32) bytes.Error!usize {
    if (!std.mem.eql(u8, try bytes.some(data, 0, 4), "ttcf")) return if (which == 0) 0 else error.BadFont;
    if (which >= try bytes.u32At(data, 8)) return error.BadFont;
    return try bytes.u32At(data, 12 + 4 * @as(usize, which));
}

pub fn tableOf(data: []const u8, face: usize, tag: *const [4]u8) bytes.Error![]const u8 {
    for (0..try bytes.u16At(data, face +| 4)) |i| {
        const record = try bytes.some(data, face + 12 + 16 * i, 16);
        if (std.mem.eql(u8, record[0..4], tag)) return bytes.some(data, try bytes.u32At(record, 8), try bytes.u32At(record, 12));
    }
    return error.BadFont;
}
