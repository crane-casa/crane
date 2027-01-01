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
            for (0..count) |i| {
                const most = left - @as(u32, @intCast(count - 1 - i));
                const fewest = 16 - std.math.log2_int(u32, most);
                const bits = @max(fewest, random.intRangeAtMost(u32, 2, 16));
                self.lengths[bits] += 1;
                left -= @as(u32, 1) << @intCast(16 - bits);
            }
            var next: u32 = 0;
            var at: usize = 0;
            for (1..17) |bits| {
                next <<= 1;
                for (self.symbols[at..][0..self.lengths[bits]]) |symbol| {
                    self.code[symbol] = @intCast(next);
                    self.bits[symbol] = @intCast(bits);
                    next += 1;
                }
                at += self.lengths[bits];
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

/// Every symbol that an AC number can have, and those that end blocks: one block (0x00), and of a picture in many scans up to 2^15.
const ac_symbols = symbols: {
    var all: [176]u8 = undefined;
    var n: usize = 0;
    for (0..16) |run| for (0..11) |size| {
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

/// One component's blocks, their numbers in a file's order.
const Part = struct {
    /// Blocks of a unit.
    across: usize,
    down: usize,
    /// In a row, with those that only fill a unit; and its own, across and down.
    stride: usize,
    own: [2]usize,
    blocks: [][64]i16,
};

/// A file that is being written, and what it is of.
const Maker = struct {
    random: Random,
    out: *std.ArrayList(u8),
    components: u8,
    units: [2]usize,
    parts: [3]Part,
    interval: u8,
    dc: [2]Codes(12) = undefined,
    ac: [2]Codes(ac_symbols.len) = undefined,
    writer: Writer,

    fn codes(self: *Maker, which: usize) !void {
        self.dc[which] = .any(self.random, .{ 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11 });
        self.ac[which] = .any(self.random, ac_symbols);
        try segment(self.out, 0xc4, &.{ &.{@intCast(which)}, self.dc[which].lengths[1..], &self.dc[which].symbols, &.{@intCast(0x10 | which)}, self.ac[which].lengths[1..], &self.ac[which].symbols });
    }

    fn begin(self: *Maker, components: []const u8, range: [2]u8, high: u8, low: u8) !void {
        var own: [6]u8 = undefined;
        for (components, 0..) |place, i| own[2 * i ..][0..2].* = .{ place + 1, if (place == 0) 0x00 else 0x11 };
        try segment(self.out, 0xda, &.{ &.{@intCast(components.len)}, own[0 .. 2 * components.len], &range, &.{high << 4 | low} });
        self.writer = .{ .out = self.out };
    }

    /// Whether a marker stands before unit `i` of a scan.
    fn restarts(self: *Maker, i: usize) !bool {
        if (self.interval == 0 or i == 0 or i % self.interval != 0) return false;
        try self.writer.end();
        self.writer = .{ .out = self.out };
        try self.out.appendSlice(testing.allocator, &.{ 0xff, 0xd0 + @as(u8, @intCast((i / self.interval - 1) & 7)) });
        return true;
    }

    /// All numbers in one scan (F.1).
    fn one(self: *Maker) !void {
        try self.begin(([_]u8{ 0, 1, 2 })[0..self.components], .{ 0, 63 }, 0, 0);
        var last: [3]i32 = @splat(0);
        for (0..self.units[0] * self.units[1]) |i| {
            if (try self.restarts(i)) last = @splat(0);
            for (self.parts[0..self.components], last[0..self.components], 0..) |*part, *before, place| {
                const which: usize = @intFromBool(place > 0);
                for (0..part.down) |y| for (0..part.across) |x| {
                    const own = &part.blocks[(i / self.units[0] * part.down + y) * part.stride + i % self.units[0] * part.across + x];
                    try self.writer.number(&self.dc[which], 0, own[0] - before.*);
                    before.* = own[0];
                    var zeros: u8 = 0;
                    for (own[1..]) |value| {
                        if (value == 0) {
                            zeros += 1;
                            continue;
                        }
                        while (zeros > 15) : (zeros -= 16) try self.symbol(which, 0xf0);
                        try self.writer.number(&self.ac[which], zeros, value);
                        zeros = 0;
                    }
                    if (zeros > 0) try self.symbol(which, 0);
                };
            }
        }
        try self.writer.end();
    }

    fn symbol(self: *Maker, which: usize, of: u8) !void {
        try self.writer.put(self.ac[which].code[of], self.ac[which].bits[of]);
    }

    /// The first numbers, their bits from `low` on; or bit `low` of them alone (G.1.2.1).
    fn firsts(self: *Maker, components: []const u8, high: u8, low: u4) !void {
        try self.begin(components, .{ 0, 0 }, high, low);
        const alone = components.len == 1;
        const units = if (alone) self.parts[components[0]].own else self.units;
        var last: [3]i32 = @splat(0);
        for (0..units[0] * units[1]) |i| {
            if (try self.restarts(i)) last = @splat(0);
            for (components) |place| {
                const part = &self.parts[place];
                const wide = if (alone) 1 else part.across;
                const tall = if (alone) 1 else part.down;
                for (0..tall) |y| for (0..wide) |x| {
                    const value = @as(i32, part.blocks[(i / units[0] * tall + y) * part.stride + i % units[0] * wide + x][0]) >> low;
                    if (high == 0) {
                        try self.writer.number(&self.dc[@intFromBool(place > 0)], 0, value - last[place]);
                        last[place] = value;
                    } else try self.writer.put(@intCast(value & 1), 1);
                };
            }
        }
        try self.writer.end();
    }

    /// So many blocks end where they are, and what those had still to say of numbers that were there.
    const Run = struct { blocks: u32 = 0, corrections: std.ArrayList(u1) = .empty };

    fn endRun(self: *Maker, which: usize, run: *Run) !void {
        if (run.blocks == 0) return;
        const size = std.math.log2_int(u32, run.blocks);
        try self.symbol(which, @as(u8, size) << 4);
        try self.writer.put(run.blocks - (@as(u32, 1) << size), size);
        for (run.corrections.items) |bit| try self.writer.put(bit, 1);
        run.corrections.clearRetainingCapacity();
        run.blocks = 0;
    }

    /// Numbers `from` to `to` of one component, their bits from `low` on; or bit `low` of them alone, and those that begin with it (G.1.2.2, G.1.2.3).
    fn others(self: *Maker, place: u8, from: u8, to: u8, high: u8, low: u4) !void {
        try self.begin(&.{place}, .{ from, to }, high, low);
        const part = &self.parts[place];
        const which: usize = @intFromBool(place > 0);
        var run: Run = .{};
        defer run.corrections.deinit(testing.allocator);
        var own_corrections: std.ArrayList(u1) = .empty;
        defer own_corrections.deinit(testing.allocator);
        for (0..part.own[0] * part.own[1]) |i| {
            if (self.interval != 0 and i != 0 and i % self.interval == 0) try self.endRun(which, &run);
            _ = try self.restarts(i);
            const block = &part.blocks[i / part.own[0] * part.stride + i % part.own[0]];
            // The last one that is new.
            var end: usize = 0;
            for (from..@as(usize, to) + 1) |k| if (@abs(block[k]) >> low != 0 and (high == 0 or @abs(block[k]) >> low == 1)) {
                end = k;
            };
            var zeros: u8 = 0;
            for (from..@as(usize, to) + 1) |k| {
                const size = @abs(block[k]) >> low;
                if (size == 0) {
                    zeros += 1;
                    continue;
                }
                while (zeros > 15 and k <= end) : (zeros -= 16) {
                    try self.endRun(which, &run);
                    try self.symbol(which, 0xf0);
                    for (own_corrections.items) |bit| try self.writer.put(bit, 1);
                    own_corrections.clearRetainingCapacity();
                }
                if (high != 0 and size > 1) {
                    try own_corrections.append(testing.allocator, @intCast(size & 1));
                    continue;
                }
                try self.endRun(which, &run);
                try self.writer.number(&self.ac[which], zeros, if (block[k] < 0) -@as(i32, size) else size);
                for (own_corrections.items) |bit| try self.writer.put(bit, 1);
                own_corrections.clearRetainingCapacity();
                zeros = 0;
            }
            if (zeros > 0 or own_corrections.items.len > 0) {
                run.blocks += 1;
                try run.corrections.appendSlice(testing.allocator, own_corrections.items);
                own_corrections.clearRetainingCapacity();
                // (No more than the largest of the symbols can say here, and now and then before.)
                if (run.blocks == 0x7fff or self.random.uintLessThan(u8, 40) == 0) try self.endRun(which, &run);
            }
        }
        try self.endRun(which, &run);
        try self.writer.end();
    }

    /// The same in many scans: any that there can be.
    fn many(self: *Maker) !void {
        const random = self.random;
        const all = ([_]u8{ 0, 1, 2 })[0..self.components];
        var low = random.uintAtMost(u4, 2);
        if (random.boolean() or all.len == 1) try self.firsts(all, 0, low) else {
            try self.firsts(all[0..1], 0, low);
            try self.firsts(all[1..], 0, low);
        }
        while (low > 0) : (low -= 1) {
            try self.between();
            try self.firsts(all, low, low - 1);
        }
        for (all) |place| {
            const cut = random.intRangeAtMost(u8, 1, 63);
            for ([2][2]u8{ .{ 1, cut }, .{ cut + 1, 63 } }) |range| {
                if (range[0] > range[1]) continue;
                try self.between();
                low = random.uintAtMost(u4, 3);
                try self.others(place, range[0], range[1], 0, low);
                while (low > 0) : (low -= 1) {
                    try self.between();
                    try self.others(place, range[0], range[1], low, low - 1);
                }
            }
        }
    }

    /// What may stand between two scans.
    fn between(self: *Maker) !void {
        if (self.random.uintLessThan(u8, 4) == 0) try segment(self.out, 0xfe, &.{"a comment"});
        if (self.random.uintLessThan(u8, 4) == 0) try self.codes(self.random.uintLessThan(usize, if (self.components == 1) 1 else 2));
        if (self.random.uintLessThan(u8, 8) == 0) {
            self.interval = self.random.uintAtMost(u8, 9);
            try segment(self.out, 0xdd, &.{&.{ 0, self.interval }});
        }
    }
};

/// A file, and where its first scan begins.
fn anyFile(random: Random, out: *std.ArrayList(u8)) !usize {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const components: u8 = if (random.uintLessThan(u8, 4) == 0) 1 else 3;
    const across = random.intRangeAtMost(u8, 1, 2);
    const down = random.intRangeAtMost(u8, 1, across);
    // Not two columns of a colour, which the library takes as they are.
    const longest: u8 = if (random.uintLessThan(u8, 8) == 0) 255 else 80;
    const width = random.intRangeAtMost(u8, 5, longest);
    const height = random.intRangeAtMost(u8, 1, longest);
    const is_progressive = random.boolean();
    try out.appendSlice(testing.allocator, &.{ 0xff, 0xd8 });
    for (0..2) |i| {
        var table: [64]u8 = undefined;
        const largest: u8 = if (random.uintLessThan(u8, 8) == 0) 255 else 20;
        for (&table) |*entry| entry.* = random.intRangeAtMost(u8, 1, largest);
        try segment(out, 0xdb, &.{ &.{@intCast(i)}, &table });
    }
    const factors = if (components == 1) 0x11 else across << 4 | down;
    try segment(out, if (is_progressive) 0xc2 else 0xc0, &.{ &.{ 8, 0, height, 0, width, components }, ([_]u8{ 1, factors, 0, 2, 0x11, 1, 3, 0x11, 1 })[0 .. 3 * @as(usize, components)] });

    const unit: [2]usize = if (components == 1) .{ 1, 1 } else .{ across, down };
    var maker: Maker = .{ .random = random, .out = out, .components = components, .units = .{ (width + 8 * unit[0] - 1) / (8 * unit[0]), (height + 8 * unit[1] - 1) / (8 * unit[1]) }, .parts = undefined, .interval = 0, .writer = undefined };
    for (0..if (components == 1) 1 else 2) |which| try maker.codes(which);
    if (random.boolean()) {
        maker.interval = random.intRangeAtMost(u8, 1, 9);
        try segment(out, 0xdd, &.{&.{ 0, maker.interval }});
    }
    const most = ([_]usize{ 0, 2, 8, 63 })[random.uintLessThan(usize, 4)];
    for (maker.parts[0..components], 0..) |*part, i| {
        const own: [2]usize = if (i == 0) unit else .{ 1, 1 };
        const shown: [2]usize = if (i == 0) .{ width, height } else .{ (width + unit[0] - 1) / unit[0], (height + unit[1] - 1) / unit[1] };
        const stride = maker.units[0] * own[0];
        part.* = .{ .across = own[0], .down = own[1], .stride = stride, .own = .{ (shown[0] + 7) / 8, (shown[1] + 7) / 8 }, .blocks = try arena.alloc([64]i16, stride * maker.units[1] * own[1]) };
        for (part.blocks) |*block| {
            block.* = @splat(0);
            block[0] = random.intRangeAtMost(i16, -1000, 1000);
            for (0..random.uintAtMost(usize, most)) |_| {
                const largest: i16 = if (random.uintLessThan(u8, 8) == 0) 1023 else 6;
                block[if (random.boolean()) random.intRangeAtMost(usize, 1, 63) else random.intRangeAtMost(usize, 1, 9)] = random.intRangeAtMost(i16, -largest, largest);
            }
        }
    }
    const begin = out.items.len;
    if (is_progressive) try maker.many() else try maker.one();
    try out.appendSlice(testing.allocator, &.{ 0xff, 0xd9 });
    return begin;
}

/// One change of the kind that a file has when it did not come whole, or that somebody makes.
fn damage(random: Random, file: *std.ArrayList(u8), begin: usize) !void {
    if (file.items.len < 2) return;
    const from = if (random.uintLessThan(u8, 4) == 0 or begin >= file.items.len) 0 else begin;
    const at = random.intRangeLessThan(usize, from, file.items.len);
    switch (random.uintLessThan(u8, 7)) {
        0 => file.items[at] = random.int(u8),
        1 => file.items[at] ^= @as(u8, 1) << random.int(u3),
        2 => file.items[at] = 0xff,
        // (Two such are the largest length that there is, and more than what follows.)
        3 => @memset(file.items[at..][0..@min(2, file.items.len - at)], 0xff),
        4 => _ = file.orderedRemove(at),
        5 => try file.insert(testing.allocator, at, random.int(u8)),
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
    const expected = codecs.jpegBy(testing.allocator, file, limits, .library, null);
    defer if (expected) |image| platform.DecodedImage.freePixels(testing.allocator, @constCast(image.pixels.slice())) else |_| {};
    const got = codecs.jpegBy(testing.allocator, file, limits, .scan_first, null);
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
