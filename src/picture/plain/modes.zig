//! Compositing and Blending 1: one colour put on another, both multiplied with their alpha. As the specification writes it, one case after the other.

const std = @import("std");
const dl = @import("display_list");

const Rgba = @Vector(4, f64);
const Rgb = [3]f64;

/// What is there once `s` was put on `b`.
pub fn put(mode: dl.Mode, b: Rgba, s: Rgba) Rgba {
    const as = s[3];
    const ab = b[3];
    // Its operators (9.1): how much of each stays.
    const fractions: ?[2]f64 = switch (mode) {
        .normal => .{ 1, 1 - as },
        .clear => .{ 0, 0 },
        .copy => .{ 1, 0 },
        .source_in => .{ ab, 0 },
        .source_out => .{ 1 - ab, 0 },
        .source_atop => .{ ab, 1 - as },
        .destination_over => .{ 1 - ab, 1 },
        .destination_in => .{ 0, as },
        .destination_out => .{ 0, 1 - as },
        .destination_atop => .{ 1 - ab, as },
        .xor => .{ 1 - ab, 1 - as },
        .plus_lighter => .{ 1, 1 },
        else => null,
    };
    if (fractions) |f| return @min(@as(Rgba, @splat(1)), s * @as(Rgba, @splat(f[0])) + b * @as(Rgba, @splat(f[1])));
    // Its blend modes (10): the two mixed where both are, and each alone where the other is not.
    if (as == 0) return b;
    if (ab == 0) return s;
    const cs = Rgb{ s[0] / as, s[1] / as, s[2] / as };
    const cb = Rgb{ b[0] / ab, b[1] / ab, b[2] / ab };
    const mixed: Rgb = switch (mode) {
        .hue => withLight(withSaturation(cs, saturation(cb)), light(cb)),
        .saturation => withLight(withSaturation(cb, saturation(cs)), light(cb)),
        .color => withLight(cs, light(cb)),
        .luminosity => withLight(cb, light(cs)),
        else => .{ each(mode, cb[0], cs[0]), each(mode, cb[1], cs[1]), each(mode, cb[2], cs[2]) },
    };
    var out: Rgba = undefined;
    inline for (0..3) |k| out[k] = (1 - as) * b[k] + (1 - ab) * s[k] + as * ab * mixed[k];
    out[3] = as + ab - as * ab;
    return out;
}

fn each(mode: dl.Mode, b: f64, s: f64) f64 {
    return switch (mode) {
        .multiply => b * s,
        .screen => b + s - b * s,
        .overlay => each(.hard_light, s, b),
        .darken => @min(b, s),
        .lighten => @max(b, s),
        .color_dodge => if (b == 0) 0 else if (s >= 1) 1 else @min(1, b / (1 - s)),
        .color_burn => if (b >= 1) 1 else if (s <= 0) 0 else 1 - @min(1, (1 - b) / s),
        .hard_light => if (s <= 0.5) b * 2 * s else each(.screen, b, 2 * s - 1),
        .soft_light => if (s <= 0.5) b - (1 - 2 * s) * b * (1 - b) else b + (2 * s - 1) * ((if (b <= 0.25) ((16 * b - 12) * b + 4) * b else @sqrt(b)) - b),
        .difference => @abs(b - s),
        .exclusion => b + s - 2 * b * s,
        else => s,
    };
}

fn light(c: Rgb) f64 {
    return 0.3 * c[0] + 0.59 * c[1] + 0.11 * c[2];
}

fn withLight(c: Rgb, l: f64) Rgb {
    const d = l - light(c);
    var out: Rgb = .{ c[0] + d, c[1] + d, c[2] + d };
    const own = light(out);
    const least = @min(out[0], out[1], out[2]);
    const most = @max(out[0], out[1], out[2]);
    for (&out) |*n| {
        if (least < 0) n.* = own + (n.* - own) * own / (own - least);
        if (most > 1) n.* = own + (n.* - own) * (1 - own) / (most - own);
    }
    return out;
}

fn saturation(c: Rgb) f64 {
    return @max(c[0], c[1], c[2]) - @min(c[0], c[1], c[2]);
}

fn withSaturation(c: Rgb, s: f64) Rgb {
    const least = @min(c[0], c[1], c[2]);
    const most = @max(c[0], c[1], c[2]);
    if (most == least) return .{ 0, 0, 0 };
    var out: Rgb = undefined;
    for (&out, c) |*to, n| to.* = (n - least) * s / (most - least);
    return out;
}

test "colours that the specification and every browser agree on" {
    const testing = std.testing;
    const near = struct {
        fn near(want: Rgba, got: Rgba) !void {
            inline for (0..4) |i| try testing.expectApproxEqAbs(want[i], got[i], 1e-9);
        }
    }.near;
    const red: Rgba = .{ 1, 0, 0, 1 };
    const half_blue: Rgba = .{ 0, 0, 0.5, 0.5 };
    try near(.{ 0.5, 0, 0.5, 1 }, put(.normal, red, half_blue));
    try near(.{ 0, 0, 0, 0 }, put(.clear, red, half_blue));
    try near(half_blue, put(.copy, red, half_blue));
    try near(.{ 0.5, 0, 0, 0.5 }, put(.destination_in, red, half_blue));
    try near(.{ 0.5, 0, 0, 0.5 }, put(.destination_out, red, half_blue));
    try near(red, put(.destination_over, red, half_blue));
    try near(.{ 0.5, 0, 0, 1 }, put(.multiply, red, half_blue));
    try near(.{ 1, 0, 0.5, 1 }, put(.screen, red, half_blue));
    try near(.{ 1, 0, 1, 1 }, put(.difference, red, .{ 0, 0, 1, 1 }));
    // The light of white on red is white, and red's colour on grey is a light red.
    try near(.{ 1, 1, 1, 1 }, put(.luminosity, red, .{ 1, 1, 1, 1 }));
    try near(.{ 0.3, 0.3, 0.3, 1 }, put(.saturation, red, .{ 0.5, 0.5, 0.5, 1 }));
}
