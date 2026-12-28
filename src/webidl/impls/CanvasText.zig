//! Implementation for CanvasText interface
//!
//! HTML 4.12.5.1.12: fillText, strokeText and measureText for whichever 2D
//! context includes this mixin (dom.canvas_2d holds its state). The layout
//! measures a text and gives its glyphs (html.canvas_text).

const std = @import("std");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const typedefs = @import("typedefs");
const enums = @import("enums");
const dictionaries = @import("dictionaries");
const callbacks = @import("callbacks");
const webidl = @import("webidl");
const dom = @import("dom");
const CanvasText = interfaces.CanvasText;

pub const State = CanvasText.State;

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

/// The 2D context's state; an InvalidStateError for one whose state is gone
/// (or an includer that keeps none).
fn stateOf(instance: *runtime.Instance) !*dom.canvas_2d.Context2D {
    return dom.canvas_2d.stateOf(instance) orelse error.InvalidStateError;
}

fn widthOf(max_width: webidl.Opt(f64)) ?f64 {
    return if (max_width.wasPassed()) max_width.getValue() else null;
}

/// Operation: strokeText(text, x, y, maxWidth).
pub fn call_strokeText(instance: *runtime.Instance, text: runtime.DOMString, x: f64, y: f64, maxWidth: webidl.Opt(f64)) anyerror!void {
    return @import("html").canvas_text.drawText(instance, try stateOf(instance), .stroke, text.asSlice(), x, y, widthOf(maxWidth));
}

/// Operation: fillText(text, x, y, maxWidth).
pub fn call_fillText(instance: *runtime.Instance, text: runtime.DOMString, x: f64, y: f64, maxWidth: webidl.Opt(f64)) anyerror!void {
    return @import("html").canvas_text.drawText(instance, try stateOf(instance), .fill, text.asSlice(), x, y, widthOf(maxWidth));
}

/// Operation: measureText(text): "run the text preparation algorithm,
/// passing it text and the object implementing the CanvasText interface,
/// and then using the returned inline box return a new TextMetrics object"
/// (html.canvas_text), in this's relevant realm.
pub fn call_measureText(instance: *runtime.Instance, text: runtime.DOMString) anyerror!*runtime.Instance {
    return @import("html").canvas_text.measureText(instance, try stateOf(instance), text.asSlice());
}
