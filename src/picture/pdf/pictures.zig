//! Pictures as image objects (ISO 32000-2, 8.9): the colours, and how much of each pixel is there as a second one beside it. Each picture of a list goes in once, however often it is
//! drawn, whole: a part of it is seen through a clip.

const std = @import("std");
const dropping = @import("dropping");
const dl = @import("display_list");
const files = @import("file.zig");
const shapes = @import("shapes.zig");
const jpeg = @import("jpeg.zig");
const documents = @import("document.zig");
const Player = @import("player.zig").Player;
const Allocator = std.mem.Allocator;
const Matrix = shapes.Matrix;
const Text = files.Text;
const Ref = files.Ref;
const Error = files.Error;

/// Those of a document that are in it already.
pub const Pictures = struct {
    allocator: Allocator,
    known: std.AutoHashMapUnmanaged(Key, Ref) = .empty,
    /// Those that were made here or are in a list more than once, by what is on them: a shadow on each sheet, say, of what stands there on every one. So much of what was used last is remembered, and
    /// compared byte for byte: a sum says only where to look.
    same: std.ArrayList(Same) = .empty,
    bytes: usize = 0,
    clock: u64 = 0,

    const most_bytes = 64 << 20;
    const most = 1024;

    const Key = struct { pixels: usize, width: u32, height: u32, is_smooth: bool, times: u32 };

    /// `kind`: what the bytes are, its pixels or the file of it.
    const Same = struct { sum: u64, data: []u8, width: u32, height: u32, is_smooth: bool, kind: dl.Encoding, ref: Ref, used: u64 };

    pub fn init(allocator: Allocator) Pictures {
        return .{ .allocator = allocator };
    }

    pub fn deinit(self: *Pictures) void {
        self.known.deinit(self.allocator);
        for (self.same.items) |own| self.allocator.free(own.data);
        self.same.deinit(self.allocator);
        self.* = undefined;
    }

    /// The lists are let go of: other pixels may be where theirs were.
    pub fn forget(self: *Pictures) void {
        dropping.all(&self.known);
    }

    const What = struct { data: []const u8, width: u32, height: u32, is_smooth: bool, kind: dl.Encoding };

    fn sumOf(what: *const What) u64 {
        return std.hash.Wyhash.hash(0, what.data);
    }

    fn find(self: *Pictures, what: *const What, sum: u64) ?Ref {
        self.clock += 1;
        for (self.same.items) |*own| if (own.sum == sum and own.width == what.width and own.height == what.height and own.is_smooth == what.is_smooth and own.kind == what.kind and std.mem.eql(u8, own.data, what.data)) {
            own.used = self.clock;
            return own.ref;
        };
        return null;
    }

    fn remember(self: *Pictures, what: *const What, sum: u64, ref: Ref) Allocator.Error!void {
        if (what.data.len > most_bytes) return;
        while (self.same.items.len == most or self.bytes + what.data.len > most_bytes) {
            var oldest: usize = 0;
            for (self.same.items, 0..) |*own, i| if (own.used < self.same.items[oldest].used) {
                oldest = i;
            };
            const gone = self.same.swapRemove(oldest);
            self.bytes -= gone.data.len;
            self.allocator.free(gone.data);
        }
        try self.same.ensureUnusedCapacity(self.allocator, 1);
        self.same.appendAssumeCapacity(.{ .sum = sum, .data = try self.allocator.dupe(u8, what.data), .width = what.width, .height = what.height, .is_smooth = what.is_smooth, .kind = what.kind, .ref = ref, .used = self.clock });
        self.bytes += what.data.len;
    }

    /// Draws `image`, whose own part goes from the unit square, y down, through `to`; the path that the player has made is where that is.
    pub fn draw(self: *Pictures, player: *Player, image: *const dl.DrawImage, to: Matrix) Error!void {
        const own = &player.list.images[image.image];
        if (own.width == 0 or own.height == 0) return;
        const is_smooth = image.sampling != .nearest;
        const key: Key = .{ .pixels = @intFromPtr(own.pixels.ptr), .width = own.width, .height = own.height, .is_smooth = is_smooth, .times = if (is_smooth) 1 else timesFor(own, image, to) };
        const ref = self.known.get(key) orelse made: {
            try self.known.ensureUnusedCapacity(self.allocator, 1);
            const ref = if (key.times > 1) try addLarger(player.doc, own, key.times) else try add(player.doc, own, is_smooth);
            self.known.putAssumeCapacity(key, ref);
            break :made ref;
        };
        const width: f64 = @floatFromInt(own.width);
        const height: f64 = @floatFromInt(own.height);
        const s = image.source;
        // All of the picture, where its part is in the unit square; and PDF has a picture's first row at 1.
        const whole = to.multiply(.{ .a = width / s.width, .d = -height / s.height, .e = -s.x / @as(f64, s.width), .f = (height - s.y) / s.height });
        const is_part = s.x > 0 or s.y > 0 or s.x + s.width < width or s.y + s.height < height;
        const content = player.content;
        if (is_part) try content.clip(player.path.bytes.items, .nonzero);
        try player.doc.setState(content, image.opacity, .Normal, null);
        try put(player, ref, whole);
        if (is_part) try content.unclip();
    }

    /// `ref` from the unit square, y up, through `to`.
    pub fn put(player: *Player, ref: Ref, to: Matrix) Error!void {
        const content = player.content;
        try content.save();
        try to.write(&content.text);
        try content.text.add("cm\n");
        try content.name(.object, ref);
        try content.text.add("Do\n");
        try content.restore();
    }
};

/// How many times as large a picture goes in whose pixels are to be seen as squares: some readers, Apple's for one, make every picture smooth that they enlarge. So wide are their edges.
fn timesFor(own: *const dl.Image, image: *const dl.DrawImage, to: Matrix) u32 {
    const across = std.math.hypot(to.a, to.b) / image.source.width;
    const down = std.math.hypot(to.c, to.d) / image.source.height;
    const scale = @max(across, down);
    if (!(scale > 1)) return 1;
    // As many as its pixels are wide in CSS pixels, so that at that size no edge is between two; else so many that none is wide.
    const wanted = @min(64, if (scale >= 8 and scale == @round(scale)) scale else @ceil(2 * scale));
    const most = @floor(@sqrt((4 << 20) / (@as(f64, @floatFromInt(own.width)) * @as(f64, @floatFromInt(own.height)))));
    return @intFromFloat(@max(1, @min(wanted, most)));
}

/// `image` with each pixel as so many beside one another and below.
fn addLarger(doc: *documents.Document, image: *const dl.Image, times: u32) Error!Ref {
    const four = std.mem.bytesAsSlice([4]u8, image.pixels);
    const width = image.width * times;
    const pixels = try doc.allocator.alloc([4]u8, four.len * times * times);
    defer doc.allocator.free(pixels);
    for (0..image.height) |y| {
        const rows = pixels[y * times * width ..][0 .. times * width];
        for (four[y * image.width ..][0..image.width], 0..) |p, x| @memset(rows[x * times ..][0..times], p);
        for (1..times) |n| @memcpy(rows[n * width ..][0..width], rows[0..width]);
    }
    return addPixels(doc, std.mem.sliceAsBytes(pixels), width, image.height * times, false);
}

fn add(doc: *documents.Document, image: *const dl.Image, is_smooth: bool) Error!Ref {
    if (image.encoding == .jpeg) if (jpeg.of(image.encoded, image.width, image.height)) |its| {
        const what: Pictures.What = .{ .data = image.encoded, .width = image.width, .height = image.height, .is_smooth = is_smooth, .kind = .jpeg };
        const sum = Pictures.sumOf(&what);
        if (doc.pictures.find(&what, sum)) |ref| return ref;
        const ref = try doc.file.reserve();
        const body = &doc.body;
        body.clear();
        try head(body, image.width, image.height, if (its.is_grey) "DeviceGray" else "DeviceRGB", is_smooth);
        try body.add("/Filter/DCTDecode");
        try doc.file.stream(ref, body.bytes.items, image.encoded, .none);
        try doc.pictures.remember(&what, sum, ref);
        return ref;
    };
    return addPixels(doc, image.pixels, image.width, image.height, is_smooth);
}

fn head(out: *Text, width: u32, height: u32, space: []const u8, is_smooth: bool) Allocator.Error!void {
    try out.print("/Type/XObject/Subtype/Image/Width {d}/Height {d}/ColorSpace/{s}/BitsPerComponent 8", .{ width, height, space });
    if (is_smooth) try out.add("/Interpolate true");
}

/// `width * height * 4` bytes, red, green, blue and alpha, not multiplied with it, as an image and, where it is see-through, its mask.
pub fn addPixels(doc: *documents.Document, pixels: []const u8, width: u32, height: u32, is_smooth: bool) Error!Ref {
    const what: Pictures.What = .{ .data = pixels, .width = width, .height = height, .is_smooth = is_smooth, .kind = .none };
    const sum = Pictures.sumOf(&what);
    if (doc.pictures.find(&what, sum)) |ref| return ref;
    const ref = try addNew(doc, pixels, width, height, is_smooth);
    try doc.pictures.remember(&what, sum, ref);
    return ref;
}

fn addNew(doc: *documents.Document, pixels: []const u8, width: u32, height: u32, is_smooth: bool) Error!Ref {
    const four = std.mem.bytesAsSlice([4]u8, pixels);
    var is_opaque = true;
    var is_grey = true;
    var has_empty = false;
    for (four) |p| {
        is_opaque = is_opaque and p[3] == 255;
        has_empty = has_empty or p[3] == 0;
        is_grey = is_grey and (p[3] == 0 or p[0] == p[1] and p[1] == p[2]);
    }
    if (is_opaque) return addPart(doc, four, width, height, if (is_grey) .grey else .colors, null, is_smooth);
    const mask = try addPart(doc, four, width, height, .alpha, null, is_smooth);
    if (!has_empty) return addPart(doc, four, width, height, if (is_grey) .grey else .colors, mask, is_smooth);
    const seen = try doc.allocator.dupe([4]u8, four);
    defer doc.allocator.free(seen);
    try spread(doc.allocator, seen, width);
    return addPart(doc, seen, width, height, if (is_grey) .grey else .colors, mask, is_smooth);
}

/// Gives each pixel that cannot be seen the colour of one nearest to it that can. A reader mixes the colours of an image and its mask apart from one another (8.9.5.3 leaves to it how),
/// so what a pixel that is not there has for a colour is seen beside it: black, there was a grey line around each shadow.
fn spread(allocator: Allocator, pixels: [][4]u8, width: u32) Allocator.Error!void {
    const far = std.math.maxInt(u16);
    const steps = try allocator.alloc(u16, pixels.len);
    defer allocator.free(steps);
    for (steps, pixels) |*step, p| step.* = if (p[3] == 0) far else 0;
    // From the left and above, then from the right and below.
    for (0..pixels.len) |i| {
        if (i % width > 0) nearer(pixels, steps, i, i - 1);
        if (i >= width) nearer(pixels, steps, i, i - width);
    }
    var i = pixels.len;
    while (i > 0) {
        i -= 1;
        if (i % width < width - 1) nearer(pixels, steps, i, i + 1);
        if (i + width < pixels.len) nearer(pixels, steps, i, i + width);
    }
}

fn nearer(pixels: [][4]u8, steps: []u16, i: usize, other: usize) void {
    const step = steps[other] +| 1;
    if (step >= steps[i]) return;
    steps[i] = step;
    pixels[i][0..3].* = pixels[other][0..3].*;
}

const Part = enum {
    colors,
    grey,
    alpha,

    fn count(self: Part) usize {
        return if (self == .colors) 3 else 1;
    }
};

fn addPart(doc: *documents.Document, pixels: []const [4]u8, width: u32, height: u32, part: Part, mask: ?Ref, is_smooth: bool) Error!Ref {
    const allocator = doc.allocator;
    const count = part.count();
    const long = @as(usize, width) * count;
    const data = try allocator.alloc(u8, (long + 1) * height);
    defer allocator.free(data);
    // What stands above the first row: nothing.
    const rows = try allocator.alloc(u8, 2 * long);
    defer allocator.free(rows);
    var above = rows[0..long];
    var own = rows[long..];
    @memset(above, 0);
    for (0..height) |y| {
        for (pixels[y * width ..][0..width], 0..) |p, x| switch (part) {
            .colors => own[3 * x ..][0..3].* = p[0..3].*,
            .grey => own[x] = p[0],
            .alpha => own[x] = p[3],
        };
        filtered(data[y * (long + 1) ..][0 .. long + 1], own, above, count);
        std.mem.swap([]u8, &above, &own);
    }
    const ref = try doc.file.reserve();
    const body = &doc.body;
    body.clear();
    try head(body, width, height, if (part == .colors) "DeviceRGB" else "DeviceGray", is_smooth);
    // (7.4.4.4: 15, each row says itself how it is written.)
    try body.print("/DecodeParms<</Predictor 15/Colors {d}/Columns {d}>>", .{ count, width });
    if (mask) |its| try body.print("/SMask {d} 0 R", .{its});
    try doc.file.stream(ref, body.bytes.items, data, .pixels);
    return ref;
}

/// A row as PNG writes one: what is left of it when the pixel before it is taken away, or the one above, or neither, whichever has the smallest numbers. `data` begins with which.
fn filtered(data: []u8, own: []const u8, above: []const u8, count: usize) void {
    var sums: [3]usize = @splat(0);
    for (own, above, 0..) |byte, up, i| {
        const before = if (i < count) 0 else own[i - count];
        for (&sums, [_]u8{ byte, byte -% before, byte -% up }) |*sum, left| sum.* += @min(left, 0 -% left);
    }
    const which = std.mem.findMin(usize, &sums);
    data[0] = @intCast(which);
    for (data[1..], own, above, 0..) |*to, byte, up, i| to.* = byte -% switch (which) {
        0 => 0,
        1 => if (i < count) 0 else own[i - count],
        else => up,
    };
}

const testing = std.testing;

test "a pixel that cannot be seen has the colour of one beside it" {
    const none: [4]u8 = .{ 0, 0, 0, 0 };
    const red: [4]u8 = .{ 255, 0, 0, 9 };
    const blue: [4]u8 = .{ 0, 0, 255, 255 };
    var pixels = [_][4]u8{
        none, red,  none, none,
        none, none, none, none,
        none, none, none, blue,
    };
    try spread(testing.allocator, &pixels, 4);
    for (pixels, "rrrrrrrbrrbb", 0..) |p, wanted, i| {
        try testing.expectEqualSlices(u8, if (wanted == 'r') red[0..3] else blue[0..3], p[0..3]);
        try testing.expectEqual(@as(u8, switch (i) {
            1 => 9,
            11 => 255,
            else => 0,
        }), p[3]);
    }
}

test "a row is written as what is smallest of it" {
    var data: [7]u8 = undefined;
    filtered(&data, &.{ 10, 20, 11, 21, 12, 22 }, &.{ 200, 100, 90, 80, 70, 60 }, 2);
    try testing.expectEqualSlices(u8, &.{ 1, 10, 20, 1, 1, 1, 1 }, &data);
    filtered(&data, &.{ 10, 200, 11, 21, 120, 22 }, &.{ 10, 199, 11, 21, 120, 22 }, 2);
    try testing.expectEqualSlices(u8, &.{ 2, 0, 1, 0, 0, 0, 0 }, &data);
    filtered(&data, &.{ 0, 1, 0, 1, 0, 1 }, &.{ 100, 100, 100, 100, 100, 100 }, 1);
    try testing.expectEqualSlices(u8, &.{ 0, 0, 1, 0, 1, 0, 1 }, &data);
}
