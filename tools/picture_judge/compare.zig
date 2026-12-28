//! How far one picture is from another: as a number, and as a picture of where.
//!
//! No two browsers give a letter's edge the same grey, and none puts it on the same quarter of a pixel, so to count the pixels that are not the same says little: Chrome
//! and Firefox differ in most letters of a page that nobody could tell apart. What counts here is a pixel that is OFF: its colour is none that the other picture has
//! right there. "There" is the pixel and the eight around it, and a colour is one of theirs where each of its parts lies between the least and the most that they have,
//! or outside of that by `tolerance` at most. So the grey of an edge is between the letter and the page, a line that is a pixel away is still there, and a letter that
//! is missing, a box of another colour or one that is two pixels too wide is not. It is asked both ways: what one has too much is off, and what it has not got.
//!
//! The number is the share of what is on the page: of the pixels that have another colour than the page's own (the one that most of them have) in one picture or the other.
//! A small box that is missing on a white page is all that there was, and not two in a hundred.

const std = @import("std");
const Picture = @import("picture.zig").Picture;
const Allocator = std.mem.Allocator;

/// Of 255, in each of red, green and blue. (Between two browsers' gradients there is less, and between a colour and the one that it was mistaken for, more.)
pub const tolerance = 16;

pub const Distance = struct {
    /// All pixels, those that have another colour at all, those that are off, and those that something is on.
    pixels: u64 = 0,
    another: u64 = 0,
    off: u64 = 0,
    seen: u64 = 0,
    /// Around all that is off.
    where: ?Box = null,

    pub const Box = struct { left: u32, top: u32, right: u32, bottom: u32 };

    /// The share of what is on the page that is off, in a hundred. (What is off is seen in one of the two, but for a page's own colour that is another one.)
    pub fn share(self: *const Distance) f64 {
        if (self.off == 0) return 0;
        return 100 * @min(1, @as(f64, @floatFromInt(self.off)) / @as(f64, @floatFromInt(@max(self.seen, 1))));
    }
};

const Rgb = [3]u8;

fn at(picture: *const Picture, x: usize, y: usize) Rgb {
    return picture.pixels[(y * picture.width + x) * 4 ..][0..3].*;
}

/// How far `a` is from `b`. Where one is larger, what the other has not got is off. With `marks`, a byte for each pixel of the larger size: 0 for one that is right, 1 for
/// one that has another colour and is near enough, 2 for one that is off.
pub fn distance(a: *const Picture, b: *const Picture, marks: ?[]u8) Distance {
    const width = @max(a.width, b.width);
    const height = @max(a.height, b.height);
    const page = .{ commonest(a), commonest(b) };
    var out: Distance = .{ .pixels = @as(u64, width) * height };
    for (0..height) |y| for (0..width) |x| {
        const in = .{ x < a.width and y < a.height, x < b.width and y < b.height };
        var mark: u8 = 2;
        if (in[0] and in[1]) {
            const ca = at(a, x, y);
            const cb = at(b, x, y);
            if (!std.mem.eql(u8, &ca, &page[0]) or !std.mem.eql(u8, &cb, &page[1])) out.seen += 1;
            if (std.mem.eql(u8, &ca, &cb)) {
                mark = 0;
            } else {
                out.another += 1;
                if (isThere(ca, b, x, y) and isThere(cb, a, x, y)) mark = 1;
            }
        } else {
            out.seen += 1;
            out.another += 1;
        }
        if (marks) |to| to[y * width + x] = mark;
        if (mark != 2) continue;
        out.off += 1;
        const px: u32 = @intCast(x);
        const py: u32 = @intCast(y);
        if (out.where) |*box| {
            box.left = @min(box.left, px);
            box.right = @max(box.right, px + 1);
            box.bottom = @max(box.bottom, py + 1);
        } else out.where = .{ .left = px, .top = py, .right = px + 1, .bottom = py + 1 };
    };
    return out;
}

/// Whether `color` is one that `picture` has at `x`, `y` or right beside it.
fn isThere(color: Rgb, picture: *const Picture, x: usize, y: usize) bool {
    var least: Rgb = @splat(255);
    var most: Rgb = @splat(0);
    for (y -| 1..@min(y + 2, picture.height)) |ny| for (x -| 1..@min(x + 2, picture.width)) |nx| {
        for (at(picture, nx, ny), &least, &most) |part, *l, *m| {
            l.* = @min(l.*, part);
            m.* = @max(m.*, part);
        }
    };
    for (color, least, most) |part, l, m| if (part + @as(u16, tolerance) < l or part > m + @as(u16, tolerance)) return false;
    return true;
}

/// The colour that more pixels have than half of them, or else the one that a long row of the same comes to: a page's own.
fn commonest(picture: *const Picture) Rgb {
    // Boyer and Moore's vote: right where one colour has most pixels, and any other time as good as any.
    var held: Rgb = @splat(255);
    var votes: usize = 0;
    var i: usize = 0;
    while (i < picture.pixels.len) : (i += 4) {
        const color = picture.pixels[i..][0..3].*;
        if (std.mem.eql(u8, &color, &held)) {
            votes += 1;
        } else if (votes == 0) {
            held = color;
            votes = 1;
        } else votes -= 1;
    }
    return held;
}

/// Three pictures beside one another: `ours`, `theirs`, and theirs again in light grey with what is off in red and what is merely another colour in blue.
pub fn beside(allocator: Allocator, ours: *const Picture, theirs: *const Picture) Allocator.Error!Picture {
    const width = @max(ours.width, theirs.width);
    const height = @max(ours.height, theirs.height);
    const marks = try allocator.alloc(u8, @as(usize, width) * height);
    defer allocator.free(marks);
    _ = distance(ours, theirs, marks);
    const gap = 8;
    var out: Picture = try .init(allocator, 3 * width + 2 * gap, height);
    // (What a picture has not got is grey.)
    for (0..out.pixels.len / 4) |i| out.pixels[4 * i ..][0..4].* = .{ 128, 128, 128, 255 };
    for (0..height) |y| for (0..width) |x| {
        inline for (.{ ours, theirs }, 0..) |picture, k| if (x < picture.width and y < picture.height) {
            const c = at(picture, x, y);
            out.set(x + k * (width + gap), y, c);
        };
        const c = if (x < theirs.width and y < theirs.height) at(theirs, x, y) else Rgb{ 255, 255, 255 };
        const light: u8 = @intCast(@min(255, 192 + (@as(u32, c[0]) + c[1] + c[2]) / 12));
        out.set(x + 2 * (width + gap), y, switch (marks[y * width + x]) {
            2 => .{ 255, 0, 0 },
            1 => .{ light - 64, light - 64, 255 },
            else => .{ light, light, light },
        });
    };
    return out;
}

const testing = std.testing;

const Made = struct {
    picture: Picture,

    fn init() !Made {
        return .{ .picture = try .init(testing.allocator, 40, 30) };
    }
    fn box(self: *Made, x0: usize, y0: usize, x1: usize, y1: usize, color: Rgb) void {
        for (y0..y1) |y| for (x0..x1) |x| self.picture.set(x, y, color);
    }
};

test "what is off, and what is not" {
    var a: Made = try .init();
    defer a.picture.deinit(testing.allocator);
    a.box(10, 10, 20, 20, .{ 0, 0, 0 });
    const Case = struct { []const u8, [4]usize, Rgb, u64 };
    for ([_]Case{
        .{ "the same", .{ 10, 10, 20, 20 }, .{ 0, 0, 0 }, 0 },
        .{ "a colour that is nearly the same", .{ 10, 10, 20, 20 }, .{ 10, 10, 10 }, 0 },
        // Its middle has nothing of the kind around it; its edges have the page beside them, and black.
        .{ "another colour", .{ 10, 10, 20, 20 }, .{ 200, 0, 0 }, 100 },
        .{ "a pixel to the right", .{ 11, 10, 21, 20 }, .{ 0, 0, 0 }, 0 },
        // Two columns on each side, but for the corners of the inner ones, which have the page beside them.
        .{ "two pixels to the right", .{ 12, 10, 22, 20 }, .{ 0, 0, 0 }, 36 },
        .{ "nothing there", .{ 0, 0, 0, 0 }, .{ 0, 0, 0 }, 100 },
    }) |case| {
        var b: Made = try .init();
        defer b.picture.deinit(testing.allocator);
        b.box(case[1][0], case[1][1], case[1][2], case[1][3], case[2]);
        const found = distance(&a.picture, &b.picture, null);
        errdefer std.debug.print("{s}: {any}\n", .{ case[0], found });
        try testing.expectEqual(case[3], found.off);
        try testing.expectEqual(found.off, distance(&b.picture, &a.picture, null).off);
    }
}

test "a page of another size is off where the two differ, and a small box that is missing is all there was" {
    var a: Made = try .init();
    defer a.picture.deinit(testing.allocator);
    var b: Picture = try .init(testing.allocator, 40, 40);
    defer b.deinit(testing.allocator);
    const found = distance(&a.picture, &b, null);
    try testing.expectEqual(@as(u64, 400), found.off);
    try testing.expectEqual(Distance.Box{ .left = 0, .top = 30, .right = 40, .bottom = 40 }, found.where.?);
    a.box(4, 4, 8, 8, .{ 0, 0, 0 });
    var c: Made = try .init();
    defer c.picture.deinit(testing.allocator);
    const gone = distance(&a.picture, &c.picture, null);
    try testing.expectEqual(@as(u64, 16), gone.seen);
    try testing.expectEqual(@as(f64, 100), gone.share());
}

test "the picture of it has the two and what is off between them" {
    var a: Made = try .init();
    defer a.picture.deinit(testing.allocator);
    a.box(10, 10, 20, 20, .{ 0, 0, 0 });
    var b: Made = try .init();
    defer b.picture.deinit(testing.allocator);
    var all = try beside(testing.allocator, &a.picture, &b.picture);
    defer all.deinit(testing.allocator);
    try testing.expectEqual(@as(u32, 3 * 40 + 16), all.width);
    try testing.expectEqual(Rgb{ 0, 0, 0 }, at(&all, 15, 15));
    try testing.expectEqual(Rgb{ 255, 255, 255 }, at(&all, 48 + 15, 15));
    try testing.expectEqual(Rgb{ 255, 0, 0 }, at(&all, 96 + 15, 15));
    try testing.expectEqual(Rgb{ 255, 255, 255 }, at(&all, 96 + 5, 5));
}
