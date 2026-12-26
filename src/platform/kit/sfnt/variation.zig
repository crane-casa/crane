//! The axes of a variable font, and what they do to the advances of its letters (OpenType 1.9.1, "OpenType font variations"; GitHub #514): `fvar`, `avar`, and
//! `HVAR`, or for want of that the phantom points of the outlines, which `gvar` moves (`Phantoms`).
//!
//! The file is a stranger's, and letters.zig says how it is read: each number within its table or not at all.

const std = @import("std");
const platform = @import("platform");
const bytes = @import("bytes.zig");
const sfnt = @import("sfnt.zig");
const tables = @import("tables.zig");

const Allocator = std.mem.Allocator;
const tag = bytes.tag;
const u16At = bytes.u16At;
const i16At = bytes.i16At;
const u32At = bytes.u32At;
const from = bytes.from;
const Reader = bytes.Reader;

const Error = error{ Corrupt, OutOfMemory };

/// The axes of a variable font, and what they do to the advances (OpenType 1.9.1, "Font variations").
pub const Variation = struct {
    axes: [most_axes]Axis,
    count: usize,
    avar: []const u8 = &.{},
    hvar: []const u8 = &.{},
    /// Of a font that has no `HVAR`.
    phantoms: Phantoms = .{},

    /// A font with more is taken as it is drawn itself. (Roboto Flex has thirteen.)
    pub const most_axes = 16;
    /// What the advances of one instance may take, in looks at a region: the letters beyond have those that the font is drawn with. (Google's variable font of
    /// ideographs takes 30,000; one glyph can say that it goes by 65,535 regions.)
    pub const most_steps = 4_000_000;

    /// 16.16 fixed.
    const Axis = struct { tag: u32, least: f32, own: f32, most: f32 };

    pub fn of(face: sfnt.Face, fvar: []const u8) Error!?Variation {
        const at = try u16At(fvar, 4);
        const count = try u16At(fvar, 8);
        const size = try u16At(fvar, 10);
        if (count == 0 or count > most_axes or size < 20) return null;
        var self: Variation = .{ .axes = undefined, .count = count };
        for (self.axes[0..count], 0..) |*axis, i| {
            const record = try bytes.slice(fvar, @as(usize, at) + i * size, 20);
            axis.* = .{ .tag = try u32At(record, 0), .least = fixed(try u32At(record, 4)), .own = fixed(try u32At(record, 8)), .most = fixed(try u32At(record, 12)) };
            if (!(axis.least <= axis.own and axis.own <= axis.most)) return error.Corrupt;
        }
        if (face.find(tag("avar"))) |avar| switch (u16At(avar, 0) catch 0) {
            1, 2 => self.avar = avar,
            else => {},
        };
        if (face.find(tag("HVAR"))) |hvar| if ((u16At(hvar, 0) catch 0) == 1) {
            self.hvar = hvar;
        };
        return self;
    }

    /// What an instance is made of when the file is gone. `glyphs`: those that a character has.
    pub fn keep(self: *const Variation, arena: Allocator, gpa: Allocator, face: sfnt.Face, checked: tables.Checked, glyphs: []const u16) error{OutOfMemory}!Variation {
        var copy = self.*;
        copy.avar = try arena.dupe(u8, self.avar);
        copy.hvar = try arena.dupe(u8, self.hvar);
        if (self.hvar.len == 0) copy.phantoms = Phantoms.read(arena, gpa, face, checked, self.count, glyphs) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.Corrupt, error.TooMuch => .{},
        };
        return copy;
    }

    fn fixed(value: u32) f32 {
        return @as(f32, @floatFromInt(@as(i32, @bitCast(value)))) / 65536;
    }

    /// Where the axes stand for `axes`, in 1/16384 between -1 and 1: each value within its axis, by the axis' own scale and then by `avar`'s.
    pub fn placeOf(self: *const Variation, axes: platform.FontAxes) [most_axes]i16 {
        var place: [most_axes]i16 = @splat(0);
        var maps: usize = 8;
        for (self.axes[0..self.count], place[0..self.count]) |axis, *out| {
            const asked: f32 = asked: {
                // (The last setting of a name counts.)
                var i = axes.settings.len;
                while (i != 0) {
                    i -= 1;
                    if (axes.settings[i].tag == axis.tag) break :asked axes.settings[i].value;
                }
                break :asked switch (axis.tag) {
                    tag("wght") => axes.weight,
                    tag("wdth") => axes.width,
                    tag("slnt") => -axes.slant,
                    tag("ital") => if (axes.italic) 1 else 0,
                    tag("opsz") => axes.size orelse axis.own,
                    else => axis.own,
                };
            };
            const value = if (std.math.isNan(asked)) axis.own else std.math.clamp(asked, axis.least, axis.most);
            const scaled: f32 = if (value < axis.own) (value - axis.own) / (axis.own - axis.least) else if (value > axis.own) (value - axis.own) / (axis.most - axis.own) else 0;
            var at: i16 = @intFromFloat(@round(std.math.clamp(scaled, -1, 1) * 16384));
            if (self.avar.len != 0) at = self.mapped(&maps, at) catch at;
            out.* = at;
        }
        if ((u16At(self.avar, 0) catch 1) != 1) self.movedTogether(maps, &place) catch {};
        return place;
    }

    /// The second version of `avar`, whose maps end at `end`: each axis goes on by where all of them stand (OpenType 1.9.1, "avar version 2.0"; HarfBuzz's
    /// `avar::map_coords`). A font has it whose weight makes its letters wider too.
    fn movedTogether(self: *const Variation, end: usize, place: *[most_axes]i16) (Error || error{TooMuch})!void {
        const store: Store = try .of(self.avar, end + 4, end, self.count);
        const counts: struct {
            store: *const Store,
            regions: []const u8,
            place: []const i16,

            fn of(its: @This(), region: usize) Error!f32 {
                return its.store.shareOf(its.regions, region, its.place);
            }
        } = .{ .store = &store, .regions = try store.regions(), .place = place };
        var steps: usize = 100_000;
        var all: [most_axes]i16 = @splat(0);
        for (all[0..self.count], place[0..self.count], 0..) |*to, now, axis| to.* = @intCast(std.math.clamp(now + try store.delta(@intCast(axis), counts, &steps), -16384, 16384));
        place.* = all;
    }

    /// `at` by the segment map of `avar` that begins at `next.*`, which goes on to the one after it.
    fn mapped(self: *const Variation, next: *usize, at: i16) Error!i16 {
        const count: usize = try u16At(self.avar, next.*);
        const map = next.* + 2;
        next.* = map + 4 * count;
        var before: [2]i32 = .{ -16384, -16384 };
        for (0..count) |i| {
            const pair: [2]i32 = .{ try i16At(self.avar, map + 4 * i), try i16At(self.avar, map + 4 * i + 2) };
            if (at == pair[0]) return @intCast(pair[1]);
            if (at < pair[0]) {
                if (i == 0) return at;
                const span = pair[0] - before[0];
                const all = @as(f32, @floatFromInt(before[1])) + @as(f32, @floatFromInt(pair[1] - before[1])) * @as(f32, @floatFromInt(at - before[0])) / @as(f32, @floatFromInt(span));
                return @intFromFloat(@round(std.math.clamp(all, -16384, 16384)));
            }
            before = pair;
        }
        return at;
    }

    /// How much each region counts at `place`: those of `HVAR`, whose item variation store has the advances, or of the outlines' phantom points.
    pub fn scalars(self: *const Variation, allocator: Allocator, place: []const i16) error{OutOfMemory}![]f32 {
        return self.scalarsOf(allocator, place) catch |err| switch (err) {
            error.OutOfMemory => error.OutOfMemory,
            error.Corrupt => &.{},
        };
    }

    fn scalarsOf(self: *const Variation, allocator: Allocator, place: []const i16) Error![]f32 {
        if (self.hvar.len == 0) {
            const out = try allocator.alloc(f32, self.phantoms.regions.len);
            for (out, self.phantoms.regions) |*scalar, *region| {
                scalar.* = 1;
                for (region[0..self.count], place[0..self.count]) |edges, now| scalar.* *= share(edges[0], edges[1], edges[2], now);
            }
            return out;
        }
        const store: Store = try .of(self.hvar, 4, 8, self.count);
        const regions = try store.regions();
        const out = try allocator.alloc(f32, regions.len / (6 * self.count));
        errdefer allocator.free(out);
        for (out, 0..) |*scalar, region| scalar.* = try store.shareOf(regions, region, place);
        return out;
    }

    /// What the instance whose regions count by `counted` adds to the advance of `glyph`. `steps`: what is left of `most_steps`.
    pub fn advanceDelta(self: *const Variation, glyph: u16, counted: []const f32, steps: *usize) i32 {
        if (counted.len == 0) return 0;
        if (self.hvar.len == 0) return self.phantoms.advanceDelta(glyph, counted, steps) catch 0;
        const store = Store.of(self.hvar, 4, 8, self.count) catch return 0;
        const counts: struct {
            counted: []const f32,

            fn of(its: @This(), region: usize) Error!f32 {
                return if (region < its.counted.len) its.counted[region] else error.Corrupt;
            }
        } = .{ .counted = counted };
        return store.delta(glyph, counts, steps) catch 0;
    }
};

/// How much a region counts, by one axis, that begins at `start`, counts whole at `peak` and ends at `end`, where the axis stands at `now`.
fn share(start: i32, peak: i32, end: i32, now: i32) f32 {
    if (start > peak or peak > end or start < 0 and end > 0 and peak != 0 or peak == 0 or now == peak) return 1;
    if (now <= start or now >= end) return 0;
    if (now < peak) return @as(f32, @floatFromInt(now - start)) / @as(f32, @floatFromInt(peak - start));
    return @as(f32, @floatFromInt(end - now)) / @as(f32, @floatFromInt(end - peak));
}

/// What an item of a font - a glyph's advance, an axis' place, a pair's kerning - has added where the axes stand: the "item variation store", and the map that says
/// which of its rows is the item's (OpenType 1.9.1, "OpenType font variations common table formats").
pub const Store = struct {
    rows: []const u8,
    /// None: the row of an item is that of its number.
    map: ?[]const u8,
    axes: usize,

    /// The two whose places `table` says at `store_at` and at `map_at`.
    fn of(table: []const u8, store_at: usize, map_at: usize, axes: usize) Error!Store {
        const map = try u32At(table, map_at);
        return .{ .rows = try from(table, try u32At(table, store_at)), .map = if (map == 0) null else try from(table, map), .axes = axes };
    }

    /// The regions of the axes that the rows go by: three places on each axis for each.
    pub fn regions(self: *const Store) Error![]const u8 {
        const list = try from(self.rows, try u32At(self.rows, 2));
        if (try u16At(list, 0) != self.axes) return error.Corrupt;
        return bytes.slice(list, 4, @as(usize, try u16At(list, 2)) * self.axes * 6);
    }

    /// How much one of `all`, the regions, counts at `place`.
    pub fn shareOf(self: *const Store, all: []const u8, region: usize, place: []const i16) Error!f32 {
        var product: f32 = 1;
        for (place[0..self.axes], 0..) |now, axis| {
            const at = (region * self.axes + axis) * 6;
            product *= share(try i16At(all, at), try i16At(all, at + 2), try i16At(all, at + 4), now);
        }
        return product;
    }

    /// What is added to `item`, where `counts.of` says how much a region counts.
    fn delta(self: *const Store, item: u16, counts: anytype, steps: *usize) (Error || error{TooMuch})!i32 {
        const outer, const inner = try self.rowOf(item);
        return @intFromFloat(@round(std.math.clamp(try self.deltaOf(outer, inner, counts, steps), -1e6, 1e6)));
    }

    /// `delta` of the item whose row is `inner` in the part `outer` of the store.
    pub fn deltaOf(self: *const Store, outer: usize, inner: usize, counts: anytype, steps: *usize) (Error || error{TooMuch})!f32 {
        if (outer >= try u16At(self.rows, 6)) return 0;
        const data = try from(self.rows, try u32At(self.rows, 8 + 4 * outer));
        if (inner >= try u16At(data, 0)) return 0;
        const words = try u16At(data, 2);
        const is_long = words & 0x8000 != 0;
        const word_count: usize = words & 0x7FFF;
        const region_count: usize = try u16At(data, 4);
        if (word_count > region_count) return error.Corrupt;
        try spend(steps, region_count);
        const small: usize = if (is_long) 2 else 1;
        const row_size = word_count * 2 * small + (region_count - word_count) * small;
        const row = try bytes.slice(data, 6 + 2 * region_count + inner * row_size, row_size);
        var all: f32 = 0;
        for (0..region_count) |i| {
            const counted = try counts.of(try u16At(data, 6 + 2 * i));
            if (counted == 0) continue;
            const at = if (i < word_count) i * 2 * small else word_count * 2 * small + (i - word_count) * small;
            const value: i32 = if (i < word_count)
                (if (is_long) @as(i32, @bitCast(try u32At(row, at))) else try i16At(row, at))
            else if (is_long) try i16At(row, at) else @as(i8, @bitCast(row[at]));
            all += counted * @as(f32, @floatFromInt(value));
        }
        return all;
    }

    /// The row of `item`: which part of the store it is in, and where there.
    fn rowOf(self: *const Store, item: u16) Error!struct { usize, usize } {
        const map = self.map orelse return .{ 0, item };
        if (map.len < 2) return error.Corrupt;
        const long = map[0] == 1;
        const count: usize = if (long) try u32At(map, 2) else try u16At(map, 2);
        if (count == 0) return .{ 0, item };
        const size = @as(usize, (map[1] & 0x30) >> 4) + 1;
        // (Those beyond the last have the last one's.)
        const place = @min(item, count - 1) * size;
        var entry: u32 = 0;
        for (try bytes.slice(map, (if (long) @as(usize, 6) else 4) + place, size)) |byte| entry = entry << 8 | byte;
        const bits: u5 = @intCast((map[1] & 0x0F) + 1);
        return .{ entry >> bits, entry & (@as(u32, 1) << bits) - 1 };
    }
};

fn spend(steps: *usize, of: usize) error{TooMuch}!void {
    if (steps.* < of) return error.TooMuch;
    steps.* -= of;
}

/// How wide the letters of a font are that has no `HVAR`. Four points of each outline are not drawn, the "phantom points"; the first two of them stand where the
/// letter begins and where the next one does, and `gvar` moves them with the others. FreeType and HarfBuzz take the advance from there, and so do the browsers.
/// (Al Jazeera's font and the titles' of Spotify are such ones.)
///
/// The outlines' other points take most of `gvar`: it is read once, with the font, and what is kept is what each region of the axes adds to each advance.
const Phantoms = struct {
    regions: []const Region = &.{},
    /// By glyph, its part of `moves`.
    rows: []const Row = &.{},
    moves: []const Move = &.{},

    const Region = [Variation.most_axes][3]i16;
    const Row = struct { first: u32, count: u16 };
    const Move = struct { region: u16, units: i16 };

    /// What the moves of a font may take, and as much the list by its glyphs.
    const most_bytes = 256 << 10;
    /// What it may take to read them, in looks at a point, at a run of them or at a part of an outline.
    const most_steps = 4_000_000;

    fn advanceDelta(self: *const Phantoms, glyph: u16, counted: []const f32, steps: *usize) error{TooMuch}!i32 {
        if (glyph >= self.rows.len) return 0;
        const row = self.rows[glyph];
        try spend(steps, row.count);
        var all: f32 = 0;
        for (self.moves[row.first..][0..row.count]) |move| all += counted[move.region] * @as(f32, @floatFromInt(move.units));
        return @intFromFloat(@round(std.math.clamp(all, -1e6, 1e6)));
    }

    fn read(arena: Allocator, gpa: Allocator, face: sfnt.Face, checked: tables.Checked, axes: usize, glyphs: []const u16) (Error || error{TooMuch})!Phantoms {
        const gvar = face.find(tag("gvar")) orelse return .{};
        var steps: usize = most_steps;
        const outlines: Outlines = .{ .glyf = checked.glyf orelse return .{}, .loca = checked.loca orelse return .{}, .format = checked.index_to_loc_format, .steps = &steps };
        if (try u16At(gvar, 0) != 1 or try u16At(gvar, 4) != axes) return error.Corrupt;
        const shared_count: usize = try u16At(gvar, 6);
        const shared = try bytes.slice(gvar, try u32At(gvar, 8), shared_count * axes * 2);
        const count: usize = try u16At(gvar, 12);
        const is_long = try u16At(gvar, 14) & 1 != 0;
        const data = try from(gvar, try u32At(gvar, 16));

        var regions: std.ArrayList(Region) = .empty;
        defer regions.deinit(gpa);
        var moves: std.ArrayList(Move) = .empty;
        defer moves.deinit(gpa);
        if (@as(usize, checked.num_glyphs) * @sizeOf(Row) > most_bytes) return error.TooMuch;
        const rows = try arena.alloc(Row, checked.num_glyphs);
        @memset(rows, .{ .first = 0, .count = 0 });
        for (glyphs) |glyph| {
            const its = try outlines.metricsOf(glyph);
            if (rows[its].count == 0 and its < count) {
                const start: usize = if (is_long) try u32At(gvar, 20 + 4 * @as(usize, its)) else @as(usize, try u16At(gvar, 20 + 2 * @as(usize, its))) * 2;
                const end: usize = if (is_long) try u32At(gvar, 24 + 4 * @as(usize, its)) else @as(usize, try u16At(gvar, 22 + 2 * @as(usize, its))) * 2;
                if (end < start) return error.Corrupt;
                const first = moves.items.len;
                if (end != start) try readGlyph(gpa, try bytes.slice(data, start, end - start), axes, shared, try outlines.pointsOf(its), &regions, &moves, &steps);
                if (moves.items.len * @sizeOf(Move) > most_bytes) return error.TooMuch;
                rows[its] = .{ .first = @intCast(first), .count = @intCast(moves.items.len - first) };
            }
            rows[glyph] = rows[its];
        }
        if (moves.items.len == 0) return .{};
        return .{ .regions = try arena.dupe(Region, regions.items), .rows = rows, .moves = try arena.dupe(Move, moves.items) };
    }

    /// What the tuple variations in `data`, a glyph's, do to its first two phantom points, which come behind the `points` of its outline.
    fn readGlyph(gpa: Allocator, data: []const u8, axes: usize, shared: []const u8, points: usize, regions: *std.ArrayList(Region), moves: *std.ArrayList(Move), steps: *usize) (Error || error{TooMuch})!void {
        const flags = try u16At(data, 0);
        var heads: Reader = try .at(data, 4);
        var body: Reader = try .at(data, try u16At(data, 2));
        const for_all: Phantom = if (flags & 0x8000 != 0) try .read(&body, points, steps) else .{ .left = points, .right = points + 1 };
        for (0..flags & 0x0FFF) |_| {
            try spend(steps, 4);
            const size = try heads.u16_();
            const index = try heads.u16_();
            const peak = if (index & 0x8000 != 0) try heads.take(2 * axes) else try bytes.slice(shared, @as(usize, index & 0x0FFF) * axes * 2, 2 * axes);
            const edges: ?[]const u8 = if (index & 0x4000 != 0) try heads.take(4 * axes) else null;
            var own: Reader = .init(try body.take(size));
            const phantom: Phantom = if (index & 0x2000 != 0) try .read(&own, points, steps) else for_all;
            const units = std.math.clamp(try phantom.moved(&own, steps), std.math.minInt(i16), std.math.maxInt(i16));
            if (units == 0) continue;
            var region: Region = @splat(@splat(0));
            for (region[0..axes], 0..) |*its, axis| {
                const at = try i16At(peak, 2 * axis);
                its.* = if (edges) |both| .{ try i16At(both, 2 * axis), at, try i16At(both, 2 * (axes + axis)) } else .{ @min(at, 0), at, @max(at, 0) };
            }
            try moves.append(gpa, .{ .region = try placeIn(gpa, regions, &region, steps), .units = @intCast(units) });
        }
    }

    /// The place of `region` in `regions`, which gets it when it is new. (The letters of a font have a handful.)
    fn placeIn(gpa: Allocator, regions: *std.ArrayList(Region), region: *const Region, steps: *usize) (Error || error{TooMuch})!u16 {
        try spend(steps, regions.items.len);
        for (regions.items, 0..) |*known, i| if (std.meta.eql(known.*, region.*)) return @intCast(i);
        if (regions.items.len == 512) return error.TooMuch;
        try regions.append(gpa, region.*);
        return @intCast(regions.items.len - 1);
    }

    /// Where among the points that a tuple moves the two are, if they are.
    const Phantom = struct {
        left: ?usize = null,
        right: ?usize = null,

        /// The "packed point numbers" of a tuple of a glyph that has `points` of its own.
        fn read(data: *Reader, points: usize, steps: *usize) (Error || error{TooMuch})!Phantom {
            const low = try data.u8_();
            // All of them.
            if (low == 0) return .{ .left = points, .right = points + 1 };
            const count: usize = if (low & 0x80 != 0) @as(usize, low & 0x7F) << 8 | try data.u8_() else low;
            try spend(steps, count);
            var self: Phantom = .{};
            var number: usize = 0;
            var i: usize = 0;
            while (i < count) {
                const control = try data.u8_();
                const run = @as(usize, control & 0x7F) + 1;
                if (run > count - i) return error.Corrupt;
                const size: usize = if (control & 0x80 != 0) 2 else 1;
                const steps_ = try data.take(run * size);
                for (0..run) |j| {
                    number += if (size == 2) try u16At(steps_, 2 * j) else steps_[j];
                    if (number == points) self.left = i + j;
                    if (number == points + 1) self.right = i + j;
                }
                i += run;
            }
            return self;
        }

        /// How much farther apart they are by the "packed deltas" of `data`, those of `x` first.
        fn moved(self: Phantom, data: *Reader, steps: *usize) (Error || error{TooMuch})!i32 {
            const last = @max(self.left orelse 0, self.right orelse 0);
            if (self.left == null and self.right == null) return 0;
            var all: i32 = 0;
            var i: usize = 0;
            while (i <= last) {
                try spend(steps, 1);
                const control = try data.u8_();
                const run = @as(usize, control & 0x3F) + 1;
                const size: usize = switch (@as(u2, @intCast(control >> 6))) {
                    0 => 1,
                    1 => 2,
                    2 => 0,
                    3 => 4,
                };
                const deltas = try data.take(run * size);
                for ([_]?usize{ self.left, self.right }, [_]i32{ -1, 1 }) |place, sign| {
                    const at = place orelse continue;
                    if (at < i or at - i >= run) continue;
                    const units: i32 = switch (size) {
                        1 => @as(i8, @bitCast(deltas[at - i])),
                        2 => try i16At(deltas, 2 * (at - i)),
                        4 => std.math.clamp(@as(i32, @bitCast(try u32At(deltas, 4 * (at - i)))), -100_000, 100_000),
                        else => 0,
                    };
                    all += sign * units;
                }
                i += run;
            }
            return all;
        }
    };

    /// The outlines, as far as the phantom points need them. (tables.zig has checked them.)
    const Outlines = struct {
        glyf: []const u8,
        loca: []const u8,
        format: i16,
        /// (Each letter may be a composite of one part, and that one glyph of ten thousand.)
        steps: *usize,

        /// How many points the outline of `glyph` has; a composite one has one for each of its parts.
        fn pointsOf(self: *const Outlines, glyph: u16) (Error || error{TooMuch})!usize {
            const data = try tables.glyphData(self.glyf, self.loca, self.format, glyph);
            if (data.len == 0) return 0;
            const contours = try i16At(data, 0);
            if (contours == 0) return 0;
            if (contours > 0) return @as(usize, try u16At(data, 10 + 2 * (@as(usize, @intCast(contours)) - 1))) + 1;
            var parts: Parts = .{ .data = try .at(data, 10) };
            var count: usize = 0;
            while (try parts.next()) |_| {
                try spend(self.steps, 1);
                count += 1;
            }
            return count;
        }

        /// The glyph whose metrics `glyph` has: its own, or those of the last of its parts that says so.
        fn metricsOf(self: *const Outlines, glyph: u16) (Error || error{TooMuch})!u16 {
            var its = glyph;
            // (No deeper than any font needs.)
            for (0..8) |_| {
                const data = try tables.glyphData(self.glyf, self.loca, self.format, its);
                if (data.len == 0 or try i16At(data, 0) >= 0) return its;
                var parts: Parts = .{ .data = try .at(data, 10) };
                var other: ?u16 = null;
                while (try parts.next()) |part| {
                    try spend(self.steps, 1);
                    if (part.has_metrics) other = part.glyph;
                }
                its = other orelse return its;
            }
            return its;
        }
    };

    /// The parts of a composite glyph (OpenType 1.9.1, "glyf").
    const Parts = struct {
        data: Reader,
        is_over: bool = false,

        fn next(self: *Parts) Error!?struct { glyph: u16, has_metrics: bool } {
            if (self.is_over) return null;
            const flags = try self.data.u16_();
            const glyph = try self.data.u16_();
            // Its place, in words or bytes, and how it is scaled.
            try self.data.skip(if (flags & 0x0001 != 0) 4 else 2);
            try self.data.skip(if (flags & 0x0008 != 0) 2 else if (flags & 0x0040 != 0) 4 else if (flags & 0x0080 != 0) 8 else 0);
            self.is_over = flags & 0x0020 == 0;
            return .{ .glyph = glyph, .has_metrics = flags & 0x0200 != 0 };
        }
    };
};
