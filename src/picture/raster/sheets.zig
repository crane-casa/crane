//! Sheets: bitmaps of their own that lie over what is under them, with their filters and the way they are put down.

const std = @import("std");
const dl = @import("display_list");
const geometry = @import("geometry.zig");
const pixels = @import("pixels.zig");
const modes = @import("modes.zig");
const blurs = @import("blur.zig");
const steps = @import("steps.zig");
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
    /// Which parts of it have something on them. Null: all of it, as a bitmap that is somebody's.
    parts: ?*Parts = null,

    /// An empty one, which has room for `box`. Its pixels are no pixels until they are asked for with `ready`.
    pub fn init(allocator: Allocator, box: Box) Allocator.Error!Sheet {
        const all = try pixels.allocUnfilled(allocator, box.width() * box.height());
        errdefer pixels.freeUnfilled(allocator, all);
        const parts = try allocator.create(Parts);
        errdefer allocator.destroy(parts);
        parts.* = try .init(allocator, box);
        return .{ .box = box, .pixels = all, .parts = parts };
    }

    /// Of one that `init` made.
    pub fn deinit(self: *Sheet, allocator: Allocator) void {
        const parts = self.parts.?;
        allocator.free(parts.used);
        allocator.destroy(parts);
        pixels.freeUnfilled(allocator, self.pixels);
        self.* = undefined;
    }

    pub fn row(self: *const Sheet, y: i32, from: i32, to: i32) pixels.Pixels {
        const width = self.box.width();
        return self.pixels[@as(usize, @intCast(y - self.box.top)) * width ..][@intCast(from - self.box.left)..@intCast(to - self.box.left)];
    }

    /// From the first pixel of so many rows to the last of them, with what is beside them in between: the next row begins as many pixels on as the sheet is wide.
    pub fn block(self: *const Sheet, y: i32, rows: usize, from: i32, to: i32) pixels.Pixels {
        if (rows == 0 or to <= from) return &.{};
        const width = self.box.width();
        const start = @as(usize, @intCast(y - self.box.top)) * width + @as(usize, @intCast(from - self.box.left));
        return self.pixels[start..][0 .. (rows - 1) * width + @as(usize, @intCast(to - from))];
    }

    /// Whoever draws in `box`, or reads there, asks for it first: a part that nobody asked for before is cleared.
    pub fn ready(self: *const Sheet, box: Box) void {
        const parts = self.parts orelse return;
        const own = box.within(self.box);
        if (own.isEmpty()) return;
        var line = own.top >> Parts.shift;
        while (line <= (own.bottom - 1) >> Parts.shift) : (line += 1) {
            var column = own.left >> Parts.shift;
            while (column <= (own.right - 1) >> Parts.shift) : (column += 1) {
                const is_used = parts.at(column, line) orelse continue;
                if (is_used.*) continue;
                is_used.* = true;
                parts.count += 1;
                const part = Parts.boxOf(column, column + 1, line).within(self.box);
                var y = part.top;
                while (y < part.bottom) : (y += 1) pixels.set(self.row(y, part.left, part.right), 0);
            }
        }
    }

    /// How much memory it has, as far as something is on it.
    pub fn bytesUsed(self: *const Sheet) usize {
        return if (self.parts) |parts| parts.count << (2 * Parts.shift + 2) else 0;
    }

    fn isUsed(self: *const Sheet, column: i32, line: i32) bool {
        const parts = self.parts orelse return true;
        return if (parts.at(column, line)) |is_used| is_used.* else false;
    }

    /// The least box that has all of the parts with something on them.
    fn used(self: *const Sheet) Box {
        var out: Box = .{};
        var each: Used = .init(self.box, self, null);
        while (each.next()) |box| out = out.with(box);
        return out;
    }
};

/// The parts of a sheet, squares of 64 pixels, which are the same squares of the picture for every sheet.
const Parts = struct {
    /// Where the first one is, and how many there are in a row.
    left: i32,
    top: i32,
    across: i32,
    used: []bool,
    count: usize = 0,

    const shift = 6;

    fn init(allocator: Allocator, box: Box) Allocator.Error!Parts {
        if (box.isEmpty()) return .{ .left = 0, .top = 0, .across = 0, .used = &.{} };
        const left = box.left >> shift;
        const top = box.top >> shift;
        const across = ((box.right - 1) >> shift) - left + 1;
        const down = ((box.bottom - 1) >> shift) - top + 1;
        const all = try allocator.alloc(bool, @as(usize, @intCast(across)) * @as(usize, @intCast(down)));
        @memset(all, false);
        return .{ .left = left, .top = top, .across = across, .used = all };
    }

    fn at(self: *const Parts, column: i32, line: i32) ?*bool {
        const x = column - self.left;
        const y = line - self.top;
        if (x < 0 or y < 0 or x >= self.across) return null;
        const i = @as(usize, @intCast(y)) * @as(usize, @intCast(self.across)) + @as(usize, @intCast(x));
        return if (i < self.used.len) &self.used[i] else null;
    }

    fn boxOf(from: i32, to: i32, line: i32) Box {
        return .{ .left = from << shift, .top = line << shift, .right = to << shift, .bottom = (line + 1) << shift };
    }
};

/// The parts in `box` in which one of two sheets has something, those beside one another together.
pub const Used = struct {
    box: Box,
    one: *const Sheet,
    other: ?*const Sheet,
    column: i32,
    line: i32,

    pub fn init(box: Box, one: *const Sheet, other: ?*const Sheet) Used {
        return .{ .box = box, .one = one, .other = other, .column = box.left >> Parts.shift, .line = box.top >> Parts.shift };
    }

    pub fn next(self: *Used) ?Box {
        const box = self.box;
        if (box.isEmpty()) return null;
        const last = (box.right - 1) >> Parts.shift;
        while (self.line <= (box.bottom - 1) >> Parts.shift) {
            while (self.column <= last and !self.isUsed(self.column)) self.column += 1;
            if (self.column > last) {
                self.column = box.left >> Parts.shift;
                self.line += 1;
                continue;
            }
            const from = self.column;
            while (self.column <= last and self.isUsed(self.column)) self.column += 1;
            return Parts.boxOf(from, self.column, self.line).within(box);
        }
        return null;
    }

    fn isUsed(self: *const Used, column: i32) bool {
        if (self.one.isUsed(column, self.line)) return true;
        return if (self.other) |other| other.isUsed(column, self.line) else false;
    }
};

/// How a sheet is put down (`dl.Layer`).
pub const How = struct {
    bounds: dl.Rect,
    opacity: f32 = 1,
    mode: dl.Mode = .normal,
    filters: []const dl.Filter = &.{},
    backdrop: []const dl.Filter = &.{},
    behind: dl.RoundRect = .{},
    root: dl.Layer.BackdropRoot = .is,
    /// Whether a backdrop filter on it sees what is beside that.
    is_looked_at: bool = false,
    /// Of which the steps of the filters are, if they have any.
    list: ?*const dl.List = null,
    /// Who draws a pattern of that list for one of them; without one they have none.
    drawer: ?Drawer = null,
};

/// The pixels that pattern number `pattern` has in `box`, under `matrix` and whatever the pattern has for one. They are `allocator`'s, and the caller's.
pub const Drawer = struct {
    context: *anyopaque,
    allocator: Allocator,
    draw: *const fn (context: *anyopaque, pattern: u32, matrix: *const Matrix, box: Box) Allocator.Error!pixels.Pixels,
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

/// How far right and down the shadow of a sheet falls, in whole pixels.
fn offsetOf(one: *const dl.Filter, matrix: *const Matrix) [2]i32 {
    const m = &matrix.m;
    const x: f64 = one.numbers[0];
    const y: f64 = one.numbers[1];
    return .{ geometry.whole(@round(m[0] * x + m[1] * y)), geometry.whole(@round(m[3] * x + m[4] * y)) };
}

/// Which pixels of a sheet are asked for, so that `filters` make what is in `out` of them.
pub fn neededFor(list: ?*const dl.List, filters: []const dl.Filter, matrix: *const Matrix, out: Box) Box {
    var box = out;
    var i = filters.len;
    while (i > 0) {
        i -= 1;
        box = neededForOne(list, &filters[i], matrix, box).near(out);
    }
    return box;
}

fn neededForOne(list: ?*const dl.List, one: *const dl.Filter, matrix: *const Matrix, out: Box) Box {
    const scales = matrix.scales();
    const n = &one.numbers;
    return switch (one.kind) {
        .blur => out.wider(blurs.reachOf(sigmaOf(n[0], scales.x)), blurs.reachOf(sigmaOf(n[1], scales.y))),
        .drop_shadow => blk: {
            const by = offsetOf(one, matrix);
            break :blk out.with(out.moved(-by[0], -by[1]).wider(blurs.reachOf(sigmaOf(n[2], scales.x)), blurs.reachOf(sigmaOf(n[2], scales.y))));
        },
        .steps => steps.neededFor(list orelse return out, one, matrix, out),
        else => out,
    };
}

/// Pixels as the filters count with them.
pub const Plane = struct {
    box: Box,
    data: []Exact,

    pub fn init(allocator: Allocator, box: Box) Allocator.Error!Plane {
        const data = try allocator.alloc(Exact, box.width() * box.height());
        @memset(data, @splat(0));
        return .{ .box = box, .data = data };
    }

    fn row(self: *const Plane, y: i32, from: i32, to: i32) []Exact {
        const width = self.box.width();
        return self.data[@as(usize, @intCast(y - self.box.top)) * width ..][@intCast(from - self.box.left)..@intCast(to - self.box.left)];
    }

    /// Those of its pixels that are in `box`, and nothing around them.
    pub fn on(self: *const Plane, allocator: Allocator, box: Box) Allocator.Error!Plane {
        const out: Plane = try .init(allocator, box);
        const both = box.within(self.box);
        var y = both.top;
        while (y < both.bottom) : (y += 1) @memcpy(out.row(y, both.left, both.right), self.row(y, both.left, both.right));
        return out;
    }

    /// It is `other` from here on, which has the same allocator.
    fn become(self: *Plane, allocator: Allocator, other: Plane) void {
        allocator.free(self.data);
        self.* = other;
    }
};

/// What `filters`, one after the other, make of a sheet: those pixels in `out` that they put something on, all of them there. They are the caller's.
pub fn filtered(allocator: Allocator, list: ?*const dl.List, sheet: *const Sheet, filters: []const dl.Filter, matrix: *const Matrix, out: Box, drawer: ?Drawer) Allocator.Error!Sheet {
    const scales = matrix.scales();
    const some = sheet.used().within(neededFor(list, filters, matrix, out));
    sheet.ready(some);
    if (areOfColors(filters)) return recolored(allocator, sheet, filters, usedOf(sheet, some), out);
    var now: Plane = try .init(allocator, usedOf(sheet, some));
    defer allocator.free(now.data);
    {
        var y = now.box.top;
        while (y < now.box.bottom) : (y += 1) for (now.row(y, now.box.left, now.box.right), sheet.row(y, now.box.left, now.box.right)) |*to, pixel| {
            to.* = pixels.exact(pixel);
        };
    }
    for (filters, 1..) |*one, next| {
        // What those that come after it need of what this one makes.
        const needed = neededFor(list, filters[next..], matrix, out);
        const n = &one.numbers;
        switch (one.kind) {
            .blur => {
                const across = sigmaOf(n[0], scales.x);
                const down = sigmaOf(n[1], scales.y);
                const reach = [2]i32{ blurs.reachOf(across), blurs.reachOf(down) };
                now.become(allocator, try now.on(allocator, now.box.wider(reach[0], reach[1]).within(needed.wider(reach[0], reach[1]).near(needed))));
                try blurs.blur(Exact, allocator, now.data, now.box.width(), now.box.height(), across, down);
            },
            .color_matrix => {
                // One that makes a colour of nothing does so everywhere.
                if (n[19] > 0) now.become(allocator, try now.on(allocator, needed));
                for (now.data) |*color| color.* = colored(n, color.*);
            },
            .drop_shadow => {
                const across = sigmaOf(n[2], scales.x);
                const down = sigmaOf(n[2], scales.y);
                const by = offsetOf(one, matrix);
                const wide = blurs.reachOf(across);
                const high = blurs.reachOf(down);
                const box = now.box.moved(by[0], by[1]).wider(wide, high).within(needed.wider(wide, high).near(needed));
                const dark = pixels.multiplied(.{ .red = n[4], .green = n[5], .blue = n[6], .alpha = n[7] });
                const amounts = try allocator.alloc(f32, box.width() * box.height());
                defer allocator.free(amounts);
                @memset(amounts, 0);
                const there = now.box.moved(by[0], by[1]).within(box);
                var y = there.top;
                while (y < there.bottom) : (y += 1) {
                    const own = amounts[@as(usize, @intCast(y - box.top)) * box.width() + @as(usize, @intCast(there.left - box.left)) ..][0..there.width()];
                    for (own, now.row(y - by[1], there.left - by[0], there.right - by[0])) |*to, color| to.* = color[3];
                }
                try blurs.blur(f32, allocator, amounts, box.width(), box.height(), across, down);
                now.become(allocator, try now.on(allocator, now.box.with(box).within(needed)));
                const seen = box.within(now.box);
                y = seen.top;
                while (y < seen.bottom) : (y += 1) {
                    const own = amounts[@as(usize, @intCast(y - box.top)) * box.width() + @as(usize, @intCast(seen.left - box.left)) ..][0..seen.width()];
                    for (now.row(y, seen.left, seen.right), own) |*to, amount| to.* += dark * @as(Exact, @splat(amount * (1 - to.*[3])));
                }
            },
            .steps => now.become(allocator, try steps.run(allocator, list orelse continue, one, matrix, &now, needed, drawer)),
            _ => {},
        }
    }
    const box = now.box.within(out);
    const own: Sheet = .{ .box = box, .pixels = try pixels.alloc(allocator, box.width() * box.height()) };
    var y = box.top;
    while (y < box.bottom) : (y += 1) for (own.row(y, box.left, box.right), now.row(y, box.left, box.right)) |*to, color| {
        to.* = pixels.rounded(color);
    };
    return own;
}

/// Each pixel becomes what it is by itself: all of these are `grayscale`, `invert`, `opacity` and the like.
fn areOfColors(filters: []const dl.Filter) bool {
    for (filters) |*one| if (one.kind != .color_matrix) return false;
    return true;
}

/// What such ones make of a sheet that has something in `used`. A page has the same colour in many pixels beside one another: what became of the last one is known.
fn recolored(allocator: Allocator, sheet: *const Sheet, filters: []const dl.Filter, used: Box, out: Box) Allocator.Error!Sheet {
    const nothing = throughAll(filters, 0);
    // One that makes a colour of nothing does so everywhere.
    const own: Sheet = blk: {
        const box = if (nothing != 0) out else used.within(out);
        break :blk .{ .box = box, .pixels = try pixels.alloc(allocator, box.width() * box.height()) };
    };
    const both = own.box.within(used);
    if (nothing != 0) pixels.set(own.pixels, nothing);
    var last: Pixel = 0;
    var is_now = nothing;
    var y = both.top;
    while (y < both.bottom) : (y += 1) for (own.row(y, both.left, both.right), sheet.row(y, both.left, both.right)) |*to, pixel| {
        if (pixel != last) {
            last = pixel;
            is_now = throughAll(filters, pixel);
        }
        to.* = is_now;
    };
    return own;
}

fn throughAll(filters: []const dl.Filter, pixel: Pixel) Pixel {
    var color = pixels.exact(pixel);
    for (filters) |*one| color = colored(&one.numbers, color);
    return pixels.rounded(color);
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

/// The least box that has all of a sheet that is not empty in `box`.
fn usedOf(sheet: *const Sheet, box: Box) Box {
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

/// What is behind a sheet, as its backdrop filters make it, in `box`: `under` are the sheets that it sees, the innermost first, and `all` is where of them it looks. "The backdrop image is ...
/// clipped to the border box", and what a filter asks for beyond that is the same again, turned at the edge (Filter Effects 2 2, the edge mode "mirror"; Chrome 160, Firefox 162 and Safari 27.3).
pub fn behind(allocator: Allocator, list: ?*const dl.List, under: []const Sheet, all: Box, filters: []const dl.Filter, matrix: *const Matrix, box: Box, drawer: ?Drawer) Allocator.Error!Sheet {
    const seen: Sheet = .{ .box = all, .pixels = try pixels.alloc(allocator, all.width() * all.height()) };
    defer allocator.free(seen.pixels);
    pixels.set(seen.pixels, 0);
    var i = under.len;
    while (i != 0) {
        i -= 1;
        const one = &under[i];
        const both = all.within(one.box);
        var y = both.top;
        while (y < both.bottom) : (y += 1) pixels.put(seen.row(y, both.left, both.right), one.row(y, both.left, both.right), null, 65535);
    }
    const needed = neededFor(list, filters, matrix, box);
    const large: Sheet = .{ .box = needed, .pixels = try pixels.alloc(allocator, needed.width() * needed.height()) };
    defer allocator.free(large.pixels);
    var y = needed.top;
    while (y < needed.bottom) : (y += 1) {
        const from = seen.row(mirrored(y, all.top, all.bottom), all.left, all.right);
        const row = large.row(y, needed.left, needed.right);
        if (needed.left >= all.left and needed.right <= all.right) {
            @memcpy(row, from[@intCast(needed.left - all.left)..@intCast(needed.right - all.left)]);
        } else for (row, 0..) |*pixel, x| pixel.* = from[@intCast(mirrored(needed.left + @as(i32, @intCast(x)), all.left, all.right) - all.left)];
    }
    const made = try filtered(allocator, list, &large, filters, matrix, box, drawer);
    defer allocator.free(made.pixels);
    const out: Sheet = .{ .box = box, .pixels = try pixels.alloc(allocator, box.width() * box.height()) };
    pixels.set(out.pixels, 0);
    y = made.box.top;
    while (y < made.box.bottom) : (y += 1) @memcpy(out.row(y, made.box.left, made.box.right), made.row(y, made.box.left, made.box.right));
    return out;
}

/// Which of `from` to `to` stands at `at`, where they go on beyond their ends as in mirrors.
fn mirrored(at: i32, from: i32, to: i32) i32 {
    const count = to - from;
    const place = @mod(at - from, 2 * count);
    return from + if (place < count) place else 2 * count - 1 - place;
}
