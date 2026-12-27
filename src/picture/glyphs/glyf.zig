//! The outlines of a TrueType font's letters: `glyf`, with its composites. A beginning: it believes what the file says, so a damaged one can end the process, and it moves nothing
//! by a variable font's settings.

const std = @import("std");
const Allocator = std.mem.Allocator;

/// Within a letter: where a composite has one of its parts.
const Part = struct {
    m: [6]f64 = .{ 1, 0, 0, 1, 0, 0 },

    fn at(self: *const Part, x: f64, y: f64) struct { f64, f64 } {
        return .{ self.m[0] * x + self.m[2] * y + self.m[4], self.m[1] * x + self.m[3] * y + self.m[5] };
    }
};

pub const Face = struct {
    data: []const u8,
    glyf: usize,
    loca: usize,
    long: bool,
    glyphs: u16,
    units_per_em: f64,

    pub fn of(data: []const u8) ?Face {
        const head = tableOf(data, "head") orelse return null;
        return .{
            .data = data,
            .glyf = tableOf(data, "glyf") orelse return null,
            .loca = tableOf(data, "loca") orelse return null,
            .long = u16At(data, head + 50) != 0,
            .glyphs = u16At(data, (tableOf(data, "maxp") orelse return null) + 4),
            .units_per_em = @floatFromInt(u16At(data, head + 18)),
        };
    }

    fn tableOf(data: []const u8, name: *const [4]u8) ?usize {
        for (0..u16At(data, 4)) |i| if (std.mem.eql(u8, data[12 + 16 * i ..][0..4], name)) return u32At(data, 12 + 16 * i + 8);
        return null;
    }

    fn u16At(data: []const u8, at: usize) u16 {
        return std.mem.readInt(u16, data[at..][0..2], .big);
    }

    fn u32At(data: []const u8, at: usize) u32 {
        return std.mem.readInt(u32, data[at..][0..4], .big);
    }

    fn numberAt(data: []const u8, at: usize) f64 {
        return @floatFromInt(@as(i16, @bitCast(u16At(data, at))));
    }

    fn scaleAt(data: []const u8, at: usize) f64 {
        return numberAt(data, at) / 16384;
    }

    /// The letter `id` told to `to`, in the font's units, y going up: `to.move(x, y)`, `to.line(x, y)`, `to.quad(cx, cy, x, y)` and `to.close()`, each of which may fail for
    /// lack of memory.
    pub fn outline(self: *const Face, id: u16, to: anytype) Allocator.Error!void {
        return self.part(id, .{}, to, 0);
    }

    fn part(self: *const Face, id: u16, how: Part, to: anytype, depth: u32) Allocator.Error!void {
        if (id >= self.glyphs or depth > 8) return;
        const starts = .{
            if (self.long) u32At(self.data, self.loca + 4 * @as(usize, id)) else 2 * @as(usize, u16At(self.data, self.loca + 2 * @as(usize, id))),
            if (self.long) u32At(self.data, self.loca + 4 * @as(usize, id) + 4) else 2 * @as(usize, u16At(self.data, self.loca + 2 * @as(usize, id) + 2)),
        };
        const own = self.data[self.glyf + starts[0] .. self.glyf + starts[1]];
        if (own.len == 0) return;
        const contours: i16 = @bitCast(u16At(own, 0));
        if (contours < 0) return self.composite(own, how, to, depth);
        const ends = 10;
        const count = if (contours == 0) 0 else @as(usize, u16At(own, ends + 2 * @as(usize, @intCast(contours)) - 2)) + 1;
        var at = ends + 2 * @as(usize, @intCast(contours));
        at += 2 + u16At(own, at);
        var flags: [1024]u8 = undefined;
        var xs: [1024]f64 = undefined;
        var ys: [1024]f64 = undefined;
        if (count > flags.len) return;
        var i: usize = 0;
        while (i < count) {
            const flag = own[at];
            at += 1;
            var times: usize = 1;
            if (flag & 8 != 0) {
                times += own[at];
                at += 1;
            }
            for (0..times) |_| {
                flags[i] = flag;
                i += 1;
            }
        }
        inline for (.{ .{ &xs, 2, 16 }, .{ &ys, 4, 32 } }) |axis| {
            var value: f64 = 0;
            for (0..count) |k| {
                const short = flags[k] & axis[1] != 0;
                const same = flags[k] & axis[2] != 0;
                if (short) {
                    value += if (same) @as(f64, @floatFromInt(own[at])) else -@as(f64, @floatFromInt(own[at]));
                    at += 1;
                } else if (!same) {
                    value += numberAt(own, at);
                    at += 2;
                }
                axis[0][k] = value;
            }
        }
        var first: usize = 0;
        for (0..@intCast(contours)) |c| {
            const last: usize = u16At(own, ends + 2 * c);
            defer first = last + 1;
            const n = last - first + 1;
            if (n < 2) continue;
            const on = struct {
                fn on(flag: u8) bool {
                    return flag & 1 != 0;
                }
            }.on;
            // Where it begins: at a point on the curve, or halfway between two that are off it.
            var begin: usize = 0;
            while (begin < n and !on(flags[first + begin])) begin += 1;
            const halfway = begin == n;
            if (halfway) begin = 0;
            const start = if (halfway) .{ (xs[first] + xs[last]) / 2, (ys[first] + ys[last]) / 2 } else .{ xs[first + begin], ys[first + begin] };
            const s = how.at(start[0], start[1]);
            try to.move(s[0], s[1]);
            var control: ?[2]f64 = null;
            for (if (halfway) 0 else 1..n + @intFromBool(!halfway)) |k| {
                const j = first + (begin + k) % n;
                const p = [2]f64{ xs[j], ys[j] };
                if (on(flags[j])) {
                    const e = how.at(p[0], p[1]);
                    if (control) |bend| {
                        const q = how.at(bend[0], bend[1]);
                        try to.quad(q[0], q[1], e[0], e[1]);
                    } else try to.line(e[0], e[1]);
                    control = null;
                } else {
                    if (control) |bend| {
                        const q = how.at(bend[0], bend[1]);
                        const e = how.at((bend[0] + p[0]) / 2, (bend[1] + p[1]) / 2);
                        try to.quad(q[0], q[1], e[0], e[1]);
                    }
                    control = p;
                }
            }
            if (control) |bend| {
                const q = how.at(bend[0], bend[1]);
                try to.quad(q[0], q[1], s[0], s[1]);
            }
            try to.close();
        }
    }

    fn composite(self: *const Face, own: []const u8, how: Part, to: anytype, depth: u32) Allocator.Error!void {
        var at: usize = 10;
        while (true) {
            const flags = u16At(own, at);
            const id = u16At(own, at + 2);
            at += 4;
            var m = [6]f64{ 1, 0, 0, 1, 0, 0 };
            if (flags & 1 != 0) {
                m[4] = numberAt(own, at);
                m[5] = numberAt(own, at + 2);
                at += 4;
            } else {
                m[4] = @floatFromInt(@as(i8, @bitCast(own[at])));
                m[5] = @floatFromInt(@as(i8, @bitCast(own[at + 1])));
                at += 2;
            }
            if (flags & 0x08 != 0) {
                m[0] = scaleAt(own, at);
                m[3] = m[0];
                at += 2;
            } else if (flags & 0x40 != 0) {
                m[0] = scaleAt(own, at);
                m[3] = scaleAt(own, at + 2);
                at += 4;
            } else if (flags & 0x80 != 0) {
                for (m[0..4], 0..) |*n, i| n.* = scaleAt(own, at + 2 * i);
                at += 8;
            }
            const o = how.m;
            try self.part(id, .{ .m = .{
                o[0] * m[0] + o[2] * m[1],        o[1] * m[0] + o[3] * m[1],
                o[0] * m[2] + o[2] * m[3],        o[1] * m[2] + o[3] * m[3],
                o[0] * m[4] + o[2] * m[5] + o[4], o[1] * m[4] + o[3] * m[5] + o[5],
            } }, to, depth + 1);
            if (flags & 0x20 == 0) return;
        }
    }
};
