//! What one font makes of the words of the scripts of India, of Khmer and of Burmese (syllables.zig; GitHub #2061): the rules that it has for each script, read when a text first asks for them, and how wide the syllables of its words
//! are, kept for the next time: a page has the same words again and again, and each is measured before it is placed.

const std = @import("std");
const syllables = @import("syllables.zig");
const Font = @import("font.zig").Font;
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

    pub fn advanceOf(self: Reader, glyph: u16) i32 {
        return @intFromFloat(@round(self.font.advanceOf(glyph) * self.font.units_per_em));
    }
};

/// It stays where it is once it was asked something.
pub const Words = struct {
    tables: Tables = .{},
    scripts: [syllables.script_count]union(enum) { unread, none, some: *Shaper } = @splat(.unread),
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

    /// How wide each syllable of `characters` is, a word of one script or a part of one, into `each`, in 1/2048 em: how many they are. 0 where the font has no rules for them, and without memory. `units`: how many
    /// of the font's own are an em.
    pub fn widthsOf(self: *Words, allocator: Allocator, reader: anytype, units: u32, characters: []const u21, each: []i32) usize {
        var key: u64 = characters.len;
        for (characters) |character| key = std.hash.int(key ^ character);
        if (self.known.get(key)) |its| if (its.count <= each.len) {
            @memcpy(each[0..its.count], self.widths.items[its.from..][0..its.count]);
            return its.count;
        };
        const shaper = for (characters) |character| {
            if (syllables.scriptOf(character) != null) break self.shaperOf(allocator, reader, character) catch return 0;
        } else null;
        const count = if (shaper) |own| self.shaped(own, reader, units, characters, each) else 0;
        if (self.known.count() >= most_known) {
            self.known.clearRetainingCapacity();
            self.widths.clearRetainingCapacity();
        }
        // (Without memory it is asked again.)
        self.widths.ensureUnusedCapacity(allocator, count) catch return count;
        self.known.put(allocator, key, .{ .from = @intCast(self.widths.items.len), .count = @intCast(count) }) catch return count;
        self.widths.appendSliceAssumeCapacity(each[0..count]);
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
        for (each[0..count]) |*own| {
            const wide = @divFloor(@as(i64, own.*) * units_per_em * 2 + units, @as(i64, @max(units, 1)) * 2);
            own.* = std.math.cast(i32, wide) orelse 0;
        }
        return count;
    }
};
