//! A display list as bytes: for another process, for a file, for a test. Its head, its tables one after the other as they are in memory, what is said of each picture
//! and each font, and then their bytes. Who reads one reads the tables in place.
//!
//! It is for two programs of one build, or for a test: the head names the version of the format, and one of another version is not read. All of it comes from a
//! stranger where a page's process wrote it, so nothing is believed: lengths first, then `check`.

const std = @import("std");
const builtin = @import("builtin");
const root = @import("root.zig");
const Owned = @import("builder.zig").Owned;
const Allocator = std.mem.Allocator;
const List = root.List;

/// A number to raise with every change of root.zig's tables.
pub const version = 2;

const magic = [8]u8{ 'C', 'r', 'a', 'n', 'e', 'D', 'L', version };

const table_names = @typeInfo(root.Tables).@"struct".field_names;

const Head = extern struct {
    magic: [8]u8 = magic,
    /// Of the whole.
    length: u64,
    size: root.Point,
    main: root.Range,
    title: root.Range,
    language: root.Range,
    images: u32,
    fonts: u32,
    counts: [table_names.len]u32,
    /// (To eight bytes.)
    rest: [(table_names.len) % 2]u32 = @splat(0),
};

const ImageHead = extern struct {
    width: u32,
    height: u32,
    is_opaque: u32,
    encoding: root.Encoding,
    pixels: u64,
    encoded: u64,
};

const FontHead = extern struct {
    face: u32,
    axes: root.Range,
    rest: u32 = 0,
    key: u64,
    data: u64,
};

pub const ReadError = error{ OutOfMemory, BadList };

comptime {
    // A number is written as it stands.
    if (builtin.cpu.arch.endian() != .little) @compileError("a display list's file is little-endian");
    // No table has bytes between its entries, or in them, that nobody has set.
    for (table_names) |name| if (hasGap(std.meta.Elem(@FieldType(root.Tables, name)))) @compileError("a gap in " ++ name);
    for (.{ Head, ImageHead, FontHead }) |T| if (hasGap(T)) @compileError("a gap in a head");
}

fn hasGap(comptime T: type) bool {
    const info = switch (@typeInfo(T)) {
        .@"struct" => |info| info,
        else => return false,
    };
    if (info.layout == .@"packed") return false;
    var size: usize = 0;
    for (info.field_names) |name| {
        const Field = @FieldType(T, name);
        if (hasGap(Field)) return true;
        size += @sizeOf(Field);
    }
    return size != @sizeOf(T);
}

/// How many bytes `write` writes of `list`.
pub fn lengthOf(list: *const List) u64 {
    var out: u64 = @sizeOf(Head);
    inline for (table_names) |name| out += whole(std.mem.sliceAsBytes(@field(list.tables, name)).len);
    out += list.images.len * @sizeOf(ImageHead) + list.fonts.len * @sizeOf(FontHead);
    for (list.images) |*image| out += whole(image.pixels.len) + whole(image.encoded.len);
    for (list.fonts) |*font| out += whole(font.data.len);
    return out;
}

/// `list`, which is a good one, as bytes.
pub fn write(list: *const List, out: *std.Io.Writer) std.Io.Writer.Error!void {
    var head: Head = .{
        .length = lengthOf(list),
        .size = list.size,
        .main = list.main,
        .title = list.title,
        .language = list.language,
        .images = @intCast(list.images.len),
        .fonts = @intCast(list.fonts.len),
        .counts = undefined,
    };
    inline for (table_names, &head.counts) |name, *n| n.* = @intCast(@field(list.tables, name).len);
    try out.writeAll(std.mem.asBytes(&head));
    inline for (table_names) |name| try writeWhole(out, std.mem.sliceAsBytes(@field(list.tables, name)));
    for (list.images) |*image| try out.writeAll(std.mem.asBytes(&ImageHead{
        .width = image.width,
        .height = image.height,
        .is_opaque = @intFromBool(image.is_opaque),
        .encoding = image.encoding,
        .pixels = image.pixels.len,
        .encoded = image.encoded.len,
    }));
    for (list.fonts) |*font| try out.writeAll(std.mem.asBytes(&FontHead{ .face = font.face, .axes = font.axes, .key = font.key, .data = font.data.len }));
    for (list.images) |*image| {
        try writeWhole(out, image.pixels);
        try writeWhole(out, image.encoded);
    }
    for (list.fonts) |*font| try writeWhole(out, font.data);
}

/// Every part begins at a whole number of eight bytes.
fn whole(len: u64) u64 {
    return (len + 7) & ~@as(u64, 7);
}

fn writeWhole(out: *std.Io.Writer, bytes: []const u8) std.Io.Writer.Error!void {
    try out.writeAll(bytes);
    try out.splatByteAll(0, @intCast(whole(bytes.len) - bytes.len));
}

/// The list that `bytes` are, which stands in them: they are the list's from here on, and `allocator`'s, unless this fails.
pub fn read(allocator: Allocator, bytes: []align(8) const u8) ReadError!Owned {
    var in: Input = .{ .bytes = bytes };
    const head = (try in.some(Head, 1))[0];
    if (!std.mem.eql(u8, &head.magic, &magic) or head.length != bytes.len) return error.BadList;
    var list: List = .{ .size = head.size, .main = head.main, .title = head.title, .language = head.language };
    inline for (table_names, head.counts) |name, n| @field(list.tables, name) = try in.some(std.meta.Elem(@FieldType(root.Tables, name)), n);
    const image_heads = try in.some(ImageHead, head.images);
    const font_heads = try in.some(FontHead, head.fonts);
    const images = try allocator.alloc(root.Image, image_heads.len);
    errdefer allocator.free(images);
    for (images, image_heads) |*image, *said| image.* = .{
        .width = said.width,
        .height = said.height,
        .is_opaque = said.is_opaque != 0,
        .encoding = said.encoding,
        .pixels = try in.some(u8, said.pixels),
        .encoded = try in.some(u8, said.encoded),
    };
    const fonts = try allocator.alloc(root.Font, font_heads.len);
    errdefer allocator.free(fonts);
    for (fonts, font_heads) |*font, *said| font.* = .{ .face = said.face, .axes = said.axes, .key = said.key, .data = try in.some(u8, said.data) };
    if (in.at != bytes.len) return error.BadList;
    list.images = images;
    list.fonts = fonts;
    try root.check(&list);
    return .{ .list = list, .allocator = allocator, .bytes = bytes };
}

const Input = struct {
    bytes: []align(8) const u8,
    at: usize = 0,

    fn some(self: *Input, comptime T: type, n: u64) error{BadList}![]const T {
        const len = std.math.mul(u64, n, @sizeOf(T)) catch return error.BadList;
        const left = self.bytes.len - self.at;
        // (Asked first: `whole` of the largest number would begin anew.)
        if (len > left or whole(len) > left) return error.BadList;
        const start = self.at;
        self.at += @intCast(whole(len));
        const from: [*]const T = @ptrCast(@alignCast(self.bytes.ptr + start));
        return from[0..@intCast(n)];
    }
};

/// Room for `len` bytes of a file, where `read` can have its numbers in place; the caller frees it.
pub fn roomFor(allocator: Allocator, len: usize) Allocator.Error![]align(8) u8 {
    const memory = allocator.rawAlloc(len, .@"8", @returnAddress()) orelse return error.OutOfMemory;
    return @alignCast(memory[0..len]);
}

const testing = std.testing;

fn bytesOf(allocator: Allocator, list: *const List) ![]align(8) u8 {
    const bytes = try roomFor(allocator, @intCast(lengthOf(list)));
    errdefer allocator.free(bytes);
    var out: std.Io.Writer = .fixed(bytes);
    try write(list, &out);
    try testing.expectEqual(bytes.len, out.end);
    return bytes;
}

test "every list made by hand is the same once it was written and read" {
    const allocator = testing.allocator;
    for (root.samples.all) |sample| {
        var made = try sample.make(allocator);
        defer made.deinit();
        const bytes = try bytesOf(allocator, &made.list);
        var again = read(allocator, bytes) catch |err| {
            allocator.free(bytes);
            return err;
        };
        defer again.deinit();
        inline for (table_names) |name| try testing.expectEqualSlices(u8, std.mem.sliceAsBytes(@field(made.list.tables, name)), std.mem.sliceAsBytes(@field(again.list.tables, name)));
        for (made.list.images, again.list.images) |a, b| try testing.expectEqualDeep(a, b);
        for (made.list.fonts, again.list.fonts) |a, b| try testing.expectEqualDeep(a, b);
        // And its lines are.
        const lines = .{ try linesOf(allocator, &made.list), try linesOf(allocator, &again.list) };
        defer inline for (lines) |text| allocator.free(text);
        try testing.expectEqualStrings(lines[0], lines[1]);
    }
}

fn linesOf(allocator: Allocator, list: *const List) ![]u8 {
    var out: std.Io.Writer.Allocating = .init(allocator);
    defer out.deinit();
    try root.write(list, &out.writer);
    return out.toOwnedSlice();
}

test "a file with any of its bytes wrong is refused, or is a good list; one that is too short or too long is refused" {
    const allocator = testing.allocator;
    var prng: std.Random.DefaultPrng = .init(testing.random_seed);
    const random = prng.random();
    for (root.samples.all) |sample| {
        var made = try sample.make(allocator);
        defer made.deinit();
        const right = try bytesOf(allocator, &made.list);
        defer allocator.free(right);
        const bytes = try roomFor(allocator, right.len + 8);
        defer allocator.free(bytes);
        @memcpy(bytes[0..right.len], right);
        @memset(bytes[right.len..], 0);
        try testing.expectError(error.BadList, read(allocator, bytes));
        for (0..200) |_| {
            const short = random.uintLessThan(usize, right.len);
            try testing.expectError(error.BadList, read(allocator, bytes[0..short]));
        }
        for (0..2000) |_| {
            // One to three bytes, more often in the head and the tables than in a picture.
            const n = random.intRangeAtMost(usize, 1, 3);
            for (0..n) |_| bytes[random.uintLessThan(usize, if (random.boolean()) @min(right.len, 1024) else right.len)] = random.int(u8);
            if (read(allocator, bytes[0..right.len])) |again| {
                // A good list: who reads all of it steps nowhere wrong.
                const text = try linesOf(allocator, &again.list);
                allocator.free(text);
                allocator.free(again.list.images);
                allocator.free(again.list.fonts);
            } else |err| try testing.expectEqual(error.BadList, err);
            @memcpy(bytes[0..right.len], right);
        }
    }
}
