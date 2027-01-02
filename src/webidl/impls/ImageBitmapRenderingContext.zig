//! Implementation for ImageBitmapRenderingContext interface
//!
//! HTML 4.12.5.2: a context that only shows an ImageBitmap, whose pixels it takes over. A canvas element makes one, and an OffscreenCanvas, by
//! getContext("bitmaprenderer") (`construction_args`: the canvas, its size and the `alpha` of the options).
//!
//! Spec: https://html.spec.whatwg.org/multipage/canvas.html#the-imagebitmaprenderingcontext-interface

const std = @import("std");
const runtime = @import("runtime");
const engine = @import("engine");
const interfaces = @import("interfaces");
const typedefs = @import("typedefs");
const dom = @import("dom");
const ImageBitmapRenderingContext = interfaces.ImageBitmapRenderingContext;
const Bitmap = dom.image_bitmaps.Bitmap;

pub const State = ImageBitmapRenderingContext.State;

pub const ImplError = error{
    NotImplemented,
};

/// The creation algorithm's target, the numeric values of its width and height, and the settings' `alpha`.
pub const construction_args = .{ "canvas", "width", "height", "alpha" };

pub const InternalState = struct {
    allocator: std.mem.Allocator,
    /// The output bitmap, OWNED. Null: transparent black, `width` by `height`.
    bitmap: ?*Bitmap = null,
    width: u32,
    height: u32,
    /// "The bitmap mode, which can be set to blank or valid." Blank: the bitmap is as large as the canvas, and has nothing on it.
    mode: enum { blank, valid } = .blank,
    /// The alpha flag: "if the flag is set to false, then the output bitmap's alpha component must be fixed to 1.0 (fully opaque) for all pixels".
    alpha: bool,
    canvas: dom.ContextCanvas = .{},

    /// The engine is told of it with the context, and again by who puts another one here or takes this.
    pub fn outsideBytes(self: *const InternalState) usize {
        return Bitmap.heldBytes(self.bitmap);
    }

    /// "Set an ImageBitmapRenderingContext's output bitmap" with no bitmap, step 1: the mode is blank, and the bitmap transparent black, of the canvas's size.
    fn blank(self: *InternalState, width: u32, height: u32) error{OutOfMemory}!void {
        const black = if (self.alpha) null else black: {
            const made = try Bitmap.create(self.allocator, width, height);
            close(made);
            break :black made;
        };
        self.put(black);
        self.mode = .blank;
        self.width = width;
        self.height = height;
    }

    fn put(self: *InternalState, bitmap: ?*Bitmap) void {
        if (self.bitmap) |old| old.destroy();
        self.bitmap = bitmap;
    }

    fn close(bitmap: *Bitmap) void {
        for (dom.image_sources.asPixels(bitmap.pixels)) |*pixel| pixel[3] = 255;
    }
};

fn getInternal(instance: *runtime.Instance) ?*InternalState {
    const state = instance.stateAs(State) orelse return null;
    return state.own._internal;
}

/// The ImageBitmapRenderingContext creation algorithm, steps 2 to 6 (step 1, converting the options, is getContext's).
pub fn initOwn(instance: *runtime.Instance, allocator: std.mem.Allocator, comptime StateType: type, args: anytype) !void {
    _ = StateType;
    if (comptime !@hasField(@TypeOf(args), "canvas")) return;
    const internal = try allocator.create(InternalState);
    errdefer allocator.destroy(internal);
    // 6. "If settings["alpha"] is true, then set context's alpha flag to true."
    internal.* = .{ .allocator = allocator, .width = 0, .height = 0, .alpha = args.alpha };
    // 5. "Run the steps to set an ImageBitmapRenderingContext's output bitmap" with nothing given.
    try internal.blank(args.width, args.height);
    errdefer internal.put(null);
    // 3. "Initialize context's canvas attribute to point to target."
    try internal.canvas.hold(instance, args.canvas);
    instance.getState(State).own._internal = internal;
}

pub fn deinitOwn(instance: *runtime.Instance) void {
    const state = instance.stateAs(State) orelse return;
    const internal = state.own._internal orelse return;
    state.own._internal = null;
    internal.canvas.release(instance);
    internal.put(null);
    internal.allocator.destroy(internal);
}

/// What its canvas asks of it (dom.image_sources `BitmapRendererSteps`).
pub fn installHooks() void {
    dom.image_sources.installBitmapRenderer(.{ .source = source, .resized = resized, .take = take });
}

fn source(instance: *runtime.Instance) dom.image_sources.ImageSource {
    const nothing: dom.image_sources.ImageSource = .{ .width = 0, .height = 0, .pixels = &.{}, .alpha = .premultiplied, .origin_clean = true };
    const internal = getInternal(instance) orelse return nothing;
    if (internal.bitmap) |bitmap| return bitmap.source();
    var out = nothing;
    out.width = internal.width;
    out.height = internal.height;
    return out;
}

fn resized(instance: *runtime.Instance, width: u32, height: u32) error{OutOfMemory}!void {
    const internal = getInternal(instance) orelse return;
    if (internal.mode != .blank) return;
    try internal.blank(width, height);
    engine.instanceStorageChanged(instance);
}

fn take(instance: *runtime.Instance) error{OutOfMemory}!*Bitmap {
    const internal = getInternal(instance) orelse return error.OutOfMemory;
    const width, const height = if (internal.bitmap) |bitmap| .{ bitmap.width, bitmap.height } else .{ internal.width, internal.height };
    const bitmap = internal.bitmap orelse try Bitmap.create(internal.allocator, width, height);
    internal.bitmap = null;
    internal.width = width;
    internal.height = height;
    internal.mode = .blank;
    engine.instanceStorageChanged(instance);
    return bitmap;
}

/// Getter for canvas: "the value it was initialized to when the object was created".
pub fn get_canvas(instance: *runtime.Instance) anyerror!typedefs.HTMLCanvasElementOrOffscreenCanvas {
    const internal = getInternal(instance) orelse return error.InvalidStateError;
    const canvas = internal.canvas.get() orelse return error.InvalidStateError;
    return if (canvas.stateAs(interfaces.OffscreenCanvas.State) != null) .{ .offscreen_canvas = canvas } else .{ .htmlcanvas_element = canvas };
}

/// Operation: transferFromImageBitmap(bitmap).
pub fn call_transferFromImageBitmap(instance: *runtime.Instance, bitmap: ?*runtime.Instance) anyerror!void {
    // 1. "Let bitmapContext be the ImageBitmapRenderingContext object on which the transferFromImageBitmap() method was called."
    const internal = getInternal(instance) orelse return error.InvalidStateError;
    // 2. "If bitmap is null, then run the steps to set an ImageBitmapRenderingContext's output bitmap, with bitmapContext as the context argument and no bitmap
    //    argument, then return."
    const given = bitmap orelse {
        const width, const height = try sizeOf(internal);
        try internal.blank(width, height);
        engine.instanceStorageChanged(instance);
        return changed(internal);
    };
    // 3. "If the value of bitmap's [[Detached]] internal slot is set to true, then throw an "InvalidStateError" DOMException."
    // 5-6. "Set the value of bitmap's [[Detached]] internal slot to true", and "Unset bitmap's bitmap data."
    const taken = try dom.image_bitmaps.takeBitmap(given);
    // 4. "Run the steps to set an ImageBitmapRenderingContext's output bitmap, with the context argument equal to bitmapContext, and the bitmap argument referring to
    //    bitmap's underlying bitmap data."
    if (taken.alpha == .straight) {
        // (A canvas's bitmap is multiplied by its alpha: 4.12.5.7.)
        for (dom.image_sources.asPixels(taken.pixels)) |*pixel| pixel.* = dom.canvas_colors.multiplied(pixel.*);
        taken.alpha = .premultiplied;
    }
    if (!internal.alpha) InternalState.close(taken);
    internal.put(taken);
    internal.mode = .valid;
    engine.instanceStorageChanged(instance);
    changed(internal);
}

fn changed(internal: *const InternalState) void {
    const canvas = internal.canvas.get() orelse return;
    if (canvas.stateAs(interfaces.OffscreenCanvas.State) != null) return dom.image_sources.offscreenCanvasChanged(canvas);
    dom.frame_viewers.looksOtherwise(interfaces.Node.get_ownerDocument(canvas) catch return orelse return);
}

/// The size of the canvas, as it is now.
fn sizeOf(internal: *const InternalState) !struct { u32, u32 } {
    const canvas = internal.canvas.get() orelse return error.InvalidStateError;
    if (canvas.stateAs(interfaces.OffscreenCanvas.State) == null) return .{ try interfaces.HTMLCanvasElement.get_width(canvas), try interfaces.HTMLCanvasElement.get_height(canvas) };
    const most = std.math.maxInt(u32);
    return .{ @intCast(@min(try interfaces.OffscreenCanvas.get_width(canvas), most)), @intCast(@min(try interfaces.OffscreenCanvas.get_height(canvas), most)) };
}
