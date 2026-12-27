//! The trial of the design, 25 million instructions for a page of 1280 by 720 with text: written to be measured, not to land. Its own small reader of TrueType; `png.zig` beside it was a writer of PNG.
const std = @import("std");
const png = @import("png.zig");
const A = std.heap.smp_allocator;
fn u16At(d: []const u8, o: usize) u16 {
    return std.mem.readInt(u16, d[o..][0..2], .big);
}
fn i16At(d: []const u8, o: usize) i16 {
    return std.mem.readInt(i16, d[o..][0..2], .big);
}
fn u32At(d: []const u8, o: usize) u32 {
    return std.mem.readInt(u32, d[o..][0..4], .big);
}
const P = struct { x: f32, y: f32 };
const Font = struct {
    d: []const u8,
    glyf: usize,
    loca: usize,
    cmap: usize,
    hmtx: usize,
    n_hm: usize,
    long: bool,
    em: f32,
    fn table(d: []const u8, name: []const u8) usize {
        for (0..u16At(d, 4)) |i| {
            const r = 12 + 16 * i;
            if (std.mem.eql(u8, d[r..][0..4], name)) return u32At(d, r + 8);
        }
        unreachable;
    }
    fn init(d: []const u8) Font {
        const head = table(d, "head");
        const cm = table(d, "cmap");
        var sub: usize = 0;
        for (0..u16At(d, cm + 2)) |i| {
            const s = cm + u32At(d, cm + 4 + 8 * i + 4);
            if (u16At(d, s) == 4) sub = s;
        }
        return .{ .d = d, .glyf = table(d, "glyf"), .loca = table(d, "loca"), .cmap = sub, .hmtx = table(d, "hmtx"), .n_hm = u16At(d, table(d, "hhea") + 34), .long = i16At(d, head + 50) != 0, .em = @floatFromInt(u16At(d, head + 18)) };
    }
    fn glyph(f: *const Font, c: u16) u16 {
        const s = f.cmap;
        const n = u16At(f.d, s + 6) / 2;
        for (0..n) |j| {
            const e = u16At(f.d, s + 14 + 2 * j);
            if (c > e) continue;
            const st = u16At(f.d, s + 16 + 2 * n + 2 * j);
            if (c < st) return 0;
            const dl = u16At(f.d, s + 16 + 4 * n + 2 * j);
            const ro = u16At(f.d, s + 16 + 6 * n + 2 * j);
            if (ro == 0) return c +% dl;
            return u16At(f.d, s + 16 + 6 * n + 2 * j + ro + 2 * (c - st)) +% dl;
        }
        return 0;
    }
    fn advance(f: *const Font, g: u16) f32 {
        return @floatFromInt(u16At(f.d, f.hmtx + 4 * @min(@as(usize, g), f.n_hm - 1)));
    }
    fn at(f: *const Font, g: u16) []const u8 {
        const a: usize = if (f.long) u32At(f.d, f.loca + 4 * @as(usize, g)) else @as(usize, u16At(f.d, f.loca + 2 * @as(usize, g))) * 2;
        const b: usize = if (f.long) u32At(f.d, f.loca + 4 * @as(usize, g) + 4) else @as(usize, u16At(f.d, f.loca + 2 * @as(usize, g) + 2)) * 2;
        return f.d[f.glyf + a .. f.glyf + b];
    }
};
/// Signed areas: what each edge adds to the pixels on its row and to all that are right of them (font-rs, FreeType's and AGG's cells, Blend2D): a sum along the row is the coverage.
const Acc = struct {
    w: usize,
    h: usize,
    a: []f32,
    fn line(s: *Acc, p0: P, p1: P) void {
        if (p0.y == p1.y) return;
        const dir: f32 = if (p0.y < p1.y) 1 else -1;
        const a, const b = if (p0.y < p1.y) .{ p0, p1 } else .{ p1, p0 };
        const dxdy = (b.x - a.x) / (b.y - a.y);
        var x = a.x;
        if (a.y < 0) x -= a.y * dxdy;
        var y: usize = @intFromFloat(@max(a.y, 0));
        const end: usize = @min(s.h, @as(usize, @intFromFloat(@ceil(@max(b.y, 0)))));
        while (y < end) : (y += 1) {
            const row = s.a[y * s.w ..];
            const fy: f32 = @floatFromInt(y);
            const dy = @min(fy + 1, b.y) - @max(fy, a.y);
            const xn = x + dxdy * dy;
            const d = dy * dir;
            const x0, const x1 = if (x < xn) .{ x, xn } else .{ xn, x };
            const x0f = @floor(x0);
            const x0i: usize = @intFromFloat(x0f);
            const x1c = @ceil(x1);
            const x1i: usize = @intFromFloat(x1c);
            if (x1i <= x0i + 1) {
                const xm = 0.5 * (x + xn) - x0f;
                row[x0i] += d - d * xm;
                row[x0i + 1] += d * xm;
            } else {
                const s_ = 1 / (x1 - x0);
                const x0r = x0 - x0f;
                const a0 = 0.5 * s_ * (1 - x0r) * (1 - x0r);
                const x1r = x1 - x1c + 1;
                const am = 0.5 * s_ * x1r * x1r;
                row[x0i] += d * a0;
                if (x1i == x0i + 2) row[x0i + 1] += d * (1 - a0 - am) else {
                    const a1 = s_ * (1.5 - x0r);
                    row[x0i + 1] += d * (a1 - a0);
                    for (x0i + 2..x1i - 1) |xi| row[xi] += d * s_;
                    const a2 = a1 + @as(f32, @floatFromInt(x1i - x0i - 3)) * s_;
                    row[x1i - 1] += d * (1 - a2 - am);
                }
                row[x1i] += d * am;
            }
            x = xn;
        }
    }
    fn quad(s: *Acc, p0: P, c: P, p1: P) void {
        const dx = p0.x - 2 * c.x + p1.x;
        const dy = p0.y - 2 * c.y + p1.y;
        const dd = dx * dx + dy * dy;
        if (dd < 0.333) return s.line(p0, p1);
        const n: usize = 1 + @as(usize, @intFromFloat(@sqrt(@sqrt(3 * dd))));
        var p = p0;
        for (1..n + 1) |i| {
            const t = @as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(n));
            const u = 1 - t;
            const q: P = .{ .x = u * u * p0.x + 2 * u * t * c.x + t * t * p1.x, .y = u * u * p0.y + 2 * u * t * c.y + t * t * p1.y };
            s.line(p, q);
            p = q;
        }
    }
};
const Mask = struct { x: i32 = 0, y: i32 = 0, w: usize = 0, h: usize = 0, a: []u8 = &.{} };
fn outline(f: *const Font, g: u16, scale: f32, dx: f32, dy: f32, acc: *Acc) void {
    const r = f.at(g);
    if (r.len == 0) return;
    const nc = i16At(r, 0);
    if (nc < 0) {
        var o: usize = 10;
        while (true) {
            const fl = u16At(r, o);
            const gi = u16At(r, o + 2);
            o += 4;
            const ax: f32 = if (fl & 1 != 0) @floatFromInt(i16At(r, o)) else @floatFromInt(@as(i8, @bitCast(r[o])));
            const ay: f32 = if (fl & 1 != 0) @floatFromInt(i16At(r, o + 2)) else @floatFromInt(@as(i8, @bitCast(r[o + 1])));
            o += if (fl & 1 != 0) 4 else 2;
            outline(f, gi, scale, dx + ax * scale, dy - ay * scale, acc);
            if (fl & 0x20 == 0) return;
        }
    }
    const n: usize = @as(usize, u16At(r, 10 + 2 * @as(usize, @intCast(nc)) - 2)) + 1;
    var flags: [512]u8 = undefined;
    var pts: [512]P = undefined;
    var o = 10 + 2 * @as(usize, @intCast(nc));
    o += 2 + u16At(r, o);
    var i: usize = 0;
    while (i < n) {
        const fl = r[o];
        o += 1;
        flags[i] = fl;
        i += 1;
        if (fl & 8 != 0) {
            for (0..r[o]) |_| {
                flags[i] = fl;
                i += 1;
            }
            o += 1;
        }
    }
    var v: i32 = 0;
    for (0..n) |k| {
        const fl = flags[k];
        if (fl & 2 != 0) {
            v += if (fl & 16 != 0) @as(i32, r[o]) else -@as(i32, r[o]);
            o += 1;
        } else if (fl & 16 == 0) {
            v += i16At(r, o);
            o += 2;
        }
        pts[k].x = @as(f32, @floatFromInt(v)) * scale + dx;
    }
    v = 0;
    for (0..n) |k| {
        const fl = flags[k];
        if (fl & 4 != 0) {
            v += if (fl & 32 != 0) @as(i32, r[o]) else -@as(i32, r[o]);
            o += 1;
        } else if (fl & 32 == 0) {
            v += i16At(r, o);
            o += 2;
        }
        pts[k].y = dy - @as(f32, @floatFromInt(v)) * scale;
    }
    var first: usize = 0;
    for (0..@intCast(nc)) |c| {
        const last: usize = u16At(r, 10 + 2 * c);
        defer first = last + 1;
        if (last < first + 1) continue;
        const m = last - first + 1;
        const half = struct {
            fn mid(a: P, b: P) P {
                return .{ .x = (a.x + b.x) / 2, .y = (a.y + b.y) / 2 };
            }
        }.mid;
        const start = if (flags[first] & 1 != 0) pts[first] else if (flags[last] & 1 != 0) pts[last] else half(pts[first], pts[last]);
        var p = start;
        var ctl: ?P = null;
        for (0..m + 1) |k| {
            const q = first + k % m;
            const on = flags[q] & 1 != 0;
            const pt = pts[q];
            if (k == 0 and on) continue;
            if (on) {
                if (ctl) |z| acc.quad(p, z, pt) else acc.line(p, pt);
                p = pt;
                ctl = null;
            } else {
                if (k == m) break;
                if (ctl) |z| {
                    const e = half(z, pt);
                    acc.quad(p, z, e);
                    p = e;
                }
                ctl = pt;
            }
        }
        if (ctl) |z| acc.quad(p, z, start) else acc.line(p, start);
    }
}
var buffer: [256 * 256]f32 = undefined;
fn mask(f: *const Font, g: u16, size: f32, sub: f32) !Mask {
    const r = f.at(g);
    if (r.len == 0) return .{};
    const s = size / f.em;
    const l = @floor(@as(f32, @floatFromInt(i16At(r, 2))) * s + sub);
    const t = @floor(-@as(f32, @floatFromInt(i16At(r, 8))) * s);
    const ri = @ceil(@as(f32, @floatFromInt(i16At(r, 6))) * s + sub);
    const b = @ceil(-@as(f32, @floatFromInt(i16At(r, 4))) * s);
    const w: usize = @intFromFloat(ri - l);
    const h: usize = @intFromFloat(b - t);
    var acc: Acc = .{ .w = w + 2, .h = h, .a = buffer[0 .. (w + 2) * h] };
    @memset(acc.a, 0);
    outline(f, g, s, sub - l, -t, &acc);
    const out = try A.alloc(u8, w * h);
    for (0..h) |y| {
        var sum: f32 = 0;
        for (0..w) |x| {
            sum += acc.a[y * acc.w + x];
            out[y * w + x] = @intFromFloat(@min(@abs(sum), 1) * 255 + 0.5);
        }
    }
    return .{ .x = @intFromFloat(l), .y = @intFromFloat(t), .w = w, .h = h, .a = out };
}
const V = @Vector(8, u16);
const W = 1280;
const H = 720;
fn div(v: V) V {
    const s = v + @as(V, @splat(128));
    return (s + (s >> @splat(8))) >> @splat(8);
}
fn blit(px: []u32, m: *const Mask, ox: i32, oy: i32, color: u32) void {
    const c: [4]u8 = @bitCast(color);
    for (0..m.h) |y| {
        const py = oy + m.y + @as(i32, @intCast(y));
        if (py < 0 or py >= H) continue;
        for (0..m.w) |x| {
            const a = m.a[y * m.w + x];
            if (a == 0) continue;
            const qx = ox + m.x + @as(i32, @intCast(x));
            if (qx < 0 or qx >= W) continue;
            const p: *[4]u8 = @ptrCast(&px[@as(usize, @intCast(py)) * W + @as(usize, @intCast(qx))]);
            for (0..4) |k| {
                const v = @as(u32, c[k]) * a + @as(u32, p[k]) * (255 - a) + 128;
                p[k] = @intCast((v + (v >> 8)) >> 8);
            }
        }
    }
}
pub fn main(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    const what = args[1];
    const n = try std.fmt.parseInt(usize, args[2], 10);
    const file = try std.Io.Dir.cwd().readFileAlloc(init.io, args[3], A, .unlimited);
    const font: Font = .init(file);
    const px = try A.alloc(u32, W * H);
    const text = "The quick brown fox jumps over the lazy dog, and 1234567890 more of them read on (as they do) in every page. ";
    const size: f32 = 16;
    var masks: [128][4]Mask = undefined;
    var glyphs: [128]u16 = undefined;
    for (0..128) |c| glyphs[c] = font.glyph(@intCast(c));
    if (std.mem.eql(u8, what, "none")) return;
    if (std.mem.eql(u8, what, "masks")) {
        for (0..n) |_| for (33..127) |c| for (0..4) |s| {
            masks[c][s] = try mask(&font, glyphs[c], size, @as(f32, @floatFromInt(s)) / 4);
        };
        return;
    }
    for (32..127) |c| for (0..4) |s| {
        masks[c][s] = try mask(&font, glyphs[c], size, @as(f32, @floatFromInt(s)) / 4);
    };
    const picture = try A.alloc(u32, 200 * 150);
    for (picture, 0..) |*p, i| p.* = @as(u32, @truncate(i *% 2654435761)) | 0xFF000000;
    var out: []u8 = &.{};
    png.fast = std.mem.indexOf(u8, what, "fast") != null;
    for (0..n) |_| {
        const all = std.mem.eql(u8, what, "page") or std.mem.startsWith(u8, what, "png");
        if (all or std.mem.eql(u8, what, "rects")) {
            @memset(px, 0xFFFFFFFF);
            for (0..400) |i| {
                const x = (i * 97) % 1000;
                const y = (i * 53) % 680;
                const w = 40 + (i * 31) % 240;
                const h = 10 + (i * 17) % 60;
                const c: u32 = 0xFF000000 | @as(u32, @truncate(0xF0F0F0 -% (i % 7) * 0x010203));
                for (y..@min(H, y + h)) |yy| @memset(px[yy * W + x ..][0..@min(w, W - x)], c);
            }
        }
        if (all or std.mem.eql(u8, what, "text")) {
            var x: f32 = 20;
            var y: i32 = 30;
            for (0..4000) |i| {
                const c = text[i % text.len];
                const whole = @floor(x);
                const s: usize = @intFromFloat((x - whole) * 4);
                blit(px, &masks[c][s], @intFromFloat(whole), y, 0xFF202020);
                x += font.advance(glyphs[c]) * size / font.em;
                if (x > W - 60) {
                    x = 20;
                    y += 20;
                }
            }
        }
        if ((all and !std.mem.endsWith(u8, what, "plain")) or std.mem.eql(u8, what, "pictures")) for (0..6) |i| {
            const x0 = 200 * i + 20;
            const y0 = 560;
            for (0..120) |y| for (0..160) |x| { // bilinear, 200x150 into 160x120
                const fx = (@as(f32, @floatFromInt(x)) + 0.5) * 1.25 - 0.5;
                const fy = (@as(f32, @floatFromInt(y)) + 0.5) * 1.25 - 0.5;
                const ix: usize = @intFromFloat(@max(fx, 0));
                const iy: usize = @intFromFloat(@max(fy, 0));
                const ax: V = @splat(@intFromFloat((fx - @floor(fx)) * 255));
                const ay: V = @splat(@intFromFloat((fy - @floor(fy)) * 255));
                const wide = struct {
                    fn g(p: u32) V {
                        const b: @Vector(4, u8) = @bitCast(p);
                        const q: @Vector(4, u16) = b;
                        return @shuffle(u16, q, @as(@Vector(4, u16), @splat(0)), [8]i32{ 0, 1, 2, 3, -1, -1, -1, -1 });
                    }
                }.g;
                const x1 = @min(ix + 1, 199);
                const y1 = @min(iy + 1, 149);
                const m255: V = @splat(255);
                const top = div(wide(picture[iy * 200 + ix]) * (m255 - ax) + wide(picture[iy * 200 + x1]) * ax);
                const bot = div(wide(picture[y1 * 200 + ix]) * (m255 - ax) + wide(picture[y1 * 200 + x1]) * ax);
                const v: @Vector(8, u8) = @intCast(div(top * (m255 - ay) + bot * ay));
                const a: [8]u8 = v;
                px[(y0 + y) * W + x0 + x] = @bitCast(a[0..4].*);
            };
        };
        if (std.mem.startsWith(u8, what, "png")) out = try png.encode(A, W, H, std.mem.sliceAsBytes(px));
    }
    if (out.len != 0 and args.len > 4) try std.Io.Dir.cwd().writeFile(init.io, .{ .sub_path = args[4], .data = out });
    std.mem.doNotOptimizeAway(px.ptr);
}
