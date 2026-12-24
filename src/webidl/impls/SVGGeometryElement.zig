//! Implementation for SVGGeometryElement interface

const std = @import("std");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const dom = @import("dom");
const html = @import("html");
const typedefs = @import("typedefs");
const enums = @import("enums");
const dictionaries = @import("dictionaries");
const callbacks = @import("callbacks");
const webidl = @import("webidl");
const SVGGeometryElement = interfaces.SVGGeometryElement;

pub const State = SVGGeometryElement.State;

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

/// SVG 2 paths.html: pathLength, reflected as an SVGAnimatedNumber (SVG 2 types.html
/// 4.6; dom.svg_reflection.path_length): one object per element, kept by the
/// generated [SameObject] cache.
pub fn get_pathLength(instance: *runtime.Instance) anyerror!*runtime.Instance {
    return interfaces.SVGAnimatedNumber.initWith(instance.ctx.allocator, instance.ctx, .{
        .reflected_element = instance,
        .reflected = &dom.svg_reflection.path_length,
    });
}

/// SVG 2 4.4.3 isPointInFill(point) and isPointInStroke(point): whether `point`, in the element's own coordinates, is inside of its outline,
/// and whether it is in the stroke along it (dom.svg_geometry). An element that is not rendered has nothing inside; the text has an
/// InvalidStateError where a browser cannot tell, which none of them throws.
pub fn call_isPointInFill(instance: *runtime.Instance, point: webidl.Opt(dictionaries.DOMPointInit)) anyerror!bool {
    var inside = (try html.layout_reads.shapeOf(instance, instance.ctx.allocator)) orelse return false;
    defer inside.deinit();
    return inside.drawing.isInFill(inside.node, givenPoint(point) orelse return false);
}

pub fn call_isPointInStroke(instance: *runtime.Instance, point: webidl.Opt(dictionaries.DOMPointInit)) anyerror!bool {
    var inside = (try html.layout_reads.shapeOf(instance, instance.ctx.allocator)) orelse return false;
    defer inside.deinit();
    return inside.drawing.isInStroke(inside.node, givenPoint(point) orelse return false);
}

/// "If either of the x or y properties on point are infinite or NaN, then the method must return false": null then.
fn givenPoint(point: webidl.Opt(dictionaries.DOMPointInit)) ?dom.canvas_path.Point {
    const given: dictionaries.DOMPointInit = if (point.was_passed) point.value else .{};
    const at: dom.canvas_path.Point = .{ .x = given.x orelse 0, .y = given.y orelse 0 };
    return if (std.math.isFinite(at.x) and std.math.isFinite(at.y)) at else null;
}

/// 4.4.3 getTotalLength(): the length of the element's outline in its own units (dom.path_length), 0 for one that is not rendered, as in all
/// three browsers; `pathLength` does not count.
pub fn call_getTotalLength(instance: *runtime.Instance) anyerror!f32 {
    var path = (try outlineOf(instance)) orelse return 0;
    defer path.deinit(instance.ctx.allocator);
    return dom.svg_values.clampToFloat(dom.path_length.total(path.commands.items));
}

/// 4.4.3 getPointAtLength(distance).
pub fn call_getPointAtLength(instance: *runtime.Instance, distance: f32) anyerror!*runtime.Instance {
    // 1. "If current element is a non-rendered element, and the UA is not able to compute the total length of the path, then throw an
    //    InvalidStateError."
    var path = (try outlineOf(instance)) orelse return error.InvalidStateError;
    defer path.deinit(instance.ctx.allocator);
    // 2-4. "Clamp distance to \[0, length\]"; the point there.
    const at = dom.path_length.pointAt(path.commands.items, distance) orelse return error.InvalidStateError;
    // 5. "Return a newly created, detached SVGPoint object."
    return interfaces.SVGPoint.initWith(instance.ctx.allocator, instance.ctx, .{
        .point = dom.svg_values.Point{ .x = dom.svg_values.clampToFloat(at.x), .y = dom.svg_values.clampToFloat(at.y) },
    });
}

fn outlineOf(instance: *runtime.Instance) !?dom.canvas_path.Path {
    var inside = (try html.layout_reads.shapeOf(instance, instance.ctx.allocator)) orelse return null;
    defer inside.deinit();
    return inside.drawing.outlineOf(inside.node);
}
