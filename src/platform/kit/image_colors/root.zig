//! kit/image_colors: which colours the numbers of a picture are, and the same colours in the numbers that the rest of Crane counts with (GitHub #2011).
//!
//! A file says it by an ICC profile (ICC.1:2022), or by three numbers of ITU-T H.273 ("cicp"). Of a profile this reads what most are: three primaries and a curve for
//! each, or one curve for a grey picture ("matrix/TRC", ICC.1 F.3 and F.2), and the table that printers' and scanners' have (table.zig), which goes before the other where a
//! profile has both (8.10.2). The numbers of the two curves for light that is brighter than white (PQ and HLG) are taken for sRGB's: they want a tone mapping first.
//!
//! What comes out is sRGB, or Display P3 where a picture has colours that sRGB has no numbers for and the caller takes that (`platform.ImageLimits.colors`). A
//! picture that is one of the two already, as nearly all are that have a profile, keeps its numbers.
//!
//! The bytes are a stranger's: every place in them is checked, and one that is wrong anywhere is as if it were not there.

const std = @import("std");
const platform = @import("platform");
const tables = @import("table.zig");
const profile_bytes = @import("profile.zig");
const Table = tables.Table;

pub const Space = platform.ImageSpace;

/// What a file says of its colours.
pub const Said = union(enum) {
    nothing,
    /// A profile's bytes.
    icc: []const u8,
    /// H.273's codes for the primaries and the curve.
    cicp: struct { primaries: u8, transfer: u8 },

    /// Who finds it in a file of one format. What has to be put together for it is `arena`'s.
    pub const Finder = *const fn (arena: std.mem.Allocator, file: []const u8) error{OutOfMemory}!Said;
};

const Matrix = tables.Matrix;
const identity: Matrix = .{ .{ 1, 0, 0 }, .{ 0, 1, 0 }, .{ 0, 0, 1 } };

/// Linear light of Display P3 as linear light of sRGB, and back (CSS Color 4, 19: by D65 both).
const p3_to_srgb: Matrix = .{
    .{ 1.2249401762805598, -0.22494017628055996, 0 },
    .{ -0.042056954709688163, 1.0420569547096881, 0 },
    .{ -0.019637554590334432, -0.078636045550631889, 1.0982736001409663 },
};
const srgb_to_p3: Matrix = .{
    .{ 0.82246196871436230, 0.17753803128563775, 0 },
    .{ 0.033194198850961685, 0.96680580114903829, 0 },
    .{ 0.017082630721147118, 0.072397440663754797, 0.91051992861509815 },
};
const rec2020_to_srgb: Matrix = .{
    .{ 1.6604910021084345, -0.58764113878854951, -0.072849863319884883 },
    .{ -0.12455047452159074, 1.1328998971259603, -0.0083494226043694768 },
    .{ -0.018150763354905303, -0.10057889800800739, 1.1187296613629127 },
};
/// A profile's XYZ, which is by D50 (ICC.1 6.3.4.3), as linear light of sRGB: the inverse of what sRGB's own profile says.
const xyz_to_srgb: Matrix = .{
    .{ 3.1341864106, -1.6172090011, -0.4906940755 },
    .{ -0.9787484762, 1.9161300935, 0.0334334059 },
    .{ 0.0719639036, -0.2289938829, 1.4057538031 },
};

fn multiply(a: Matrix, b: Matrix) Matrix {
    var out: Matrix = undefined;
    for (0..3) |i| for (0..3) |j| {
        out[i][j] = a[i][0] * b[0][j] + a[i][1] * b[1][j] + a[i][2] * b[2][j];
    };
    return out;
}

/// A picture's colours: how much light each of its bytes is, and how much of the linear light of sRGB each of its three is.
const Colors = struct {
    light: [3][256]f64,
    matrix: Matrix,

    fn of(said: Said) ?Colors {
        return switch (said) {
            .nothing => null,
            .icc => |profile| ofProfile(profile) catch null,
            .cicp => |codes| .{
                // (`2`, unspecified, says nothing.)
                .matrix = switch (codes.primaries) {
                    1 => identity,
                    9 => rec2020_to_srgb,
                    12 => p3_to_srgb,
                    else => return null,
                },
                .light = @splat(lightOf(switch (codes.transfer) {
                    // BT.709's, .601's and .2020's curve is a camera's; what a screen makes of it is as near to sRGB's as makes no difference, and the browsers take it so.
                    1, 6, 14, 15, 13 => srgb_curve,
                    4 => .{ .function = .{ .g = 2.2 } },
                    5 => .{ .function = .{ .g = 2.8 } },
                    8 => .{ .function = .{ .g = 1 } },
                    else => return null,
                })),
            },
        };
    }
};

const srgb_curve: Curve = .{ .function = .{ .g = 2.4, .a = 1.0 / 1.055, .b = 0.055 / 1.055, .c = 1.0 / 12.92, .d = 0.04045 } };

fn lightOf(curve: Curve) [256]f64 {
    var light: [256]f64 = undefined;
    for (&light, 0..) |*y, byte| y.* = curve.at(@as(f64, @floatFromInt(byte)) / 255);
    return light;
}

const encoded = tables.encoded;

// An ICC profile.

const Curve = profile_bytes.Curve;
const Error = profile_bytes.Error;
const int = profile_bytes.int;
const fixed = profile_bytes.fixed;
const is = profile_bytes.is;
const tag = profile_bytes.tag;

fn ofProfile(profile: []const u8) Error!Colors {
    // 7.2: the signature, that its numbers are XYZ's, and for what kind of picture it is.
    if (!try is(profile, 36, "acsp") or !try is(profile, 20, "XYZ ")) return error.Unread;
    if (try is(profile, 16, "GRAY")) {
        // A grey is as much light of each.
        return .{ .light = @splat(try curveOf(try tag(profile, "kTRC"))), .matrix = identity };
    }
    if (!try is(profile, 16, "RGB ")) return error.Unread;
    var primaries: Matrix = undefined;
    var light: [3][256]f64 = undefined;
    inline for (.{ "rXYZ", "gXYZ", "bXYZ" }, .{ "rTRC", "gTRC", "bTRC" }, 0..) |color, curve, i| {
        const of = try tag(profile, color);
        if (!try is(of, 0, "XYZ ")) return error.Unread;
        for (0..3) |k| primaries[k][i] = try fixed(of, 8 + 4 * k);
        light[i] = try curveOf(try tag(profile, curve));
    }
    // Together they are white (F.3): primaries that are not are no picture's, and would make one of it that nobody sees.
    const white = [3]f64{ 0.9642, 1, 0.8249 };
    for (primaries, white) |row, y| if (@abs(row[0] + row[1] + row[2] - y) > 0.05) return error.Unread;
    return .{ .light = light, .matrix = multiply(xyz_to_srgb, primaries) };
}

/// How much light each byte is.
fn curveOf(element: []const u8) Error![256]f64 {
    return lightOf((try Curve.read(element)).curve);
}

// The change.

/// Makes a picture's numbers those of sRGB, or of Display P3.
pub const Change = union(enum) {
    primaries: Primaries,
    /// (Its memory is the arena's that the plan was made in.)
    table: *Table,

    /// `pixels`, not multiplied by their alpha.
    pub fn apply(self: *Change, pixels: [][4]u8) void {
        switch (self.*) {
            .primaries => |*own| own.apply(pixels),
            .table => |table| table.apply(pixels),
        }
    }
};

/// Three curves and a matrix.
const Primaries = struct {
    light: [3][256]f32,
    matrix: [3][3]f32,
    brightness: tables.Brightness,
    /// The last pixel: most have one like it before them.
    last: u32 = 0,
    was: u32 = 0,

    fn apply(self: *Primaries, pixels: [][4]u8) void {
        for (pixels) |*pixel| {
            const own: u32 = @bitCast(pixel.*);
            if (own != self.last) {
                self.last = own;
                self.was = self.of(pixel.*);
            }
            pixel.* = @bitCast(self.was);
        }
    }

    fn of(self: *const Primaries, pixel: [4]u8) u32 {
        var out: [4]u8 = .{ 0, 0, 0, pixel[3] };
        const light = [3]f32{ self.light[0][pixel[0]], self.light[1][pixel[1]], self.light[2][pixel[2]] };
        for (out[0..3], self.matrix) |*channel, row| channel.* = tables.numberOf(&self.brightness, row[0] * light[0] + row[1] * light[1] + row[2] * light[2]);
        return @bitCast(out);
    }
};

/// Which space the numbers of a picture are in once `change` is done; no `change`: they are so already.
pub const Plan = struct { space: Space = .srgb, change: ?Change = null };

/// `takes_p3`: the picture may be in Display P3, where it has colours that sRGB has not. `arena` has what the plan's change needs.
pub fn planOf(arena: std.mem.Allocator, said: Said, takes_p3: bool) error{OutOfMemory}!Plan {
    // 8.10.2: the table first that the profile is for, then the first of all, then the curves. (Another one than those is better than none.)
    if (try tablePlan(arena, said, 3, .wanted, takes_p3)) |plan| return plan;
    const colors = Colors.of(said) orelse return try tablePlan(arena, said, 3, .any, takes_p3) orelse .{};
    // (Ten thousandths less than nothing are how the numbers of a profile are rounded.)
    const is_within = for (colors.matrix) |row| {
        if (@min(row[0], @min(row[1], row[2])) < -0.01) break false;
    } else true;
    const space: Space = if (is_within or !takes_p3) .srgb else .display_p3;
    const matrix = if (space == .srgb) colors.matrix else multiply(srgb_to_p3, colors.matrix);
    var is_so = true;
    for (matrix, identity) |row, own| for (row, own) |number, one| {
        if (@abs(number - one) > 0.004) is_so = false;
    };
    for (colors.light) |light| for (light, 0..) |y, byte| {
        if (@abs(encoded(y) - @as(f64, @floatFromInt(byte)) / 255) > 0.75 / 255.0) is_so = false;
    };
    if (is_so) return .{ .space = space };
    var change: Primaries = .{ .light = undefined, .matrix = undefined, .brightness = undefined };
    for (&change.light, colors.light) |*to, from| for (to, from) |*y, own| {
        y.* = @floatCast(own);
    };
    for (&change.matrix, matrix) |*to, from| for (to, from) |*number, own| {
        number.* = @floatCast(own);
    };
    tables.brightnessOf(&change.brightness);
    // (The pixel that stands for "none before": transparent black, which stays so.)
    change.was = change.of(.{ 0, 0, 0, 0 });
    return .{ .space = space, .change = .{ .primaries = change } };
}

/// The plan for a picture in four inks, each from none, 0, to all, 255 (GitHub #2437). null: its profile has no table for it.
pub fn planOfInks(arena: std.mem.Allocator, said: Said, takes_p3: bool) error{OutOfMemory}!?Plan {
    return try tablePlan(arena, said, 4, .wanted, takes_p3) orelse try tablePlan(arena, said, 4, .any, takes_p3);
}

fn tablePlan(arena: std.mem.Allocator, said: Said, channels: u32, which: tables.Which, takes_p3: bool) error{OutOfMemory}!?Plan {
    if (said != .icc) return null;
    const table = try tables.of(arena, said.icc, channels, which, xyz_to_srgb) orelse return null;
    const space: Space = if (takes_p3 and table.isWide()) .display_p3 else .srgb;
    table.into(if (space == .srgb) identity else srgb_to_p3);
    return .{ .space = space, .change = .{ .table = table } };
}

/// Display P3 as an ICC profile of version 4 (ICC.1:2022), for who writes a picture in it: Crane's own words, and the numbers of CSS Color 4 10.3 as ICC.1 has them.
pub const display_p3_profile: []const u8 = &made: {
    @setEvalBranchQuota(20_000);
    const tags = 10;
    const head = 128 + 4 + 12 * tags;
    var data: []const u8 = "";
    var table: []const u8 = "";
    const colors = [_][3]f64{ .{ 0.51512, 0.24120, -0.00105 }, .{ 0.29198, 0.69225, 0.04189 }, .{ 0.15710, 0.06657, 0.78407 } };
    const white = [3]f64{ 0.9642, 1, 0.8249 };
    const Entry = struct { name: []const u8, of: []const u8 };
    const curve = "para\x00\x00\x00\x00\x00\x03\x00\x00" ++ numbersOf(&.{ 2.4, 1.0 / 1.055, 0.055 / 1.055, 1.0 / 12.92, 0.04045 });
    // From the white of a screen, D65, to that of a profile (Bradford, ICC.1 E).
    const adapted = "sf32\x00\x00\x00\x00" ++ numbersOf(&.{ 1.04788, 0.02292, -0.05022, 0.02959, 0.99048, -0.01707, -0.00925, 0.01508, 0.75168 });
    for ([_]Entry{
        .{ .name = "desc", .of = textOf("Display P3") },
        .{ .name = "cprt", .of = textOf("No copyright, use freely") },
        .{ .name = "wtpt", .of = "XYZ \x00\x00\x00\x00" ++ numbersOf(&white) },
        .{ .name = "chad", .of = adapted },
        .{ .name = "rXYZ", .of = "XYZ \x00\x00\x00\x00" ++ numbersOf(&colors[0]) },
        .{ .name = "gXYZ", .of = "XYZ \x00\x00\x00\x00" ++ numbersOf(&colors[1]) },
        .{ .name = "bXYZ", .of = "XYZ \x00\x00\x00\x00" ++ numbersOf(&colors[2]) },
        .{ .name = "rTRC", .of = curve },
        .{ .name = "gTRC", .of = curve },
        .{ .name = "bTRC", .of = curve },
    }) |entry| {
        table = table ++ entry.name ++ word(head + data.len) ++ word(entry.of.len);
        data = data ++ entry.of ++ nothing((4 - entry.of.len % 4) % 4);
    }
    const size = head + data.len;
    const header = word(size) ++ "\x00\x00\x00\x00" ++ "\x04\x40\x00\x00" ++ "mntrRGB XYZ " ++
        "\x07\xea\x00\x0c\x00\x1b\x00\x00\x00\x00\x00\x00" ++ "acsp" ++ nothing(28) ++ numbersOf(&white) ++ nothing(48);
    const all = header ++ word(tags) ++ table ++ data;
    std.debug.assert(header.len == 128 and all.len == size);
    break :made all[0..size].*;
};

fn nothing(comptime count: usize) []const u8 {
    return &@as([count]u8, @splat(0));
}

fn word(comptime number: usize) []const u8 {
    return &std.mem.toBytes(std.mem.nativeToBig(u32, number));
}

fn numbersOf(comptime numbers: []const f64) []const u8 {
    var out: []const u8 = "";
    for (numbers) |number| out = out ++ std.mem.toBytes(std.mem.nativeToBig(i32, @intFromFloat(@round(number * 65536))));
    return out;
}

/// 10.15, `mluc`, with one text, in English.
fn textOf(comptime text: []const u8) []const u8 {
    var wide: []const u8 = "";
    for (text) |letter| wide = wide ++ [2]u8{ 0, letter };
    return "mluc\x00\x00\x00\x00" ++ word(1) ++ word(12) ++ "enUS" ++ word(wide.len) ++ word(28) ++ wide;
}

// Who finds what a file says.

/// The profile in a JPEG's APP2 markers (ICC.1 B.4), whose parts are put together in `arena`: none, where one of them is missing.
pub fn ofJpeg(arena: std.mem.Allocator, file: []const u8) error{OutOfMemory}!Said {
    const name = "ICC_PROFILE\x00";
    // Each part in its place: they may stand in any order, and mostly there is one.
    var parts: [256][]const u8 = @splat("");
    var count: usize = 0;
    var len: usize = 0;
    var at: usize = 2;
    while (at + 4 <= file.len and file[at] == 0xFF) {
        const marker = file[at + 1];
        if (marker == 0xFF) {
            at += 1;
            continue;
        }
        // The scans begin, or the end: a profile stands before.
        if (marker == 0xDA or marker == 0xD9) break;
        const length = std.mem.readInt(u16, file[at + 2 ..][0..2], .big);
        if (length < 2 or file.len - at - 2 < length) break;
        const data = file[at + 4 ..][0 .. length - 2];
        at += 2 + @as(usize, length);
        if (marker != 0xE2 or data.len <= name.len + 2 or !std.mem.startsWith(u8, data, name)) continue;
        const number = data[name.len];
        if (parts[number].len != 0) continue;
        parts[number] = data[name.len + 2 ..];
        len += parts[number].len;
        count = data[name.len + 1];
    }
    if (count == 0) return .nothing;
    if (count == 1) return if (parts[1].len != 0) .{ .icc = parts[1] } else .nothing;
    const all = try arena.alloc(u8, len);
    var end: usize = 0;
    for (parts[1 .. count + 1]) |part| {
        if (part.len == 0) return .nothing;
        @memcpy(all[end..][0..part.len], part);
        end += part.len;
    }
    return .{ .icc = all[0..end] };
}

/// The profile in a WebP's `ICCP` (RFC 9649 2.7.1.4), which stands right behind its `VP8X`.
pub fn ofWebp(_: std.mem.Allocator, file: []const u8) error{OutOfMemory}!Said {
    if (file.len < 30 or !std.mem.eql(u8, file[0..4], "RIFF") or !std.mem.eql(u8, file[8..16], "WEBPVP8X")) return .nothing;
    // (Bit 5 of the flags: there is one.)
    if (file[20] & 0x20 == 0) return .nothing;
    var at: usize = 12;
    while (at + 8 <= file.len) {
        const length = std.mem.readInt(u32, file[at + 4 ..][0..4], .little);
        if (file.len - at - 8 < length) return .nothing;
        if (std.mem.eql(u8, file[at..][0..4], "ICCP")) return .{ .icc = file[at + 8 ..][0..length] };
        at += 8 + @as(usize, length) + (length & 1);
    }
    return .nothing;
}

// ---------------------------------------------------------------------------

const testing = std.testing;

/// A profile of three primaries and one curve, as a file has it.
const TestProfile = struct {
    bytes: [132 + 6 * 12 + 3 * 20 + 64]u8 = @splat(0),
    len: usize = 0,

    const srgb = [3][3]f64{ .{ 0.43607, 0.22249, 0.01392 }, .{ 0.38515, 0.71687, 0.09708 }, .{ 0.14307, 0.06061, 0.71410 } };
    const p3 = [3][3]f64{ .{ 0.51512, 0.24120, -0.00105 }, .{ 0.29198, 0.69225, 0.04189 }, .{ 0.15710, 0.06657, 0.78407 } };
    const adobe = [3][3]f64{ .{ 0.60974, 0.31111, 0.01947 }, .{ 0.20528, 0.62567, 0.06087 }, .{ 0.14919, 0.06322, 0.74457 } };

    fn of(primaries: [3][3]f64, curve: []const u8) TestProfile {
        var self: TestProfile = .{};
        @memcpy(self.bytes[16..20], "RGB ");
        @memcpy(self.bytes[20..24], "XYZ ");
        @memcpy(self.bytes[36..40], "acsp");
        std.mem.writeInt(u32, self.bytes[128..132], 6, .big);
        var data: usize = 132 + 6 * 12;
        for ([_]*const [4]u8{ "rXYZ", "gXYZ", "bXYZ" }, primaries, 0..) |name, color, i| {
            self.entry(i, name, data, 20);
            @memcpy(self.bytes[data..][0..4], "XYZ ");
            for (color, 0..) |number, k| std.mem.writeInt(i32, self.bytes[data + 8 + 4 * k ..][0..4], @intFromFloat(@round(number * 65536)), .big);
            data += 20;
        }
        for ([_]*const [4]u8{ "rTRC", "gTRC", "bTRC" }, 3..) |name, i| self.entry(i, name, data, curve.len);
        @memcpy(self.bytes[data..][0..curve.len], curve);
        self.len = data + curve.len;
        return self;
    }

    fn entry(self: *TestProfile, i: usize, name: *const [4]u8, at: usize, len: usize) void {
        @memcpy(self.bytes[132 + 12 * i ..][0..4], name);
        std.mem.writeInt(u32, self.bytes[132 + 12 * i + 4 ..][0..4], @intCast(at), .big);
        std.mem.writeInt(u32, self.bytes[132 + 12 * i + 8 ..][0..4], @intCast(len), .big);
    }

    fn said(self: *const TestProfile) Said {
        return .{ .icc = self.bytes[0..self.len] };
    }

    /// sRGB's, as profiles have it: function 3.
    const srgb_curve_bytes = "para\x00\x00\x00\x00\x00\x03\x00\x00" ++ "\x00\x02\x66\x66" ++ "\x00\x00\xf2\xa7" ++ "\x00\x00\x0d\x59" ++ "\x00\x00\x13\xd0" ++ "\x00\x00\x0a\x5b";
    /// 563 / 256, Adobe RGB's.
    const gamma = "curv\x00\x00\x00\x00\x00\x00\x00\x01\x02\x33";
};

test "a picture in sRGB or in Display P3 keeps its numbers" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const own = TestProfile.of(TestProfile.srgb, TestProfile.srgb_curve_bytes);
    for ([_]bool{ false, true }) |takes_p3| {
        const plan = try planOf(arena, own.said(), takes_p3);
        try testing.expectEqual(Space.srgb, plan.space);
        try testing.expectEqual(null, plan.change);
    }
    const wide = TestProfile.of(TestProfile.p3, TestProfile.srgb_curve_bytes);
    const plan = try planOf(arena, wide.said(), true);
    try testing.expectEqual(Space.display_p3, plan.space);
    try testing.expectEqual(null, plan.change);
    try testing.expectEqual(null, (try planOf(arena, .nothing, true)).change);
    try testing.expectEqual(null, (try planOf(arena, .{ .cicp = .{ .primaries = 1, .transfer = 13 } }, true)).change);
    try testing.expectEqual(Space.display_p3, (try planOf(arena, .{ .cicp = .{ .primaries = 12, .transfer = 13 } }, true)).space);
    // PQ, and primaries that nobody named.
    try testing.expectEqual(null, (try planOf(arena, .{ .cicp = .{ .primaries = 9, .transfer = 16 } }, true)).change);
    try testing.expectEqual(null, (try planOf(arena, .{ .cicp = .{ .primaries = 2, .transfer = 13 } }, true)).change);
}

test "the profile that Crane writes is read as Display P3" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const plan = try planOf(arena, .{ .icc = display_p3_profile }, true);
    try testing.expectEqual(Space.display_p3, plan.space);
    try testing.expectEqual(null, plan.change);
    try testing.expectEqual(display_p3_profile.len, try int(u32, display_p3_profile, 0));
    // (Every tag stands at a multiple of four: 7.3.1.)
    for (0..10) |i| try testing.expectEqual(0, try int(u32, display_p3_profile, 132 + 12 * i + 4) % 4);
}

test "the colours of another space are the same in sRGB" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const wide = TestProfile.of(TestProfile.p3, TestProfile.srgb_curve_bytes);
    var change = (try planOf(arena, wide.said(), false)).change.?;
    // White, black and greys stay; sRGB's own red is a paler one in Display P3; that of Display P3 is cut to sRGB's.
    var pixels = [_][4]u8{ .{ 255, 255, 255, 255 }, .{ 0, 0, 0, 255 }, .{ 128, 128, 128, 7 }, .{ 234, 51, 35, 255 }, .{ 255, 0, 0, 255 }, .{ 255, 0, 0, 255 }, .{ 0, 0, 0, 0 } };
    change.apply(&pixels);
    const wanted = [_][4]u8{ .{ 255, 255, 255, 255 }, .{ 0, 0, 0, 255 }, .{ 128, 128, 128, 7 }, .{ 255, 0, 0, 255 }, .{ 255, 0, 0, 255 }, .{ 255, 0, 0, 255 }, .{ 0, 0, 0, 0 } };
    for (wanted, pixels) |want, got| for (want, got) |a, b| try testing.expect(@max(a, b) - @min(a, b) <= 1);
    // Adobe RGB's green is one of neither, and nearer in Display P3; its greys are other numbers, by its curve.
    const adobe = TestProfile.of(TestProfile.adobe, TestProfile.gamma);
    const plan = try planOf(arena, adobe.said(), true);
    try testing.expectEqual(Space.display_p3, plan.space);
    change = plan.change.?;
    var few = [_][4]u8{ .{ 0, 255, 0, 255 }, .{ 255, 255, 255, 255 }, .{ 50, 50, 50, 255 } };
    change.apply(&few);
    try testing.expect(few[0][0] == 0 and few[0][1] > 245 and few[0][1] < 255);
    try testing.expect(few[1][0] >= 254 and few[1][1] >= 254 and few[1][2] >= 254);
    try testing.expect(few[2][0] < 50 and few[2][0] > 40 and few[2][0] == few[2][1]);
}

test "a grey picture has the curve that its profile says" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var profile = TestProfile.of(TestProfile.srgb, TestProfile.gamma);
    @memcpy(profile.bytes[16..20], "GRAY");
    @memcpy(profile.bytes[132 + 12 * 3 ..][0..4], "kTRC");
    var change = (try planOf(arena, profile.said(), true)).change.?;
    var pixels = [_][4]u8{.{ 50, 50, 50, 255 }};
    change.apply(&pixels);
    try testing.expect(pixels[0][0] < 50 and pixels[0][0] == pixels[0][2]);
}

test "a profile that is cut short or wrong anywhere says nothing, or something, and never ends the process" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const wide = TestProfile.of(TestProfile.adobe, TestProfile.srgb_curve_bytes);
    for (0..wide.len) |len| _ = try planOf(arena, .{ .icc = wide.bytes[0..len] }, true);
    try testing.expectEqual(null, (try planOf(arena, .{ .icc = wide.bytes[0..200] }, true)).change);
    var prng = std.Random.DefaultPrng.init(2011);
    const random = prng.random();
    for (0..20_000) |_| {
        var damaged = wide;
        for (0..random.uintLessThan(usize, 6) + 1) |_| {
            const at = random.uintLessThan(usize, damaged.len);
            damaged.bytes[at] = switch (random.uintLessThan(u8, 4)) {
                0 => 0,
                1 => 0xFF,
                2 => 0x80,
                else => random.int(u8),
            };
        }
        _ = arena_state.reset(.retain_capacity);
        const plan = try planOf(arena, .{ .icc = damaged.bytes[0..damaged.len] }, random.boolean());
        var change = plan.change orelse continue;
        var pixels = [_][4]u8{ .{ 0, 1, 254, 255 }, .{ random.int(u8), random.int(u8), random.int(u8), random.int(u8) } };
        change.apply(&pixels);
    }
}

/// A profile with a table, as a file has it: 10.10 `mft2`, or 10.12 `mAB ` with all that it may have.
const TestTable = struct {
    /// Another table that stands beside the first one, or behind a matrix.
    const Kind = enum { plain, curves };

    fn element(arena: std.mem.Allocator, kind: Kind, channels: u8, colors: []const [3]f64) ![]const u8 {
        var out: std.ArrayList(u8) = .empty;
        if (kind == .plain) {
            try out.appendSlice(arena, "mft2\x00\x00\x00\x00");
            try out.appendSlice(arena, &.{ channels, 3, 2, 0 });
            try out.appendNTimes(arena, 0, 36);
            for ([_]u16{ 2, 2 }) |count| try number(arena, &out, u16, count);
            for (0..channels) |_| for ([_]u16{ 0, 65535 }) |own| try number(arena, &out, u16, own);
            // Lab, in the numbers of 10.10.
            for (colors) |color| for ([_]f64{ color[0] * 652.8, (color[1] + 128) * 256, (color[2] + 128) * 256 }) |own| try number(arena, &out, u16, @intFromFloat(@round(own)));
            for (0..3) |_| for ([_]u16{ 0, 65535 }) |own| try number(arena, &out, u16, own);
            return out.toOwnedSlice(arena);
        }
        try out.appendSlice(arena, "mAB \x00\x00\x00\x00");
        try out.appendSlice(arena, &.{ channels, 3, 0, 0 });
        const line = "curv\x00\x00\x00\x00\x00\x00\x00\x00";
        const square = "curv\x00\x00\x00\x00\x00\x00\x00\x01\x02\x00\x00\x00";
        const points_len = std.mem.alignForward(usize, 20 + 3 * colors.len, 4);
        const middle = 32 + 3 * line.len;
        const curves = middle + 48;
        const points = curves + 3 * square.len;
        for ([_]usize{ 32, middle, curves, points, points + points_len }) |at| try number(arena, &out, u32, @intCast(at));
        for (0..3) |_| try out.appendSlice(arena, line);
        // Half of the red to the red, and a tenth more of each.
        for ([_]f64{ 0.5, 0, 0, 0, 0.5, 0, 0, 0, 0.5, 0.1, 0.1, 0.1 }) |own| try number(arena, &out, i32, @intFromFloat(own * 65536));
        for (0..3) |_| try out.appendSlice(arena, square);
        for (0..16) |i| try out.append(arena, if (i < channels) 2 else 0);
        try out.appendSlice(arena, &.{ 1, 0, 0, 0 });
        for (colors) |color| for (color) |own| try out.append(arena, @intFromFloat(@round(255 * own)));
        try out.appendNTimes(arena, 0, points + points_len - out.items.len);
        for (0..channels) |_| try out.appendSlice(arena, line);
        return out.toOwnedSlice(arena);
    }

    fn number(arena: std.mem.Allocator, out: *std.ArrayList(u8), comptime T: type, own: T) !void {
        try out.appendSlice(arena, &std.mem.toBytes(std.mem.nativeToBig(T, own)));
    }

    const Tag = struct { name: *const [4]u8, of: []const u8 };

    fn profile(arena: std.mem.Allocator, colors: *const [4]u8, space: *const [4]u8, intent: u32, tags: []const Tag) ![]u8 {
        var out: std.ArrayList(u8) = .empty;
        try out.appendNTimes(arena, 0, 128);
        @memcpy(out.items[16..20], colors);
        @memcpy(out.items[20..24], space);
        @memcpy(out.items[36..40], "acsp");
        std.mem.writeInt(u32, out.items[64..68], intent, .big);
        try number(arena, &out, u32, @intCast(tags.len));
        var at = 132 + 12 * tags.len;
        for (tags) |own| {
            try out.appendSlice(arena, own.name);
            for ([_]usize{ at, own.of.len }) |one| try number(arena, &out, u32, @intCast(one));
            at += std.mem.alignForward(usize, own.of.len, 4);
        }
        for (tags) |own| {
            try out.appendSlice(arena, own.of);
            try out.appendNTimes(arena, 0, std.mem.alignForward(usize, own.of.len, 4) - own.of.len);
        }
        return out.toOwnedSlice(arena);
    }

    /// One grey for whatever a pixel is, by its L*.
    fn gray(comptime channels: u8, lightness: f64) [1 << channels][3]f64 {
        return @splat(.{ lightness, 0, 0 });
    }
};

fn expectOne(plan: ?Plan, own: [4]u8, want: [4]u8) !void {
    var pixels = [_][4]u8{ own, own };
    var change = plan.?.change.?;
    change.apply(&pixels);
    for (pixels) |pixel| for (want, pixel) |a, b| if (@max(a, b) - @min(a, b) > 1) {
        std.debug.print("{any}, not {any}\n", .{ pixel, want });
        return error.TestUnexpectedResult;
    };
}

test "of several tables the one is taken that the profile is for, and a table before the curves" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    // L* of 0, 50 and 100: 0, 119 and 255 of sRGB.
    const black = try TestTable.element(arena, .plain, 3, &TestTable.gray(3, 0));
    const gray = try TestTable.element(arena, .plain, 3, &TestTable.gray(3, 50));
    const white = try TestTable.element(arena, .plain, 3, &TestTable.gray(3, 100));
    const all = [_]TestTable.Tag{ .{ .name = "A2B0", .of = black }, .{ .name = "A2B1", .of = gray }, .{ .name = "A2B2", .of = white } };
    const own = [4]u8{ 9, 200, 30, 77 };
    for ([_]u8{ 0, 119, 255, 119 }, 0..) |want, intent| {
        const profile = try TestTable.profile(arena, "RGB ", "Lab ", @intCast(intent), &all);
        try expectOne(try planOf(arena, .{ .icc = profile }, true), own, .{ want, want, want, 77 });
    }
    // The first one for want of the other, and the other for want of the first.
    try expectOne(try planOf(arena, .{ .icc = try TestTable.profile(arena, "RGB ", "Lab ", 1, all[0..1]) }, true), own, .{ 0, 0, 0, 77 });
    try expectOne(try planOf(arena, .{ .icc = try TestTable.profile(arena, "RGB ", "Lab ", 0, all[1..2]) }, true), own, .{ 119, 119, 119, 77 });
    // Beside curves: the table where it is the one for it, and else the curves.
    const primaries = TestProfile.of(TestProfile.adobe, TestProfile.gamma);
    var tags: [7]TestTable.Tag = undefined;
    for (tags[0..6], [_]*const [4]u8{ "rXYZ", "gXYZ", "bXYZ", "rTRC", "gTRC", "bTRC" }) |*to, name| to.* = .{ .name = name, .of = try tag(primaries.bytes[0..primaries.len], name) };
    const table = try TestTable.element(arena, .curves, 3, &@as([8][3]f64, @splat(.{ 0, 0, 0 })));
    tags[6] = .{ .name = "A2B0", .of = table };
    const with_table = try planOf(arena, .{ .icc = try TestTable.profile(arena, "RGB ", "XYZ ", 0, &tags) }, true);
    try testing.expect(with_table.change.? == .table);
    tags[6].name = "A2B1";
    const with_curves = try planOf(arena, .{ .icc = try TestTable.profile(arena, "RGB ", "XYZ ", 0, &tags) }, true);
    try testing.expect(with_curves.change.? == .primaries);
}

test "a table's curves and matrix, and a colour that is wider than sRGB" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    // Points of a half: squared, halved and a tenth more is 0.225 of 65535 / 32768 (as 128 of 255 is a little more), in X, Y and Z.
    const half = try TestTable.element(arena, .curves, 3, &@as([8][3]f64, @splat(.{ 0.5, 0.5, 0.5 })));
    const plan = try planOf(arena, .{ .icc = try TestTable.profile(arena, "RGB ", "XYZ ", 0, &.{.{ .name = "A2B0", .of = half }}) }, false);
    const light = (0.5 * std.math.pow(f64, 128.0 / 255.0, 2) + 0.1) * 65535.0 / 32768.0;
    var want: [4]u8 = .{ 0, 0, 0, 3 };
    for (want[0..3], xyz_to_srgb) |*channel, row| channel.* = @intFromFloat(@round(255 * encoded(std.math.clamp(light * (row[0] + row[1] + row[2]), 0, 1))));
    try expectOne(plan, .{ 1, 2, 3, 3 }, want);
    // A green that sRGB has no numbers for: in Display P3 for who takes that, and else the nearest.
    const green = try TestTable.element(arena, .plain, 3, &@as([8][3]f64, @splat(.{ 85, -110, 80 })));
    const profile = try TestTable.profile(arena, "RGB ", "Lab ", 0, &.{.{ .name = "A2B0", .of = green }});
    const wide = try planOf(arena, .{ .icc = profile }, true);
    try testing.expectEqual(Space.display_p3, wide.space);
    const near = try planOf(arena, .{ .icc = profile }, false);
    try testing.expectEqual(Space.srgb, near.space);
    var pixels = [_][4]u8{.{ 5, 5, 5, 255 }};
    var change = near.change.?;
    change.apply(&pixels);
    try testing.expectEqual(0, pixels[0][0]);
}

test "four inks have a table of their own, and an opaque colour" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    // White where there is no black, and black where there is, whatever the others are.
    var colors = TestTable.gray(4, 0);
    for (0..8) |i| colors[2 * i][0] = 100;
    const profile = try TestTable.profile(arena, "CMYK", "Lab ", 0, &.{.{ .name = "A2B1", .of = try TestTable.element(arena, .plain, 4, &colors) }});
    const plan = try planOfInks(arena, .{ .icc = profile }, true);
    try expectOne(plan, .{ 0, 0, 0, 0 }, .{ 255, 255, 255, 255 });
    try expectOne(plan, .{ 90, 255, 3, 0 }, .{ 255, 255, 255, 255 });
    try expectOne(plan, .{ 90, 255, 3, 255 }, .{ 0, 0, 0, 255 });
    try expectOne(plan, .{ 7, 7, 7, 51 }, .{ 198, 198, 198, 255 });
    // It is none for a picture in RGB, and one of those is none for inks.
    try testing.expectEqual(null, (try planOf(arena, .{ .icc = profile }, true)).change);
    try testing.expectEqual(null, try planOfInks(arena, .{ .icc = display_p3_profile }, true));
    try testing.expectEqual(null, try planOfInks(arena, .nothing, true));
}

test "a table that is cut short or wrong anywhere says nothing, or something, and never ends the process" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var whole: [4][]const u8 = undefined;
    for (&whole, 0..) |*own, i| {
        const channels: u8 = if (i < 2) 3 else 4;
        const element = try TestTable.element(testing.allocator, if (i % 2 == 0) .plain else .curves, channels, TestTable.gray(4, 0.5)[0 .. @as(usize, 1) << @intCast(channels)]);
        defer testing.allocator.free(element);
        own.* = try TestTable.profile(testing.allocator, if (channels == 3) "RGB " else "CMYK", if (i == 0) "Lab " else "XYZ ", 0, &.{.{ .name = "A2B0", .of = element }});
    }
    defer for (whole) |own| testing.allocator.free(own);
    var prng = std.Random.DefaultPrng.init(2437);
    const random = prng.random();
    for (whole, 0..) |own, i| {
        const channels: usize = if (i < 2) 3 else 4;
        for (0..own.len) |len| {
            _ = arena_state.reset(.retain_capacity);
            const plan = if (channels == 3) try planOf(arena, .{ .icc = own[0..len] }, true) else try planOfInks(arena, .{ .icc = own[0..len] }, true);
            try testing.expect(plan == null or plan.?.change == null);
        }
        const damaged = try testing.allocator.dupe(u8, own);
        defer testing.allocator.free(damaged);
        for (0..2_000) |_| {
            _ = arena_state.reset(.retain_capacity);
            @memcpy(damaged, own);
            for (0..random.uintLessThan(usize, 4) + 1) |_| damaged[random.uintLessThan(usize, damaged.len)] = switch (random.uintLessThan(u8, 4)) {
                0 => 0,
                1 => 0xFF,
                2 => 0x80,
                else => random.int(u8),
            };
            const said: Said = .{ .icc = damaged };
            const plan = (if (channels == 3) try planOf(arena, said, random.boolean()) else try planOfInks(arena, said, random.boolean())) orelse continue;
            var change = plan.change orelse continue;
            var pixels = [_][4]u8{ .{ 0, 1, 254, 255 }, .{ 255, 255, 255, 255 }, .{ random.int(u8), random.int(u8), random.int(u8), random.int(u8) } };
            change.apply(&pixels);
        }
    }
}

test "a JPEG's profile is put together of its parts, wherever they stand" {
    const head = "\xff\xd8\xff\xe0\x00\x04ab";
    const second = "\xff\xe2\x00\x13ICC_PROFILE\x00\x02\x02def";
    const first = "\xff\xe2\x00\x13ICC_PROFILE\x00\x01\x02abc";
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const memory = arena.allocator();
    try testing.expectEqualStrings("abcdef", (try ofJpeg(memory, head ++ second ++ first ++ "\xff\xda\x00\x02")).icc);
    try testing.expectEqual(Said.nothing, ofJpeg(memory, head ++ second ++ "\xff\xda\x00\x02" ++ first));
    try testing.expectError(error.OutOfMemory, ofJpeg(testing.failing_allocator, head ++ first ++ second));
    const alone = "\xff\xe2\x00\x13ICC_PROFILE\x00\x01\x01abc";
    try testing.expectEqualStrings("abc", (try ofJpeg(memory, head ++ alone)).icc);
    for (0..head.len + alone.len) |len| _ = try ofJpeg(memory, (head ++ alone)[0..len]);
}

test "a WebP's profile stands behind its header" {
    const file = "RIFF\x30\x00\x00\x00WEBPVP8X\x0a\x00\x00\x00\x20\x00\x00\x00\x00\x00\x00\x00\x00\x00ICCP\x03\x00\x00\x00abc\x00VP8 ";
    try testing.expectEqualStrings("abc", (try ofWebp(testing.allocator, file)).icc);
    for (0..file.len) |len| _ = try ofWebp(testing.allocator, file[0..len]);
    var other = file.*;
    other[20] = 0;
    try testing.expectEqual(Said.nothing, ofWebp(testing.allocator, &other));
}
