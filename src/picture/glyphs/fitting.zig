//! Small letters with their heights on whole pixels, across which they stay where they are: the top of an `x`, of an `H` and of an `l`, the baseline and the bars between them are as dark as
//! ink is, and not grey for two rows. So letters look on Linux in Chrome and Firefox (FreeType's light fitting); on macOS none of the three browsers does it. A picture of one pixel to a pixel is
//! read by people and by models, and both read a sharp line better.
//!
//! It is done to the outline of one letter where its mask is made, and to nothing that a layout counts with.
//!
//! The slope under 1 of 14 that counts as level, and the rounding up from 24 of 64, are FreeType's: src/autofit/afhints.c, aflatin.c.
//!
//! Translated from pkg/paint/grid_fit.blood of https://github.com/context-dot-dev/blood-browser at commit 7de0bf2, with changes (THIRD_PARTY_NOTICES.md):
//!
//!   Copyright (c) 2026 Context.dev and Blood Browser contributors
//!
//!   Permission is hereby granted, free of charge, to any person obtaining a copy of this software and associated documentation files (the "Software"), to deal in the Software without
//!   restriction, including without limitation the rights to use, copy, modify, merge, publish, distribute, sublicense, and/or sell copies of the Software, and to permit persons to whom the
//!   Software is furnished to do so, subject to the following conditions: The above copyright notice and this permission notice shall be included in all copies or substantial portions of the
//!   Software. THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY, FITNESS FOR A PARTICULAR
//!   PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE,
//!   ARISING FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.

const std = @import("std");
const outlines = @import("outline.zig");
const Font = @import("font.zig").Font;
const Allocator = std.mem.Allocator;
const Outline = outlines.Outline;

/// Where the letters of a font end, up and down, in em and up: what is to be on a whole pixel.
pub const Zones = struct {
    kind: enum { none, ideographs, letters } = .none,
    /// The bars between go with the height that the letters get (Khmer, Myanmar).
    is_raised: bool = false,
    x: f32 = 0,
    /// Of a round one, which is a little higher.
    round_x: f32 = 0,
    capital: f32 = 0,
    tall: f32 = 0,
    below: f32 = 0,

    pub fn of(allocator: Allocator, font: *const Font) Allocator.Error!Zones {
        var room: Outline = .{};
        defer room.deinit(allocator);
        var edge: Edge = .{ .allocator = allocator, .font = font, .room = &room };
        const x = try edge.of('x', .top);
        // (A font of boxes, such as Ahem, has the same box there: a line in the middle is what an ideograph is.)
        if (font.glyphOf(0x4E00) != 0 and (x == 0 or @abs(try edge.of(0x4E00, .top) - x) > 0.001 or @abs(try edge.of(0x4E00, .bottom) - try edge.of('x', .bottom)) > 0.001)) return .{ .kind = .ideographs };
        if (x == 0) {
            // Letters that stand for the others of their script: Georgian, Armenian, Ethiopic, Tamil, Telugu, Bengali, Devanagari, Thai, Khmer and Myanmar.
            for ([_]u21{ 0x10D0, 0x561, 0x1200, 0x0B95, 0x0C05, 0x995, 0x915, 0xE01, 0x1780, 0x1000 }) |character| {
                const y = try edge.of(character, .top);
                if (y >= 0.35 and y < 0.85) return .{ .kind = .letters, .is_raised = character == 0x1780 or character == 0x1000, .x = y, .round_x = y, .capital = y, .tall = y };
            }
            return .{};
        }
        // (One round letter may be off by a few units, enough for a whole pixel.)
        var round = try edge.of('o', .top);
        const e = try edge.of('e', .top);
        const c = try edge.of('c', .top);
        if (e > 0 and c > 0) round = std.math.clamp(round, @min(e, c), @max(e, c));
        const capital = try edge.of('H', .top);
        if (x < 0.25 or x > 0.9 or @abs(round - x) > 0.08 or capital < x or capital > 1.2) return .{};
        return .{ .kind = .letters, .x = x, .round_x = round, .capital = capital, .tall = try edge.of('l', .top), .below = try edge.of('p', .bottom) };
    }

    const Edge = struct {
        allocator: Allocator,
        font: *const Font,
        room: *Outline,

        fn of(self: *Edge, character: u21, which: enum { top, bottom }) Allocator.Error!f32 {
            const glyph = self.font.glyphOf(character);
            if (glyph == 0) return 0;
            self.room.clear();
            try self.font.outline(self.allocator, glyph, 1, .{}, self.room);
            var out: f32 = 0;
            for (self.room.points.items) |p| if (std.math.isFinite(p.y)) {
                out = if (which == .top) @max(out, -p.y) else @min(out, -p.y);
            };
            return out;
        }
    };
};

/// To a 64th of a pixel, as the fitting was measured.
fn fine(v: f32) f32 {
    return @round(v * 64) / 64;
}

/// Nothing larger is fitted, and nothing smaller.
const least_size = 5;
const most_size = 100;
const most_edges = 96;

/// Something level in a letter: a line, or where a curve turns.
const Level = struct {
    y: f32,
    left: f32,
    right: f32,
    is_forward: bool,
    is_curve: bool,
    /// Where it goes, in pixels.
    to: f32 = 0,
    is_set: bool = false,
};

/// `outline`, a letter of a font with `zones`, is `size` pixels to the em, its origin at 0, 0: its points go up or down until its edges are on whole pixels.
pub fn fit(outline: *Outline, zones: *const Zones, size: f32) void {
    const points = outline.points.items;
    if (zones.kind == .none or points.len > 512 or !(size >= least_size and size <= most_size)) return;
    var room: [most_edges]Level = undefined;
    const levels = levelsOf(outline, size, &room);
    if (levels.len == 0) return;
    const scale = scaleOf(zones, size);
    place(levels, zones, scale);
    for (points) |*p| p.y = -fine(moved(levels, -p.y / size, scale));
}

/// The round letters' height decides, a little rather up than down, which keeps small letters readable; everything else is as much larger or smaller.
fn scaleOf(zones: *const Zones, size: f32) f32 {
    // (Of a script with one height its edge alone is moved.)
    if (zones.capital == zones.x and !zones.is_raised) return size;
    const high = fine(size * zones.round_x);
    if (high < 2) return size;
    return size * @floor(high + 0.625) / high;
}

/// The level things in a letter, from below; none for one that has too many.
fn levelsOf(outline: *const Outline, size: f32, room: *[most_edges]Level) []Level {
    var count: usize = 0;
    const points = outline.points.items;
    var i: usize = 0;
    var start: usize = 0;
    for (outline.verbs.items) |verb| {
        if (verb == .move) {
            start = i;
            i += 1;
            continue;
        }
        const own = verb.points();
        if (i == 0 or i + own > points.len) return room[0..0];
        for (i..i + @max(own, 1)) |j| {
            const a = points[j - 1];
            const b = points[if (own == 0) start else j];
            const span = @abs(a.x - b.x) / size;
            // (Up to four degrees or so is level still.)
            if (span < 0.003 or @abs(a.y - b.y) / size > @max(0.001, span / 14)) continue;
            const one: Level = .{ .is_curve = own > 1, .y = -(a.y + b.y) / 2 / size, .left = @min(a.x, b.x) / size, .right = @max(a.x, b.x) / size, .is_forward = a.x < b.x };
            if (count > 0) {
                const last = &room[count - 1];
                if (@abs(last.y - one.y) < 0.001 and last.is_forward == one.is_forward) {
                    last.left = @min(last.left, one.left);
                    last.right = @max(last.right, one.right);
                    continue;
                }
            }
            if (count == room.len) return room[0..0];
            room[count] = one;
            count += 1;
        }
        i += own;
    }
    for (1..@max(1, count)) |at| {
        const one = room[at];
        var to = at;
        while (to > 0 and room[to - 1].y > one.y) : (to -= 1) room[to] = room[to - 1];
        room[to] = one;
    }
    return room[0..count];
}

fn place(levels: []Level, zones: *const Zones, scale: f32) void {
    // (Large ones keep that a flat top is lower than a round one.)
    const flat = if ((zones.round_x - zones.x) * scale >= 0.5) zones.x else zones.round_x;
    for (levels) |*level| {
        var best = @min(0.020, 0.5 / scale);
        for ([_]f32{ 0, flat, zones.round_x, zones.capital, zones.tall, zones.below }) |y| {
            const far = @abs(y - level.y);
            if (far >= best) continue;
            best = far;
            level.is_set = true;
            level.to = @round(fine(y * scale));
        }
        if (!level.is_set) level.to = fine(level.y * scale);
    }
    const has_two = zones.capital > zones.x;
    for (levels) |*level| {
        if (level.is_set) continue;
        // The other side of the ink.
        var best: f32 = 0.18;
        var other: ?*Level = null;
        for (levels) |*one| {
            if (level.is_forward == one.is_forward) continue;
            const both = @min(level.right, one.right) - @max(level.left, one.left);
            const far = @abs(level.y - one.y);
            if (both > 0.002 and far > 0.008 and far < best) {
                best = far;
                other = one;
            }
        }
        const pair = other orelse continue;
        const thick = best * scale;
        // (Two curves far from one another are a bowl, and no bar.)
        if (has_two and !pair.is_set and level.is_curve and pair.is_curve and thick >= 1.25) continue;
        const high = if (pair.is_set or level.is_curve or pair.is_curve) fine(thick) else barOf(thick);
        const by = if (pair.y > level.y) high else -high;
        if (!pair.is_set) {
            const a = @round(level.to);
            const b = @round(pair.to) - by;
            const middle = (level.y + pair.y) / 2;
            const fitted = moved(levels, middle, scale);
            const wanted = fitted + (if (has_two) (middle * scale - fitted) / 4 else 0) - by / 2;
            pair.to = by + (if (@abs(a - wanted) <= @abs(b - wanted)) a else b);
            pair.is_set = true;
        }
        level.to = pair.to - by;
        level.is_set = true;
    }
}

/// How high a bar is that stands alone: nearly a pixel is one, and others go to a quarter.
fn barOf(thick: f32) f32 {
    if (fine(thick) >= 50.0 / 64.0 and thick < 1) return 1;
    return @round(thick * 4) / 4;
}

/// Where what is at `y`, in em, goes: between the nearest two that are set.
fn moved(levels: []const Level, y: f32, scale: f32) f32 {
    var before: ?*const Level = null;
    for (levels) |*level| {
        if (!level.is_set) continue;
        if (level.y >= y) {
            const low = before orelse return level.to + (y - level.y) * scale;
            if (level.y == low.y) return level.to;
            return low.to + (level.to - low.to) * (y - low.y) / (level.y - low.y);
        }
        before = level;
    }
    const low = before orelse return y * scale;
    return low.to + (y - low.y) * scale;
}

const testing = std.testing;

test "the tops of letters, the baseline and what hangs below it are on whole pixels" {
    const builtin = @import("builtin.zig");
    for ([_]builtin.Face{ .serif, .sans, .sans_bold, .sans_italic, .mono, .dejavu_sans }) |face| {
        const data = try builtin.data(testing.allocator, face);
        defer testing.allocator.free(data);
        try isFitted(data);
    }
}

fn isFitted(data: []const u8) !void {
    var font = try Font.open(testing.allocator, data, 0, &.{});
    defer font.deinit(testing.allocator);
    const zones: Zones = try .of(testing.allocator, &font);
    try testing.expectEqual(.letters, zones.kind);
    var outline: Outline = .{};
    defer outline.deinit(testing.allocator);
    for (9..40) |size| for ("xzHElTpq") |letter| {
        outline.clear();
        try font.outline(testing.allocator, font.glyphOf(letter), @floatFromInt(size), .{}, &outline);
        const before = outline.bounds().?;
        fit(&outline, &zones, @floatFromInt(size));
        const after = outline.bounds().?;
        errdefer std.debug.print("{c} at {d}: {d} to {d}, before {d} to {d}\n", .{ letter, size, after.least.y, after.most.y, before.least.y, before.most.y });
        // (Nearly: a serif may be a little askew.)
        try testing.expectApproxEqAbs(@round(after.least.y), after.least.y, 0.05);
        try testing.expectApproxEqAbs(@round(after.most.y), after.most.y, 0.05);
        // Nobody sees another letter, and none is wider.
        try testing.expect(@abs(after.least.y - before.least.y) < 1.5 and @abs(after.most.y - before.most.y) < 1.5);
        try testing.expectEqual(before.least.x, after.least.x);
        try testing.expectEqual(before.most.x, after.most.x);
    };
}
