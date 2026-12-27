//! Where a variable font stands: its axes (`fvar`), the maps that bend them (`avar`), and what a place on them adds to a number of the font: by regions of the axes, each of
//! which counts more the nearer the place is to its middle (OpenType 1.9.1, "OpenType font variations" and "common table formats").

const std = @import("std");
const bytes = @import("bytes.zig");
const list = @import("display_list");
const Error = bytes.Error;
const u16At = bytes.u16At;
const i16At = bytes.i16At;
const u32At = bytes.u32At;

/// A font with more is drawn as it is without settings. (Roboto Flex has 13, the largest of Google's 22.)
pub const most_axes = 64;

/// A place on the axes, each from -1 to 1 in 1/16384, 0 where the font's own letters are.
pub const Place = struct {
    count: usize = 0,
    at: [most_axes]i16 = @splat(0),

    pub fn of(fvar: []const u8, avar: []const u8, settings: []const list.Axis) Place {
        return read(fvar, avar, settings) catch .{};
    }

    /// Whether the letters are the font's own.
    pub fn isOwn(self: *const Place) bool {
        return std.mem.allEqual(i16, self.at[0..self.count], 0);
    }

    fn read(fvar: []const u8, avar: []const u8, settings: []const list.Axis) Error!Place {
        const start: usize = try u16At(fvar, 4);
        const count = try u16At(fvar, 8);
        const size: usize = try u16At(fvar, 10);
        if (count > most_axes or size < 20) return error.BadFont;
        var self: Place = .{ .count = count };
        for (self.at[0..count], 0..) |*at, i| {
            const axis = try bytes.some(fvar, start + i * size, 20);
            const least = try bytes.fixedAt(axis, 4);
            const own = try bytes.fixedAt(axis, 8);
            const most = try bytes.fixedAt(axis, 12);
            if (!(least <= own and own <= most)) return error.BadFont;
            var value = own;
            // (The last one of a name counts.)
            for (settings) |setting| if (std.mem.eql(u8, &setting.tag, axis[0..4]) and !std.math.isNan(setting.value)) {
                value = std.math.clamp(setting.value, least, most);
            };
            const scaled = if (value < own) (value - own) / (own - least) else if (value > own) (value - own) / (most - own) else 0;
            at.* = @intFromFloat(@round(scaled * 16384));
        }
        self.bend(avar) catch {};
        return self;
    }

    fn bend(self: *Place, avar: []const u8) Error!void {
        const version = try u16At(avar, 0);
        if (version != 1 and version != 2) return;
        var next: usize = 8;
        for (self.at[0..@min(self.count, try u16At(avar, 6))]) |*at| {
            const count: usize = try u16At(avar, next);
            const map = try bytes.some(avar, next + 2, 4 * count);
            next += 2 + 4 * count;
            at.* = try mapped(map, at.*);
        }
        if (version == 1) return;
        // Version 2: then each goes on by where all of them stand (HarfBuzz's `avar::map_coords`, FreeType's `tt_var_load_avar` read for the rounding).
        const store: Store = try .of(avar, try u32At(avar, next + 4), self.count);
        const map_at = try u32At(avar, next);
        const map: Map = if (map_at == 0) .{} else .{ .data = try bytes.from(avar, map_at) };
        const before = self.*;
        for (self.at[0..self.count], before.at[0..self.count], 0..) |*to, now, axis| {
            const row = try map.rowOf(@intCast(axis));
            const more = @round(try store.delta(&before, row[0], row[1]));
            to.* = @intFromFloat(std.math.clamp(@as(f32, @floatFromInt(now)) + more, -16384, 16384));
        }
    }

    fn mapped(map: []const u8, at: i16) Error!i16 {
        var before: [2]f32 = .{ -16384, -16384 };
        const now: f32 = @floatFromInt(at);
        for (0..map.len / 4) |i| {
            const pair: [2]f32 = .{ @floatFromInt(try i16At(map, 4 * i)), @floatFromInt(try i16At(map, 4 * i + 2)) };
            if (now == pair[0]) return @intFromFloat(pair[1]);
            if (now < pair[0]) {
                if (i == 0) return at;
                return @intFromFloat(@round(std.math.clamp(before[1] + (pair[1] - before[1]) * (now - before[0]) / (pair[0] - before[0]), -16384, 16384)));
            }
            before = pair;
        }
        return at;
    }
};

/// How much a region counts, by one axis, that begins at `start`, counts whole at `peak` and ends at `end`, where the axis stands at `now`.
pub fn share(start: i32, peak: i32, end: i32, now: i32) f32 {
    if (peak == 0 or now == peak or start > peak or peak > end or (start < 0 and end > 0)) return 1;
    if (now <= start or now >= end) return 0;
    if (now < peak) return @as(f32, @floatFromInt(now - start)) / @as(f32, @floatFromInt(peak - start));
    return @as(f32, @floatFromInt(end - now)) / @as(f32, @floatFromInt(end - peak));
}

/// Rows of what regions of the axes add to a number of the font: the "item variation store".
pub const Store = struct {
    data: []const u8,
    /// Three places on each axis for each.
    regions: []const u8,
    axes: usize,

    pub fn of(table: []const u8, at: usize, axes: usize) Error!Store {
        const data = try bytes.from(table, at);
        const all = try bytes.from(data, try u32At(data, 2));
        if (axes == 0 or try u16At(all, 0) != axes) return error.BadFont;
        return .{ .data = data, .regions = try bytes.some(all, 4, @as(usize, try u16At(all, 2)) * axes * 6), .axes = axes };
    }

    fn shareOf(self: *const Store, place: *const Place, region: usize) Error!f32 {
        const its = try bytes.some(self.regions, region * self.axes * 6, self.axes * 6);
        var product: f32 = 1;
        for (place.at[0..self.axes], 0..) |now, i| product *= share(try i16At(its, 6 * i), try i16At(its, 6 * i + 2), try i16At(its, 6 * i + 4), now);
        return product;
    }

    fn part(self: *const Store, outer: usize) Error![]const u8 {
        if (outer >= try u16At(self.data, 6)) return error.BadFont;
        return bytes.from(self.data, try u32At(self.data, 8 + 4 * outer));
    }

    /// How much each region counts that the rows of `outer` go by, for who has the rows elsewhere (CFF2).
    pub fn shares(self: *const Store, place: *const Place, outer: usize, out: []f32) Error![]f32 {
        const its = try self.part(outer);
        const count = try u16At(its, 4);
        if (count > out.len) return error.BadFont;
        for (out[0..count], 0..) |*to, i| to.* = try self.shareOf(place, try u16At(its, 6 + 2 * i));
        return out[0..count];
    }

    /// What is added to the number whose row is `inner` of `outer`.
    pub fn delta(self: *const Store, place: *const Place, outer: usize, inner: usize) Error!f32 {
        if (outer == 0xFFFF and inner == 0xFFFF) return 0;
        const its = try self.part(outer);
        if (inner >= try u16At(its, 0)) return 0;
        const says = try u16At(its, 2);
        const large: usize = if (says & 0x8000 != 0) 4 else 2;
        const larges: usize = says & 0x7FFF;
        const count: usize = try u16At(its, 4);
        if (larges > count) return error.BadFont;
        const small = large / 2;
        const size = larges * large + (count - larges) * small;
        const row = try bytes.some(its, 6 + 2 * count + inner * size, size);
        var all: f32 = 0;
        var at: usize = 0;
        for (0..count) |i| {
            const width = if (i < larges) large else small;
            const value: i32 = switch (width) {
                1 => @as(i8, @bitCast(row[at])),
                2 => try i16At(row, at),
                else => try bytes.i32At(row, at),
            };
            at += width;
            if (value != 0) all += @as(f32, @floatFromInt(value)) * try self.shareOf(place, try u16At(its, 6 + 2 * i));
        }
        return all;
    }
};

/// Which row of a store is that of an item: its own number's where there is no map.
pub const Map = struct {
    data: ?[]const u8 = null,

    pub fn rowOf(self: *const Map, item: u32) Error![2]usize {
        const data = self.data orelse return .{ item >> 16, item & 0xFFFF };
        const is_long = try bytes.u8At(data, 0) == 1;
        const format = try bytes.u8At(data, 1);
        const count: u32 = if (is_long) try u32At(data, 2) else try u16At(data, 2);
        if (count == 0) return .{ 0, item };
        const size = @as(usize, format >> 4 & 3) + 1;
        // (Those beyond the last have the last one's.)
        var entry: u32 = 0;
        for (try bytes.some(data, @as(usize, if (is_long) 6 else 4) + @min(item, count - 1) * size, size)) |byte| entry = entry << 8 | byte;
        const bits: u5 = @intCast((format & 0xF) + 1);
        return .{ entry >> bits, entry & ((@as(u32, 1) << bits) - 1) };
    }
};
