//! The bytes of an ICC profile (ICC.1:2022): its tags, its numbers and its curves. They are a stranger's: every place in them is checked, and one that is wrong is `Unread`.

const std = @import("std");

pub const Error = error{Unread};

pub fn some(bytes: []const u8, at: usize, len: usize) Error![]const u8 {
    if (at > bytes.len or bytes.len - at < len) return error.Unread;
    return bytes[at..][0..len];
}

pub fn int(comptime T: type, bytes: []const u8, at: usize) Error!T {
    return std.mem.readInt(T, (try some(bytes, at, @sizeOf(T)))[0..@sizeOf(T)], .big);
}

/// 4.6, s15Fixed16Number.
pub fn fixed(bytes: []const u8, at: usize) Error!f64 {
    return @as(f64, @floatFromInt(try int(i32, bytes, at))) / 65536;
}

pub fn is(bytes: []const u8, at: usize, comptime name: *const [4]u8) Error!bool {
    return std.mem.eql(u8, try some(bytes, at, 4), name);
}

/// 7.3: the element that has `name`.
pub fn tag(profile: []const u8, name: *const [4]u8) Error![]const u8 {
    // (Of the many that a profile may name nobody looks at more than it has room for.)
    const count = @min(try int(u32, profile, 128), (profile.len - 128) / 12);
    for (0..count) |i| {
        const entry = 132 + 12 * i;
        if (!std.mem.eql(u8, try some(profile, entry, 4), name)) continue;
        return some(profile, try int(u32, profile, entry + 4), try int(u32, profile, entry + 8));
    }
    return error.Unread;
}

/// 10.18, function 4, of which the others are special cases: y = (a x + b)^g + e from d on, and c x + f before that.
pub const Function = struct {
    g: f64,
    a: f64 = 1,
    b: f64 = 0,
    c: f64 = 0,
    d: f64 = 0,
    e: f64 = 0,
    f: f64 = 0,

    pub fn at(self: Function, x: f64) f64 {
        const y = if (x >= self.d) std.math.pow(f64, @max(0, self.a * x + self.b), self.g) + self.e else self.c * x + self.f;
        return if (std.math.isFinite(y)) std.math.clamp(y, 0, 1) else 0;
    }
};

/// Numbers of one byte or of two, of which the highest is 1.
pub const Numbers = struct {
    bytes: []const u8,
    is_wide: bool,

    /// `count` of them from `at` on.
    pub fn of(bytes: []const u8, at: usize, count: usize, is_wide: bool) Error!Numbers {
        const len = std.math.mul(usize, count, if (is_wide) 2 else 1) catch return error.Unread;
        return .{ .bytes = try some(bytes, at, len), .is_wide = is_wide };
    }

    pub fn number(self: Numbers, i: usize) f64 {
        return self.stored(i) / self.most();
    }

    fn stored(self: Numbers, i: usize) f64 {
        return @floatFromInt(if (self.is_wide) std.mem.readInt(u16, self.bytes[2 * i ..][0..2], .big) else self.bytes[i]);
    }

    fn most(self: Numbers) f64 {
        return if (self.is_wide) 65535 else 255;
    }

    fn many(self: Numbers) usize {
        return if (self.is_wide) self.bytes.len / 2 else self.bytes.len;
    }
};

/// A curve from 0 to 1.
pub const Curve = union(enum) {
    function: Function,
    /// Points at equal distances, two at least, between which it is straight.
    points: Numbers,

    pub fn at(self: Curve, x: f64) f64 {
        const points = switch (self) {
            .function => |function| return function.at(x),
            .points => |points| points,
        };
        const last = points.many() - 1;
        const place = std.math.clamp(x, 0, 1) * @as(f64, @floatFromInt(last));
        const before: usize = @intFromFloat(@floor(place));
        const own = points.stored(before);
        return (own + (points.stored(@min(before + 1, last)) - own) * (place - @floor(place))) / points.most();
    }

    /// 10.6 `curv` and 10.18 `para`, and how many bytes it takes.
    pub fn read(of: []const u8) Error!struct { curve: Curve, len: usize } {
        if (try is(of, 0, "para")) {
            const kind = try int(u16, of, 8);
            var numbers: [7]f64 = @splat(0);
            const count = switch (kind) {
                0 => @as(usize, 1),
                1 => 3,
                2 => 4,
                3 => 5,
                4 => 7,
                else => return error.Unread,
            };
            for (numbers[0..count], 0..) |*number, i| number.* = try fixed(of, 12 + 4 * i);
            const g, const a, const b, const c, const d, const e, const f = numbers;
            if (kind != 0 and a == 0) return error.Unread;
            return .{
                .len = 12 + 4 * count,
                .curve = .{
                    .function = switch (kind) {
                        0 => .{ .g = g },
                        1 => .{ .g = g, .a = a, .b = b, .d = -b / a },
                        // (Its `c` is added to both parts.)
                        2 => .{ .g = g, .a = a, .b = b, .d = -b / a, .e = c, .f = c },
                        3 => .{ .g = g, .a = a, .b = b, .c = c, .d = d },
                        else => .{ .g = g, .a = a, .b = b, .c = c, .d = d, .e = e, .f = f },
                    },
                },
            };
        }
        if (!try is(of, 0, "curv")) return error.Unread;
        const count = try int(u32, of, 8);
        // "If n is equal to 0, an identity response is assumed. If n is equal to 1, then the curve value shall be interpreted as a gamma value", in 256ths.
        if (count == 0) return .{ .len = 12, .curve = .{ .function = .{ .g = 1 } } };
        if (count == 1) return .{ .len = 14, .curve = .{ .function = .{ .g = @as(f64, @floatFromInt(try int(u16, of, 12))) / 256 } } };
        const points: Numbers = try .of(of, 12, count, true);
        return .{ .len = 12 + points.bytes.len, .curve = .{ .points = points } };
    }
};
