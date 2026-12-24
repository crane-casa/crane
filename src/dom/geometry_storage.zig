//! lint-impls: hook for DOMPointReadOnly, DOMRectReadOnly, DOMMatrixReadOnly
//! Geometry Interfaces: setting a point's, rectangle's or matrix's internal
//! member variables.
//!
//! Those variables belong to the read-only interface - "DOMPointReadOnly as
//! well as the inheriting interface DOMPoint must be able to access and set
//! the value of these variables" (Geometry 2; 3 and 6 say the same of
//! rectangles and matrices). The read-only interface keeps them; everyone
//! else reads them through its IDL members (interfaces.DOMPointReadOnly.get_x)
//! and sets them here, since the read-only interface has no IDL member that
//! writes them: the mutable interface's setters and constructor (DOMPoint,
//! DOMRect, DOMMatrix), and whoever makes one with given values (a DOMQuad's
//! points, a deserialized object). Each owner installs its step once, at
//! process start, from its installHooks.
//!
//! Spec: https://drafts.fxtf.org/geometry/

const runtime = @import("runtime");
const webidl = @import("webidl");
const typedefs = @import("typedefs");
const geometry = @import("css").geometry;
const Hook = @import("hook.zig").Hook;

pub const Point = geometry.Point;
pub const Rect = geometry.Rect;
pub const Matrix = geometry.Matrix;

/// Set `point`'s (a DOMPointReadOnly or a DOMPoint) x coordinate, y
/// coordinate, z coordinate and w perspective.
pub const SetPoint = *const fn (point: *runtime.Instance, value: Point) void;
/// Set `rect`'s (a DOMRectReadOnly or a DOMRect) x coordinate, y coordinate,
/// width dimension and height dimension.
pub const SetRect = *const fn (rect: *runtime.Instance, value: Rect) void;
/// Set `matrix`'s (a DOMMatrixReadOnly or a DOMMatrix) m11 to m44 elements
/// and is 2D.
pub const SetMatrix = *const fn (matrix: *runtime.Instance, value: Matrix) void;

// process-wide: hook written once at process start by DOMPointReadOnly.installHooks (B0); comptime in B9
var set_point: Hook(?SetPoint) = .init(null);
// process-wide: hook written once at process start by DOMRectReadOnly.installHooks (B0); comptime in B9
var set_rect: Hook(?SetRect) = .init(null);
// process-wide: hook written once at process start by DOMMatrixReadOnly.installHooks (B0); comptime in B9
var set_matrix: Hook(?SetMatrix) = .init(null);

pub fn installPoint(step: SetPoint) void {
    set_point.install(step);
}

pub fn installRect(step: SetRect) void {
    set_rect.install(step);
}

pub fn installMatrix(step: SetMatrix) void {
    set_matrix.install(step);
}

pub fn setPoint(point: *runtime.Instance, value: Point) error{NotSupportedError}!void {
    (set_point.get() orelse return error.NotSupportedError)(point, value);
}

pub fn setRect(rect: *runtime.Instance, value: Rect) error{NotSupportedError}!void {
    (set_rect.get() orelse return error.NotSupportedError)(rect, value);
}

pub fn setMatrix(matrix: *runtime.Instance, value: Matrix) error{NotSupportedError}!void {
    (set_matrix.get() orelse return error.NotSupportedError)(matrix, value);
}

/// What the constructor of an interface whose objects are a few numbers (engines/v8 number_objects.zig) is given, when it is plain: nothing,
/// a String's text, or the numbers of an Array that nobody can tell was not iterated. BORROWED for the call.
pub const Given = union(enum) { nothing, text: []const u8, numbers: []const f64 };

/// `matrixFromInit` of a 2D matrix that is made of `given` at once: its numbers. Null for any other, which `matrixFromInit` makes or
/// refuses.
pub fn numbersFromInit(ctx: runtime.Context, given: Given) ?[6]f64 {
    return switch (given) {
        .nothing => geometry.Matrix.identity.numbers(),
        .numbers => |values| if (values.len == 6) values[0..6].* else null,
        .text => |text| if (ctx.isWindow()) geometry.numbersOfTransform(text) else null,
    };
}

/// Geometry 6.3, the DOMMatrixReadOnly(init) and DOMMatrix(init)
/// constructors, for `init` a (DOMString or sequence<unrestricted double>):
/// the abstract matrix they make.
pub fn matrixFromInit(ctx: runtime.Context, init_data: webidl.Opt(typedefs.DOMStringOrSequenceOfUnrestrictedDouble)) !geometry.Matrix {
    // If init is omitted: a 2d matrix with the sequence [1, 0, 0, 1, 0, 0].
    if (!init_data.was_passed) return geometry.Matrix.identity;
    // `init` is (DOMString or sequence<unrestricted double>), converted by
    // the binding (WebIDL 3.2.25: an object with @@iterator is the sequence).
    const text = switch (init_data.value) {
        // If init is a sequence with 6 elements: create a 2d matrix; with 16
        // elements: create a 3d matrix. Otherwise throw a TypeError.
        .double_sequence => |values| return geometry.Matrix.fromSequence(values),
        .domstring => |string| string.asSlice(),
    };

    // 1. If current global object is not a Window object, then throw a
    //    TypeError exception.
    if (!ctx.isWindow()) return error.TypeError;
    // 2. Parse init into an abstract matrix (6.2); failure is a
    //    "SyntaxError" DOMException.
    const parsed = (try geometry.parseTransformList(ctx.allocator, text)) orelse return error.SyntaxError;
    // 3. 2dTransform true: a 2d matrix of m11, m12, m21, m22, m41 and m42;
    //    otherwise a 3d matrix of all sixteen (parseTransformList's result).
    return parsed;
}
