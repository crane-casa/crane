//! Compositing and Blending 1: one colour put on another in any mode, both multiplied with their alpha.

const std = @import("std");
const hot = @import("invariant").hot;
const dl = @import("display_list");
const pixels = @import("pixels.zig");
const Exact = pixels.Exact;

fn all(n: f32) callconv(hot) Exact {
    return @splat(n);
}

/// Whether a colour of nothing changes what it is put on: such a mode is felt beside a sheet, too.
pub fn changesBeside(mode: dl.Mode) bool {
    return switch (mode) {
        .clear, .copy, .source_in, .source_out, .destination_in, .destination_atop => true,
        else => false,
    };
}

/// `count` pixels of `row`, onto which those of `colors` are put, each times `opacity`; and of what comes out as much as `mask` says, the rest as it was.
pub fn put(mode: dl.Mode, row: pixels.Pixels, colors: pixels.Read, mask: ?[]const u8, opacity: f32) void {
    switch (mode) {
        inline else => |known| rowOf(known, row, colors, mask, opacity),
        _ => {},
    }
}

fn rowOf(comptime mode: dl.Mode, row: pixels.Pixels, colors: pixels.Read, mask: ?[]const u8, opacity: f32) void {
    for (row, colors, 0..) |*to, color, i| {
        if (color == 0 and !comptime changesBeside(mode)) continue;
        const under = pixels.exact(to.*);
        var out = one(mode, under, pixels.exact(color) * all(opacity));
        if (mask) |amounts| {
            if (amounts[i] == 0) continue;
            out = under + (out - under) * all(@as(f32, @floatFromInt(amounts[i])) / 255);
        }
        to.* = pixels.rounded(out);
    }
}

/// What is there once `s` was put on `b`.
pub fn one(comptime mode: dl.Mode, b: Exact, s: Exact) callconv(hot) Exact {
    const as = s[3];
    const ab = b[3];
    return switch (mode) {
        // Its operators (9.1): how much of each stays.
        .normal => s + b * all(1 - as),
        .clear => all(0),
        .copy => s,
        .source_in => s * all(ab),
        .source_out => s * all(1 - ab),
        .source_atop => s * all(ab) + b * all(1 - as),
        .destination_over => s * all(1 - ab) + b,
        .destination_in => b * all(as),
        .destination_out => b * all(1 - as),
        .destination_atop => s * all(1 - ab) + b * all(as),
        .xor => s * all(1 - ab) + b * all(1 - as),
        .plus_lighter => @min(all(1), s + b),
        // Its blend modes (10): the two mixed where both are, and each alone where the other is not. (Written for colours that are multiplied with alpha.)
        .multiply => both(b, s, b * s),
        .screen => both(b, s, s * all(ab) + b * all(as) - s * b),
        .darken => both(b, s, @min(s * all(ab), b * all(as))),
        .lighten => both(b, s, @max(s * all(ab), b * all(as))),
        .difference => both(b, s, @abs(s * all(ab) - b * all(as))),
        .exclusion => both(b, s, s * all(ab) + b * all(as) - all(2) * s * b),
        .hard_light => both(b, s, hardLight(b, s)),
        .overlay => both(b, s, hardLight(s, b)),
        .color_dodge, .color_burn, .soft_light, .hue, .saturation, .color, .luminosity => blk: {
            if (as <= 0) break :blk b;
            if (ab <= 0) break :blk s;
            const cb = b / all(ab);
            const cs = s / all(as);
            const mixed: Exact = switch (mode) {
                .color_dodge => .{ dodge(cb[0], cs[0]), dodge(cb[1], cs[1]), dodge(cb[2], cs[2]), 1 },
                .color_burn => .{ burn(cb[0], cs[0]), burn(cb[1], cs[1]), burn(cb[2], cs[2]), 1 },
                .soft_light => .{ soft(cb[0], cs[0]), soft(cb[1], cs[1]), soft(cb[2], cs[2]), 1 },
                .hue => withLight(withSaturation(cs, saturation(cb)), light(cb)),
                .saturation => withLight(withSaturation(cb, saturation(cs)), light(cb)),
                .color => withLight(cs, light(cb)),
                else => withLight(cb, light(cs)),
            };
            break :blk both(b, s, mixed * all(as * ab));
        },
        _ => s,
    };
}

/// Each where the other is not, and `mixed`, which is multiplied with both alphas, where both are.
fn both(b: Exact, s: Exact, mixed: Exact) callconv(hot) Exact {
    const as = s[3];
    const ab = b[3];
    const color = b * all(1 - as) + s * all(1 - ab) + mixed;
    return .{ color[0], color[1], color[2], as + ab - as * ab };
}

/// Where the upper one is dark both multiplied, and where it is light both screened; each times both alphas.
fn hardLight(b: Exact, s: Exact) callconv(hot) Exact {
    const as = all(s[3]);
    const ab = all(b[3]);
    const dark = all(2) * s * b;
    const lit = as * ab - all(2) * (ab - b) * (as - s);
    return @select(f32, all(2) * s <= as, dark, lit);
}

fn dodge(b: f32, s: f32) f32 {
    return if (b <= 0) 0 else if (s >= 1) 1 else @min(1, b / (1 - s));
}

fn burn(b: f32, s: f32) f32 {
    return if (b >= 1) 1 else if (s <= 0) 0 else 1 - @min(1, (1 - b) / s);
}

fn soft(b: f32, s: f32) f32 {
    if (s <= 0.5) return b - (1 - 2 * s) * b * (1 - b);
    return b + (2 * s - 1) * ((if (b <= 0.25) ((16 * b - 12) * b + 4) * b else @sqrt(b)) - b);
}

fn light(c: Exact) f32 {
    return 0.3 * c[0] + 0.59 * c[1] + 0.11 * c[2];
}

fn withLight(c: Exact, l: f32) Exact {
    var out = c + all(l - light(c));
    const own = light(out);
    const least = @min(out[0], out[1], out[2]);
    const most = @max(out[0], out[1], out[2]);
    // (Where all three are the same but for a rounding there is nothing to bring nearer.)
    if (least < 0 and own > least) out = all(own) + (out - all(own)) * all(own / (own - least));
    if (most > 1 and most > own) out = all(own) + (out - all(own)) * all((1 - own) / (most - own));
    return out;
}

fn saturation(c: Exact) f32 {
    return @max(c[0], c[1], c[2]) - @min(c[0], c[1], c[2]);
}

fn withSaturation(c: Exact, s: f32) Exact {
    const least = @min(c[0], c[1], c[2]);
    const most = @max(c[0], c[1], c[2]);
    return if (most <= least) all(0) else (c - all(least)) * all(s / (most - least));
}

test "every mode is as the plain drawer has it" {
    const testing = std.testing;
    if (!@hasDecl(@import("plain"), "modes")) return error.SkipZigTest;
    const plain = @import("plain").modes;
    var prng: std.Random.DefaultPrng = .init(testing.random_seed);
    const random = prng.random();
    const color = struct {
        fn color(r: std.Random) Exact {
            const a: f32 = switch (r.uintLessThan(u8, 4)) {
                0 => 0,
                1 => 1,
                else => r.float(f32),
            };
            const part = struct {
                fn part(s: std.Random) f32 {
                    return @as(f32, @floatFromInt(s.uintAtMost(u8, 4))) / 4;
                }
            }.part;
            return .{ part(r) * a, part(r) * a, part(r) * a, a };
        }
    }.color;
    for (0..2000) |_| {
        const b = color(random);
        const s = color(random);
        inline for (comptime std.enums.values(dl.Mode)) |mode| {
            const want = plain.put(mode, b, s);
            const got = one(mode, b, s);
            inline for (0..4) |k| testing.expectApproxEqAbs(@as(f32, @floatCast(want[k])), got[k], 1e-4) catch |err| {
                std.debug.print("{t}: {any} on {any} is {any}, not {any}\n", .{ mode, s, b, got, want });
                return err;
            };
        }
    }
}
