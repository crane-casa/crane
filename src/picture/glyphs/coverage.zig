//! How much of each pixel an outline covers, exactly, but for curves, which are straight lines short enough that nobody sees them.
//!
//! Each side of the outline adds to the pixels of its rows how much it covers of them to its right, and a sum along the row then says it of each pixel: the signed
//! area way, as FreeType's smooth rasterizer keeps it in cells and font-rs in one field for each pixel. `Field.line` follows font-rs (src/raster.rs at 297f749066f8,
//! `draw_line`, Apache-2.0, changed: THIRD_PARTY_NOTICES.md); FreeType's ftgrays.c was read beside it. Where contours lie over one another
//! the parts are added, so that a letter made of two that overlap is full there and not empty (nonzero), and a hole that runs the other way is one.

const std = @import("std");
const hot = @import("invariant").hot;
const list = @import("display_list");
const outlines = @import("outline.zig");
const Allocator = std.mem.Allocator;
const Point = list.Point;

/// How much of each pixel something covers: 0 none, 255 all of it; rows top down.
pub const Mask = struct {
    /// Where its corner is, in pixels.
    left: i32 = 0,
    top: i32 = 0,
    width: u32 = 0,
    height: u32 = 0,
    coverage: []const u8 = &.{},
    /// Of a letter that is a block (`Font.blockOf`): that, from its origin.
    block: ?@import("display_list").Rect = null,

    pub fn at(self: *const Mask, x: i32, y: i32) u8 {
        if (x < self.left or y < self.top or x - self.left >= self.width or y - self.top >= self.height) return 0;
        return self.coverage[@as(usize, @intCast(y - self.top)) * self.width + @as(usize, @intCast(x - self.left))];
    }
};

/// A mask has no more pixels than this: what is larger is for who draws a path.
pub const most_pixels = 1 << 22;

/// The mask of `outline`, whose coverage the caller frees; an empty one where nothing is to be seen, or where it is too large.
pub fn cover(allocator: Allocator, outline: *const outlines.Outline, rule: list.FillRule) Allocator.Error!Mask {
    const box = outline.bounds() orelse return .{};
    const least_x = @floor(box.least.x);
    const least_y = @floor(box.least.y);
    const wide = @ceil(box.most.x) - least_x;
    const high = @ceil(box.most.y) - least_y;
    if (!(wide >= 1 and high >= 1 and wide * high <= most_pixels and @abs(least_x) < 1e6 and @abs(least_y) < 1e6)) return .{};
    const width: usize = @intFromFloat(wide);
    const height: usize = @intFromFloat(high);
    // (Letters of a text have room here.)
    var few: [16 * 1024]u8 align(@alignOf(f32)) = undefined;
    var first: std.heap.BufferFirstAllocator = .init(&few, allocator);
    const scratch = first.allocator();
    var field: Field = .{ .stride = width + 2, .height = high, .cells = try scratch.alloc(f32, (width + 2) * height) };
    defer scratch.free(field.cells);
    @memset(field.cells, 0);

    var at: usize = 0;
    var here: Point = .{};
    var began: Point = .{};
    const points = outline.points.items;
    const origin: Point = .{ .x = least_x, .y = least_y };
    for (outline.verbs.items) |verb| {
        const own = points[at..][0..verb.points()];
        at += own.len;
        switch (verb) {
            .move => {
                field.line(here, began);
                here = sub(own[0], origin);
                began = here;
            },
            .line => {
                const to = sub(own[0], origin);
                field.line(here, to);
                here = to;
            },
            .quad => here = field.quad(here, sub(own[0], origin), sub(own[1], origin)),
            .cubic => here = field.cubic(here, sub(own[0], origin), sub(own[1], origin), sub(own[2], origin)),
            .close => {
                field.line(here, began);
                here = began;
            },
            _ => {},
        }
    }
    field.line(here, began);

    const coverage = try allocator.alloc(u8, width * height);
    for (0..height) |y| {
        var sum: f32 = 0;
        for (coverage[y * width ..][0..width], field.cells[y * field.stride ..][0..width]) |*out, cell| {
            sum += cell;
            out.* = @intFromFloat(@min(255, 255 * inside(sum, rule) + 0.5));
        }
    }
    return .{ .left = @intFromFloat(least_x), .top = @intFromFloat(least_y), .width = @intCast(width), .height = @intCast(height), .coverage = coverage };
}

fn inside(sum: f32, rule: list.FillRule) callconv(hot) f32 {
    const size = @abs(sum);
    if (rule != .evenodd) return @min(size, 1);
    // (Up to 1 and down again: how far it is from the nearest even number.)
    return @abs(size - 2 * @round(size / 2));
}

fn sub(p: Point, from: Point) Point {
    return .{ .x = p.x - from.x, .y = p.y - from.y };
}

fn between(a: Point, b: Point, t: f32) Point {
    return .{ .x = a.x + (b.x - a.x) * t, .y = a.y + (b.y - a.y) * t };
}

const Field = struct {
    stride: usize,
    height: f32,
    /// For each pixel, and two more of each row, how much more of it is covered than of the one before it.
    cells: []f32,

    /// How far a curve may be from the lines that are drawn for it, in pixels: three of 255 steps of a grey at most, along the side of a pixel. (A third of that costs a
    /// letter of 16 pixels half as much again: 16,600 instructions.)
    const flat = 1.0 / 64.0;

    fn quad(self: *Field, a: Point, b: Point, c: Point) Point {
        // A curve of the second order is off its chord by a quarter of how far its bend is off the middle, and parts of it by the square of how many there are.
        const x = a.x - 2 * b.x + c.x;
        const y = a.y - 2 * b.y + c.y;
        const count = parts(@sqrt(x * x + y * y) / 4);
        var here = a;
        for (1..count + 1) |i| {
            const t = @as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(count));
            const to = if (i == count) c else between(between(a, b, t), between(b, c, t), t);
            self.line(here, to);
            here = to;
        }
        return c;
    }

    fn cubic(self: *Field, a: Point, b: Point, c: Point, d: Point) Point {
        const x = @max(@abs(a.x - 2 * b.x + c.x), @abs(b.x - 2 * c.x + d.x));
        const y = @max(@abs(a.y - 2 * b.y + c.y), @abs(b.y - 2 * c.y + d.y));
        const count = parts(@sqrt(x * x + y * y) * 0.75);
        var here = a;
        for (1..count + 1) |i| {
            const t = @as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(count));
            const bc = between(b, c, t);
            const to = if (i == count) d else between(between(between(a, b, t), bc, t), between(bc, between(c, d, t), t), t);
            self.line(here, to);
            here = to;
        }
        return d;
    }

    fn parts(off: f32) usize {
        return @intFromFloat(@min(256, @max(1, @ceil(@sqrt(off / flat)))));
    }

    /// `p`, which is in the field but for what is rounded.
    fn within(self: *const Field, p: Point) Point {
        return .{ .x = @min(@max(p.x, 0), @as(f32, @floatFromInt(self.stride - 2))), .y = @min(@max(p.y, 0), self.height) };
    }

    /// The side from `one_end` to `other_end`.
    fn line(self: *Field, one_end: Point, other_end: Point) void {
        const a = self.within(one_end);
        const b = self.within(other_end);
        if (a.y == b.y) return;
        const down: f32 = if (a.y < b.y) 1 else -1;
        const from, const to = if (a.y < b.y) .{ a, b } else .{ b, a };
        const slope = (to.x - from.x) / (to.y - from.y);
        const last: usize = @intFromFloat(@ceil(to.y));
        const width: f32 = @floatFromInt(self.stride - 2);
        var row: usize = @intFromFloat(@floor(from.y));
        var x = from.x;
        while (row < last) : (row += 1) {
            const y: f32 = @floatFromInt(row);
            const high = @min(to.y, y + 1) - @max(from.y, y);
            const next = if (to.y <= y + 1) to.x else @min(width, @max(0, from.x + (y + 1 - from.y) * slope));
            const cells = self.cells[row * self.stride ..][0..self.stride];
            const part = down * high;
            const near = @min(x, next);
            const far = @max(x, next);
            x = next;
            const first = @floor(near);
            const at: usize = @intFromFloat(first);
            const end = @ceil(far);
            if (end <= first + 1) {
                // In one pixel: it covers to its right all of the next, and of this one what is right of its middle.
                const middle = (near + far) / 2 - first;
                cells[at] += part * (1 - middle);
                cells[at + 1] += part * middle;
                continue;
            }
            // Through several: of the first a triangle, of the last all but one, and of each between them as much as of the one before it and a step more.
            const step = 1 / (far - near);
            const left = first + 1 - near;
            const one = 0.5 * step * left * left;
            cells[at] += part * one;
            const count: usize = @intFromFloat(end - first);
            if (count == 2) {
                const right = far - first - 1;
                const two = 1 - 0.5 * step * right * right;
                cells[at + 1] += part * (two - one);
                cells[at + 2] += part * (1 - two);
                continue;
            }
            const second = step * (left + 0.5);
            cells[at + 1] += part * (second - one);
            for (cells[at + 2 ..][0 .. count - 3]) |*cell| cell.* += part * step;
            const before_last = second + @as(f32, @floatFromInt(count - 3)) * step;
            const right = far - (end - 1);
            const whole = 1 - 0.5 * step * right * right;
            cells[at + count - 1] += part * (whole - before_last);
            cells[at + count] += part * (1 - whole);
        }
    }
};

const testing = std.testing;

/// The same by looking at 32 by 32 places of each pixel, as slowly as it is sure.
fn byPlaces(outline: *const outlines.Outline, x: i32, y: i32, rule: list.FillRule) f32 {
    var hits: usize = 0;
    for (0..32) |j| for (0..32) |i| {
        const px = @as(f32, @floatFromInt(x)) + (@as(f32, @floatFromInt(i)) + 0.5) / 32;
        const py = @as(f32, @floatFromInt(y)) + (@as(f32, @floatFromInt(j)) + 0.5) / 32;
        var winding: i32 = 0;
        var at: usize = 0;
        var here: Point = .{};
        var began: Point = .{};
        for (outline.verbs.items) |verb| {
            const own = outline.points.items[at..][0..verb.points()];
            at += own.len;
            switch (verb) {
                .move => {
                    here = own[0];
                    began = here;
                },
                .line => {
                    winding += crosses(here, own[0], px, py);
                    here = own[0];
                },
                .quad => {
                    const a = here;
                    for (1..65) |k| {
                        const t = @as(f32, @floatFromInt(k)) / 64;
                        const to = between(between(a, own[0], t), between(own[0], own[1], t), t);
                        winding += crosses(here, to, px, py);
                        here = to;
                    }
                },
                .cubic => {
                    const a = here;
                    for (1..65) |k| {
                        const t = @as(f32, @floatFromInt(k)) / 64;
                        const bc = between(own[0], own[1], t);
                        const to = between(between(between(a, own[0], t), bc, t), between(bc, between(own[1], own[2], t), t), t);
                        winding += crosses(here, to, px, py);
                        here = to;
                    }
                },
                .close => {
                    winding += crosses(here, began, px, py);
                    here = began;
                },
                _ => {},
            }
        }
        if (if (rule == .evenodd) @mod(winding, 2) != 0 else winding != 0) hits += 1;
    };
    return @as(f32, @floatFromInt(hits)) / 1024;
}

fn crosses(a: Point, b: Point, x: f32, y: f32) i32 {
    if ((a.y <= y) == (b.y <= y)) return 0;
    const at = a.x + (y - a.y) / (b.y - a.y) * (b.x - a.x);
    if (at > x) return 0;
    return if (a.y < b.y) 1 else -1;
}

test "a rectangle covers what it covers" {
    var outline: outlines.Outline = .{};
    defer outline.deinit(testing.allocator);
    try outline.add(testing.allocator, .move, &.{.{ .x = 1.25, .y = -0.5 }});
    for ([_]Point{ .{ .x = 3.5, .y = -0.5 }, .{ .x = 3.5, .y = 1 }, .{ .x = 1.25, .y = 1 } }) |p| try outline.add(testing.allocator, .line, &.{p});
    try outline.add(testing.allocator, .close, &.{});
    const mask = try cover(testing.allocator, &outline, .nonzero);
    defer testing.allocator.free(mask.coverage);
    try testing.expectEqual([4]i64{ 1, -1, 3, 2 }, [4]i64{ mask.left, mask.top, mask.width, mask.height });
    try testing.expectEqualSlices(u8, &.{ 96, 128, 64, 191, 255, 128 }, mask.coverage);
    try testing.expectEqual(0, mask.at(0, 0));
    try testing.expectEqual(255, mask.at(2, 0));
}

test "random outlines cover each pixel as much as places in it say" {
    var prng = std.Random.DefaultPrng.init(testing.random_seed);
    const rand = prng.random();
    for (0..12) |_| {
        var outline: outlines.Outline = .{};
        defer outline.deinit(testing.allocator);
        const p = struct {
            fn p(r: std.Random) Point {
                return .{ .x = r.float(f32) * 9 - 3, .y = r.float(f32) * 9 - 3 };
            }
        }.p;
        // One contour, whose sides may cross: there the parts are added, so only whether a pixel is touched is sure.
        try outline.add(testing.allocator, .move, &.{p(rand)});
        const corners = 2 + rand.uintLessThan(usize, 2);
        for (0..corners) |_| switch (rand.uintLessThan(u8, 3)) {
            0 => try outline.add(testing.allocator, .line, &.{p(rand)}),
            1 => try outline.add(testing.allocator, .quad, &.{ p(rand), p(rand) }),
            else => try outline.add(testing.allocator, .cubic, &.{ p(rand), p(rand), p(rand) }),
        };
        try outline.add(testing.allocator, .close, &.{});
        const mask = try cover(testing.allocator, &outline, .nonzero);
        defer testing.allocator.free(mask.coverage);
        for (0..mask.height) |j| for (0..mask.width) |i| {
            const x = mask.left + @as(i32, @intCast(i));
            const y = mask.top + @as(i32, @intCast(j));
            const own = @as(f32, @floatFromInt(mask.at(x, y))) / 255;
            const sure = byPlaces(&outline, x, y, .nonzero);
            // (A curve that crosses itself in the pixel is there twice, or not at all.)
            if (sure == 1 or sure == 0) {
                if (@abs(own - sure) > 0.02 and !crossesItself(&outline)) return error.TestUnexpectedResult;
            } else if (@abs(own - sure) > 0.05 and !crossesItself(&outline)) return error.TestUnexpectedResult;
        };
    }
}

/// Whether two of its sides, as 64 lines each, cross.
fn crossesItself(outline: *const outlines.Outline) bool {
    var lines: [512][2]Point = undefined;
    var count: usize = 0;
    var at: usize = 0;
    var here: Point = .{};
    var began: Point = .{};
    for (outline.verbs.items) |verb| {
        const own = outline.points.items[at..][0..verb.points()];
        at += own.len;
        const a = here;
        const steps: usize = switch (verb) {
            .move => 0,
            .line, .close => 1,
            else => 64,
        };
        if (verb == .move) began = own[0];
        const end = switch (verb) {
            .close => began,
            else => own[own.len - 1],
        };
        for (1..steps + 1) |k| {
            const t = @as(f32, @floatFromInt(k)) / @as(f32, @floatFromInt(steps));
            const to = switch (verb) {
                .quad => between(between(a, own[0], t), between(own[0], own[1], t), t),
                .cubic => between(between(between(a, own[0], t), between(own[0], own[1], t), t), between(between(own[0], own[1], t), between(own[1], own[2], t), t), t),
                else => end,
            };
            lines[count] = .{ here, to };
            count += 1;
            here = to;
        }
        here = end;
    }
    for (lines[0..count], 0..) |one, i| for (lines[i + 1 .. count]) |two| {
        const d = struct {
            fn d(a: Point, b: Point, c: Point) f32 {
                return (b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x);
            }
        }.d;
        if (d(one[0], one[1], two[0]) * d(one[0], one[1], two[1]) < 0 and d(two[0], two[1], one[0]) * d(two[0], two[1], one[1]) < 0) return true;
    };
    return false;
}
