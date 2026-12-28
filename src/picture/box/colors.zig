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
/// Blink takes 0.33 from the strongest part of the colour for the dark one, and gives as much to the light one where the two would hardly differ
/// (box_border_painter.cc `CalculateBorderStyleColor`, color.cc `Dark`, `Light`; BSD), WebKit half as it is for the dark ones alone (`BorderPainter::calculateBorderStyleColor`),
/// Gecko goes by how bright the colour is (nsStyleUtil `GetSpecial3DColors`). The first is taken, and for a colour that is nearly black WebKit's: such a one has no darker one, and both sides
/// are lighter than it says, the one as much again as the other (0x54 and 0xA8 for black; 0x4C and 0xB2 in Firefox 162).
pub fn shaded(color: dl.Color) struct { dark: dl.Color, light: dl.Color } {
    const most = @max(color.red, color.green, color.blue);
    if (most < 0.125) return .{ .dark = lighter(color), .light = lighter(lighter(color)) };
    const dark = scaled(color, @max(0, (most - 0.33) / most));
    const light = if (contrast(color, dark) >= 1.75) color else lighter(color);
    return .{ .dark = dark, .light = light };
}

fn lighter(color: dl.Color) dl.Color {
    const most = @max(color.red, color.green, color.blue);
    return if (most <= 0) .{ .red = 0.33, .green = 0.33, .blue = 0.33, .alpha = color.alpha } else scaled(color, @min(1, most + 0.33) / most);
}

fn scaled(color: dl.Color, by: f32) dl.Color {
    return .{ .red = color.red * by, .green = color.green * by, .blue = color.blue * by, .alpha = color.alpha };
}

/// The contrast ratio of WCAG 2.
fn contrast(a: dl.Color, b: dl.Color) f32 {
    const x = luminance(a);
    const y = luminance(b);
    return (@max(x, y) + 0.05) / (@min(x, y) + 0.05);
}

fn luminance(color: dl.Color) f32 {
    var all: f32 = 0;
    for ([3]f32{ color.red, color.green, color.blue }, [3]f32{ 0.2126, 0.7152, 0.0722 }) |part, share| {
        const c = std.math.clamp(part, 0, 1);
        all += share * (if (c <= 0.04045) c / 12.92 else std.math.pow(f32, (c + 0.055) / 1.055, 2.4));
    }
    return all;
}
