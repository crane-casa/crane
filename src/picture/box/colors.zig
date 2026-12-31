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

/// The two colours of a border that looks carved or raised: `inset`, `outset`, `groove` and `ridge`.
pub const Relief = struct { dark: dl.Color, light: dl.Color };

/// How far a side goes from the border's colour: this much of the way between nothing and full, for the strongest of red, green and blue.
const relief_step = 0.33;
/// As dark as #202020, and as light as #EBEBEB, by `luminance`.
const very_dark = 0.014446;
const very_light = 0.8308;

/// Backgrounds 3 3.2 asks for "two colors that are slightly lighter and darker than the specified" one, leaves which to the browser, and says that
/// "border colors close to black or white may need different color calculations". Written from what the browsers show of 9,000 colours, of which the test beside this holds some fifty:
/// - Chrome 160 and Safari 27.3 have a side a third darker and one a third lighter. For a colour that is dark already both are lighter, for there is no darker one to be seen; one that is
///   nearly white is its own light side, or that side would be gone on a white page. How dark and how light goes by the luminance.
/// - Firefox 162 has two thirds of the colour and the colour itself, and two greys for black alone.
/// Crane does as the first two: the sides can be told apart for every colour. With Firefox's rule they are nearly one on a dark border: #202020 is beside #151515, 1.1 to 1.
pub fn reliefOf(color: dl.Color) Relief {
    const light = luminance(color);
    if (light <= very_dark) return .{ .dark = moved(color, relief_step), .light = moved(color, 2 * relief_step) };
    return .{ .dark = moved(color, -relief_step), .light = if (light > very_light) color else moved(color, relief_step) };
}

/// `color` with its strongest part moved by `step` and the two others in proportion, so that it keeps its hue. Black has none and becomes a grey.
fn moved(color: dl.Color, step: f32) dl.Color {
    const strongest = @max(color.red, color.green, color.blue);
    const wanted = std.math.clamp(strongest + step, 0, 1);
    var out = color;
    inline for (.{ "red", "green", "blue" }) |part| @field(out, part) = if (strongest > 0) @field(color, part) / strongest * wanted else wanted;
    return out;
}

/// How light a colour is to the eye, 0 to 1: the Y of Color 4's `lin_sRGB_to_XYZ`.
fn luminance(color: dl.Color) f32 {
    var out: f32 = 0;
    inline for (.{ "red", "green", "blue" }, .{ 0.2126, 0.7152, 0.0722 }) |part, share| {
        const value = @field(color, part);
        out += share * if (value <= 0.04045) value / 12.92 else std.math.pow(f32, (value + 0.055) / 1.055, 2.4);
    }
    return out;
}
