//! A number with a stroke as a fraction, where a style asks for it (`font-variant-numeric: diagonal-fractions`, CSS Fonts 4 6.7: the features `frac` and `afrc`): small digits over the stroke and small ones under
//! it, or one glyph for all. Which digit is which a font says by what stands around it (`GSUB`, lookup types 5, 6 and 8; rules.zig), so a number is shaped as one.

const std = @import("std");
const bytes = @import("bytes.zig");
const rules = @import("rules.zig");
const substitutes = @import("substitutes.zig");
const Feature = substitutes.Feature;
const Ligatures = @import("ligatures.zig").Ligatures;
const Moved = @import("marks.zig").Moved;
const Allocator = std.mem.Allocator;

pub const Buffer = rules.Buffer;

/// So many characters are shaped together at the most: numbers are shorter.
pub const most = 44;

/// Whether `character` is one of those that a fraction is made of.
pub fn isOne(character: u21) bool {
    return character >= '/' and character <= '9' or character == 0x2044;
}

/// Whether a style with `features` asks for fractions.
pub fn areAsked(features: []const Feature) bool {
    return for (names) |name| {
        if (isOn(features, name)) break true;
    } else false;
}

const names = [_]*const [4]u8{ "frac", "afrc" };

fn isOn(features: []const Feature, name: *const [4]u8) bool {
    return for (features) |*feature| {
        if (std.mem.eql(u8, &feature.tag, name)) break !substitutes.isOff(features, name);
    } else false;
}

/// The rules of a font for its digits, with all that a style asks of it.
pub const Shaper = struct {
    shapes: rules.Rules,
    places: rules.Rules,
    /// Those that give letters others, in their order, and from `moves_from` on those that move them.
    lookups: []const rules.Lookup,
    moves_from: usize,

    pub const Tables = struct { gsub: []const u8 = &.{}, gpos: []const u8 = &.{}, gdef: []const u8 = &.{}, moved: ?*const Moved = null };

    /// Null for a font that has no fractions. The tables are borrowed.
    pub fn of(allocator: Allocator, tables: Tables, features: []const Feature) Allocator.Error!?Shaper {
        const classes: rules.Classes = .{ .gdef = tables.gdef };
        const shapes: rules.Rules = .{ .table = tables.gsub, .classes = classes, .kind = .shapes };
        const language = (Ligatures.languageFor(tables.gsub, "latn", substitutes.languageIn(features)) catch null) orelse return null;
        var all: std.ArrayList(rules.Lookup) = .empty;
        errdefer all.deinit(allocator);
        const taker: Taker = .{ .allocator = allocator, .all = &all };
        for (names) |name| if (isOn(features, name)) try shapes.eachLookup(language, name, taker);
        if (all.items.len == 0) return null;
        try shapes.eachLookup(language, null, taker);
        for (&substitutes.by_themselves) |*feature| if (!substitutes.isOff(features, &feature.tag)) try shapes.eachLookup(language, &feature.tag, taker);
        for (features) |*feature| if (isOn(features, &feature.tag)) try shapes.eachLookup(language, &feature.tag, taker);
        const moves_from = all.items.len;
        const places: rules.Rules = .{ .table = tables.gpos, .classes = classes, .kind = .places, .moved = tables.moved };
        if (Ligatures.languageFor(tables.gpos, "latn", substitutes.languageIn(features)) catch null) |its| {
            const mover: Taker = .{ .allocator = allocator, .all = &all, .from = moves_from };
            if (!substitutes.isOff(features, "kern")) try places.eachLookup(its, "kern", mover);
            for (features) |*feature| if (isOn(features, &feature.tag)) try places.eachLookup(its, &feature.tag, mover);
        }
        return .{ .shapes = shapes, .places = places, .lookups = try all.toOwnedSlice(allocator), .moves_from = moves_from };
    }

    /// Puts each lookup once among those from `from` on, by its number: they are applied so, whichever feature each is of.
    const Taker = struct {
        allocator: Allocator,
        all: *std.ArrayList(rules.Lookup),
        from: usize = 0,

        pub fn take(self: Taker, number: u16) Allocator.Error!void {
            const own = self.all.items;
            var at = own.len;
            while (at > self.from and own[at - 1].number > number) at -= 1;
            if (at > self.from and own[at - 1].number == number or own.len >= 512) return;
            try self.all.insert(self.allocator, at, .{ .number = number, .mask = rules.everywhere, .past_joiners = true });
        }
    };

    pub fn deinit(self: *Shaper, allocator: Allocator) void {
        allocator.free(self.lookups);
        self.* = undefined;
    }

    /// The glyphs that the font has for `characters`, no more than `most`, each with how far it takes the line on, and in `syllable` the number of the character that it is of: of several that are one glyph that of
    /// the first. `reader.ownGlyphOf(character)` is the one that a character has without any feature.
    pub fn shape(self: *const Shaper, reader: anytype, characters: []const u21, buffer: *Buffer) void {
        buffer.len = 0;
        for (characters, 0..) |character, i| {
            var item: rules.Item = .{ .glyph = reader.ownGlyphOf(character), .syllable = @intCast(i) };
            self.shapes.classes.tell(&item);
            buffer.append(item);
        }
        for (self.lookups[0..self.moves_from]) |lookup| self.shapes.apply(lookup, buffer);
        for (buffer.all()) |*item| item.advance = reader.advanceOf(item.glyph);
        for (self.lookups[self.moves_from..]) |lookup| self.places.apply(lookup, buffer);
    }

    /// How far each of `characters` takes the line on, into `each`, in the font's units. Those that one glyph stands for have an equal part of it each.
    pub fn widthsOf(self: *const Shaper, reader: anytype, characters: []const u21, each: []i32) void {
        var buffer: Buffer = .{};
        self.shape(reader, characters, &buffer);
        @memset(each, 0);
        const items = buffer.all();
        for (items, 0..) |*item, i| {
            const end = if (i + 1 == items.len) characters.len else @max(items[i + 1].syllable, item.syllable);
            const count: i64 = @intCast(@max(end -| item.syllable, 1));
            for (each[item.syllable..][0..@intCast(count)], 0..) |*own, nth| {
                const k: i64 = @intCast(nth);
                own.* +|= @intCast(@divFloor(@as(i64, item.advance) * (k + 1), count) - @divFloor(@as(i64, item.advance) * k, count));
            }
        }
    }
};

test "the digits before a stroke and those behind it are others, by what stands beside each" {
    const testing = std.testing;
    try testing.expect(areAsked(&.{.{ .tag = "frac".*, .value = 1 }}));
    try testing.expect(!areAsked(&.{ .{ .tag = "frac".*, .value = 1 }, .{ .tag = "frac".*, .value = 0 } }));
    try testing.expect(!areAsked(&.{.{ .tag = "tnum".*, .value = 1 }}));
    for ([_]u21{ '0', '9', '/', 0x2044 }) |character| try testing.expect(isOne(character));
    for ([_]u21{ '.', ':', ' ', 'a', 0x661 }) |character| try testing.expect(!isOne(character));
}
