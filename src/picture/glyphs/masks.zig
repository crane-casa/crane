//! Masks of letters, kept for the next one that is the same: most letters of a page stand on it many times. A letter begins at one of four places in a pixel, so
//! that a word is as wide as the layout has it, and a line of text stands on whole pixels, as Chrome 160 has it where no transform turns the page.

const std = @import("std");
const list = @import("display_list");
const outlines = @import("outline.zig");
const coverage = @import("coverage.zig");
const fitting = @import("fitting.zig");
const Font = @import("font.zig").Font;
const Allocator = std.mem.Allocator;
const Mask = coverage.Mask;

pub const Masks = struct {
    allocator: Allocator,
    /// All of them together take no more than this.
    most_bytes: usize,
    bytes: usize = 0,
    kept: std.AutoArrayHashMapUnmanaged(Key, Kept) = .empty,
    /// Where the letters of each font end, by its key.
    zones: std.AutoHashMapUnmanaged(u64, fitting.Zones) = .empty,
    /// Where the next look for one that nobody asked for begins.
    hand: usize = 0,
    /// The last one of a font that nobody can name again.
    loose: ?Mask = null,
    /// How often one was made, for a test.
    made: u64 = 0,

    const Key = struct { font: u64, size: u32, slant: u32, embolden: u32, glyph: u16, quarter: u16 };
    const Kept = struct { mask: Mask, is_used: bool };

    pub fn init(allocator: Allocator, most_bytes: usize) Masks {
        return .{ .allocator = allocator, .most_bytes = most_bytes };
    }

    pub fn deinit(self: *Masks) void {
        for (self.kept.values()) |*one| self.allocator.free(one.mask.coverage);
        self.kept.deinit(self.allocator);
        self.zones.deinit(self.allocator);
        if (self.loose) |mask| self.allocator.free(mask.coverage);
        self.* = undefined;
    }

    /// Letter `glyph` of `font`, `size` pixels to the em, whose origin is at `origin` in pixels: to the nearest quarter of one across and to the nearest whole one down.
    /// `key` is the font's for as long as this lives (`display_list.Font.key`), 0 for one that has none, whose masks are not kept. Null where nothing is to be seen.
    /// What it answers has its corner where that is in the picture, and is good until this is asked again.
    pub fn at(self: *Masks, font: *const Font, key: u64, glyph: u16, size: f32, look: outlines.Look, origin: list.Point) Allocator.Error!?Mask {
        if (!(@abs(origin.x) < 1e6 and @abs(origin.y) < 1e6 and size > 0 and size < 1e5)) return null;
        const quarters: i32 = @intFromFloat(@floor(origin.x * 4 + 0.5));
        const x = @divFloor(quarters, 4);
        const y: i32 = @intFromFloat(@floor(origin.y + 0.5));
        const quarter: u16 = @intCast(quarters - 4 * x);
        const own = try self.ofLetter(font, .{ .font = key, .size = @bitCast(size), .slant = @bitCast(look.slant), .embolden = @bitCast(look.embolden), .glyph = glyph, .quarter = quarter });
        if (own.width == 0) return null;
        return .{ .left = own.left + x, .top = own.top + y, .width = own.width, .height = own.height, .coverage = own.coverage, .block = own.block };
    }

    fn ofLetter(self: *Masks, font: *const Font, key: Key) Allocator.Error!Mask {
        if (key.font != 0) if (self.kept.getPtr(key)) |one| {
            one.is_used = true;
            return one.mask;
        };
        const mask = try self.make(font, key);
        if (key.font == 0) {
            if (self.loose) |before| self.allocator.free(before.coverage);
            self.loose = mask;
            return mask;
        }
        errdefer self.allocator.free(mask.coverage);
        const size = weight(&mask);
        if (self.bytes + size > self.most_bytes) self.makeRoom(size);
        try self.kept.put(self.allocator, key, .{ .mask = mask, .is_used = true });
        self.bytes += size;
        return mask;
    }

    fn make(self: *Masks, font: *const Font, key: Key) Allocator.Error!Mask {
        self.made += 1;
        var outline: outlines.Outline = .{};
        defer outline.deinit(self.allocator);
        try font.outline(self.allocator, key.glyph, @bitCast(key.size), .{ .slant = @bitCast(key.slant), .embolden = @bitCast(key.embolden) }, &outline);
        const block = font.blockOf(key.glyph, @bitCast(key.size), &outline);
        const zones = try self.zonesOf(font, key.font);
        fitting.fit(&outline, &zones, @bitCast(key.size));
        const shift = @as(f32, @floatFromInt(key.quarter)) / 4;
        if (shift != 0) for (outline.points.items) |*p| {
            p.x += shift;
        };
        var mask = try coverage.cover(self.allocator, &outline, .nonzero);
        mask.block = block;
        return mask;
    }

    fn zonesOf(self: *Masks, font: *const Font, key: u64) Allocator.Error!fitting.Zones {
        if (key == 0) return .of(self.allocator, font);
        if (self.zones.get(key)) |known| return known;
        const own: fitting.Zones = try .of(self.allocator, font);
        try self.zones.put(self.allocator, key, own);
        return own;
    }

    fn weight(mask: *const Mask) usize {
        return mask.coverage.len + @sizeOf(Key) + @sizeOf(Kept);
    }

    /// Those that nobody asked for since the last look go, until there is room for `size` more and a quarter of all.
    fn makeRoom(self: *Masks, size: usize) void {
        const enough = self.most_bytes - @min(self.most_bytes, @max(size, self.most_bytes / 4));
        while (self.bytes > enough and self.kept.count() != 0) {
            if (self.hand >= self.kept.count()) self.hand = 0;
            const one = &self.kept.values()[self.hand];
            if (one.is_used) {
                one.is_used = false;
                self.hand += 1;
                continue;
            }
            self.bytes -= weight(&one.mask);
            self.allocator.free(one.mask.coverage);
            self.kept.swapRemoveAt(self.hand);
        }
    }
};
