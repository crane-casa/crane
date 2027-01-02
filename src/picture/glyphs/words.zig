//! What one font makes of the words of the scripts of India, of Khmer and of Burmese (syllables.zig; GitHub #2061): the rules that it has for each script, read when a text first asks for them, and how wide the syllables of its words
//! are, kept for the next time: a page has the same words again and again, and each is measured before it is placed.

const std = @import("std");
const arabic = @import("arabic.zig");
const fractions = @import("fractions.zig");
const joining = @import("joining.zig");
const syllables = @import("syllables.zig");
const Font = @import("font.zig").Font;
const Feature = @import("substitutes.zig").Feature;
const Moved = @import("marks.zig").Moved;
const Allocator = std.mem.Allocator;
const Shaper = syllables.Shaper;

/// What is read of a font's file, which is borrowed.
pub const Tables = struct {
    gsub: []const u8 = &.{},
    gpos: []const u8 = &.{},
    gdef: []const u8 = &.{},
    morx: []const u8 = &.{},
    moved: ?Moved = null,
    /// What a style asks of the font, which its fractions go by (fractions.zig).
    asked: []const Feature = &.{},

    /// `font` stays where it is as long as they are used.
    pub fn of(font: *const Font) Tables {
        const none: []const u8 = &.{};
        return .{ .gsub = font.table("GSUB") catch none, .gpos = font.table("GPOS") catch none, .gdef = font.table("GDEF") catch none, .morx = font.table("morx") catch none, .moved = font.movedMarks() };
    }
};

/// The letters of a font that is open, in its units, for who shapes with it.
pub const Reader = struct {
    font: *const Font,

    pub fn glyphOf(self: Reader, character: u21) u16 {
        return self.font.glyphOf(character);
    }

    pub fn ownGlyphOf(self: Reader, character: u21) u16 {
        return self.font.ownGlyphOf(character);
    }

    pub fn advanceOf(self: Reader, glyph: u16) i32 {
        return @intFromFloat(@round(self.font.advanceOf(glyph) * self.font.units_per_em));
    }
};

/// It stays where it is once it was asked something.
pub const Words = struct {
    tables: Tables = .{},
    scripts: [syllables.script_count]union(enum) { unread, none, some: *Shaper } = @splat(.unread),
    /// The same of the scripts whose letters are joined.
    joined: [arabic.script_count]union(enum) { unread, none, some: *arabic.Shaper } = @splat(.unread),
    fractions: union(enum) { unread, none, some: *fractions.Shaper } = .unread,
    /// By a hash of a word where the widths of its syllables are among `widths`.
    known: std.AutoHashMapUnmanaged(u64, struct { from: u32, count: u32 }) = .empty,
    widths: std.ArrayList(i32) = .empty,

    /// With more all are forgotten: a page may have as many as it likes.
    const most_known = 8 * 1024;
    /// What the widths are told in.
    const units_per_em = 2048;

    pub fn deinit(self: *Words, allocator: Allocator) void {
        for (&self.scripts) |*own| switch (own.*) {
            .unread, .none => {},
            .some => |shaper| {
                shaper.deinit(allocator);
                allocator.destroy(shaper);
            },
        };
        for (&self.joined) |*own| switch (own.*) {
            .unread, .none => {},
            .some => |shaper| {
                shaper.deinit(allocator);
                allocator.destroy(shaper);
            },
        };
        if (self.fractions == .some) {
            self.fractions.some.deinit(allocator);
            allocator.destroy(self.fractions.some);
        }
        self.known.deinit(allocator);
        self.widths.deinit(allocator);
        self.* = undefined;
    }

    /// The rules for the script of `character`; null for a font that has none. `reader`: as syllables.zig wants it.
    pub fn shaperOf(self: *Words, allocator: Allocator, reader: anytype, character: u21) Allocator.Error!?*const Shaper {
        const own = &self.scripts[syllables.scriptOf(character) orelse return null];
        if (own.* == .unread) {
            const its = &self.tables;
            var found = try Shaper.of(allocator, reader, .{ .gsub = its.gsub, .gpos = its.gpos, .gdef = its.gdef, .morx = its.morx, .moved = if (its.moved) |*moved| moved else null }, character);
            own.* = if (found) |*shaper| some: {
                errdefer shaper.deinit(allocator);
                const kept = try allocator.create(Shaper);
                kept.* = shaper.*;
                break :some .{ .some = kept };
            } else .none;
        }
        return switch (own.*) {
            .unread, .none => null,
            .some => |shaper| shaper,
        };
    }

    /// The rules for the script of `character`, whose letters are joined; null for a font that has none.
    pub fn joinedOf(self: *Words, allocator: Allocator, character: u21) Allocator.Error!?*const arabic.Shaper {
        const script = arabic.scriptOf(character);
        const own = &self.joined[script];
        if (own.* == .unread) {
            const its = &self.tables;
            var found = try arabic.Shaper.of(allocator, .{ .gsub = its.gsub, .gpos = its.gpos, .gdef = its.gdef, .moved = if (its.moved) |*moved| moved else null }, script);
            own.* = if (found) |*shaper| some: {
                errdefer shaper.deinit(allocator);
                const kept = try allocator.create(arabic.Shaper);
                kept.* = shaper.*;
                break :some .{ .some = kept };
            } else .none;
        }
        return switch (own.*) {
            .unread, .none => null,
            .some => |shaper| shaper,
        };
    }

    /// The rules for fractions; null for a font that has none, or is not asked for them.
    pub fn fractionsOf(self: *Words, allocator: Allocator) Allocator.Error!?*const fractions.Shaper {
        if (self.fractions == .unread) {
            const its = &self.tables;
            var found = try fractions.Shaper.of(allocator, .{ .gsub = its.gsub, .gpos = its.gpos, .gdef = its.gdef, .moved = if (its.moved) |*moved| moved else null }, its.asked);
            self.fractions = if (found) |*shaper| some: {
                errdefer shaper.deinit(allocator);
                const kept = try allocator.create(fractions.Shaper);
                kept.* = shaper.*;
                break :some .{ .some = kept };
            } else .none;
        }
        return switch (self.fractions) {
            .unread, .none => null,
            .some => |shaper| shaper,
        };
    }

    /// `widths` as the rules have the letters, where they are more than one glyph for another (`Shaper.isPlain`): whether that is so.
    pub fn fillJoins(self: *Words, allocator: Allocator, reader: anytype, units: u32, widths: *joining.Widths) Allocator.Error!bool {
        var any = false;
        for (0..arabic.script_count) |script| {
            const shaper = (try self.joinedOf(allocator, arabic.probes[script])) orelse continue;
            if (shaper.isPlain()) continue;
            any = true;
            for (&widths.letters, joining.first..) |*own, i| {
                const character: u21 = @intCast(i);
                if (arabic.scriptOf(character) != script or joining.isTransparent(character) or reader.glyphOf(character) == 0) continue;
                const by_itself = one(shaper, reader, units, &.{character}, 0);
                const first = one(shaper, reader, units, &.{ character, joining.joiner }, 0);
                const middle = one(shaper, reader, units, &.{ joining.joiner, character, joining.joiner }, 1);
                const last = one(shaper, reader, units, &.{ joining.joiner, character }, 1);
                own.* = .{ apart(first, by_itself), apart(middle, last), apart(last, by_itself) };
            }
            if (script == 0) for (&widths.lam_alef, joining.alefs) |*both, alef| {
                if (reader.glyphOf(alef) == 0 or reader.glyphOf(joining.lam) == 0) continue;
                const its_alef = one(shaper, reader, units, &.{alef}, 0);
                const together = one(shaper, reader, units, &.{ joining.lam, alef }, null);
                const joined_together = one(shaper, reader, units, &.{ joining.joiner, joining.lam, alef }, null);
                both.* = .{
                    apart(together, one(shaper, reader, units, &.{joining.lam}, 0) +| its_alef),
                    apart(joined_together, one(shaper, reader, units, &.{ joining.joiner, joining.lam }, 1) +| its_alef),
                };
            };
        }
        return any;
    }

    /// How wide character `at` of `characters` is there, or all of them where that is null.
    fn one(shaper: *const arabic.Shaper, reader: anytype, units: u32, characters: []const u21, at: ?usize) i32 {
        var each: [3]i32 = undefined;
        shaper.widthsOf(reader, characters, each[0..characters.len]);
        if (at) |i| return inUnits(each[i], units);
        var all: i32 = 0;
        for (each[0..characters.len]) |own| all +|= own;
        return inUnits(all, units);
    }

    fn apart(a: i32, b: i32) i16 {
        return @intCast(std.math.clamp(a -| b, -0x7FFF, 0x7FFF));
    }

    /// How wide each syllable of `characters` is, a word of one script or a part of one, into `each`, in 1/2048 em: how many they are. 0 where the font has no rules for them, and without memory. `units`: how many
    /// of the font's own are an em.
    pub fn widthsOf(self: *Words, allocator: Allocator, reader: anytype, units: u32, characters: []const u21, each: []i32) usize {
        var key: u64 = characters.len;
        for (characters) |character| key = std.hash.int(key ^ character);
        if (self.known.get(key)) |its| if (its.count <= each.len) {
            @memcpy(each[0..its.count], self.widths.items[its.from..][0..its.count]);
            return its.count;
        };
        if (characters.len != 0 and fractions.isOne(characters[0])) {
            const own = (self.fractionsOf(allocator) catch return 0) orelse return self.keep(allocator, key, each[0..0]);
            if (characters.len > @min(fractions.most, each.len)) return 0;
            own.widthsOf(reader, characters, each[0..characters.len]);
            byEdges(each[0..characters.len], units);
            return self.keep(allocator, key, each[0..characters.len]);
        }
        const is_joined = for (characters) |character| {
            if (joining.isJoining(character)) break character;
        } else null;
        if (is_joined) |character| {
            const own = (self.joinedOf(allocator, character) catch return 0) orelse return self.keep(allocator, key, each[0..0]);
            if (characters.len > @min(arabic.most, each.len)) return 0;
            own.widthsOf(reader, characters, each[0..characters.len]);
            byEdges(each[0..characters.len], units);
            return self.keep(allocator, key, each[0..characters.len]);
        }
        const shaper = for (characters) |character| {
            if (syllables.scriptOf(character) != null) break self.shaperOf(allocator, reader, character) catch return 0;
        } else null;
        const count = if (shaper) |own| self.shaped(own, reader, units, characters, each) else 0;
        return self.keep(allocator, key, each[0..count]);
    }

    /// Has `each` in 1/2048 em. (Each edge between two letters is rounded, and not each letter: a word is as wide as it is, to half a unit.)
    fn byEdges(each: []i32, units: u32) void {
        var so_far: i32 = 0;
        var edge: i32 = 0;
        for (each) |*wide| {
            so_far +|= wide.*;
            const next = inUnits(so_far, units);
            wide.* = next -| edge;
            edge = next;
        }
    }

    /// Keeps `each` for the word whose hash is `key`: how many they are.
    fn keep(self: *Words, allocator: Allocator, key: u64, each: []const i32) usize {
        const count = each.len;
        if (self.known.count() >= most_known) {
            self.known.clearRetainingCapacity();
            self.widths.clearRetainingCapacity();
        }
        // (Without memory it is asked again.)
        self.widths.ensureUnusedCapacity(allocator, count) catch return count;
        self.known.put(allocator, key, .{ .from = @intCast(self.widths.items.len), .count = @intCast(count) }) catch return count;
        self.widths.appendSliceAssumeCapacity(each);
        return count;
    }

    fn shaped(_: *const Words, shaper: *const Shaper, reader: anytype, units: u32, characters: []const u21, each: []i32) usize {
        var count: usize = 0;
        var at: usize = 0;
        while (at < characters.len and count < each.len) : (count += 1) at += syllables.length(characters[at..]);
        @memset(each[0..count], 0);
        var buffer: syllables.Buffer = .{};
        shaper.shape(reader, characters, true, &buffer);
        for (buffer.all()) |*item| if (item.syllable < count) {
            each[item.syllable] +|= item.advance;
        };
        for (each[0..count]) |*own| own.* = inUnits(own.*, units);
        return count;
    }

    /// `own` of a font with so many `units` to an em, in 1/2048 em.
    fn inUnits(own: i32, units: u32) i32 {
        const wide = @divFloor(@as(i64, own) * units_per_em * 2 + units, @as(i64, @max(units, 1)) * 2);
        return std.math.lossyCast(i32, wide);
    }
};
