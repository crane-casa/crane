//! The page of the design's trial (docs/research/screenshots-and-pdf.md): 1280 by 720 with 400 boxes, 4,000 letters and six pictures. `raster_page <what> <times>`.
const std = @import("std");
const dl = @import("display_list");
const glyphs = @import("glyphs");
const raster = @import("root.zig");

pub fn main(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    const what = args[1];
    const times = try std.fmt.parseInt(usize, args[2], 10);
    const allocator = std.heap.smp_allocator;
    const file = try glyphs.builtin.data(allocator, .sans);
    var font = try glyphs.Font.open(allocator, file, 0, &.{});
    var b: dl.Builder = .init(allocator);
    const all = std.mem.eql(u8, what, "page");
    const size = 1280 * 720;
    _ = size;
    if (all or std.mem.eql(u8, what, "boxes")) for (0..400) |i| {
        const x = (i * 97) % 1000;
        const y = (i * 53) % 680;
        const c: u24 = @truncate(0xF0F0F0 -% (i % 7) * 0x010203);
        try b.add(.fill_rect, .{ .rect = .of(@floatFromInt(x), @floatFromInt(y), @floatFromInt(40 + (i * 31) % 240), @floatFromInt(10 + (i * 17) % 60)), .paint = .of(.hex(c)) });
    };
    if (all or std.mem.eql(u8, what, "text")) {
        const own = try b.font(.{ .data = file, .key = 7 }, &.{});
        const text = "The quick brown fox jumps over the lazy dog, and 1234567890 more of them read on (as they do) in every page. ";
        var x: f32 = 20;
        var y: f32 = 30;
        var line: [400]dl.Builder.Glyph = undefined;
        var n: usize = 0;
        for (0..4000) |i| {
            const id = font.glyphOf(text[i % text.len]);
            line[n] = .{ .id = id, .x = x, .y = y };
            n += 1;
            x += font.advanceOf(id) * 16;
            if (x > 1220 or i == 3999) {
                try b.add(.glyphs, .{ .font = own, .size = 16, .glyphs = try b.glyphsOf(line[0..n]), .paint = .of(.hex(0x202020)) });
                n = 0;
                x = 20;
                y += 20;
            }
        }
    }
    if (all or std.mem.eql(u8, what, "pictures")) {
        const pixels = try allocator.alloc(u8, 200 * 150 * 4);
        for (std.mem.bytesAsSlice(u32, pixels), 0..) |*p, i| p.* = @as(u32, @truncate(i *% 2654435761)) | 0xFF000000;
        const image = try b.picture(.{ .width = 200, .height = 150, .pixels = pixels, .is_opaque = true });
        for (0..6) |i| try b.add(.image, .{ .image = image, .source = .of(0, 0, 200, 150), .target = .of(@floatFromInt(200 * i + 20), 560, 160, 120) });
    }
    if (std.mem.eql(u8, what, "corners")) for (0..400) |i| {
        const x = (i * 97) % 1000;
        const y = (i * 53) % 680;
        const c: u24 = @truncate(0xF0F0F0 -% (i % 7) * 0x010203);
        try b.add(.fill_round_rect, .{ .shape = .{ .rect = .of(@floatFromInt(x), @floatFromInt(y), @floatFromInt(40 + (i * 31) % 240), @floatFromInt(10 + (i * 17) % 60)), .radii = @splat(.{ .x = 5, .y = 5 }) }, .paint = .of(.hex(c)) });
    };
    if (std.mem.eql(u8, what, "shadows")) for (0..40) |i| {
        const x = (i * 97) % 1000;
        const y = (i * 53) % 680;
        const r: dl.RoundRect = .{ .rect = .of(@floatFromInt(x), @floatFromInt(y), 240, 160), .radii = @splat(.{ .x = 8, .y = 8 }) };
        try b.add(.shadow, .{ .shape = r, .box = r, .sigma = 10, .color = .withAlpha(.black, 0.2) });
    };
    if (std.mem.eql(u8, what, "gradients")) for (0..40) |i| {
        const x = (i * 97) % 1000;
        const y = (i * 53) % 680;
        try b.add(.fill_rect, .{ .rect = .of(@floatFromInt(x), @floatFromInt(y), 240, 160), .paint = try b.gradient(.{ .kind = if (i % 2 == 0) .linear else .radial, .from = .{ .x = @floatFromInt(x), .y = @floatFromInt(y) }, .to = .{ .x = @floatFromInt(x + 240), .y = @floatFromInt(y + 160) }, .to_radius = 100 }, &.{ .{ .offset = 0, .color = .hex(0xFF0000) }, .{ .offset = 1, .color = .hex(0x0000FF) } }, 1) });
    };
    if (std.mem.eql(u8, what, "strokes")) for (0..400) |i| {
        try b.beginPath();
        const x: f32 = @floatFromInt((i * 97) % 1000);
        const y: f32 = @floatFromInt((i * 53) % 680);
        try b.moveTo(x, y);
        try b.cubicTo(.{ .x = x + 20, .y = y }, .{ .x = x + 24, .y = y + 4 }, .{ .x = x + 24, .y = y + 24 });
        try b.cubicTo(.{ .x = x + 20, .y = y + 40 }, .{ .x = x + 4, .y = y + 34 }, .{ .x = x, .y = y + 24 });
        try b.close();
        try b.add(.stroke_path, .{ .path = try b.endPath(), .width = 2, .paint = .of(.black) });
    };
    if (std.mem.eql(u8, what, "blur")) {
        try b.add(.layer, .{ .bounds = .of(0, 0, 1280, 720), .filters = try b.filtersOf(&.{.{ .kind = .blur, .numbers = @as([2]f32, .{ 10, 10 }) ++ @as([18]f32, @splat(0)) }}) });
        try b.add(.fill_rect, .{ .rect = .of(100, 100, 1000, 500), .paint = .of(.hex(0x336699)) });
        try b.pop();
    }
    var list = try b.finish(.{ .x = 1280, .y = 720 });
    for (0..times) |_| {
        const picture = try raster.draw(allocator, &list.list, .{ .width = 1280, .height = 720 });
        if (args.len > 3) {
            var out: std.ArrayList(u8) = .empty;
            try out.print(allocator, "P6\n1280 720\n255\n", .{});
            for (0..1280 * 720) |i| try out.appendSlice(allocator, picture[4 * i ..][0..3]);
            try std.Io.Dir.cwd().writeFile(init.io, .{ .sub_path = args[3], .data = out.items });
        }
        std.mem.doNotOptimizeAway(picture.ptr);
        allocator.free(picture);
    }
}
