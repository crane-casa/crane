//! What jpeg_scan.zig makes of a picture is what libjpeg-turbo makes of it: files of any numbers and any codes, of 1 to 16 bits, with markers between the units
//! and without, whole and damaged.

const std = @import("std");
const platform = @import("platform");
const c = @import("image_codecs_c");
const codecs = @import("root.zig");
const jpeg_scan = @import("jpeg_scan.zig");

const testing = std.testing;
const turns = 300;
const Random = std.Random;

/// The codes of `count` symbols.
fn Codes(comptime count: usize) type {
    return struct {
        lengths: [17]u8 = @splat(0),
        symbols: [count]u8,
        code: [256]u16 = undefined,
        bits: [256]u5 = undefined,

        /// Any that there can be: a code of n bits takes 2^(16-n) of the 65,536 there are, and that of ones alone is no code.
        fn any(random: Random, symbols: [count]u8) @This() {
            var self: @This() = .{ .symbols = symbols };
            random.shuffle(u8, &self.symbols);
            var left: u32 = 0xffff;
            var chosen: [count]u5 = undefined;
            for (&chosen, 0..) |*bits, i| {
                const most = left - @as(u32, @intCast(count - 1 - i));
                const fewest = 16 - std.math.log2_int(u32, most);
                bits.* = @intCast(@max(fewest, random.intRangeAtMost(u32, 2, 16)));
                left -= @as(u32, 1) << @intCast(16 - @as(u32, bits.*));
            }
            std.mem.sort(u5, &chosen, {}, std.sort.asc(u5));
            var next: u32 = 0;
            for (chosen, self.symbols, 0..) |bits, symbol, i| {
                if (i > 0) next = (next + 1) << @intCast(bits - chosen[i - 1]);
                self.lengths[bits] += 1;
                self.code[symbol] = @intCast(next);
                self.bits[symbol] = bits;
            }
            return self;
        }
    };
}

const Writer = struct {
    out: *std.ArrayList(u8),
    bits: u64 = 0,
    count: u6 = 0,

    fn put(self: *Writer, value: u32, count: u6) !void {
        self.bits = self.bits << count | value;
        self.count += count;
        while (self.count >= 8) {
            self.count -= 8;
            const byte: u8 = @truncate(self.bits >> self.count);
            try self.out.append(testing.allocator, byte);
            if (byte == 0xff) try self.out.append(testing.allocator, 0);
        }
    }

    /// A symbol whose lower four bits are how many the number behind it has (T.81, F.1.2.1).
    fn number(self: *Writer, codes: anytype, zeros: u8, value: i32) !void {
        const size: u6 = @intCast(32 - @clz(@abs(value)));
        const symbol = zeros << 4 | @as(u8, size);
        try self.put(codes.code[symbol], codes.bits[symbol]);
        try self.put(@intCast(if (value < 0) value + (@as(i32, 1) << @intCast(size)) - 1 else value), size);
    }

    fn end(self: *Writer) !void {
        if (self.count > 0) try self.put((@as(u32, 1) << @intCast(8 - self.count)) - 1, 8 - self.count);
    }
};

const ac_symbols = symbols: {
    var all: [162]u8 = undefined;
    all[0] = 0x00;
    all[1] = 0xf0;
    var n: usize = 2;
    for (0..16) |run| for (1..11) |size| {
        all[n] = run << 4 | size;
        n += 1;
    };
    break :symbols all;
};

fn segment(out: *std.ArrayList(u8), marker: u8, parts: []const []const u8) !void {
    var len: usize = 2;
    for (parts) |part| len += part.len;
    try out.appendSlice(testing.allocator, &.{ 0xff, marker, @intCast(len >> 8), @truncate(len) });
    for (parts) |part| try out.appendSlice(testing.allocator, part);
}

/// A file, and where its scan begins.
fn anyFile(random: Random, out: *std.ArrayList(u8)) !usize {
    const components: u8 = if (random.uintLessThan(u8, 4) == 0) 1 else 3;
    const across = random.intRangeAtMost(u8, 1, 2);
    const down = random.intRangeAtMost(u8, 1, across);
    // Not two columns of a colour, which the library takes as they are.
    const longest: u8 = if (random.uintLessThan(u8, 8) == 0) 255 else 80;
    const width = random.intRangeAtMost(u8, 5, longest);
    const height = random.intRangeAtMost(u8, 1, longest);
    try out.appendSlice(testing.allocator, &.{ 0xff, 0xd8 });
    for (0..2) |i| {
        var table: [64]u8 = undefined;
        const largest: u8 = if (random.uintLessThan(u8, 8) == 0) 255 else 20;
        for (&table) |*entry| entry.* = random.intRangeAtMost(u8, 1, largest);
        try segment(out, 0xdb, &.{ &.{@intCast(i)}, &table });
    }
    const factors = if (components == 1) 0x11 else across << 4 | down;
    try segment(out, 0xc0, &.{ &.{ 8, 0, height, 0, width, components }, ([_]u8{ 1, factors, 0, 2, 0x11, 1, 3, 0x11, 1 })[0 .. 3 * @as(usize, components)] });
    var dc: [2]Codes(12) = undefined;
    var ac: [2]Codes(162) = undefined;
    for (&dc, &ac, 0..) |*of_dc, *of_ac, i| {
        of_dc.* = .any(random, .{ 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11 });
        of_ac.* = .any(random, ac_symbols);
        try segment(out, 0xc4, &.{ &.{@intCast(i)}, of_dc.lengths[1..], &of_dc.symbols });
        try segment(out, 0xc4, &.{ &.{@intCast(0x10 | i)}, of_ac.lengths[1..], &of_ac.symbols });
    }
    const interval = if (random.boolean()) 0 else random.intRangeAtMost(u8, 1, 9);
    if (interval != 0) try segment(out, 0xdd, &.{&.{ 0, interval }});
    try segment(out, 0xda, &.{ &.{components}, ([_]u8{ 1, 0x00, 2, 0x11, 3, 0x11 })[0 .. 2 * @as(usize, components)], &.{ 0, 63, 0 } });
    const begin = out.items.len;

    const unit: [2]usize = if (components == 1) .{ 8, 8 } else .{ @as(usize, across) * 8, @as(usize, down) * 8 };
    const units = ((width + unit[0] - 1) / unit[0]) * ((height + unit[1] - 1) / unit[1]);
    const most = ([_]usize{ 0, 2, 8, 63 })[random.uintLessThan(usize, 4)];
    var writer: Writer = .{ .out = out };
    var last: [3]i32 = @splat(0);
    for (0..units) |i| {
        if (interval != 0 and i > 0 and i % interval == 0) {
            try writer.end();
            try out.appendSlice(testing.allocator, &.{ 0xff, 0xd0 + @as(u8, @intCast((i / interval - 1) & 7)) });
            last = @splat(0);
        }
        for (0..components) |component| {
            const blocks: usize = if (component == 0 and components == 3) @as(usize, across) * down else 1;
            for (0..blocks) |_| {
                const which: usize = @intFromBool(component > 0);
                const level = random.intRangeAtMost(i32, -1000, 1000);
                try writer.number(&dc[which], 0, level - last[component]);
                last[component] = level;
                const numbers = random.uintAtMost(usize, most);
                var k: usize = 1;
                for (0..numbers) |_| {
                    if (k > 63) break;
                    var zeros = if (most == 63) 0 else random.uintAtMost(usize, @min(40, 63 - k));
                    k += zeros + 1;
                    while (zeros > 15) : (zeros -= 16) try writer.put(ac[which].code[0xf0], ac[which].bits[0xf0]);
                    const largest: i32 = if (random.uintLessThan(u8, 8) == 0) 1023 else 6;
                    const value = random.intRangeAtMost(i32, 1, largest);
                    try writer.number(&ac[which], @intCast(zeros), if (random.boolean()) value else -value);
                }
                if (k <= 63) try writer.put(ac[which].code[0], ac[which].bits[0]);
            }
        }
    }
    try writer.end();
    try out.appendSlice(testing.allocator, &.{ 0xff, 0xd9 });
    return begin;
}

/// One change of the kind that a file has when it did not come whole, or that somebody makes.
fn damage(random: Random, file: *std.ArrayList(u8), begin: usize) !void {
    if (file.items.len < 2) return;
    const from = if (random.uintLessThan(u8, 4) == 0 or begin >= file.items.len) 0 else begin;
    const at = random.intRangeLessThan(usize, from, file.items.len);
    switch (random.uintLessThan(u8, 6)) {
        0 => file.items[at] = random.int(u8),
        1 => file.items[at] ^= @as(u8, 1) << random.int(u3),
        2 => file.items[at] = 0xff,
        3 => _ = file.orderedRemove(at),
        4 => try file.insert(testing.allocator, at, random.int(u8)),
        else => file.shrinkRetainingCapacity(@max(at, 1)),
    }
}

/// The whole way of a picture without the library's half: false where the library would have to.
fn isScanned(file: []const u8) !bool {
    var width: u32 = 0;
    var height: u32 = 0;
    var result: c_int = 0;
    const codec = c.crane_jpeg_open(file.ptr, file.len, &width, &height, &result) orelse return error.TestUnexpectedResult;
    defer c.crane_jpeg_close(codec);
    var plan: jpeg_scan.Plan = undefined;
    if (c.crane_jpeg_plan(codec, @ptrCast(&plan)) == 0) return false;
    const pixels = try testing.allocator.alloc(u8, @as(usize, width) * height * 4);
    defer testing.allocator.free(pixels);
    return jpeg_scan.decode(testing.allocator, &plan, pixels);
}

fn expectTheLibrarys(file: []const u8) !void {
    const limits: platform.ImageLimits = .{ .max_dimension = 1 << 15, .max_pixels = 1 << 20 };
    const expected = codecs.jpegBy(testing.allocator, file, limits, .library);
    defer if (expected) |image| platform.DecodedImage.freePixels(testing.allocator, @constCast(image.pixels.slice())) else |_| {};
    const got = codecs.jpegBy(testing.allocator, file, limits, .scan_first);
    defer if (got) |image| platform.DecodedImage.freePixels(testing.allocator, @constCast(image.pixels.slice())) else |_| {};
    const image = expected catch |err| return testing.expectError(err, got);
    const own = try got;
    try testing.expectEqual(image.status, own.status);
    try testing.expectEqual(image.empty, own.empty);
    try testing.expectEqual([2]u32{ image.width, image.height }, [2]u32{ own.width, own.height });
    try testing.expectEqualSlices(u8, image.pixels.slice(), own.pixels.slice());
}

test "a picture's pixels are the library's, whole and damaged" {
    var prng: Random.DefaultPrng = .init(testing.random_seed);
    const random = prng.random();
    var file: std.ArrayList(u8) = .empty;
    defer file.deinit(testing.allocator);
    for (0..turns) |_| {
        file.clearRetainingCapacity();
        const begin = try anyFile(random, &file);
        try testing.expect(try isScanned(file.items));
        try expectTheLibrarys(file.items);
        for (0..4) |_| {
            try damage(random, &file, begin);
            try expectTheLibrarys(file.items);
        }
    }
}
