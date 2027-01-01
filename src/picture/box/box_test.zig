//! Boxes with a style, drawn by the plain drawer, and the pixels that nobody doubts.

const std = @import("std");
const css = @import("css");
const dl = @import("display_list");
const plain = @import("plain");
const root = @import("root.zig");

const testing = std.testing;
const Allocator = std.mem.Allocator;

/// A box as `style` says, its borders so thick, in a picture of `size`; what it is asked for says `part`.
const Shown = struct {
    pixels: []const u8,
    list: dl.Owned,

    fn deinit(self: *Shown) void {
        testing.allocator.free(self.pixels);
        self.list.deinit();
    }

    fn expect(self: *const Shown, x: u32, y: u32, color: u24) !void {
        const p = self.at(x, y);
        const found = @as(u24, p[0]) << 16 | @as(u24, p[1]) << 8 | p[2];
        if (p[3] == 255 and found == color) return;
        std.debug.print("{d}, {d}: {x:0>6} of alpha {d} for {x:0>6}\n", .{ x, y, found, p[3], color });
        return error.TestUnexpectedResult;
    }

    /// Nearly so, each part.
    fn expectNear(self: *const Shown, x: u32, y: u32, color: u24, by: u8) !void {
        const p = self.at(x, y);
        for ([3]u8{ @truncate(color >> 16), @truncate(color >> 8), @truncate(color) }, p[0..3]) |a, b| {
            if (@max(a, b) - @min(a, b) <= by) continue;
            std.debug.print("{d}, {d}: {any} for {x:0>6}\n", .{ x, y, p, color });
            return error.TestUnexpectedResult;
        }
    }

    fn at(self: *const Shown, x: u32, y: u32) [4]u8 {
        return self.pixels[(y * 100 + x) * 4 ..][0..4].*;
    }
};

const Part = enum { decorations, outline, canvas };

fn shown(text: []const u8, box: root.Box, part: Part) !Shown {
    return shownIn(testing.allocator, text, box, part);
}

fn shownIn(allocator: Allocator, text: []const u8, box: root.Box, part: Part) !Shown {
    var block = css.declarations.DeclarationBlock.init(allocator);
    defer block.deinit();
    var parts = std.mem.splitScalar(u8, text, ';');
    while (parts.next()) |one| {
        const colon = std.mem.indexOfScalar(u8, one, ':') orelse continue;
        const name = std.mem.trim(u8, one[0..colon], " ");
        if (try block.setProperty(.{ .allocator = allocator }, name, std.mem.trim(u8, one[colon + 1 ..], " "), "")) continue;
        // (The same as it had, or no value of its.)
        var has: std.ArrayList(u8) = .empty;
        defer has.deinit(allocator);
        try block.getPropertyValue(name, &has);
        if (has.items.len != 0) continue;
        std.debug.print("not taken: {s}\n", .{one});
        return error.Rejected;
    }
    const style = try css.cascade.cascade(.{ .allocator = allocator, .parent = null }, &.{.{ .block = &block, .source = .{ .origin = .author } }});
    defer style.destroy();
    var arena: std.heap.ArenaAllocator = .init(allocator);
    defer arena.deinit();
    var to: dl.Builder = .init(allocator);
    defer to.deinit();
    const asked: root.Asked = .{ .style = style, .box = box, .to = &to, .scratch = arena.allocator() };
    switch (part) {
        .decorations => try asked.decorations(true),
        .outline => try asked.outline(),
        .canvas => try asked.canvas(.of(0, 0, 100, 60)),
    }
    var list = try to.finish(.{ .x = 100, .y = 60 });
    errdefer list.deinit();
    return .{ .pixels = try plain.draw(allocator, &list.list, 100, 60, .{ .background = .white }), .list = list };
}

fn boxAt(x: f32, y: f32, width: f32, height: f32, borders: f64, paddings: f64) root.Box {
    var box: root.Box = .of(.of(x, y, width, height));
    box.borders = @splat(borders);
    box.paddings = @splat(paddings);
    return box;
}

const white = 0xFFFFFF;

test "a background colour is under the border, or where background-clip says" {
    for ([_]struct { []const u8, u24, u24 }{
        .{ "border-box", 0x0000FF, 0x0000FF },
        .{ "padding-box", white, 0x0000FF },
        .{ "content-box", white, white },
    }) |case| {
        const clip, const in_border, const in_padding = case;
        var text: [128]u8 = undefined;
        var seen = try shown(try std.fmt.bufPrint(&text, "background: blue; background-clip: {s}; border: 5px solid transparent", .{clip}), boxAt(10, 10, 60, 40, 5, 5), .decorations);
        defer seen.deinit();
        try seen.expect(9, 30, white);
        try seen.expect(12, 30, in_border);
        try seen.expect(17, 30, in_padding);
        try seen.expect(22, 30, 0x0000FF);
        try seen.expect(69, 30, in_border);
        try seen.expect(70, 30, white);
    }
}

test "borders: one colour is a ring, and two meet on the line between the corners" {
    var one = try shown("border: 10px solid #008000", boxAt(10, 10, 60, 40, 10, 0), .decorations);
    defer one.deinit();
    for ([_][2]u32{ .{ 10, 10 }, .{ 19, 19 }, .{ 69, 49 }, .{ 40, 15 }, .{ 65, 30 } }) |p| try one.expect(p[0], p[1], 0x008000);
    try one.expect(20, 20, white);
    try one.expect(59, 39, white);
    try testing.expectEqual(1, one.list.list.main.len);

    var two = try shown("border: 10px solid red; border-left-color: blue; border-right-color: blue", boxAt(10, 10, 60, 40, 10, 0), .decorations);
    defer two.deinit();
    try two.expect(16, 12, 0xFF0000);
    try two.expect(12, 16, 0x0000FF);
    try two.expect(63, 12, 0xFF0000);
    try two.expect(67, 17, 0x0000FF);
    try two.expect(12, 43, 0x0000FF);
    try two.expect(16, 47, 0xFF0000);
    // On the line itself nothing but the two is seen.
    const p = two.at(14, 14);
    try testing.expectEqual(0, p[1]);
    try testing.expectEqual(255, p[3]);
}

test "borders: a side that is not there, or not seen" {
    var box = boxAt(10, 10, 60, 40, 10, 0);
    box.borders[0] = 0;
    var none = try shown("border: 10px solid red; border-top-style: none", box, .decorations);
    defer none.deinit();
    try none.expect(40, 12, white);
    try none.expect(12, 11, 0xFF0000);
    try none.expect(67, 11, 0xFF0000);
    var clear = try shown("border: 10px solid red; border-top-color: transparent", boxAt(10, 10, 60, 40, 10, 0), .decorations);
    defer clear.deinit();
    try clear.expect(40, 12, white);
    try clear.expect(16, 12, white);
    try clear.expect(12, 16, 0xFF0000);
    // The arrow that pages make of a box without a size.
    var arrow_box: root.Box = .of(.of(20, 10, 40, 20));
    arrow_box.borders = .{ 20, 20, 0, 20 };
    var arrow = try shown("border: 20px solid transparent; border-top-color: black; border-bottom-style: none", arrow_box, .decorations);
    defer arrow.deinit();
    try arrow.expect(40, 12, 0);
    try arrow.expect(39, 26, 0);
    try arrow.expect(22, 15, white);
    try arrow.expect(57, 15, white);
}

test "borders: double, inset, groove, dashed and dotted" {
    var double = try shown("border: 9px double black", boxAt(10, 10, 60, 40, 9, 0), .decorations);
    defer double.deinit();
    for ([_]struct { u32, u24 }{ .{ 10, 0 }, .{ 12, 0 }, .{ 13, white }, .{ 15, white }, .{ 16, 0 }, .{ 18, 0 }, .{ 19, white } }) |p| try double.expect(p[0], 30, p[1]);
    var five = try shown("border: 5px double black", boxAt(10, 10, 60, 40, 5, 0), .decorations);
    defer five.deinit();
    for ([_]struct { u32, u24 }{ .{ 10, 0 }, .{ 11, 0 }, .{ 12, white }, .{ 13, 0 }, .{ 14, 0 }, .{ 15, white } }) |p| try five.expect(p[0], 30, p[1]);

    var inset = try shown("border: 10px inset #808080", boxAt(10, 10, 60, 40, 10, 0), .decorations);
    defer inset.deinit();
    try inset.expect(40, 12, 0x2C2C2C);
    try inset.expect(12, 30, 0x2C2C2C);
    try inset.expect(40, 47, 0xD4D4D4);
    try inset.expect(67, 30, 0xD4D4D4);
    var groove = try shown("border: 10px groove #808080", boxAt(10, 10, 60, 40, 10, 0), .decorations);
    defer groove.deinit();
    try groove.expect(40, 12, 0x2C2C2C);
    try groove.expect(40, 17, 0xD4D4D4);
    try groove.expect(40, 42, 0x2C2C2C);
    try groove.expect(40, 47, 0xD4D4D4);

    var dashed = try shown("border: 4px dashed black", boxAt(10, 10, 60, 40, 4, 0), .decorations);
    defer dashed.deinit();
    // A dash at each corner, both ways.
    for ([_][2]u32{ .{ 10, 10 }, .{ 17, 12 }, .{ 12, 17 }, .{ 69, 12 }, .{ 62, 12 }, .{ 67, 49 } }) |p| try dashed.expect(p[0], p[1], 0);
    try dashed.expect(19, 12, white);
    var dotted = try shown("border: 10px dotted black", boxAt(10, 10, 60, 40, 10, 0), .decorations);
    defer dotted.deinit();
    try dotted.expect(15, 15, 0);
    try dotted.expect(65, 15, 0);
    try dotted.expect(65, 45, 0);
    try dotted.expect(10, 10, white);
    try dotted.expect(15, 22, white);
}

/// The two sides of an `inset` border: its colour, then dark and light in Chrome 160, then dark and light in Safari 27.3. (Firefox 162 has another rule: `reliefOf`.)
const reliefs = [_][5]u24{
    .{ 0x000000, 0x545454, 0xA8A8A8, 0x545454, 0xA8A8A8 }, .{ 0x010101, 0x555555, 0xA9A9A9, 0x555555, 0xA9A9A9 }, .{ 0x101010, 0x646464, 0xB8B8B8, 0x646464, 0xB8B8B8 },
    .{ 0x202020, 0x747474, 0xC8C8C8, 0x747474, 0xC8C8C8 }, .{ 0x282828, 0x000000, 0x7C7C7C, 0x000000, 0x7C7C7C }, .{ 0x333333, 0x000000, 0x878787, 0x000000, 0x878787 },
    .{ 0x404040, 0x000000, 0x949494, 0x000000, 0x949494 }, .{ 0x545454, 0x000000, 0xA8A8A8, 0x000000, 0xA8A8A8 }, .{ 0x555555, 0x000000, 0xA9A9A9, 0x010101, 0xA9A9A9 },
    .{ 0x606060, 0x0B0B0B, 0xB4B4B4, 0x0C0C0C, 0xB4B4B4 }, .{ 0x777777, 0x222222, 0xCBCBCB, 0x232323, 0xCBCBCB }, .{ 0x808080, 0x2C2C2C, 0xD4D4D4, 0x2C2C2C, 0xD4D4D4 },
    .{ 0x999999, 0x454545, 0xEEEEEE, 0x454545, 0xEDEDED }, .{ 0xAAAAAA, 0x565656, 0xFFFFFF, 0x565656, 0xFEFEFE }, .{ 0xC0C0C0, 0x6C6C6C, 0xFFFFFF, 0x6C6C6C, 0xFFFFFF },
    .{ 0xCCCCCC, 0x787878, 0xFFFFFF, 0x787878, 0xFFFFFF }, .{ 0xE0E0E0, 0x8C8C8C, 0xFFFFFF, 0x8C8C8C, 0xFFFFFF }, .{ 0xE8E8E8, 0x949494, 0xFFFFFF, 0x949494, 0xFFFFFF },
    .{ 0xEEEEEE, 0x9A9A9A, 0xEEEEEE, 0x9A9A9A, 0xEEEEEE }, .{ 0xF0F0F0, 0x9C9C9C, 0xF0F0F0, 0x9C9C9C, 0xF0F0F0 }, .{ 0xFFFFFF, 0xABABAB, 0xFFFFFF, 0xABABAB, 0xFFFFFF },
    .{ 0x400000, 0x940000, 0xE90000, 0x940000, 0xE80000 }, .{ 0x004000, 0x000000, 0x009400, 0x000000, 0x009400 }, .{ 0x000040, 0x000094, 0x0000E9, 0x000094, 0x0000E8 },
    .{ 0x404000, 0x000000, 0x949400, 0x000000, 0x949400 }, .{ 0x004040, 0x000000, 0x009494, 0x000000, 0x009494 }, .{ 0x400040, 0x000000, 0x940094, 0x000000, 0x940094 },
    .{ 0x800000, 0x2C0000, 0xD40000, 0x2C0000, 0xD40000 }, .{ 0x008000, 0x002C00, 0x00D400, 0x002C00, 0x00D400 }, .{ 0x000080, 0x00002C, 0x0000D4, 0x00002C, 0x0000D4 },
    .{ 0x808000, 0x2C2C00, 0xD4D400, 0x2C2C00, 0xD4D400 }, .{ 0xC00000, 0x6C0000, 0xFF0000, 0x6C0000, 0xFF0000 }, .{ 0x00C000, 0x006C00, 0x00FF00, 0x006C00, 0x00FF00 },
    .{ 0x0000C0, 0x00006C, 0x0000FF, 0x00006C, 0x0000FF }, .{ 0xFF0000, 0xAB0000, 0xFF0000, 0xAB0000, 0xFF0000 }, .{ 0x00FF00, 0x00AB00, 0x00FF00, 0x00AB00, 0x00FF00 },
    .{ 0x0000FF, 0x0000AB, 0x0000FF, 0x0000AB, 0x0000FF }, .{ 0xFFFF00, 0xABAB00, 0xFFFF00, 0xABAB00, 0xFFFF00 }, .{ 0x3388CC, 0x1E5078, 0x3FAAFF, 0x1E5078, 0x40AAFF },
    .{ 0x1E90FF, 0x1460AB, 0x1E90FF, 0x1460AB, 0x1E90FF }, .{ 0xC0FFEE, 0x81ABA0, 0xC0FFEE, 0x81AB9F, 0xC0FFEE }, .{ 0xFF8080, 0xAB5656, 0xFF8080, 0xAB5656, 0xFF8080 },
    .{ 0x663399, 0x2E1745, 0x9E4FEE, 0x2E1745, 0x9E4FED }, .{ 0xFFA500, 0xAB6E00, 0xFFA500, 0xAB6F00, 0xFFA500 }, .{ 0x198754, 0x09331F, 0x28DC88, 0x093320, 0x29DB88 },
    .{ 0xDC3545, 0x88202A, 0xFF3D50, 0x88212B, 0xFF3D50 }, .{ 0x6C757D, 0x232629, 0xB5C4D1, 0x232629, 0xB5C4D1 }, .{ 0x212529, 0x000000, 0x65717D, 0x000000, 0x65717D },
    .{ 0x111827, 0x354C7B, 0x5980CF, 0x364C7B, 0x5B80CF }, .{ 0xF9FAFB, 0xA6A6A7, 0xF9FAFB, 0xA6A6A7, 0xF9FAFB }, .{ 0xDEE2E6, 0x8D8F92, 0xF7FBFF, 0x8D8F92, 0xF6FBFF },
    .{ 0x0000EE, 0x00009A, 0x0000FF, 0x00009A, 0x0000FF }, .{ 0xF0F8FF, 0xA1A6AB, 0xF0F8FF, 0xA1A6AB, 0xF0F8FF }, .{ 0x100820, 0x3A1D74, 0x6432C8, 0x3A1D74, 0x6432C8 },
    .{ 0x4A2C2A, 0x000000, 0x9E5E5A, 0x000000, 0x9E5E5A },
};

test "borders: the dark side and the light one of a colour are what Chrome and Safari show" {
    for (reliefs) |row| {
        const found = @import("colors.zig").reliefOf(.hex(row[0]));
        // The two round by themselves and are up to one step from one another.
        for ([_]dl.Color{ found.dark, found.light, found.dark, found.light }, row[1..]) |mine, theirs| {
            const wanted: dl.Color = .hex(theirs);
            inline for (.{ "red", "green", "blue" }) |part| try testing.expectApproxEqAbs(@field(wanted, part), @field(mine, part), 1.51 / 255.0);
        }
    }
    // What is seen through a border is seen through both of its sides (Chrome, Firefox and Safari).
    const half = @import("colors.zig").reliefOf(dl.Color.black.withAlpha(0.5));
    try testing.expectEqual(0.5, half.dark.alpha);
    try testing.expectEqual(0.5, half.light.alpha);
}

test "borders: the dark side of every colour can be told from the light one" {
    // Every colour of 16 steps a part.
    for (0..4096) |n| {
        const found = @import("colors.zig").reliefOf(.hex(@intCast((n >> 8) * 0x110000 + (n >> 4 & 15) * 0x1100 + (n & 15) * 0x11)));
        var apart: f32 = 0;
        inline for (.{ "red", "green", "blue" }) |part| {
            const by = @field(found.light, part) - @field(found.dark, part);
            try testing.expect(by >= 0);
            apart = @max(apart, by);
        }
        try testing.expect(apart >= 0.2);
    }
}

test "round corners: of the box, of its padding, and of a ring" {
    var round = try shown("background: blue; border-radius: 20px", boxAt(10, 10, 60, 40, 0, 0), .decorations);
    defer round.deinit();
    try round.expect(11, 11, white);
    try round.expect(30, 11, 0x0000FF);
    try round.expect(17, 17, 0x0000FF);
    var ring = try shown("border: 5px solid red; border-radius: 20px", boxAt(10, 10, 60, 40, 5, 0), .decorations);
    defer ring.deinit();
    try ring.expect(11, 11, white);
    try ring.expect(17, 17, 0xFF0000);
    try ring.expect(22, 22, white);
    var two = try shown("border: 5px solid red; border-radius: 20px; border-top-color: blue", boxAt(10, 10, 60, 40, 5, 0), .decorations);
    defer two.deinit();
    try two.expect(40, 12, 0x0000FF);
    try two.expect(20, 14, 0x0000FF);
    try two.expect(13, 21, 0xFF0000);
}

test "a shadow is outside of the box, one inside is in it" {
    var outer = try shown("box-shadow: 5px 5px 0 2px red", boxAt(10, 10, 40, 30, 0, 0), .decorations);
    defer outer.deinit();
    try outer.expect(56, 46, 0xFF0000);
    try outer.expect(57, 46, white);
    try outer.expect(49, 39, white);
    try outer.expect(52, 20, 0xFF0000);
    try outer.expect(14, 9, white);
    var inner = try shown("box-shadow: inset 5px 0 blue, inset 0 0 0 10px red; border: 2px solid black", boxAt(10, 10, 40, 30, 2, 0), .decorations);
    defer inner.deinit();
    try inner.expect(11, 20, 0);
    // The first one is on top.
    try inner.expect(14, 25, 0x0000FF);
    try inner.expect(19, 25, 0xFF0000);
    try inner.expect(30, 25, white);
    // In a box with round corners, no wider than the box: a spread of no length is none of the other sign.
    var round = try shown("box-shadow: inset 5px 0 blue; border-radius: 8px", boxAt(10, 10, 40, 30, 0, 0), .decorations);
    defer round.deinit();
    try round.expect(12, 25, 0x0000FF);
    try round.expect(10, 10, white);
    try round.expect(30, 25, white);
}

test "an outline is outside of its box, and its offset" {
    var seen = try shown("outline: 3px solid red; outline-offset: 2px", boxAt(20, 20, 40, 20, 0, 0), .outline);
    defer seen.deinit();
    try seen.expect(20, 20, white);
    try seen.expect(18, 30, white);
    try seen.expect(17, 30, 0xFF0000);
    try seen.expect(15, 15, 0xFF0000);
    try seen.expect(14, 30, white);
}

test "gradients: along the sides, into a corner, and in the middle" {
    var across = try shown("background: linear-gradient(to right, red, blue)", boxAt(0, 0, 100, 60, 0, 0), .decorations);
    defer across.deinit();
    try across.expectNear(0, 30, 0xFE0001, 2);
    try across.expectNear(49, 30, 0x81007E, 2);
    try across.expectNear(99, 30, 0x0100FE, 2);
    var hard = try shown("background: linear-gradient(90deg, red 30%, lime 30% 60px, blue 0)", boxAt(0, 0, 100, 60, 0, 0), .decorations);
    defer hard.deinit();
    for ([_]struct { u32, u24 }{ .{ 29, 0xFF0000 }, .{ 30, 0x00FF00 }, .{ 59, 0x00FF00 }, .{ 60, 0x0000FF } }) |p| try hard.expect(p[0], 30, p[1]);
    // The middle is the diagonal between the two other corners.
    var corner = try shown("background: linear-gradient(to bottom right, red 50%, blue 50%)", boxAt(0, 0, 100, 60, 0, 0), .decorations);
    defer corner.deinit();
    try corner.expect(5, 50, 0xFF0000);
    try corner.expect(12, 58, 0x0000FF);
    try corner.expect(96, 6, 0x0000FF);
    var stripes = try shown("background: repeating-linear-gradient(90deg, red 0 10px, blue 10px 20px)", boxAt(0, 0, 100, 60, 0, 0), .decorations);
    defer stripes.deinit();
    for ([_]struct { u32, u24 }{ .{ 5, 0xFF0000 }, .{ 15, 0x0000FF }, .{ 25, 0xFF0000 }, .{ 95, 0x0000FF } }) |p| try stripes.expect(p[0], 30, p[1]);
    var ring = try shown("background: radial-gradient(circle 20px at 50px 30px, red 50%, blue 50% 99%, white 0)", boxAt(0, 0, 100, 60, 0, 0), .decorations);
    defer ring.deinit();
    for ([_]struct { u32, u24 }{ .{ 50, 0xFF0000 }, .{ 58, 0xFF0000 }, .{ 61, 0x0000FF }, .{ 68, 0x0000FF }, .{ 71, white } }) |p| try ring.expect(p[0], 30, p[1]);
    var ellipse = try shown("background: radial-gradient(closest-side, red 90%, blue 0)", boxAt(0, 0, 100, 60, 0, 0), .decorations);
    defer ellipse.deinit();
    try ellipse.expect(8, 30, 0xFF0000);
    try ellipse.expect(3, 30, 0x0000FF);
    try ellipse.expect(50, 5, 0xFF0000);
    try ellipse.expect(50, 1, 0x0000FF);
    var pie = try shown("background: conic-gradient(red 25%, lime 0 50%, blue 0 75%, black 0)", boxAt(0, 0, 100, 60, 0, 0), .decorations);
    defer pie.deinit();
    for ([_]struct { u32, u32, u24 }{ .{ 70, 10, 0xFF0000 }, .{ 70, 50, 0x00FF00 }, .{ 30, 50, 0x0000FF }, .{ 30, 10, 0 } }) |p| try pie.expect(p[0], p[1], p[2]);
    var checks = try shown("background: repeating-conic-gradient(red 0 25%, blue 0 50%) 0 0 / 20px 20px", boxAt(0, 0, 100, 60, 0, 0), .decorations);
    defer checks.deinit();
    for ([_]struct { u32, u32, u24 }{ .{ 15, 5, 0xFF0000 }, .{ 5, 5, 0x0000FF }, .{ 5, 15, 0xFF0000 }, .{ 55, 5, 0xFF0000 }, .{ 45, 45, 0x0000FF } }) |p| try checks.expect(p[0], p[1], p[2]);
}

test "gradients: an angle that is larger than any number" {
    // (Which way it goes nobody can say. It has the colours of the gradient, and one that turns has all of them.)
    for ([_][]const u8{ "linear-gradient(1e308turn, red, red)", "linear-gradient(-1e308turn, red, red)", "-webkit-linear-gradient(1e308turn, red, red)", "conic-gradient(from 1e308turn, red, red)", "conic-gradient(red 0 1e308turn, blue 0)", "linear-gradient(calc(infinity * 1turn), red, red)" }) |image| {
        var line: [128]u8 = undefined;
        var one = try shown(try std.fmt.bufPrint(&line, "background: {s}", .{image}), boxAt(0, 0, 100, 60, 0, 0), .decorations);
        defer one.deinit();
        try one.expect(50, 10, 0xFF0000);
    }
}

test "gradients with a prefix: from a side, from a corner to the other one, and an angle against the clock (Compatibility 3.1; Chrome 160 and Firefox 162)" {
    var down = try shown("background: -webkit-linear-gradient(top, red 50%, blue 50%)", boxAt(0, 0, 100, 60, 0, 0), .decorations);
    defer down.deinit();
    try down.expect(50, 29, 0xFF0000);
    try down.expect(50, 30, 0x0000FF);
    var corner = try shown("background: -webkit-linear-gradient(top left, red 50%, blue 50%)", boxAt(0, 0, 100, 60, 0, 0), .decorations);
    defer corner.deinit();
    for ([_]struct { u32, u32, u24 }{ .{ 65, 0, 0xFF0000 }, .{ 70, 0, 0x0000FF }, .{ 30, 59, 0xFF0000 }, .{ 35, 59, 0x0000FF } }) |p| try corner.expect(p[0], p[1], p[2]);
    // (Up and to the right.)
    var angle = try shown("background: -webkit-linear-gradient(30deg, red 50%, blue 50%)", boxAt(0, 0, 100, 60, 0, 0), .decorations);
    defer angle.deinit();
    for ([_]struct { u32, u32, u24 }{ .{ 30, 0, 0xFF0000 }, .{ 36, 0, 0x0000FF }, .{ 63, 59, 0xFF0000 }, .{ 70, 59, 0x0000FF } }) |p| try angle.expect(p[0], p[1], p[2]);
    var ring = try shown("background: -webkit-radial-gradient(30px 30px, circle cover, red 20px, blue 20px)", boxAt(0, 0, 100, 60, 0, 0), .decorations);
    defer ring.deinit();
    for ([_]struct { u32, u24 }{ .{ 8, 0x0000FF }, .{ 12, 0xFF0000 }, .{ 48, 0xFF0000 }, .{ 52, 0x0000FF } }) |p| try ring.expect(p[0], 30, p[1]);
}

test "a gradient's places: a hint, and colours in another space" {
    var hint = try shown("background: linear-gradient(90deg, black, 25%, white)", boxAt(0, 0, 100, 60, 0, 0), .decorations);
    defer hint.deinit();
    try hint.expectNear(25, 30, 0x808080, 3);
    var linear = try shown("background: linear-gradient(90deg in srgb-linear, black, white)", boxAt(0, 0, 100, 60, 0, 0), .decorations);
    defer linear.deinit();
    try linear.expectNear(49, 30, 0xBBBBBB, 2);
}

test "where a background's image is, how large and how often" {
    const image = "background-image: linear-gradient(red, red); ";
    var once = try shown(image ++ "background-size: 10px 20px; background-repeat: no-repeat; background-position: right 5px bottom 10px", boxAt(0, 0, 100, 60, 0, 0), .decorations);
    defer once.deinit();
    try once.expect(85, 30, 0xFF0000);
    try once.expect(94, 49, 0xFF0000);
    try once.expect(95, 49, white);
    try once.expect(94, 50, white);
    try once.expect(84, 30, white);
    var spaced = try shown(image ++ "background-size: 30px 60px; background-repeat: space no-repeat", boxAt(0, 0, 100, 60, 0, 0), .decorations);
    defer spaced.deinit();
    for ([_]struct { u32, u24 }{ .{ 29, 0xFF0000 }, .{ 32, white }, .{ 35, 0xFF0000 }, .{ 64, 0xFF0000 }, .{ 67, white }, .{ 70, 0xFF0000 } }) |p| try spaced.expect(p[0], 30, p[1]);
    // In the padding box, and seen under the border.
    var origin = try shown(image ++ "background-size: 10px 10px; background-repeat: no-repeat; border: 5px solid transparent", boxAt(0, 0, 100, 60, 5, 5), .decorations);
    defer origin.deinit();
    try origin.expect(4, 7, white);
    try origin.expect(5, 7, 0xFF0000);
    try origin.expect(14, 14, 0xFF0000);
    try origin.expect(15, 14, white);
    // Two of them, the first on top.
    var two = try shown("background: linear-gradient(red, red) 0 0 / 50px 60px no-repeat, linear-gradient(blue, blue)", boxAt(0, 0, 100, 60, 0, 0), .decorations);
    defer two.deinit();
    try two.expect(49, 30, 0xFF0000);
    try two.expect(50, 30, 0x0000FF);
}

test "an image that is as large as its box is there once, wherever in a pixel the box ends" {
    for ([_]root.Box{ boxAt(10, 10, 40, 20.3, 0, 0), boxAt(10.4, 10.3, 40, 20, 0, 0), boxAt(10, 10.6, 40.3, 20.2, 0, 0) }) |box| {
        for ([_][]const u8{ "", " no-repeat", " 0 0 / 100% 100%", " 0 0 / cover" }) |how| {
            var buffer: [100]u8 = undefined;
            var seen = try shown(try std.fmt.bufPrint(&buffer, "background: linear-gradient(red, blue 50%){s}", .{how}), box, .decorations);
            defer seen.deinit();
            try testing.expectEqual(0, seen.list.list.tables.patterns.len);
            // (One that is all of the box, and no smaller one in a clip.)
            try testing.expectEqual(1, seen.list.list.tables.fill_rect.len);
            try testing.expectEqual(0, seen.list.list.tables.clip_rect.len);
            try testing.expectEqual(box.border, seen.list.list.tables.fill_rect[0].rect);
        }
    }
    // One that is smaller begins again where it ends.
    var tiles = try shown("background: linear-gradient(red, blue 50%) 0 0 / 100% 10px", boxAt(10, 10, 40, 20.3, 0, 0), .decorations);
    defer tiles.deinit();
    try testing.expectEqual(1, tiles.list.list.tables.patterns.len);
}

test "an image in the middle of two boxes that have one middle is in one place, whatever parts of a pixel they begin at" {
    const css_text = "background: linear-gradient(red, red) center / 18.5px 20px no-repeat";
    var one = try shown(css_text, boxAt(23.75, 10, 47.5, 40, 0, 0), .decorations);
    defer one.deinit();
    var other = try shown(css_text, boxAt(7.5, 10, 80, 40, 0, 0), .decorations);
    defer other.deinit();
    try one.expect(45, 30, 0xFF0000);
    for (0..60) |y| for (30..65) |x| try testing.expectEqual(one.at(@intCast(x), @intCast(y)), other.at(@intCast(x), @intCast(y)));
}

test "the page's background is on all of the canvas, and placed by the root" {
    var seen = try shown("background: blue linear-gradient(red, red) 0 0 / 10px 10px no-repeat", boxAt(20, 20, 40, 20, 0, 0), .canvas);
    defer seen.deinit();
    try seen.expect(0, 0, 0x0000FF);
    try seen.expect(99, 59, 0x0000FF);
    try seen.expect(20, 20, 0xFF0000);
    try seen.expect(29, 29, 0xFF0000);
    try seen.expect(30, 29, 0x0000FF);
}

test "an image for a border: its corners, its edges, and its middle where it says fill" {
    // Three stripes across, each a third.
    const text = "border: 10px solid black; border-image: linear-gradient(90deg, red 33.33%, lime 0 66.67%, blue 0) 20";
    var seen = try shown(text, boxAt(0, 0, 60, 60, 10, 0), .decorations);
    defer seen.deinit();
    try seen.expect(5, 5, 0xFF0000);
    try seen.expect(30, 5, 0x00FF00);
    try seen.expect(55, 30, 0x0000FF);
    try seen.expect(30, 30, white);
    var filled = try shown(text ++ " fill", boxAt(0, 0, 60, 60, 10, 0), .decorations);
    defer filled.deinit();
    try filled.expect(30, 30, 0x00FF00);
}

test "a mask leaves of a group what is on it" {
    const allocator = testing.allocator;
    var block = css.declarations.DeclarationBlock.init(allocator);
    defer block.deinit();
    try testing.expect(try block.setProperty(.{ .allocator = allocator }, "mask", "linear-gradient(90deg, black 50%, transparent 0)", ""));
    const style = try css.cascade.cascade(.{ .allocator = allocator, .parent = null }, &.{.{ .block = &block, .source = .{ .origin = .author } }});
    defer style.destroy();
    var arena: std.heap.ArenaAllocator = .init(allocator);
    defer arena.deinit();
    var to: dl.Builder = .init(allocator);
    defer to.deinit();
    const asked: root.Asked = .{ .style = style, .box = .of(.of(0, 0, 100, 60)), .to = &to, .scratch = arena.allocator() };
    const opened = try asked.group();
    try testing.expectEqual(1, opened);
    try to.add(.fill_rect, .{ .rect = .of(0, 0, 100, 60), .paint = .of(.hex(0xFF0000)) });
    try asked.endGroup();
    try to.pop();
    var list = try to.finish(.{ .x = 100, .y = 60 });
    defer list.deinit();
    const seen: Shown = .{ .pixels = try plain.draw(allocator, &list.list, 100, 60, .{ .background = .white }), .list = undefined };
    defer allocator.free(seen.pixels);
    try seen.expect(49, 30, 0xFF0000);
    try seen.expect(50, 30, white);
}

test "a piece of a box on several lines has the borders that are its own" {
    var box: root.Box = .of(.of(10, 10, 40, 20));
    box.borders = @splat(5);
    // The second of two pieces of 40 px.
    box.whole = .of(-30, 10, 80, 20);
    box.is_cut[3] = true;
    var seen = try shown("border: 5px solid red; background: linear-gradient(90deg, blue 50%, lime 0)", box, .decorations);
    defer seen.deinit();
    try seen.expect(9, 20, white);
    try seen.expect(12, 20, 0x00FF00);
    try seen.expect(12, 12, 0xFF0000);
    try seen.expect(47, 20, 0xFF0000);
}

test "the look of controls that the page leaves to the browser" {
    const allocator = testing.allocator;
    const style = try css.computed_style.ComputedStyle.initial(allocator);
    defer style.destroy();
    var arena: std.heap.ArenaAllocator = .init(allocator);
    defer arena.deinit();
    var to: dl.Builder = .init(allocator);
    defer to.deinit();
    const at = struct {
        fn at(s: *const css.computed_style.ComputedStyle, t: *dl.Builder, scratch: Allocator, x: f32, y: f32, w: f32, h: f32) root.Asked {
            return .{ .style = s, .box = .of(.of(x, y, w, h)), .to = t, .scratch = scratch, .is_native = true };
        }
    }.at;
    const scratch = arena.allocator();
    try root.controls.checkbox(&at(style, &to, scratch, 0, 0, 13, 13), .{});
    try root.controls.checkbox(&at(style, &to, scratch, 20, 0, 13, 13), .{ .is_checked = true });
    try root.controls.radio(&at(style, &to, scratch, 40, 0, 13, 13), .{ .is_checked = true });
    try root.controls.slider(&at(style, &to, scratch, 0, 20, 100, 16), 0.5, &.{0.25}, .{});
    try root.controls.progress(&at(style, &to, scratch, 0, 40, 100, 16), 0.25);
    try root.controls.bullet(&at(style, &to, scratch, 90, 0, 0, 18), .disc, false, false);
    var list = try to.finish(.{ .x = 100, .y = 60 });
    defer list.deinit();
    const seen: Shown = .{ .pixels = try plain.draw(allocator, &list.list, 100, 60, .{ .background = .white }), .list = undefined };
    defer allocator.free(seen.pixels);
    try seen.expect(6, 6, white);
    try seen.expect(6, 0, 0x767676);
    try seen.expect(22, 11, 0x0075FF);
    try seen.expect(29, 33, 0x767676);
    try seen.expect(31, 33, white);
    try seen.expectNear(25, 8, white, 90);
    try seen.expect(46, 6, 0x0075FF);
    try seen.expect(42, 6, white);
    try seen.expect(20, 28, 0x0075FF);
    try seen.expect(50, 28, 0x0075FF);
    try seen.expect(80, 28, 0xEFEFEF);
    try seen.expect(12, 48, 0x0075FF);
    try seen.expect(60, 48, 0xEFEFEF);
    // 16 px: 14 above the baseline, 9 of that are two thirds, so 5 wide and 7 below their top.
    try seen.expect(76, 9, 0);
    try seen.expect(80, 9, white);
}

test "the sign for a picture that is not there, and the frame of its box" {
    const allocator = testing.allocator;
    const style = try css.computed_style.ComputedStyle.initial(allocator);
    defer style.destroy();
    var arena: std.heap.ArenaAllocator = .init(allocator);
    defer arena.deinit();
    var to: dl.Builder = .init(allocator);
    defer to.deinit();
    // Beside a text; in a box that says no size, in one with room for a frame, in one with none for the sign, and in one that is nothing but a line.
    try root.missing.sign(&.{ .style = style, .box = .of(.of(0, 0, 16, 16)), .to = &to, .scratch = arena.allocator() }, false);
    for ([_]dl.Rect{ .of(20, 0, 16, 16), .of(40, 0, 30, 30), .of(75, 0, 10, 30), .of(88, 0, 10, 2) }) |at| try root.missing.box(&.{ .style = style, .box = .of(at), .to = &to, .scratch = arena.allocator() }, false);
    var list = try to.finish(.{ .x = 100, .y = 30 });
    defer list.deinit();
    const seen: Shown = .{ .pixels = try plain.draw(allocator, &list.list, 100, 30, .{ .background = .hex(0x000080) }), .list = undefined };
    defer allocator.free(seen.pixels);
    for ([_]u32{ 0, 20, 44 }, [_]u32{ 0, 0, 4 }) |x, y| {
        try seen.expect(x + 1, y + 6, 0x8A8F98);
        try seen.expect(x + 3, y + 5, white);
        try seen.expect(x + 5, y + 11, 0x6B9E78);
    }
    try seen.expect(40, 15, 0xC4C7CC);
    try seen.expect(69, 15, 0xC4C7CC);
    try seen.expect(75, 15, 0xC4C7CC);
    try seen.expect(80, 15, 0x000080);
    try seen.expect(92, 1, 0x000080);
}

test "whatever memory there is not, nothing is lost" {
    const text = "background: linear-gradient(red, blue) 0 0 / 7px 7px, conic-gradient(red, blue); border: 5px solid red; border-top: 5px dashed blue; border-radius: 9px; box-shadow: 1px 1px red";
    try testing.checkAllAllocationFailures(testing.allocator, struct {
        fn run(allocator: Allocator) !void {
            var seen = try shownIn(allocator, text, boxAt(0, 0, 30, 20, 5, 0), .decorations);
            allocator.free(seen.pixels);
            seen.list.deinit();
        }
    }.run, .{});
}
