//! Implementation for CanvasDrawImage interface

const std = @import("std");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const typedefs = @import("typedefs");
const enums = @import("enums");
const dictionaries = @import("dictionaries");
const callbacks = @import("callbacks");
const CanvasDrawImage = interfaces.CanvasDrawImage;
const dom = @import("dom");

pub const State = CanvasDrawImage.State;

pub const ImplError = error{
    NotImplemented,
};

/// Internal state for implementation-specific data
/// Implementations can replace this with a real struct containing:
/// - Private data not exposed via WebIDL attributes
/// - Cached computations, buffers, etc.
pub const InternalState = struct {};

/// Initialize instance (creates the instance)
pub fn init(
    allocator: std.mem.Allocator,
    comptime StateType: type,
    vtable: *const runtime.VTable,
    ctx: runtime.Context,
) !*runtime.Instance {
    const instance = try runtime.Instance.init(allocator, StateType, vtable, ctx);
    // TODO: Initialize your instance state here if needed
    return instance;
}

/// Deinitialize instance
pub fn deinit(instance: *runtime.Instance) void {
    // TODO: Clean up your instance resources here
    _ = instance; // GC layer handles slab freeing - do NOT call runtime.Instance.deinit()
}

/// Operation: drawImage(image, dx, dy).
pub fn call_drawImage(instance: *runtime.Instance, image: typedefs.CanvasImageSource, dx: f64, dy: f64) anyerror!void {
    return drawImage(instance, image, null, .{ .x = dx, .y = dy, .w = null, .h = null });
}

/// Operation: drawImage(image, dx, dy, dw, dh).
pub fn call_drawImage__1(instance: *runtime.Instance, image: typedefs.CanvasImageSource, dx: f64, dy: f64, dw: f64, dh: f64) anyerror!void {
    return drawImage(instance, image, null, .{ .x = dx, .y = dy, .w = dw, .h = dh });
}

/// Operation: drawImage(image, sx, sy, sw, sh, dx, dy, dw, dh).
pub fn call_drawImage__2(instance: *runtime.Instance, image: typedefs.CanvasImageSource, sx: f64, sy: f64, sw: f64, sh: f64, dx: f64, dy: f64, dw: f64, dh: f64) anyerror!void {
    return drawImage(instance, image, .{ sx, sy, sw, sh }, .{ .x = dx, .y = dy, .w = dw, .h = dh });
}

/// A destination rectangle; a null size defaults to the source's.
const Destination = struct { x: f64, y: f64, w: ?f64, h: ?f64 };

/// HTML 4.12.5.1.15, the drawImage() method steps; the painting of the sixth is dom.canvas_2d.drawImage's. A VideoFrame is no source yet.
fn drawImage(instance: *runtime.Instance, image: typedefs.CanvasImageSource, given_source: ?[4]f64, given_destination: Destination) anyerror!void {
    const state = dom.canvas_2d.stateOf(instance) orelse return error.InvalidStateError;
    // 1. "If any of the arguments are infinite or NaN, then return."
    if (given_source) |values| for (values) |v| if (!std.math.isFinite(v)) return;
    for ([_]?f64{ given_destination.x, given_destination.y, given_destination.w, given_destination.h }) |value| {
        if (value) |v| if (!std.math.isFinite(v)) return;
    }
    // 2. Let usability be the result of checking the usability of image (a
    //    VideoFrame has no usability step yet: dom.image_sources.canvasImageUsability).
    const usability = dom.image_sources.canvasImageUsability(image, state.bitmap.space(), .later) orelse return error.NotSupportedError;
    // 3. If usability is bad, return without drawing anything; an
    //    InvalidStateError is thrown by the check itself.
    const source_image = switch (usability) {
        .good => |good| good,
        .bad => return,
        .invalid_state => return error.InvalidStateError,
    };
    // 4. The source rectangle defaults to the whole image at its natural
    //    size; the destination size defaults to the source's.
    const width: f64 = @floatFromInt(if (source_image.seen[0] != 0) source_image.seen[0] else source_image.width);
    const height: f64 = @floatFromInt(if (source_image.seen[0] != 0) source_image.seen[1] else source_image.height);
    var sx, var sy, var sw, var sh = given_source orelse [4]f64{ 0, 0, width, height };
    var dx = given_destination.x;
    var dy = given_destination.y;
    var dw = given_destination.w orelse sw;
    var dh = given_destination.h orelse sh;
    // "The image data must be processed in the original direction, even if
    // the dimensions given are negative": a negative size flips the
    // rectangle's corner, not the image.
    if (sw < 0) {
        sx += sw;
        sw = -sw;
    }
    if (sh < 0) {
        sy += sh;
        sh = -sh;
    }
    if (dw < 0) {
        dx += dw;
        dw = -dw;
    }
    if (dh < 0) {
        dy += dh;
        dh = -dh;
    }
    // 5. "If one of the sw or sh arguments is zero, then return."
    if (sw == 0 or sh == 0) return;
    // "When the source rectangle is outside the source image, the source
    // rectangle must be clipped to the source image and the destination
    // rectangle must be clipped in the same proportion."
    var across = clipped(sx, sw, dx, dw, width) orelse return;
    var down = clipped(sy, sh, dy, dh, height) orelse return;
    if (source_image.seen[0] != 0) {
        across.inPixels(source_image.width, width);
        down.inPixels(source_image.height, height);
    }
    // 6. Paint the source rectangle onto the destination rectangle.
    if (source_image.pixels.len != 0 or source_image.later != null) {
        try dom.canvas_2d.drawImage(state, source_image, .{ across.from, down.from, across.length, down.length }, .{ across.to, down.to, across.on, down.on });
    } else {
        // A bitmap that nothing stores (a canvas with no rendering context) is
        // transparent black, and as good as one pixel of it.
        const nothing: dom.image_sources.ImageSource = .{ .width = 1, .height = 1, .pixels = &.{ 0, 0, 0, 0 }, .alpha = .premultiplied, .origin_clean = true };
        try dom.canvas_2d.drawImage(state, nothing, .{ 0, 0, 1, 1 }, .{ across.to, down.to, across.on, down.on });
    }
    // 7. "If image is not origin-clean, then set the
    //    CanvasRenderingContext2D's origin-clean flag to false."
    if (!source_image.origin_clean) state.bitmap.origin_clean = false;
}

/// One direction of the two rectangles: `length` of the source from `from` on, on `on` of the destination from `to` on.
const Side = struct {
    from: f64,
    length: f64,
    to: f64,
    on: f64,

    /// Of a picture that is meant to be `seen` long there and has `pixels`.
    fn inPixels(self: *Side, pixels: u32, seen: f64) void {
        const scale = @as(f64, @floatFromInt(pixels)) / seen;
        self.from *= scale;
        self.length *= scale;
    }
};

/// Null where nothing of the image is asked for.
fn clipped(from: f64, length: f64, to: f64, on: f64, size: f64) ?Side {
    const first = @max(from, 0);
    const last = @min(from + length, size);
    if (!(last > first)) return null;
    if (first == from and last == from + length) return .{ .from = from, .length = length, .to = to, .on = on };
    const scale = on / length;
    return .{ .from = first, .length = last - first, .to = to + (first - from) * scale, .on = (last - first) * scale };
}
