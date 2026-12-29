//! What a picture says of itself in Exif data that a browser goes by: how it is to be turned, and how large it is meant to be seen.
//! The data is a TIFF file (TIFF 6.0 section 2), in a JPEG's APP1 marker and in a PNG's eXIf chunk.

const std = @import("std");
const invariant = @import("invariant");

pub const Said = struct {
    /// TIFF 6.0's Orientation: 1 is not turned, 5 to 8 lie on their side.
    orientation: u8 = 1,
    /// HTML 4.8.4.3.12's "preferred density-corrected dimensions", of the picture as it is stored; null where it has none.
    size: ?[2]u32 = null,
};

/// What `data` says of a picture that is `width` by `height` pixels in its file.
pub fn read(data: []const u8, width: u32, height: u32) Said {
    var said: Said = .{};
    const file = File.of(data) orelse return said;
    // Of two resolutions that are no whole numbers each is a numerator over a denominator.
    var resolutions: [2]?f64 = .{ null, null };
    var unit: ?u32 = null;
    var details: ?u32 = null;
    var turned = false;
    var entries = file.directory(file.first) orelse return said;
    while (entries.next()) |entry| switch (entry.tag) {
        0x112 => if (!turned) if (entry.number()) |value| if (value >= 1 and value <= 8) {
            said.orientation = @intCast(value);
            turned = true;
        },
        0x11a => resolutions[0] = entry.quotient(),
        0x11b => resolutions[1] = entry.quotient(),
        0x128 => unit = entry.number(),
        0x8769 => details = entry.number(),
        else => {},
    };
    // "If any of dimX, dimY, resX, resY ... or resUnit is not 2 (inch), then return."
    if (unit != 2) return said;
    var dimensions: [2]?u32 = .{ null, null };
    entries = file.directory(details orelse return said) orelse return said;
    while (entries.next()) |entry| switch (entry.tag) {
        0xa002 => dimensions[0] = entry.number(),
        0xa003 => dimensions[1] = entry.number(),
        else => {},
    };
    var size: [2]u32 = undefined;
    for (&size, dimensions, resolutions, [2]u32{ width, height }) |*to, dimension, resolution, pixels| {
        // The size by the resolution has to be the one that the file says beside it: many a camera writes a resolution that means nothing.
        const dots = resolution orelse return said;
        if (!(dots > 0)) return said;
        const by_resolution = @round(@as(f64, @floatFromInt(pixels)) * 72 / dots);
        to.* = dimension orelse return said;
        if (to.* == 0 or by_resolution != @as(f64, @floatFromInt(to.*))) return said;
    }
    said.size = size;
    return said;
}

const File = struct {
    data: []const u8,
    order: std.builtin.Endian,
    first: u32,

    fn of(data: []const u8) ?File {
        if (data.len < 8) return null;
        const order: std.builtin.Endian = if (std.mem.startsWith(u8, data, "II*\x00")) .little else if (std.mem.startsWith(u8, data, "MM\x00*")) .big else return null;
        return .{ .data = data, .order = order, .first = std.mem.readInt(u32, data[4..8], order) };
    }

    fn directory(self: *const File, from: u32) ?Entries {
        if (from > self.data.len or self.data.len - from < 2) return null;
        const entries = self.data[from + 2 ..];
        return .{ .file = self, .entries = entries[0 .. 12 * @min(std.mem.readInt(u16, self.data[from..][0..2], self.order), entries.len / 12)] };
    }
};

const Entries = struct {
    file: *const File,
    entries: []const u8,

    fn next(self: *Entries) ?Entry {
        if (self.entries.len == 0) return null;
        defer self.entries = self.entries[12..];
        return .{ .file = self.file, .tag = std.mem.readInt(u16, self.entries[0..2], self.file.order), .bytes = self.entries[0..12] };
    }
};

const Entry = struct {
    file: *const File,
    tag: u16,
    bytes: *const [12]u8,

    fn has(self: Entry, kind: u16) bool {
        return std.mem.readInt(u16, self.bytes[2..4], self.file.order) == kind and std.mem.readInt(u32, self.bytes[4..8], self.file.order) == 1;
    }

    /// Its value where that is one SHORT or one LONG.
    fn number(self: Entry) ?u32 {
        if (self.has(3)) return std.mem.readInt(u16, self.bytes[8..10], self.file.order);
        return if (self.has(4)) std.mem.readInt(u32, self.bytes[8..12], self.file.order) else null;
    }

    /// ... and where it is one RATIONAL.
    fn quotient(self: Entry) ?f64 {
        if (!self.has(5)) return null;
        const at = std.mem.readInt(u32, self.bytes[8..12], self.file.order);
        const data = self.file.data;
        if (at > data.len or data.len - at < 8) return null;
        const parts: [2]f64 = .{ @floatFromInt(std.mem.readInt(u32, data[at..][0..4], self.file.order)), @floatFromInt(std.mem.readInt(u32, data[at + 4 ..][0..4], self.file.order)) };
        return if (parts[1] == 0) null else parts[0] / parts[1];
    }
};

/// A file with `count` entries in its first directory and the two of the size in the next.
fn written(comptime order: std.builtin.Endian, orientation: u16, resolution: [2]u32, unit: u16, size: [2]u32) [142]u8 {
    var out: [142]u8 = @splat(0);
    var writer: std.Io.Writer = .fixed(&out);
    const put = struct {
        fn entry(to: *std.Io.Writer, tag: u16, kind: u16, value: u32) !void {
            try to.writeInt(u16, tag, order);
            try to.writeInt(u16, kind, order);
            try to.writeInt(u32, 1, order);
            if (kind == 3) {
                try to.writeInt(u16, @intCast(value), order);
                try to.writeInt(u16, 0, order);
            } else try to.writeInt(u32, value, order);
        }
    };
    (struct {
        fn all(to: *std.Io.Writer, turn: u16, dots: [2]u32, in: u16, dimensions: [2]u32) !void {
            try to.writeAll(if (order == .little) "II*\x00" else "MM\x00*");
            try to.writeInt(u32, 8, order);
            try to.writeInt(u16, 5, order);
            try put.entry(to, 0x112, 3, turn);
            try put.entry(to, 0x11a, 5, 126);
            try put.entry(to, 0x11b, 5, 134);
            try put.entry(to, 0x128, 3, in);
            try put.entry(to, 0x8769, 4, 74);
            try to.writeInt(u32, 0, order);
            try to.writeInt(u16, 2, order);
            try put.entry(to, 0xa002, 4, dimensions[0]);
            try put.entry(to, 0xa003, 3, dimensions[1]);
            _ = try to.splatByte(0, 126 - to.end);
            for (dots) |per_inch| {
                try to.writeInt(u32, per_inch * 10, order);
                try to.writeInt(u32, 10, order);
            }
        }
    }).all(&writer, orientation, resolution, unit, size) catch invariant.fail(@src(), "the room is as large as what is written");
    return out;
}

test "Exif data: the size that a picture is meant to have, where its resolution says the same" {
    const expect = std.testing.expectEqual;
    inline for (.{ .little, .big }) |order| {
        try expect(Said{ .orientation = 6, .size = .{ 50, 25 } }, read(&written(order, 6, .{ 144, 288 }, 2, .{ 50, 25 }), 100, 100));
        // Another size than the resolution makes, dots per centimeter, and a value that turns nothing.
        try expect(Said{ .orientation = 3 }, read(&written(order, 3, .{ 144, 144 }, 2, .{ 50, 49 }), 100, 100));
        try expect(Said{}, read(&written(order, 1, .{ 144, 144 }, 3, .{ 50, 50 }), 100, 100));
        try expect(Said{}, read(&written(order, 9, .{ 0, 144 }, 2, .{ 50, 50 }), 100, 100));
    }
    // Every file that ends early says less, or nothing.
    const whole = written(.little, 8, .{ 144, 144 }, 2, .{ 50, 50 });
    for (0..whole.len) |length| _ = read(whole[0..length], 100, 100);
    try expect(Said{}, read("", 1, 1));
    try expect(Said{}, read("II*\x00\xff\xff\xff\xff", 1, 1));
}
