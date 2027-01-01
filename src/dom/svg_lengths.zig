//! An SVGLength's value in user units (SVG 2 types.html 4.5.2, value getter
//! steps 1-5) and back: the "viewport size" and "font size" bases a length
//! resolves against, without layout.
//!
//! Ruling svgtyped1-4 (Crane has style, not layout):
//! - absolute units (px, cm, mm, Q, in, pt, pc, a unitless number) are exact;
//! - a percentage resolves against the SVG viewport of the length's
//!   associated element - the nearest svg ancestor's viewBox size when it
//!   has a valid viewBox, else that svg element's width and height, each
//!   resolved as a length itself (coords.html 8.9 "Units"). An outermost svg
//!   element's is its content box, as large as the page has laid it out, when a
//!   script asks (`Context.by_script`; GitHub #1710). THE APPROXIMATION: for
//!   anybody else, who may be the layout, one that is sized by a percentage or
//!   auto is as large as the initial containing block;
//! - em and rem read the computed font-size of the element and of the root
//!   element (dom.style's computed style); ex, ch, cap and ic, which need
//!   font metrics Crane's style system does not give, take CSS Values 4's
//!   fallbacks (6.1.1: "0.5em" for ex and ch, 1em for ic) and the cap height
//!   as 0.7em; lh and rlh take line-height's "normal" as 1.2em;
//! - viewport units read the document's viewport (its media values).
//! A length with no associated element (createSVGLength, a detached list
//! item) resolves against 100 and the initial font-size, 16px (4.5.2 steps
//! 3-4), as SVGLength-px.html expects.
//!
//! Lane svgtyped1, batch B, #96.
const std = @import("std");
const invariant = @import("invariant");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const values = @import("svg_values.zig");
const element_data = @import("element_data.zig");
const style_engine = @import("style/engine.zig");
const style_hooks = @import("style/hooks.zig");
const platform = @import("platform");
const Longhand = @import("css").properties.Longhand;

pub const Length = values.Length;
pub const LengthUnit = values.LengthUnit;

/// SVG 2 4.5.2: a length's directionality, from the attribute it reflects.
pub const Direction = enum { horizontal, vertical, other };

/// What a length resolves against: its associated element, if any, and its
/// directionality.
pub const Context = struct {
    element: ?*runtime.Instance = null,
    direction: Direction = .other,
    /// A script asks: the page may be laid out for the answer.
    by_script: bool = false,
};

/// The directionality of a length or length-list attribute named
/// `name` (SVG 2 types.html 4.5.2: "the direction of the attribute";
/// the same split as dom.svg_reflection's descriptors): horizontal for the
/// x-like and width-like ones, vertical for the y-like and height-like
/// ones, other (the viewport diagonal) for r, fr and any else.
pub fn directionOf(name: []const u8) Direction {
    const horizontal = [_][]const u8{ "x", "x1", "x2", "cx", "dx", "fx", "rx", "width", "refX", "markerWidth", "textLength", "startOffset" };
    const vertical = [_][]const u8{ "y", "y1", "y2", "cy", "dy", "fy", "ry", "height", "refY", "markerHeight" };
    for (horizontal) |h| if (std.mem.eql(u8, name, h)) return .horizontal;
    for (vertical) |v| if (std.mem.eql(u8, name, v)) return .vertical;
    return .other;
}

/// The initial value of font-size, medium, as an absolute length (CSS Fonts
/// 4: 16px in every browser's default).
const initial_font_size: f64 = 16;

fn isSvgElement(element: *runtime.Instance, local_name: []const u8) bool {
    const view = element_data.of(element) orelse return false;
    return view.name.namespace == .svg and std.mem.eql(u8, view.name.local_name, local_name);
}

fn attribute(element: *runtime.Instance, name: []const u8) ?[]const u8 {
    const data = element_data.of(element) orelse return null;
    const entry = element_data.getAttributeByNamespaceAndLocalName(data, null, name) orelse return null;
    return entry.value;
}

fn parentElement(element: *runtime.Instance) ?*runtime.Instance {
    return interfaces.Node.get_parentElement(element) catch null;
}

/// Whether `svg`, an svg element, is the outermost svg element of its SVG
/// document fragment (struct.html 5.1.3): its parent is no SVG element - or
/// it has none, or the parent is a foreignObject, whose content starts a
/// fragment of its own in all three browsers (Blink
/// SVGElement::IsOutermostSVGSVGElement, WebKit
/// SVGElement::isOutermostSVGSVGElement, Gecko SVGSVGElement::IsInner).
pub fn isOutermostSvg(svg: *runtime.Instance) bool {
    const parent = parentElement(svg) orelse return true;
    const view = element_data.of(parent) orelse return true;
    if (view.name.namespace != .svg) return true;
    return std.mem.eql(u8, view.name.local_name, "foreignObject");
}

/// The nearest svg element above `element`: the element that establishes
/// its SVG viewport.
fn viewportElement(element: *runtime.Instance) ?*runtime.Instance {
    var current = parentElement(element);
    while (current) |node| : (current = parentElement(node)) {
        if (isSvgElement(node, "svg")) return node;
    }
    return null;
}

/// The size of the initial containing block: the viewport the document's
/// media queries see. Null for an element of no document.
fn initialContainingBlock(element: *runtime.Instance) ?[2]f64 {
    const document = (interfaces.Node.get_ownerDocument(element) catch null) orelse return null;
    const media = style_hooks.mediaValues(document);
    return .{ media.width, media.height };
}

/// The width and height of the SVG viewport `svg` establishes for its
/// content: its viewBox's size, else its own width and height.
fn viewportSizeOf(svg: *runtime.Instance, by_script: bool, depth: u8) ?[2]f64 {
    if (attribute(svg, "viewBox")) |text| {
        if (values.parseViewBox(text)) |box| return .{ box.width, box.height };
    }
    return boxSizeOf(svg, by_script, depth);
}

/// How large the content box of `svg`, an outermost svg element, is, in its own
/// pixels; null where the page has no box of it.
///
/// Where its attributes say so many pixels and its style says the same, and
/// nothing that holds it to another size, it is as large as that, and the page is
/// not laid out for it.
fn laidOutSizeOf(svg: *runtime.Instance) ?[2]f64 {
    const said = saidSizeOf(svg);
    if (said) |size| if (isAsSaid(svg, size)) return size;
    const box = @import("html").layout_reads.contentBox(svg) orelse return said;
    const zoom = @import("zoom.zig").used(svg);
    return .{ box.content.width / zoom, box.content.height / zoom };
}

/// The `width` and the `height` of `svg` where both are so many pixels.
fn saidSizeOf(svg: *runtime.Instance) ?[2]f64 {
    var size: [2]f64 = undefined;
    for ([_][]const u8{ "width", "height" }, &size) |name, *side| {
        const parsed = values.parseLength(attribute(svg, name) orelse return null) orelse return null;
        side.* = @as(f64, parsed.value) * (parsed.unit.absolutePixels() orelse return null);
    }
    return size;
}

fn isAsSaid(svg: *runtime.Instance, size: [2]f64) bool {
    const held = (style_engine.computedStyle(svg, null) catch return false) orelse return false;
    defer held.release();
    const style = held.style;
    for ([_]Longhand{ .width, .height }, size) |side, said| {
        const own = style.get(side);
        if (own != .length or @abs(own.length.value - said) > 0.01) return false;
    }
    // (Within its own limits, and without a border and paddings that its width may have in it.)
    return style.keyword(.box_sizing) != .border_box and style.get(.max_width) == .keyword and style.get(.max_height) == .keyword and style.get(.min_width) == .keyword and style.get(.min_height) == .keyword;
}

/// `svg`'s own width and height: its width and height attributes ("100%"
/// when absent: their initial value is auto, which is 100% for an svg
/// element), a percentage resolved against the viewport `svg` is in.
fn boxSizeOf(svg: *runtime.Instance, by_script: bool, depth: u8) ?[2]f64 {
    if (depth > 32) return null;
    if (by_script and platform.capabilities.layout != .unsupported and isOutermostSvg(svg)) return laidOutSizeOf(svg);
    var size: [2]f64 = undefined;
    for ([_][]const u8{ "width", "height" }, 0..) |name, i| {
        const parsed: Length = if (attribute(svg, name)) |text| values.parseLength(text) orelse .{ .value = 100, .unit = .percentage } else .{ .value = 100, .unit = .percentage };
        if (parsed.unit != .percentage) {
            size[i] = pixels(parsed, .{ .element = svg, .direction = if (i == 0) .horizontal else .vertical, .by_script = by_script }, depth + 1) orelse return null;
            continue;
        }
        // A percentage: of the viewport the svg element itself is in - its
        // svg ancestor's, or for the outermost one the initial containing
        // block (THE APPROXIMATION, ruling svgtyped1-4).
        const outer: [2]f64 = if (viewportElement(svg)) |parent|
            viewportSizeOf(parent, by_script, depth + 1) orelse return null
        else
            initialContainingBlock(svg) orelse return null;
        size[i] = outer[i] * parsed.value / 100;
    }
    return size;
}

/// 4.5.2 value getter step 3: the basis a percentage resolves against.
fn viewportBasis(ctx: Context, depth: u8) ?f64 {
    const element = ctx.element orelse return 100;
    const size = if (viewportElement(element)) |svg|
        viewportSizeOf(svg, ctx.by_script, depth) orelse return null
    else if (ctx.by_script and isSvgElement(element, "svg"))
        // (No SVG viewport is around it: in Chrome 160 and Firefox 162 it is its own, and so is the text's "the associated element's SVG viewport".)
        boxSizeOf(element, true, depth) orelse return null
    else
        return null;
    return switch (ctx.direction) {
        .horizontal => size[0],
        .vertical => size[1],
        // "the length of the associated element's SVG viewport diagonal
        // (see Units)": sqrt((w^2 + h^2) / 2), coords.html 8.9.
        .other => @sqrt((size[0] * size[0] + size[1] * size[1]) / 2),
    };
}

/// The computed font-size of `element`, or the initial one when it has no
/// computed style (not connected, or no style engine).
fn fontSize(element: ?*runtime.Instance) f64 {
    const el = element orelse return initial_font_size;
    const held = (style_engine.computedStyle(el, null) catch return initial_font_size) orelse return initial_font_size;
    defer held.release();
    return held.style.get(.font_size).length.value;
}

fn rootFontSize(element: ?*runtime.Instance) f64 {
    const el = element orelse return initial_font_size;
    const document = (interfaces.Node.get_ownerDocument(el) catch null) orelse return initial_font_size;
    const root = (interfaces.Document.get_documentElement(document) catch null) orelse return initial_font_size;
    return fontSize(root);
}

/// What a length in one of its units is made of (CSS Values 4 6.1.1), in ems, of the font of `element` or of the root element; `assumed` for an
/// element without a style, as the style engine has it for one of a font that nobody knows.
fn figure(ctx: Context, of_root: bool, metric: @import("css").font_size_adjust.Metric, assumed: f64) f64 {
    const element = ctx.element orelse return assumed;
    var own = style_engine.fontFigureOf(element, of_root, metric);
    var rounds: u8 = 0;
    // (Of a font that is at hand, as in a computed style: `style_engine.scriptStyle`.)
    while (ctx.by_script and rounds < 3 and style_engine.takeFiguresForRead(element)) : (rounds += 1) own = style_engine.fontFigureOf(element, of_root, metric);
    return own orelse assumed;
}

/// Whether a "0" in the text of the element, or of the root element, stands upright in a vertical line, whose advance is its height (CSS Values 4 6.1.1, as css.math_values has it).
fn standsUpright(ctx: Context, of_root: bool) bool {
    var element = ctx.element orelse return false;
    if (of_root) {
        const document = (interfaces.Node.get_ownerDocument(element) catch null) orelse return false;
        element = (interfaces.Document.get_documentElement(document) catch null) orelse return false;
    }
    const held = (style_engine.computedStyle(element, null) catch null) orelse return false;
    defer held.release();
    return switch (held.style.keyword(.writing_mode)) {
        .vertical_rl, .vertical_lr => held.style.keyword(.text_orientation) == .upright,
        else => false,
    };
}

/// How high a line of `element` is, or of the root element, as the same length is in CSS; 1.2 em of the initial font for an element without a style.
fn lineHeight(ctx: Context, of_root: bool) f64 {
    const element = ctx.element orelse return initial_font_size * 1.2;
    var own = style_engine.lineHeightOf(element, of_root);
    var rounds: u8 = 0;
    while (ctx.by_script and rounds < 3 and style_engine.takeFiguresForRead(element)) : (rounds += 1) own = style_engine.lineHeightOf(element, of_root);
    return own orelse initial_font_size * 1.2;
}

/// The document's viewport, for the viewport-percentage units.
fn viewportUnits(element: ?*runtime.Instance) [2]f64 {
    const el = element orelse return .{ 0, 0 };
    return initialContainingBlock(el) orelse .{ 0, 0 };
}

/// How many user units one of `unit` is, in `ctx`; null when the basis
/// cannot be determined (4.5.2 step 5: "If the conversion is not possible
/// ... return 0").
fn unitPixels(unit: LengthUnit, ctx: Context, depth: u8) ?f64 {
    if (unit.absolutePixels()) |px| return px;
    return switch (unit) {
        .percentage => (viewportBasis(ctx, depth) orelse return null) / 100,
        .em => fontSize(ctx.element),
        .rem => rootFontSize(ctx.element),
        .ex => fontSize(ctx.element) * figure(ctx, false, .ex_height, 0.5),
        .ch => fontSize(ctx.element) * if (standsUpright(ctx, false)) figure(ctx, false, .ch_height, 1) else figure(ctx, false, .ch_width, 0.5),
        .rex => rootFontSize(ctx.element) * figure(ctx, true, .ex_height, 0.5),
        .rch => rootFontSize(ctx.element) * if (standsUpright(ctx, true)) figure(ctx, true, .ch_height, 1) else figure(ctx, true, .ch_width, 0.5),
        .ic => fontSize(ctx.element) * figure(ctx, false, .ic_width, 1),
        .ric => rootFontSize(ctx.element) * figure(ctx, true, .ic_width, 1),
        .cap => fontSize(ctx.element) * figure(ctx, false, .cap_height, 0.9),
        .rcap => rootFontSize(ctx.element) * figure(ctx, true, .cap_height, 0.9),
        .lh => lineHeight(ctx, false),
        .rlh => lineHeight(ctx, true),
        .vw, .vi, .svw, .svi, .lvw, .lvi, .dvw, .dvi => viewportUnits(ctx.element)[0] / 100,
        .vh, .vb, .svh, .svb, .lvh, .lvb, .dvh, .dvb => viewportUnits(ctx.element)[1] / 100,
        .vmin, .svmin, .lvmin, .dvmin => @min(viewportUnits(ctx.element)[0], viewportUnits(ctx.element)[1]) / 100,
        .vmax, .svmax, .lvmax, .dvmax => @max(viewportUnits(ctx.element)[0], viewportUnits(ctx.element)[1]) / 100,
        else => invariant.fail(@src(), "absolute units returned above; this switch has every relative unit"),
    };
}

fn pixels(length: Length, ctx: Context, depth: u8) ?f64 {
    const per_unit = unitPixels(length.unit, ctx, depth) orelse return null;
    return @as(f64, length.value) * per_unit;
}

/// 4.5.2 value getter steps 1-5: `length` in user units, 0 when it cannot
/// be resolved; in double precision, clamped to float's range.
pub fn toUserUnits(length: Length, ctx: Context) f32 {
    return values.clampToFloat(toUserUnits64(length, ctx));
}

/// `toUserUnits` before rounding to float: what a conversion to another
/// unit divides (convertToSpecifiedUnits, the value setter).
pub fn toUserUnits64(length: Length, ctx: Context) f64 {
    return pixels(length, ctx, 0) orelse 0;
}

/// `user_units` expressed in `unit` (the value setter and
/// convertToSpecifiedUnits), computed in double precision
/// (svg/geometry/svg-length-convert-to-percentage-precision.html: 120 of
/// 400 is exactly 30%); 0 when the unit's size is 0 or unknown.
pub fn fromUserUnits(user_units: f64, unit: LengthUnit, ctx: Context) f32 {
    const per_unit = unitPixels(unit, ctx, 0) orelse return 0;
    if (per_unit == 0 or !std.math.isFinite(per_unit)) return 0;
    return values.clampToFloat(user_units / per_unit);
}
