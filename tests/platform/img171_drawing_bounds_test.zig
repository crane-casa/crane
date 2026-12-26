//! A drawing of a few hundred bytes may ask for any amount of work and of memory (GitHub #1541). Both have a bound, as a picture's pixels have, and a drawing
//! beyond it is one with nothing in it. What it asks for is counted in steps and bytes, so a machine that is slow or busy draws the same.

const std = @import("std");
const platform = @import("platform");
const instruction_count = @import("instruction_count");
const checks = @import("img171_picture_checks.zig");
const testing = std.testing;

const svg: checks.Format = .{ .mime = "image/svg+xml", .dir = "", .extension = "svg" };
const Text = std.ArrayList(u8);

fn begin(width: u32, height: u32) !Text {
    var text: Text = .empty;
    errdefer text.deinit(testing.allocator);
    try text.print(testing.allocator, "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"{d}\" height=\"{d}\">", .{ width, height });
    return text;
}

fn draw(text: []const u8) !platform.DecodedImage {
    return svg.decode(testing.allocator, text, checks.limits);
}

fn drawAndDrop(text: []const u8) !void {
    (try draw(text)).free(testing.allocator);
}

fn readHeader(text: []const u8) !void {
    _ = try svg.metadata(text, checks.limits);
}

/// Its size, and nothing in it.
fn expectNothing(text: []const u8, width: u32, height: u32) !void {
    const image = try draw(text);
    defer image.free(testing.allocator);
    try testing.expectEqual([2]u32{ width, height }, [2]u32{ image.width, image.height });
    try testing.expectEqual(platform.ImageDecodeStatus.corrupt, image.status);
    try testing.expect(image.empty and std.mem.allEqual(u8, image.pixels.slice(), 0));
}

fn expectWhole(text: []const u8) !void {
    const image = try draw(text);
    defer image.free(testing.allocator);
    try testing.expectEqual(platform.ImageDecodeStatus.complete, image.status);
    try testing.expect(!std.mem.allEqual(u8, image.pixels.slice(), 0));
}

fn dashes(count: usize) !Text {
    var text = try begin(300, 150);
    errdefer text.deinit(testing.allocator);
    try text.print(testing.allocator, "<path stroke=\"red\" stroke-dasharray=\"1\" d=\"M0 5H{d}\"/></svg>", .{2 * count});
    return text;
}

test "many edges on one line take the work of as many, and not of their square" {
    var some = try dashes(20_000);
    defer some.deinit(testing.allocator);
    var twice = try dashes(40_000);
    defer twice.deinit(testing.allocator);
    const one = try instruction_count.of(drawAndDrop, .{some.items});
    const two = try instruction_count.of(drawAndDrop, .{twice.items});
    if (two > one * 28 / 10) {
        std.debug.print("{d} instructions for 20,000 dashes and {d} for 40,000\n", .{ one, two });
        return error.TestUnexpectedResult;
    }
}

/// `count` upright lines side by side.
fn lines(count: usize, height: u32) !Text {
    var text = try begin(10, height);
    errdefer text.deinit(testing.allocator);
    try text.appendSlice(testing.allocator, "<path fill=\"red\" d=\"");
    for (0..count) |i| try text.print(testing.allocator, "M{d} 0v{d}h1v-{d}z", .{ i % 10, height, height });
    try text.appendSlice(testing.allocator, "\"/></svg>");
    return text;
}

test "a drawing of more steps than it may have has its size and nothing in it, and none of them is taken" {
    var few = try lines(2_000, 200);
    defer few.deinit(testing.allocator);
    try expectWhole(few.items);
    // The same, a hundred times as high: 400 million times an edge crosses a line of the raster.
    var many = try lines(2_000, 20_000);
    defer many.deinit(testing.allocator);
    try expectNothing(many.items, 10, 20_000);
    const read = try instruction_count.of(readHeader, .{many.items});
    const drawn = try instruction_count.of(drawAndDrop, .{many.items});
    if (drawn > 6 * read) {
        std.debug.print("{d} instructions to read it, and {d} to find that it is not drawn\n", .{ read, drawn });
        return error.TestUnexpectedResult;
    }
}

/// Counts what is out at once.
const Peak = struct {
    child: std.mem.Allocator,
    out: usize = 0,
    most: usize = 0,

    fn allocator(self: *Peak) std.mem.Allocator {
        return .{ .ptr = self, .vtable = &.{ .alloc = alloc, .resize = resize, .remap = remap, .free = free } };
    }

    fn alloc(context: *anyopaque, len: usize, alignment: std.mem.Alignment, return_address: usize) ?[*]u8 {
        const self: *Peak = @ptrCast(@alignCast(context));
        const got = self.child.rawAlloc(len, alignment, return_address) orelse return null;
        self.out += len;
        self.most = @max(self.most, self.out);
        return got;
    }

    fn resize(_: *anyopaque, _: []u8, _: std.mem.Alignment, _: usize, _: usize) bool {
        return false;
    }

    fn remap(_: *anyopaque, _: []u8, _: std.mem.Alignment, _: usize, _: usize) ?[*]u8 {
        return null;
    }

    fn free(context: *anyopaque, memory: []u8, alignment: std.mem.Alignment, return_address: usize) void {
        const self: *Peak = @ptrCast(@alignCast(context));
        self.out -= memory.len;
        self.child.rawFree(memory, alignment, return_address);
    }
};

test "a drawing that asks for more memory than it may have has its size and nothing in it" {
    // A round corner of a line so wide has 800 pieces on each side.
    var text = try begin(300, 150);
    defer text.deinit(testing.allocator);
    try text.appendSlice(testing.allocator, "<path stroke=\"red\" stroke-width=\"260000\" stroke-linejoin=\"round\" fill=\"none\" d=\"M0 0");
    for (0..5_000) |_| try text.appendSlice(testing.allocator, "l1 1l1-1");
    try text.appendSlice(testing.allocator, "\"/></svg>");
    var peak: Peak = .{ .child = testing.allocator };
    const image = try svg.decode(peak.allocator(), text.items, checks.limits);
    defer image.free(testing.allocator);
    try testing.expectEqual([2]u32{ 300, 150 }, [2]u32{ image.width, image.height });
    try testing.expectEqual(platform.ImageDecodeStatus.corrupt, image.status);
    try testing.expect(image.empty and std.mem.allEqual(u8, image.pixels.slice(), 0));
    // Its pixels are the rest.
    try testing.expect(peak.most <= (128 << 20) + 64 * text.items.len + 300 * 150 * 4);
    try testing.expectEqual(@as(usize, 300 * 150 * 4), peak.out);
}

test "what a drawing's elements have to be looked for among has a bound as well" {
    // For each word of a class every style is looked at, and for each shape every gradient.
    var classes = try begin(10, 10);
    defer classes.deinit(testing.allocator);
    try classes.appendSlice(testing.allocator, "<style>");
    for (0..4_000) |_| try classes.appendSlice(testing.allocator, ".a{}");
    try classes.appendSlice(testing.allocator, "</style><rect width=\"9\" height=\"9\"");
    const honest = classes.items.len;
    try classes.appendSlice(testing.allocator, " class=\"a a a\"/></svg>");
    try expectWhole(classes.items);
    classes.shrinkRetainingCapacity(honest);
    try classes.appendSlice(testing.allocator, " class=\"");
    for (0..14_000) |_| try classes.appendSlice(testing.allocator, "a ");
    try classes.appendSlice(testing.allocator, "\"/></svg>");
    try testing.expectError(error.Corrupt, draw(classes.items));
    try testing.expectError(error.Corrupt, svg.metadata(classes.items, checks.limits));

    var gradients = try begin(10, 10);
    defer gradients.deinit(testing.allocator);
    for (0..8_000) |_| try gradients.appendSlice(testing.allocator, "<linearGradient id=\"a\"/>");
    for (0..8_000) |_| try gradients.appendSlice(testing.allocator, "<rect width=\"9\" height=\"9\" fill=\"url(#b)\"/>");
    try gradients.appendSlice(testing.allocator, "</svg>");
    try expectNothing(gradients.items, 10, 10);
}

/// One of each thing that asks for memory: a style and its class, gradients and one that names another, an outline, dashes, round corners, many edges.
const everything =
    \\<svg xmlns="http://www.w3.org/2000/svg" xmlns:xlink="http://www.w3.org/1999/xlink" width="40" height="30" viewBox="0 0 80 60">
    \\<style>.a, .b { stroke-width: 2.5; } .c { fill-opacity: 0.5 }</style>
    \\<defs><linearGradient id="l"><stop offset="0" stop-color="red"/><stop offset="1" stop-color="blue"/></linearGradient>
    \\<radialGradient id="r" xlink:href="#l"/></defs>
    \\<g transform="rotate(3)"><rect class="a c" x="3" y="2" width="50" height="40" rx="5" fill="url(#l)" stroke="url(#r)"/>
    \\<circle cx="40" cy="30" r="20" fill="url(#r)"/>
    \\<path fill="none" stroke="green" stroke-width="3" stroke-dasharray="4 2 1" stroke-linecap="round" d="M2 50C20 0 40 60 78 10"/>
    \\<path fill="black" fill-rule="evenodd" stroke="white" stroke-linejoin="round" d="M5 5L75 55L70 5L10 55L40 2z"/></g>
    \\</svg>
;

test "each allocation of a drawing that fails is an OutOfMemory, with nothing left behind" {
    try expectWhole(everything);
    const asked = try checks.sweepAllocations(svg, everything);
    try testing.expect(asked > 60);
}

/// A figure of 90 corners that crosses itself, so that the edges change places from line to line.
fn star(rule: []const u8, color: []const u8) !Text {
    var text = try begin(60, 40);
    errdefer text.deinit(testing.allocator);
    try text.print(testing.allocator, "<path fill=\"{s}\" fill-rule=\"{s}\" d=\"M", .{ color, rule });
    for (0..90) |i| try text.print(testing.allocator, "{s}{d} {d}", .{ if (i == 0) "" else "L", i * 37 % 60, i * 23 % 40 });
    try text.appendSlice(testing.allocator, "z\"/></svg>\n");
    return text;
}

/// Forty bars that all begin on one line, of two directions.
fn bars() !Text {
    var text = try begin(60, 40);
    errdefer text.deinit(testing.allocator);
    try text.appendSlice(testing.allocator, "<path fill=\"#0a0\" d=\"");
    for (1..40) |i| try text.print(testing.allocator, "M{d}.{d} 5v30h{s}1v-30z", .{ i * 3 / 2, i * 3 % 2 * 5, if (i % 2 == 1) "" else "-" });
    try text.appendSlice(testing.allocator, "\"/></svg>\n");
    return text;
}

test "the rows of a drawing are as NanoSVG's own loop draws them, to the pixel" {
    // (What it drew of the same files, before Crane had a loop of its own; as 2,105 drawings of WPT and of real pages, which are not here.)
    inline for (.{
        .{ star, .{ "evenodd", "#f00" }, 0x869806283b3ed3c8 },
        .{ star, .{ "nonzero", "#00f" }, 0xfecdcd93d0d073f4 },
        .{ bars, .{}, 0x3aa9958bba6724e2 },
    }) |case| {
        var text: Text = try @call(.auto, case[0], case[1]);
        defer text.deinit(testing.allocator);
        const image = try draw(text.items);
        defer image.free(testing.allocator);
        try testing.expectEqual(platform.ImageDecodeStatus.complete, image.status);
        try testing.expectEqual(@as(u64, case[2]), std.hash.Wyhash.hash(0, image.pixels.slice()));
    }
}

test "an edge that is almost level breaks no drawing" {
    // Logos have such: ten pixels to the right, and two millionths down.
    var text = try begin(10, 10);
    defer text.deinit(testing.allocator);
    try text.appendSlice(testing.allocator, "<path fill=\"red\" d=\"M0 5L10 5.000002V10H0z\"/></svg>");
    const image = try draw(text.items);
    defer image.free(testing.allocator);
    try testing.expectEqual(platform.ImageDecodeStatus.complete, image.status);
    for (0..10) |y| for (0..10) |x| {
        const pixel = image.pixels.slice()[(y * 10 + x) * 4 ..][0..4].*;
        // (Beside what is drawn the library leaves its color, with nothing of it to be seen.)
        if (y < 5) try testing.expectEqual(@as(u8, 0), pixel[3]) else try testing.expectEqual([4]u8{ 255, 0, 0, 255 }, pixel);
    };
}
