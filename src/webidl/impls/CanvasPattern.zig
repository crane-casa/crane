//! Implementation for CanvasPattern interface
//!
//! HTML 4.12.5.1.10: an opaque pattern object - its repetition behavior and
//! origin-clean mark, given by createPattern() as a construction argument,
//! and its transformation matrix. "Modifying the image used when creating
//! a CanvasPattern object after calling the createPattern() method must not
//! affect the pattern(s) rendered": it has a copy of the image's pixels,
//! which what was drawn with it shares (dom.canvas_drawing).

const std = @import("std");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const typedefs = @import("typedefs");
const enums = @import("enums");
const dictionaries = @import("dictionaries");
const callbacks = @import("callbacks");
const webidl = @import("webidl");
const dom = @import("dom");
const CanvasPattern = interfaces.CanvasPattern;

pub const State = CanvasPattern.State;

pub const ImplError = error{
    NotImplemented,
};

/// createPattern()'s facts (steps 6-7): the image, the repetition behavior,
/// and whether the image was not origin-clean.
pub const construction_args = .{"pattern"};

pub const InternalState = struct {
    allocator: std.mem.Allocator,
    /// The pattern's reference to its image is this one's.
    pattern: dom.canvas_2d.Pattern,

    /// Its picture counts with it alone: what a canvas has drawn with it shares that.
    pub fn outsideBytes(self: *const InternalState) usize {
        return if (self.pattern.image) |image| image.pixels.len else 0;
    }
};

/// CanvasPattern's own construction steps: `args.pattern` is taken, with
/// its reference to the image, once this has succeeded.
pub fn initOwn(instance: *runtime.Instance, allocator: std.mem.Allocator, comptime StateType: type, args: anytype) !void {
    _ = StateType;
    if (comptime !@hasField(@TypeOf(args), "pattern")) return;
    const internal = try allocator.create(InternalState);
    internal.* = .{ .allocator = allocator, .pattern = args.pattern };
    instance.getState(State).own._internal = internal;
}

pub fn deinitOwn(instance: *runtime.Instance) void {
    const state = instance.stateAs(State) orelse return;
    const internal = state.own._internal orelse return;
    state.own._internal = null;
    if (internal.pattern.image) |image| image.release();
    internal.allocator.destroy(internal);
}

fn getInternal(instance: *runtime.Instance) ?*InternalState {
    const state = instance.stateAs(State) orelse return null;
    return state.own._internal;
}

/// The hooks this type owns: what a pattern paints with, and whether it is
/// origin-clean, which the fillStyle and strokeStyle setters read
/// (dom.image_sources).
pub fn installHooks() void {
    dom.image_sources.installCanvasPattern(patternOf);
}

fn patternOf(instance: *runtime.Instance) ?dom.canvas_2d.Pattern {
    const internal = getInternal(instance) orelse return null;
    return internal.pattern;
}

/// Operation: setTransform(transform).
pub fn call_setTransform(instance: *runtime.Instance, transform: webidl.Opt(dictionaries.DOMMatrix2DInit)) anyerror!void {
    const internal = getInternal(instance) orelse return error.InvalidStateError;
    const given: dictionaries.DOMMatrix2DInit = if (transform.wasPassed()) transform.getValue() else .{};
    // 1. Let matrix be the result of creating a DOMMatrix from the 2D
    //    dictionary transform (validate and fixup (2D): a TypeError for a
    //    member and its alias that differ).
    const matrix = try dom.canvas_path.fromMatrix2DInit(given);
    // 2. If one or more of matrix's m11, m12, m21, m22, m41, or m42 element
    //    are infinite or NaN, then return.
    if (!matrix.isFiniteMatrix()) return;
    // 3. Reset the pattern's transformation matrix to matrix.
    internal.pattern.transform = matrix;
}
