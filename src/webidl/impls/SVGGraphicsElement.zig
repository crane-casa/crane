//! Implementation for SVGGraphicsElement interface

const std = @import("std");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const typedefs = @import("typedefs");
const enums = @import("enums");
const dictionaries = @import("dictionaries");
const callbacks = @import("callbacks");
const webidl = @import("webidl");
const dom = @import("dom");
const html = @import("html");
const geometry = @import("css").geometry;
const SVGGraphicsElement = interfaces.SVGGraphicsElement;

pub const State = SVGGraphicsElement.State;

pub const ImplError = error{
    NotImplemented,
};

/// Internal state for implementation-specific data
/// Implementations can replace this with a real struct containing:
/// - Private data not exposed via WebIDL attributes
/// - Cached computations, buffers, etc.
pub const InternalState = struct {
    /// Nothing to end (dom.plain_teardown).
    pub const plain_teardown: @import("dom").plain_teardown.Level = .nothing;
};

/// SVG 2 types.html 4.4.2: transform reflects the transform presentation
/// attribute (CSS Transforms 1 6.1), an SVGAnimatedTransformList
/// (coords.html 8.15.3) made per call and kept by the generated
/// [SameObject] cache (same_object_children.zig: made per miss).
pub fn get_transform(instance: *runtime.Instance) anyerror!*runtime.Instance {
    return interfaces.SVGAnimatedTransformList.initWith(instance.ctx.allocator, instance.ctx, .{
        .reflected_element = instance,
        .reflected = &dom.svg_lists.transform,
    });
}

/// SVG 2 4.4.2 getScreenCTM(): from the element's coordinates to those of the
/// document's viewport (dom.svg_geometry).
pub fn call_getScreenCTM(instance: *runtime.Instance) anyerror!?*runtime.Instance {
    return matrixOf(instance, .page);
}

/// SVG 2 4.4.2 getCTM(): from the element's coordinates to those of its nearest
/// viewport.
pub fn call_getCTM(instance: *runtime.Instance) anyerror!?*runtime.Instance {
    return matrixOf(instance, .viewport);
}

/// "Return a newly created, detached SVGMatrix object." Of an element that is
/// in no drawing on the page the text has none; Chrome, Firefox and Safari give
/// the identity, and a page inverts what it gets with no question asked.
fn matrixOf(instance: *runtime.Instance, comptime scope: @EnumLiteral()) !?*runtime.Instance {
    var matrix: dom.svg_geometry.Matrix = .identity;
    if (try html.layout_reads.drawingOf(instance, instance.ctx.allocator)) |inside| {
        var found = inside;
        defer found.deinit();
        matrix = try found.drawing.matrixOf(found.node, scope);
    }
    return try interfaces.SVGMatrix.initWith(instance.ctx.allocator, instance.ctx, .{
        .matrix = geometry.Matrix.create2d(.{ matrix.a, matrix.b, matrix.c, matrix.d, matrix.e, matrix.f }),
    });
}

/// SVG 2 4.4.2 getBBox(options): the bounding box (8.10) of the parts that
/// `options` names, in the element's own coordinates, in "a newly created SVGRect
/// object". Chrome and Safari take no options; Firefox and the text do.
pub fn call_getBBox(instance: *runtime.Instance, options: webidl.Opt(dictionaries.SVGBoundingBoxOptions)) anyerror!*runtime.Instance {
    const given: dictionaries.SVGBoundingBoxOptions = if (options.was_passed) options.value else .{};
    const defaults: dom.svg_geometry.Parts = .{};
    const parts: dom.svg_geometry.Parts = .{
        .fill = given.fill orelse defaults.fill,
        .stroke = given.stroke orelse defaults.stroke,
        .markers = given.markers orelse defaults.markers,
        .clipped = given.clipped orelse defaults.clipped,
    };
    var box: dom.svg_geometry.Rect = .{};
    if (try html.layout_reads.drawingOf(instance, instance.ctx.allocator)) |inside| {
        var found = inside;
        defer found.deinit();
        box = (try found.drawing.boxOf(found.node, parts)) orelse box;
    }
    const rect = try interfaces.SVGRect.init(instance.ctx.allocator, instance.ctx);
    errdefer interfaces.SVGRect.deinit(rect);
    try interfaces.SVGRect.set_x(rect, clamped(box.x));
    try interfaces.SVGRect.set_y(rect, clamped(box.y));
    try interfaces.SVGRect.set_width(rect, clamped(box.width));
    try interfaces.SVGRect.set_height(rect, clamped(box.height));
    return rect;
}

fn clamped(value: f64) f32 {
    return dom.svg_values.clampToFloat(value);
}
