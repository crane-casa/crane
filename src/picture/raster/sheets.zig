//! Sheets: bitmaps of their own that lie over what is under them, with their filters and the way they are put down.

const std = @import("std");
const dl = @import("display_list");
const geometry = @import("geometry.zig");
const pixels = @import("pixels.zig");
const modes = @import("modes.zig");
const blurs = @import("blur.zig");
const Allocator = std.mem.Allocator;
const Box = geometry.Box;
const Matrix = geometry.Matrix;
const Pixel = pixels.Pixel;
const Exact = pixels.Exact;

pub const mix = modes.put;
pub const changesBeside = modes.changesBeside;

/// Pixels, and where on the picture they are.
pub const Sheet = struct {
    box: Box,
    pixels: pixels.Pixels,

    pub fn row(self: *const Sheet, y: i32, from: i32, to: i32) pixels.Pixels {
        const width = self.box.width();
        return self.pixels[@as(usize, @intCast(y - self.box.top)) * width ..][@intCast(from - self.box.left)..@intCast(to - self.box.left)];
    }
};

/// How a sheet is put down (`dl.Layer`).
pub const How = struct {
    bounds: dl.Rect,
    opacity: f32 = 1,
    mode: dl.Mode = .normal,
    filters: []const dl.Filter = &.{},
    backdrop: []const dl.Filter = &.{},
};

/// A sheet that is being drawn on.
pub const Layer = struct {
    how: How,
    /// What is under it, and what of that it may change.
    under: Sheet,
    clip: @import("canvas.zig").Clip,
    matrix: Matrix,
};

/// How wide the bell of a filter is in pixels.
fn sigmaOf(number: f32, scale: f64) f64 {
    return @min(number * scale, blurs.widest);
}

pub const Reach = struct { across: i32 = 0, down: i32 = 0 };

/// From how far away filters bring something in.
pub fn reachOf(filters: []const dl.Filter, matrix: *const Matrix) Reach {
    const scales = matrix.scales();
    var out: Reach = .{};
    for (filters) |*one| {
        const n = &one.numbers;
        switch (one.kind) {
            .blur => out = .{ .across = out.across +| blurs.reachOf(sigmaOf(n[0], scales.x)), .down = out.down +| blurs.reachOf(sigmaOf(n[1], scales.y)) },
            .drop_shadow => {
                const by = offsetOf(one, matrix);
                out = .{ .across = out.across +| blurs.reachOf(sigmaOf(n[2], scales.x)) +| @as(i32, @intCast(@abs(by[0]))), .down = out.down +| blurs.reachOf(sigmaOf(n[2], scales.y)) +| @as(i32, @intCast(@abs(by[1]))) };
            },
            else => {},
        }
    }
    return out;
}

/// How far right and down the shadow of a sheet falls, in whole pixels.
fn offsetOf(one: *const dl.Filter, matrix: *const Matrix) [2]i32 {
    const m = &matrix.m;
    const x: f64 = one.numbers[0];
    const y: f64 = one.numbers[1];
    return .{ geometry.whole(@round(m[0] * x + m[1] * y)), geometry.whole(@round(m[3] * x + m[4] * y)) };
}

/// Does `filters` to a sheet, one after the other. What they would put outside of it is lost: it has room for that already (`reachOf`).
pub fn filter(allocator: Allocator, sheet: *Sheet, filters: []const dl.Filter, matrix: *const Matrix) Allocator.Error!void {
    const reach = reachOf(filters, matrix);
    // A matrix that makes a colour of nothing does so everywhere; else what is empty stays so, as far as nothing comes there.
    const box = if (colorsNothing(filters)) sheet.box else usedOf(sheet).wider(reach.across, reach.down).within(sheet.box);
    if (box.isEmpty()) return;
    const width = box.width();
    const height = box.height();
    const data = try allocator.alloc(Exact, width * height);
    defer allocator.free(data);
    for (0..height) |y| for (data[y * width ..][0..width], sheet.row(box.top + @as(i32, @intCast(y)), box.left, box.right)) |*to, pixel| {
        to.* = pixels.exact(pixel);
    };
    const scales = matrix.scales();
    for (filters) |*one| switch (one.kind) {
        .blur => try blurs.blur(Exact, allocator, data, width, height, sigmaOf(one.numbers[0], scales.x), sigmaOf(one.numbers[1], scales.y)),
        .color_matrix => for (data) |*color| {
            color.* = colored(&one.numbers, color.*);
        },
        .drop_shadow => {
            const n = &one.numbers;
            const dark = pixels.multiplied(.{ .red = n[4], .green = n[5], .blue = n[6], .alpha = n[7] });
            const by = offsetOf(one, matrix);
            const under = try allocator.alloc(f32, data.len);
            defer allocator.free(under);
            for (0..height) |y| for (0..width) |x| {
                const from_x = @as(i64, @intCast(x)) - by[0];
                const from_y = @as(i64, @intCast(y)) - by[1];
                const is_there = from_x >= 0 and from_y >= 0 and from_x < width and from_y < height;
                under[y * width + x] = if (is_there) data[@as(usize, @intCast(from_y)) * width + @as(usize, @intCast(from_x))][3] else 0;
            };
            try blurs.blur(f32, allocator, under, width, height, sigmaOf(n[2], scales.x), sigmaOf(n[2], scales.y));
            for (data, under) |*to, amount| to.* += dark * @as(Exact, @splat(amount * (1 - to.*[3])));
        },
        _ => {},
    };
    for (0..height) |y| for (data[y * width ..][0..width], sheet.row(box.top + @as(i32, @intCast(y)), box.left, box.right)) |color, *to| {
        to.* = pixels.rounded(color);
    };
}

fn colorsNothing(filters: []const dl.Filter) bool {
    for (filters) |*one| if (one.kind == .color_matrix and one.numbers[19] > 0) return true;
    return false;
}

fn colored(numbers: *const [20]f32, color: Exact) Exact {
    const alpha = color[3];
    const plain: Exact = if (alpha > 0) color / Exact{ alpha, alpha, alpha, 1 } else @splat(0);
    var out: Exact = undefined;
    inline for (0..4) |row| {
        const own: Exact = numbers[5 * row ..][0..4].*;
        out[row] = @reduce(.Add, own * plain) + numbers[5 * row + 4];
    }
    out = @min(@max(out, @as(Exact, @splat(0))), @as(Exact, @splat(1)));
    return out * Exact{ out[3], out[3], out[3], 1 };
}

/// The least box that has all of a sheet that is not empty.
fn usedOf(sheet: *const Sheet) Box {
    const box = sheet.box;
    var out: Box = .{ .left = box.right, .top = box.bottom, .right = box.left, .bottom = box.top };
    var y = box.top;
    while (y < box.bottom) : (y += 1) {
        const row = sheet.row(y, box.left, box.right);
        var first: usize = 0;
        while (first < row.len and row[first] == 0) first += 1;
        if (first == row.len) continue;
        var last = row.len;
        while (row[last - 1] == 0) last -= 1;
        out.top = @min(out.top, y);
        out.bottom = y + 1;
        out.left = @min(out.left, box.left + @as(i32, @intCast(first)));
        out.right = @max(out.right, box.left + @as(i32, @intCast(last)));
    }
    return if (out.isEmpty()) .{} else out;
}

/// What is under a sheet, as its backdrop filters make it: what they do to it and to what is around it, as far as they reach.
pub fn behind(allocator: Allocator, under: *const Sheet, filters: []const dl.Filter, matrix: *const Matrix, box: Box) Allocator.Error!Sheet {
    const reach = reachOf(filters, matrix);
    const wide = box.wider(reach.across, reach.down).within(under.box);
    var out: Sheet = .{ .box = wide, .pixels = try pixels.alloc(allocator, wide.width() * wide.height()) };
    errdefer allocator.free(out.pixels);
    var y = wide.top;
    while (y < wide.bottom) : (y += 1) @memcpy(out.row(y, wide.left, wide.right), under.row(y, wide.left, wide.right));
    try filter(allocator, &out, filters, matrix);
    return out;
}
