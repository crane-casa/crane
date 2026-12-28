//! The colours of a style as a list has them.

const std = @import("std");
const css = @import("css");
const dl = @import("display_list");

const Allocator = std.mem.Allocator;
const Color = css.style_values.Color;
const Rgba = css.style_values.RgbaColor;
const ComputedStyle = css.computed_style.ComputedStyle;
const Longhand = css.properties.Longhand;

/// The alpha is one of 255 steps, as the three others are and as Chrome, Firefox and Safari keep a colour of `rgb()`: half of black over white is 127 for all of them.
pub fn of(rgba: Rgba) dl.Color {
    var out: dl.Color = .hex(@as(u24, rgba.r) << 16 | @as(u24, rgba.g) << 8 | rgba.b);
    out.alpha = @round(std.math.clamp(rgba.a, 0, 1) * 255) / 255;
    return out;
}

/// The used value of a longhand that is a colour.
pub fn used(style: *const ComputedStyle, longhand: Longhand) dl.Color {
    const value = style.get(longhand);
    // One that is made of `currentcolor`, a mixture or a color that begins with it, is made of this element's (CSS Color 5 2, 4.1: such a color inherits as it is said).
    if (value == .color and value.color != .current and value.color.absolute() == null) if (style.resolvedColor(longhand, style.allocator)) |resolved| {
        defer resolved.release();
        if (resolved.absolute()) |rgba| return of(rgba);
    } else |_| {};
    return of(style.usedColor(longhand));
}

/// A colour in another value of `style`, a shadow's or a gradient's: `currentcolor` in it is the style's `color`.
pub fn within(allocator: Allocator, style: *const ComputedStyle, color: Color) Allocator.Error!dl.Color {
    if (color.absolute()) |rgba| return of(rgba);
    const resolved = try color.resolveComputed(allocator, .{ .scheme = style.flags.used_color_scheme, .current = .{ .rgba = style.usedColor(.color) } });
    defer resolved.release();
    return if (resolved.absolute()) |rgba| of(rgba) else used(style, .color);
}

/// `color` on `ground`, which nothing is seen through.
pub fn over(color: dl.Color, ground: dl.Color) dl.Color {
    var out = ground;
    inline for (.{ "red", "green", "blue" }) |part| @field(out, part) += (@field(color, part) - @field(ground, part)) * color.alpha;
    return out;
}

/// The darker colour of a border that looks as if light fell on it from the top left (`inset`, `groove`), and the lighter one (Backgrounds 3 4.2: "The color of borders
/// for the groove, ridge, inset and outset keywords depends on the element's border color properties, but UAs may choose their own algorithm to calculate the actual
/// colors used").
///
/// As Chrome 160 and Safari 27.3 have them, which are one another's in each of the ten colours that they were asked for: the dark side has 0.33 less of the strongest part of the
/// colour, and the light one as much more, for one that is not nearly white. What is nearly black has no darker one: both sides are lighter than it says, the one as much again as the
/// other. (WebKit's `BorderPainter::calculateBorderStyleColor` and `Color::darkened`, BSD, read for the rule. Firefox 162 has the colour itself on the light side and two thirds of it on the
/// dark one, where a dark gray is hardly seen to be raised.)
pub fn shaded(color: dl.Color) struct { dark: dl.Color, light: dl.Color } {
    if (distance(color, .black) <= distance(.hex(0x202020), .black)) return .{ .dark = lighter(color), .light = lighter(lighter(color)) };
    const most = @max(color.red, color.green, color.blue);
    return .{
        .dark = scaled(color, @max(0, (most - 0.33) / most)),
        .light = if (distance(color, .white) <= distance(.hex(0xEBEBEB), .white)) color else lighter(color),
    };
}

fn distance(a: dl.Color, b: dl.Color) f32 {
    const by: [3]f32 = .{ a.red - b.red, a.green - b.green, a.blue - b.blue };
    return by[0] * by[0] + by[1] * by[1] + by[2] * by[2];
}

fn lighter(color: dl.Color) dl.Color {
    const most = @max(color.red, color.green, color.blue);
    return if (most <= 0) .{ .red = 0.33, .green = 0.33, .blue = 0.33, .alpha = color.alpha } else scaled(color, @min(1, most + 0.33) / most);
}

fn scaled(color: dl.Color, by: f32) dl.Color {
    return .{ .red = color.red * by, .green = color.green * by, .blue = color.blue * by, .alpha = color.alpha };
}
