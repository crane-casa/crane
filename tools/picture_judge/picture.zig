//! A picture as the judge has it: red, green, blue and alpha of each pixel, rows top down; and the PNG files that browsers write of one.

const std = @import("std");
const png = @import("png_writer");
const Allocator = std.mem.Allocator;

pub const ReadError = error{ OutOfMemory, NoPicture };

pub const Picture = struct {
    width: u32,
    height: u32,
    pixels: []u8,

    /// A white one.
    pub fn init(allocator: Allocator, width: u32, height: u32) Allocator.Error!Picture {
        const pixels = try allocator.alloc(u8, @as(usize, width) * height * 4);
        @memset(pixels, 255);
        return .{ .width = width, .height = height, .pixels = pixels };
    }

    pub fn deinit(self: *Picture, allocator: Allocator) void {
        allocator.free(self.pixels);
        self.* = undefined;
    }

    pub fn set(self: *Picture, x: usize, y: usize, color: [3]u8) void {
        self.pixels[(y * self.width + x) * 4 ..][0..4].* = color ++ .{255};
    }

    /// Its PNG file, the caller's.
    pub fn encode(self: *const Picture, allocator: Allocator) png.Error![]u8 {
        return png.encode(allocator, self.width, self.height, &.{ .whole = self.pixels }, null);
    }

    /// The picture of a PNG file: 8 bits to a part, grey or in colours, with an alpha or without, or of a palette; not interlaced. That is all that the browsers write. What is see-through is
    /// on white.
    pub fn read(allocator: Allocator, file: []const u8) ReadError!Picture {
        if (file.len < 8 or !std.mem.eql(u8, file[0..8], "\x89PNG\r\n\x1a\n")) return error.NoPicture;
        var data: std.ArrayList(u8) = .empty;
        defer data.deinit(allocator);
        var width: u32 = 0;
        var height: u32 = 0;
        var kind: u8 = 0;
        var palette: []const u8 = "";
        var clear: []const u8 = "";
        var at: usize = 8;
        while (at + 12 <= file.len) {
            const len = std.mem.readInt(u32, file[at..][0..4], .big);
            if (len > file.len - at - 12) return error.NoPicture;
            const name = file[at + 4 ..][0..4];
            const body = file[at + 8 ..][0..len];
            at += 12 + len;
            if (std.mem.eql(u8, name, "IHDR")) {
                if (len != 13 or body[8] != 8 or body[12] != 0) return error.NoPicture;
                width = std.mem.readInt(u32, body[0..4], .big);
                height = std.mem.readInt(u32, body[4..8], .big);
                kind = body[9];
            } else if (std.mem.eql(u8, name, "PLTE")) {
                palette = body;
            } else if (std.mem.eql(u8, name, "tRNS")) {
                clear = body;
            } else if (std.mem.eql(u8, name, "IDAT")) {
                try data.appendSlice(allocator, body);
            } else if (std.mem.eql(u8, name, "IEND")) break;
        }
        const parts: usize = switch (kind) {
            0, 3 => 1,
            2 => 3,
            4 => 2,
            6 => 4,
            else => return error.NoPicture,
        };
        // (A page a hundred screens long is under this.)
        if (width == 0 or height == 0 or @as(u64, width) * height > 1 << 28) return error.NoPicture;
        const stride = width * parts;
        const rows = try allocator.alloc(u8, (stride + 1) * height);
        defer allocator.free(rows);
        const window = try allocator.alloc(u8, std.compress.flate.max_window_len);
        defer allocator.free(window);
        var in: std.Io.Reader = .fixed(data.items);
        var inflate: std.compress.flate.Decompress = .init(&in, .zlib, window);
        inflate.reader.readSliceAll(rows) catch return error.NoPicture;
        var out: Picture = try .init(allocator, width, height);
        errdefer out.deinit(allocator);
        var above: []const u8 = &.{};
        for (0..height) |y| {
            const row = rows[y * (stride + 1) ..][0 .. stride + 1];
            const own = row[1..];
            for (own, 0..) |*byte, i| {
                const a: i32 = if (i >= parts) own[i - parts] else 0;
                const b: i32 = if (y > 0) above[i] else 0;
                const c: i32 = if (y > 0 and i >= parts) above[i - parts] else 0;
                byte.* +%= @intCast(switch (row[0]) {
                    0 => 0,
                    1 => a,
                    2 => b,
                    3 => @divFloor(a + b, 2),
                    4 => blk: {
                        const p = a + b - c;
                        const pa = @abs(p - a);
                        const pb = @abs(p - b);
                        const pc = @abs(p - c);
                        break :blk if (pa <= pb and pa <= pc) a else if (pb <= pc) b else c;
                    },
                    else => return error.NoPicture,
                });
            }
            above = own;
            for (0..width) |x| {
                const p = own[x * parts ..][0..parts];
                const color: [4]u8 = switch (kind) {
                    0 => .{ p[0], p[0], p[0], 255 },
                    2 => .{ p[0], p[1], p[2], 255 },
                    4 => .{ p[0], p[0], p[0], p[1] },
                    6 => .{ p[0], p[1], p[2], p[3] },
                    else => blk: {
                        if (@as(usize, p[0]) * 3 + 3 > palette.len) return error.NoPicture;
                        const c = palette[@as(usize, p[0]) * 3 ..][0..3];
                        break :blk .{ c[0], c[1], c[2], if (p[0] < clear.len) clear[p[0]] else 255 };
                    },
                };
                var white: [3]u8 = undefined;
                for (color[0..3], &white) |part, *to| to.* = @intCast((@as(u32, part) * color[3] + 255 * (255 - @as(u32, color[3])) + 127) / 255);
                out.set(x, y, white);
            }
        }
        return out;
    }
};

test "a picture that was written is read as it was, and one that is cut off is none" {
    const testing = std.testing;
    var prng: std.Random.DefaultPrng = .init(testing.random_seed);
    var one: Picture = try .init(testing.allocator, 33, 21);
    defer one.deinit(testing.allocator);
    // Rows of every kind, so that every filter is taken.
    for (0..21) |y| for (0..33) |x| one.set(x, y, switch (y % 4) {
        0 => .{ @intCast(x), @intCast(2 * x), 7 },
        1 => .{ @intCast(5 * y), 0, @intCast(x) },
        2 => .{ prng.random().int(u8), prng.random().int(u8), prng.random().int(u8) },
        else => .{ 200, 100, 50 },
    });
    const file = try one.encode(testing.allocator);
    defer testing.allocator.free(file);
    var again: Picture = try .read(testing.allocator, file);
    defer again.deinit(testing.allocator);
    try testing.expectEqual(one.width, again.width);
    try testing.expectEqualSlices(u8, one.pixels, again.pixels);
    for ([_]usize{ 0, 7, 20, 60, file.len / 2 }) |len| try testing.expectError(error.NoPicture, Picture.read(testing.allocator, file[0..len]));
}

test "half see-through on white" {
    const testing = std.testing;
    const file = try png.encode(testing.allocator, 1, 1, &.{ .whole = &.{ 255, 0, 0, 128 } }, null);
    defer testing.allocator.free(file);
    var one: Picture = try .read(testing.allocator, file);
    defer one.deinit(testing.allocator);
    try testing.expectEqualSlices(u8, &.{ 255, 127, 127, 255 }, one.pixels);
}
