//! What the tests of a picture format that a C library decodes share (GitHub
//! #171): the fixtures and the pixels that Chrome gave for them, a table of
//! what Chrome says of every cut and every damaged byte, allocations that
//! fail, memory that somebody used before, and mutations by count.

const std = @import("std");
const platform = @import("platform");
const Used = @import("rel805_used_memory.zig").Used;

const testing = std.testing;

/// The limits that a page's pictures have (src/dom/style/available_images.zig).
pub const limits: platform.ImageLimits = .{ .max_dimension = 1 << 15, .max_pixels = 1 << 26 };

/// A format under test: its type, and the directory of its fixtures.
pub const Format = struct {
    mime: []const u8,
    dir: []const u8,
    extension: []const u8,

    pub fn decode(self: Format, allocator: std.mem.Allocator, bytes: []const u8, with: platform.ImageLimits) platform.ImageError!platform.DecodedImage {
        return platform.decodeImage(allocator, .from(self.mime), .from(bytes), with);
    }

    pub fn metadata(self: Format, bytes: []const u8, with: platform.ImageLimits) platform.ImageError!platform.ImageMetadata {
        return platform.decodeImageMetadata(.from(self.mime), .from(bytes), with);
    }

    /// The fixture `name`, OWNED by the caller.
    pub fn read(self: Format, name: []const u8) ![]u8 {
        return self.readFile(name, self.extension);
    }

    pub fn readFile(self: Format, name: []const u8, extension: []const u8) ![]u8 {
        var buffer: [256]u8 = undefined;
        const path = try std.fmt.bufPrint(&buffer, "{s}/{s}.{s}", .{ self.dir, name, extension });
        return std.Io.Dir.cwd().readFileAlloc(testing.io, path, testing.allocator, .limited(1 << 22));
    }

    /// The fixture `name` has the pixels that Chrome gave for it, which stand
    /// beside it as a PNG, but for `tolerance` in each sample.
    pub fn expectPixels(self: Format, name: []const u8, tolerance: u8) !void {
        errdefer std.debug.print("the fixture is {s}.{s}\n", .{ name, self.extension });
        const bytes = try self.read(name);
        defer testing.allocator.free(bytes);
        const answer = try self.readFile(name, "png");
        defer testing.allocator.free(answer);
        const want = try platform.decodeImage(testing.allocator, .from("image/png"), .from(answer), limits);
        defer testing.allocator.free(want.pixels.slice());
        const image = try self.decode(testing.allocator, bytes, limits);
        defer testing.allocator.free(image.pixels.slice());
        try testing.expectEqual(platform.ImageDecodeStatus.complete, image.status);
        try testing.expect(!image.empty);
        try expectSamePixels(want, image, tolerance);
        const header = try self.metadata(bytes, limits);
        try testing.expectEqual(image.width, header.width);
        try testing.expectEqual(image.height, header.height);
    }
};

pub fn expectSamePixels(want: platform.DecodedImage, image: platform.DecodedImage, tolerance: u8) !void {
    try testing.expectEqual(want.width, image.width);
    try testing.expectEqual(want.height, image.height);
    const a = want.pixels.slice();
    const b = image.pixels.slice();
    try testing.expectEqual(a.len, b.len);
    try testing.expectEqual(@as(usize, image.width) * image.height * 4, b.len);
    var differ: usize = 0;
    var most: u8 = 0;
    var first: ?usize = null;
    for (a, b, 0..) |x, y, i| {
        const by = if (x > y) x - y else y - x;
        if (by <= tolerance) continue;
        differ += 1;
        most = @max(most, by);
        if (first == null) first = i;
    }
    if (first) |i| {
        const pixel = i / 4;
        std.debug.print("{d} of {d} samples are more than {d} away, at most {d}; the first is in pixel ({d}, {d}): {any}, Chrome's {any}\n", .{ differ, b.len, tolerance, most, pixel % image.width, pixel / image.width, b[pixel * 4 ..][0..4].*, a[pixel * 4 ..][0..4].* });
        return error.TestUnexpectedResult;
    }
}

/// The header and the decode of `bytes` say the same: one error, or one size
/// ([ruling imgdecode1-1]). Whatever they say, the pixels are as many as the
/// size asks for, and nothing of what was in memory before: two decodes, each
/// into memory that is full of something else, and on a stack that is, are the
/// same. Returns what the decode said of its picture, null for no picture.
pub fn expectSound(format: Format, bytes: []const u8, with: platform.ImageLimits) !?platform.ImageDecodeStatus {
    const header = format.metadata(bytes, with);
    fillStack(0);
    const image = format.decode(testing.allocator, bytes, with) catch |err| {
        try testing.expectError(err, header);
        return null;
    };
    defer testing.allocator.free(image.pixels.slice());
    const size = try header;
    try testing.expectEqual(image.width, size.width);
    try testing.expectEqual(image.height, size.height);
    try testing.expectEqual(@as(usize, image.width) * image.height * 4, image.pixels.slice().len);
    if (image.status == .complete) try testing.expect(!image.empty);
    var used: Used = .{ .child = testing.allocator };
    // (As a float it is 12, and so is each half of a double of any size that is seen.)
    fillStack(0x41);
    const again = try format.decode(used.allocator(), bytes, with);
    defer testing.allocator.free(again.pixels.slice());
    try testing.expectEqual(image.status, again.status);
    try testing.expectEqualSlices(u8, image.pixels.slice(), again.pixels.slice());
    return image.status;
}

/// Leaves `byte` all over the stack that a decoder's frames will lie on: what it
/// does not write itself it finds there (GitHub #1573).
noinline fn fillStack(byte: u8) void {
    var below: [256 << 10]u8 = undefined;
    @memset(&below, byte);
    std.mem.doNotOptimizeAway(&below);
}

/// The answers of Chrome for the fixtures' cuts and damaged bytes: a line a
/// file and kind, `<file> <cut|flip|top> <runs>`, of runs `<n>*<answer>` or
/// `<answer>` for one, where an answer is `e` for an `<img>` that fires error
/// and else its natural size. `cut` has one for each length from 0, `flip` and
/// `top` one for each byte with all its bits turned, or its highest.
pub fn expectChromesAnswers(format: Format, table: []const u8) !void {
    var lines = std.mem.tokenizeScalar(u8, table, '\n');
    var asked: usize = 0;
    var wrong: usize = 0;
    while (lines.next()) |line| {
        if (line[0] == '#') continue;
        var words = std.mem.tokenizeScalar(u8, line, ' ');
        const file = words.next().?;
        const kind = words.next().?;
        const bytes = try format.read(file[0..std.mem.lastIndexOfScalar(u8, file, '.').?]);
        defer testing.allocator.free(bytes);
        const copy = try testing.allocator.dupe(u8, bytes);
        defer testing.allocator.free(copy);
        var at: usize = 0;
        while (words.next()) |run| {
            const star = std.mem.indexOfScalar(u8, run, '*');
            const times = if (star) |s| try std.fmt.parseInt(usize, run[0..s], 10) else 1;
            const answer = if (star) |s| run[s + 1 ..] else run;
            for (0..times) |_| {
                defer at += 1;
                asked += 1;
                const cut = std.mem.eql(u8, kind, "cut");
                const mask: u8 = if (cut) 0 else if (std.mem.eql(u8, kind, "flip")) 0xff else 0x80;
                if (!cut) copy[at] ^= mask;
                defer if (!cut) {
                    copy[at] ^= mask;
                };
                var said: [32]u8 = undefined;
                const own = if (format.metadata(if (cut) copy[0..at] else copy, limits)) |size|
                    try std.fmt.bufPrint(&said, "{d}x{d}", .{ size.width, size.height })
                else |_|
                    "e";
                // A picture larger than a page's pictures may be is broken here.
                if (std.mem.eql(u8, own, "e") and tooLarge(answer)) continue;
                if (std.mem.eql(u8, own, answer)) continue;
                wrong += 1;
                if (wrong <= 20) std.debug.print("{s}, {s} at {d}: {s}, in Chrome {s}\n", .{ file, kind, at, own, answer });
            }
        }
        // `cut` ends with the whole file.
        try testing.expectEqual(bytes.len + @intFromBool(std.mem.eql(u8, kind, "cut")), at);
    }
    try testing.expect(asked > 1000);
    if (wrong > 0) {
        std.debug.print("{d} of {d} answers are not Chrome's\n", .{ wrong, asked });
        return error.TestUnexpectedResult;
    }
}

fn tooLarge(answer: []const u8) bool {
    const x = std.mem.indexOfScalar(u8, answer, 'x') orelse return false;
    const width = std.fmt.parseInt(u64, answer[0..x], 10) catch return false;
    const height = std.fmt.parseInt(u64, answer[x + 1 ..], 10) catch return false;
    return width > limits.max_dimension or height > limits.max_dimension or width * height > limits.max_pixels;
}

/// Fails its `fail_at`th allocation alone: what a decoder that goes on after a
/// failure would build on half-made state.
pub const FailOnce = struct {
    child: std.mem.Allocator,
    fail_at: usize,
    index: usize = 0,

    pub fn allocator(self: *FailOnce) std.mem.Allocator {
        return .{ .ptr = self, .vtable = &.{ .alloc = alloc, .resize = resize, .remap = remap, .free = free } };
    }

    pub fn failed(self: *const FailOnce) bool {
        return self.index > self.fail_at;
    }

    fn alloc(context: *anyopaque, len: usize, alignment: std.mem.Alignment, return_address: usize) ?[*]u8 {
        const self: *FailOnce = @ptrCast(@alignCast(context));
        defer self.index += 1;
        if (self.index == self.fail_at) return null;
        return self.child.rawAlloc(len, alignment, return_address);
    }

    fn resize(context: *anyopaque, memory: []u8, alignment: std.mem.Alignment, len: usize, return_address: usize) bool {
        const self: *FailOnce = @ptrCast(@alignCast(context));
        return self.child.rawResize(memory, alignment, len, return_address);
    }

    fn remap(context: *anyopaque, memory: []u8, alignment: std.mem.Alignment, len: usize, return_address: usize) ?[*]u8 {
        const self: *FailOnce = @ptrCast(@alignCast(context));
        return self.child.rawRemap(memory, alignment, len, return_address);
    }

    fn free(context: *anyopaque, memory: []u8, alignment: std.mem.Alignment, return_address: usize) void {
        const self: *FailOnce = @ptrCast(@alignCast(context));
        self.child.rawFree(memory, alignment, return_address);
    }
};

/// Every allocation of a decode of `bytes` fails in turn, once alone and once
/// with all that follow: the answer is OutOfMemory each time, and nothing is
/// left. Returns how many allocations a whole decode makes.
pub fn sweepAllocations(format: Format, bytes: []const u8) !usize {
    var at: usize = 0;
    while (true) : (at += 1) {
        var once: FailOnce = .{ .child = testing.allocator, .fail_at = at };
        if (format.decode(once.allocator(), bytes, limits)) |image| {
            testing.allocator.free(image.pixels.slice());
            if (!once.failed()) break;
            std.debug.print("a decode went on after its allocation {d} had failed\n", .{at});
            return error.TestUnexpectedResult;
        } else |err| try testing.expectEqual(error.OutOfMemory, err);
        var all: testing.FailingAllocator = .init(testing.allocator, .{ .fail_index = at });
        if (format.decode(all.allocator(), bytes, limits)) |image| {
            testing.allocator.free(image.pixels.slice());
            // A block may grow where it stands, by what was in the memory before, and
            // then this decode asked for one less.
            try testing.expect(!all.has_induced_failure);
        } else |err| try testing.expectEqual(error.OutOfMemory, err);
    }
    return at;
}

/// `count` mutations of the fixtures `names`, each held to `expectSound`: cuts,
/// turned bits, bytes set to what lengths and counts go wrong at, pieces taken
/// out, doubled or carried over from another fixture. A failure names the
/// seed's turn, and `testing.random_seed` is printed by the runner.
pub fn mutate(format: Format, names: []const []const u8, count: usize) !void {
    var files: [64][]u8 = undefined;
    for (names, 0..) |name, i| files[i] = try format.read(name);
    defer for (files[0..names.len]) |file| testing.allocator.free(file);
    const became = try mutateFiles(format, files[0..names.len], count, testing.random_seed);
    // Mutations that never reach the pixels, or never go wrong there, are no test.
    if (@min(became.whole, became.damaged, became.refused) >= count / 20) return;
    std.debug.print("of {d} mutations {d} were drawn whole, {d} were damaged and {d} no picture\n", .{ count, became.whole, became.damaged, became.refused });
    return error.TestUnexpectedResult;
}

pub const Became = struct { whole: usize = 0, damaged: usize = 0, refused: usize = 0 };

pub fn mutateFiles(format: Format, files: []const []const u8, count: usize, seed: u64) !Became {
    var prng: std.Random.DefaultPrng = .init(seed);
    const random = prng.random();
    var bytes: std.ArrayList(u8) = .empty;
    defer bytes.deinit(testing.allocator);
    // No more memory than a picture of a small file needs: a damaged header may
    // say that it is large.
    const small: platform.ImageLimits = .{ .max_dimension = 1 << 12, .max_pixels = 1 << 18 };
    var became: Became = .{};
    for (0..count) |turn| {
        errdefer std.debug.print("mutation {d} of seed {d}\n", .{ turn, seed });
        bytes.clearRetainingCapacity();
        try bytes.appendSlice(testing.allocator, files[random.uintLessThan(usize, files.len)]);
        for (0..1 + random.uintLessThan(usize, 4)) |_| try change(random, &bytes, files);
        const counted = if (try expectSound(format, bytes.items, small)) |status| (if (status == .complete) &became.whole else &became.damaged) else &became.refused;
        counted.* += 1;
    }
    return became;
}

fn change(random: std.Random, bytes: *std.ArrayList(u8), files: []const []const u8) !void {
    const list = bytes.items;
    if (list.len < 32) return;
    // Half of all changes are where the headers are.
    const at = random.uintLessThan(usize, if (random.boolean()) @min(list.len, 80) else list.len);
    switch (random.uintLessThan(u8, 10)) {
        0, 1, 2 => list[at] ^= @as(u8, 1) << random.uintLessThan(u3, 7),
        3 => list[at] = random.int(u8),
        4 => list[at] = ([_]u8{ 0, 1, 0x7f, 0x80, 0xff })[random.uintLessThan(usize, 5)],
        5 => {
            const value = ([_]u32{ 0, 1, 0x7fff_ffff, 0x8000_0000, 0xffff_ffff, 0xffff_fff7, @intCast(list.len) })[random.uintLessThan(usize, 7)];
            const four = std.mem.toBytes(if (random.boolean()) std.mem.nativeToLittle(u32, value) else std.mem.nativeToBig(u32, value));
            for (four, 0..) |byte, i| if (at + i < list.len) {
                list[at + i] = byte;
            };
        },
        6 => bytes.shrinkRetainingCapacity(at),
        7 => {
            const len = random.uintAtMost(usize, @min(64, list.len - at));
            try bytes.replaceRange(testing.allocator, at, len, &.{});
        },
        8 => {
            const len = random.uintAtMost(usize, @min(64, list.len - at));
            const copy = try testing.allocator.dupe(u8, list[at..][0..len]);
            defer testing.allocator.free(copy);
            try bytes.insertSlice(testing.allocator, at, copy);
        },
        else => {
            const other = files[random.uintLessThan(usize, files.len)];
            const from = random.uintLessThan(usize, other.len);
            const len = random.uintAtMost(usize, @min(64, other.len - from));
            try bytes.insertSlice(testing.allocator, at, other[from..][0..len]);
        },
    }
}
