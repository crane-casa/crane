//! Implementation for DOMMatrixReadOnly interface
//!
//! Geometry Interfaces 6: https://drafts.fxtf.org/geometry/#DOMMatrix
//!
//! A matrix's m11 to m44 elements and its "is 2D" flag are this interface's
//! internal member variables, kept in its State (a to f are aliases of m11,
//! m12, m21, m22, m41 and m42). DOMMatrix (which inherits them) reads them
//! through this interface's getters and sets them through
//! dom.geometry_storage, the step installed here; it also makes its
//! matrices from what this interface's constructor and static methods make,
//! so the argument conversions live here once. The abstract-matrix
//! algorithms are css.geometry's.
//!
//! The immutable transformation methods (6.5) make a new DOMMatrix of a copy
//! of the current matrix and apply the algorithm css.geometry shares with
//! DOMMatrix's mutable *Self methods. A DOMString `init` is parsed by
//! css.geometry's parseTransformList (6.2).

const std = @import("std");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const typedefs = @import("typedefs");
const enums = @import("enums");
const dictionaries = @import("dictionaries");
const callbacks = @import("callbacks");
const webidl = @import("webidl");
const engine = @import("engine");
const geometry = @import("css").geometry;
const geometry_storage = @import("dom").geometry_storage;
const DOMMatrixReadOnly = interfaces.DOMMatrixReadOnly;
const reflection = @import("dom").reflection;

pub const State = DOMMatrixReadOnly.State;

pub const ImplError = error{
    NotImplemented,
};

/// Implementation-specific data: none - the matrix is State's.
pub const InternalState = struct {
    /// runtime.VTable.ends_plainly: its numbers alone.
    pub fn endsPlainly(state: anytype) bool {
        comptime {
            runtime.endKnowsFields(@TypeOf(state.own), &.{ "m11", "m12", "m13", "m14", "m21", "m22", "m23", "m24", "m31", "m32", "m33", "m34", "m41", "m42", "m43", "m44", "is2D" });
            runtime.endKnowsFields(InternalState, &.{});
        }
        return true;
    }
};

/// The hooks this type owns (src/dom), installed once, at process start.
pub fn installHooks() void {
    geometry_storage.installMatrix(&setMatrix);
}

/// Initialize instance (creates the instance): the identity matrix, 2D,
/// until its maker sets one. DOMMatrix's state is made here too, through
/// this interface's initWithState.
pub fn init(
    allocator: std.mem.Allocator,
    comptime StateType: type,
    vtable: *const runtime.VTable,
    ctx: runtime.Context,
) !*runtime.Instance {
    const instance = try runtime.Instance.init(allocator, StateType, vtable, ctx);
    setMatrix(instance, geometry.Matrix.identity);
    return instance;
}

/// Deinitialize instance
pub fn deinit(instance: *runtime.Instance) void {
    _ = instance; // GC layer handles slab freeing - do NOT call runtime.Instance.deinit()
}

/// dom.geometry_storage: set the matrix's elements and is 2D.
fn setMatrix(instance: *runtime.Instance, matrix: geometry.Matrix) void {
    const state = instance.getState(State);
    state.own.m11 = matrix.m[geometry.index(1, 1)];
    state.own.m12 = matrix.m[geometry.index(1, 2)];
    state.own.m13 = matrix.m[geometry.index(1, 3)];
    state.own.m14 = matrix.m[geometry.index(1, 4)];
    state.own.m21 = matrix.m[geometry.index(2, 1)];
    state.own.m22 = matrix.m[geometry.index(2, 2)];
    state.own.m23 = matrix.m[geometry.index(2, 3)];
    state.own.m24 = matrix.m[geometry.index(2, 4)];
    state.own.m31 = matrix.m[geometry.index(3, 1)];
    state.own.m32 = matrix.m[geometry.index(3, 2)];
    state.own.m33 = matrix.m[geometry.index(3, 3)];
    state.own.m34 = matrix.m[geometry.index(3, 4)];
    state.own.m41 = matrix.m[geometry.index(4, 1)];
    state.own.m42 = matrix.m[geometry.index(4, 2)];
    state.own.m43 = matrix.m[geometry.index(4, 3)];
    state.own.m44 = matrix.m[geometry.index(4, 4)];
    state.own.is2D = matrix.is_2d;
}

fn matrixOf(instance: *runtime.Instance) geometry.Matrix {
    return matrixIn(instance.getState(State));
}

fn matrixIn(state: *const State) geometry.Matrix {
    return .{ .m = .{
        state.own.m11,
        state.own.m12,
        state.own.m13,
        state.own.m14,
        state.own.m21,
        state.own.m22,
        state.own.m23,
        state.own.m24,
        state.own.m31,
        state.own.m32,
        state.own.m33,
        state.own.m34,
        state.own.m41,
        state.own.m42,
        state.own.m43,
        state.own.m44,
    }, .is_2d = state.own.is2D };
}

/// A new DOMMatrixReadOnly of `ctx` holding `matrix` - 6.3's "create a 2d
/// matrix" / "create a 3d matrix" of type DOMMatrixReadOnly, step 1 ("Let
/// matrix be a new instance of type") then the rest, which `matrix`
/// already holds.
fn create(ctx: runtime.Context, matrix: geometry.Matrix) !*runtime.Instance {
    const instance = try init(ctx.allocator, State, &DOMMatrixReadOnly.vtable, ctx);
    setMatrix(instance, matrix);
    return instance;
}

/// Geometry 6.3, the DOMMatrixReadOnly(init) constructor.
pub fn call_constructor(instance: *runtime.Instance, init_data: webidl.Opt(typedefs.DOMStringOrSequenceOfUnrestrictedDouble)) !void {
    setMatrix(instance, try geometry_storage.matrixFromInit(instance.ctx, init_data));
}

/// The constructor for a matrix that is six numbers (codegen direct_members.zig `of_numbers`): which ones, or null where `call_constructor`
/// is to make it or to refuse.
pub fn numbers_constructor(ctx: runtime.Context, given: geometry_storage.Given) ?[6]f64 {
    return geometry_storage.numbersFromInit(ctx, given);
}

/// `a` to `f` and `isIdentity`, direct members: of the elements alone.
pub fn direct_a(state: *const State) f64 {
    return state.own.m11;
}

pub fn direct_b(state: *const State) f64 {
    return state.own.m12;
}

pub fn direct_c(state: *const State) f64 {
    return state.own.m21;
}

pub fn direct_d(state: *const State) f64 {
    return state.own.m22;
}

pub fn direct_e(state: *const State) f64 {
    return state.own.m41;
}

pub fn direct_f(state: *const State) f64 {
    return state.own.m42;
}

pub fn direct_isIdentity(state: *const State) bool {
    return matrixIn(state).isIdentity();
}

/// Getter for a: an alias of m11 - the m11 element (Geometry 6.4).
pub fn get_a(instance: *runtime.Instance) anyerror!f64 {
    return instance.getState(State).own.m11;
}

/// Getter for b: an alias of m12 - the m12 element (Geometry 6.4).
pub fn get_b(instance: *runtime.Instance) anyerror!f64 {
    return instance.getState(State).own.m12;
}

/// Getter for c: an alias of m21 - the m21 element (Geometry 6.4).
pub fn get_c(instance: *runtime.Instance) anyerror!f64 {
    return instance.getState(State).own.m21;
}

/// Getter for d: an alias of m22 - the m22 element (Geometry 6.4).
pub fn get_d(instance: *runtime.Instance) anyerror!f64 {
    return instance.getState(State).own.m22;
}

/// Getter for e: an alias of m41 - the m41 element (Geometry 6.4).
pub fn get_e(instance: *runtime.Instance) anyerror!f64 {
    return instance.getState(State).own.m41;
}

/// Getter for f: an alias of m42 - the m42 element (Geometry 6.4).
pub fn get_f(instance: *runtime.Instance) anyerror!f64 {
    return instance.getState(State).own.m42;
}

/// Getter for isIdentity (Geometry 6.4): true when m12, m13, m14, m21, m23,
/// m24, m31, m32, m34, m41, m42 and m43 are 0 or -0 and m11, m22, m33 and
/// m44 are 1.
pub fn get_isIdentity(instance: *runtime.Instance) anyerror!bool {
    return matrixOf(instance).isIdentity();
}

/// The elements of a Float32Array or Float64Array argument, as numbers;
/// TypeError for any other value (the IDL type is the typed array).
fn floatArrayElements(ctx: runtime.Context, value: runtime.JSValue, comptime Float: type, values: *[16]f64) !usize {
    const view_type: runtime.arraybuffer_view.ViewType = if (Float == f32) .float32_array else .float64_array;
    const description = engine.describeArrayBufferView(ctx, value) orelse return error.TypeError;
    if (description.view_type != view_type) return error.TypeError;
    const bytes = (try engine.getCopyOfBufferSourceBytes(ctx, value, ctx.allocator)) orelse return error.TypeError;
    defer ctx.allocator.free(bytes);
    const count = bytes.len / @sizeOf(Float);
    // Neither 6 nor 16 elements: fromSequence's TypeError.
    if (count != 6 and count != 16) return error.TypeError;
    for (0..count) |i| {
        const bits = std.mem.readInt(@Int(.unsigned, @bitSizeOf(Float)), bytes[i * @sizeOf(Float) ..][0..@sizeOf(Float)], .little);
        values[i] = @floatCast(@as(Float, @bitCast(bits)));
    }
    return count;
}

/// Geometry 6.3, DOMMatrixReadOnly.fromFloat32Array(array32): 6 elements
/// make a 2d matrix, 16 a 3d matrix, in the provided order; otherwise a
/// TypeError.
pub fn call_static_fromFloat32Array(instance: *runtime.Instance, array32: runtime.JSValue) anyerror!*runtime.Instance {
    var values: [16]f64 = undefined;
    const count = try floatArrayElements(instance.ctx, array32, f32, &values);
    return create(instance.ctx, try geometry.Matrix.fromSequence(values[0..count]));
}

/// Geometry 6.3, DOMMatrixReadOnly.fromFloat64Array(array64): as
/// fromFloat32Array.
pub fn call_static_fromFloat64Array(instance: *runtime.Instance, array64: runtime.JSValue) anyerror!*runtime.Instance {
    var values: [16]f64 = undefined;
    const count = try floatArrayElements(instance.ctx, array64, f64, &values);
    return create(instance.ctx, try geometry.Matrix.fromSequence(values[0..count]));
}

/// Geometry 6.3, DOMMatrixReadOnly.fromMatrix(other): create a
/// DOMMatrixReadOnly from the dictionary other -
/// 1. Validate and fixup other.
/// 2. is2D true: create a 2d matrix from m11, m12, m21, m22, m41, m42;
///    otherwise a 3d matrix from all sixteen.
pub fn call_static_fromMatrix(instance: *runtime.Instance, other: webidl.Opt(dictionaries.DOMMatrixInit)) anyerror!*runtime.Instance {
    const dict = if (other.was_passed) other.value else dictionaries.DOMMatrixInit{ .base = .{} };
    return create(instance.ctx, try geometry.fromDictionary(geometry.matrixInitFrom(dict)));
}

/// Geometry 6.5, transformPoint(point): "1. Let pointObject be the result of
/// invoking create a DOMPoint from the dictionary point. 2. Return the
/// result of invoking transform a point with a matrix, given pointObject
/// and the current matrix. The passed argument does not get modified."
pub fn call_transformPoint(instance: *runtime.Instance, point: webidl.Opt(dictionaries.DOMPointInit)) anyerror!*runtime.Instance {
    // 1. (pointObject is never seen by script: its variables stand in.)
    const point_object = geometry.pointFrom(if (point.was_passed) point.value else dictionaries.DOMPointInit{});
    // 2. Geometry 2.1: a new DOMPoint with the transformed vector.
    const transformed = numbers_transformPoint(matrixOf(instance), point_object);
    return interfaces.DOMPoint.call_constructor(
        instance.ctx,
        webidl.Opt(f64).passed(transformed.x),
        webidl.Opt(f64).passed(transformed.y),
        webidl.Opt(f64).passed(transformed.z),
        webidl.Opt(f64).passed(transformed.w),
    );
}

pub fn numbers_transformPoint(matrix: geometry.Matrix, point: geometry.Point) geometry.Point {
    return matrix.transformPoint(point);
}

/// The matrix's elements in column-major order as a new typed array of
/// `view_type` in the matrix's relevant realm.
fn toFloatArray(instance: *runtime.Instance, comptime Float: type) !runtime.JSValue {
    const matrix = matrixOf(instance);
    var bytes: [16 * @sizeOf(Float)]u8 = undefined;
    for (matrix.m, 0..) |element, i| {
        const narrowed: Float = @floatCast(element);
        std.mem.writeInt(@Int(.unsigned, @bitSizeOf(Float)), bytes[i * @sizeOf(Float) ..][0..@sizeOf(Float)], @bitCast(narrowed), .little);
    }
    const buffer = try engine.createArrayBuffer(instance.ctx, &bytes);
    defer buffer.release();
    const view_type: runtime.arraybuffer_view.ViewType = if (Float == f32) .float32_array else .float64_array;
    return (try engine.createArrayBufferView(instance.ctx, view_type, buffer.borrow(), 0, 16)).take();
}

/// Geometry 6.5, toFloat32Array(): the 16 elements m11 to m44, in
/// column-major order, as a new Float32Array.
pub fn call_toFloat32Array(instance: *runtime.Instance) anyerror!runtime.JSValue {
    return toFloatArray(instance, f32);
}

/// Geometry 6.5, toFloat64Array(): as toFloat32Array, a Float64Array.
pub fn call_toFloat64Array(instance: *runtime.Instance) anyerror!runtime.JSValue {
    return toFloatArray(instance, f64);
}

/// `fromMatrix` of a dictionary that gives a 2D matrix: that one.
pub fn numbers_static_fromMatrix(other: geometry.Matrix) geometry.Matrix {
    return other;
}

// The transformation methods (Geometry 6.5) are functions of the current matrix, each written once, as `numbers_<method>`: the binding runs
// it for a matrix that is six numbers and makes the result of the numbers it returns (codegen direct_members.zig `number_operations`), and
// the method's own delegate makes an object of what it returns for any other. DOMMatrix's *Self methods are the same functions.

/// A new DOMMatrix of `ctx` holding `matrix`: what every immutable
/// transformation method returns (Geometry 6.5: "return a new DOMMatrix
/// object"). The instance is made through DOMMatrix's own interface, whose
/// state this interface's hook then fills (as DOMMatrix's `create` does).
fn createDOMMatrix(ctx: runtime.Context, matrix: geometry.Matrix) !*runtime.Instance {
    const instance = try interfaces.DOMMatrix.init(ctx.allocator, ctx);
    const generation = runtime.SlabAllocator.generationOf(instance);
    errdefer instance.releaseIfUnwrapped(generation);
    setMatrix(instance, matrix);
    return instance;
}

/// The abstract matrix of a DOMMatrixInit argument (6.3 "create a DOMMatrix
/// from the dictionary", as fromMatrix reads it): validate and fixup, then a
/// 2d or 3d matrix. `init` omitted is `{}`.
fn matrixFromDictionary(other: webidl.Opt(dictionaries.DOMMatrixInit)) !geometry.Matrix {
    const dict = if (other.was_passed) other.value else dictionaries.DOMMatrixInit{ .base = .{} };
    return geometry.fromDictionary(geometry.matrixInitFrom(dict));
}

/// Geometry 6.5, flipX(): 1. Let result be the resulting matrix initialized
/// to the values of the current matrix. 2. Post-multiply result with
/// `new DOMMatrix([-1, 0, 0, 1, 0, 0])`. 3. Return result. The current
/// matrix is not modified.
pub fn call_flipX(instance: *runtime.Instance) anyerror!*runtime.Instance {
    return createDOMMatrix(instance.ctx, numbers_flipX(matrixOf(instance)));
}

pub fn numbers_flipX(matrix: geometry.Matrix) geometry.Matrix {
    return matrix.flipX();
}

/// Geometry 6.5, flipY(): as flipX, with `[1, 0, 0, -1, 0, 0]`.
pub fn call_flipY(instance: *runtime.Instance) anyerror!*runtime.Instance {
    return createDOMMatrix(instance.ctx, numbers_flipY(matrixOf(instance)));
}

pub fn numbers_flipY(matrix: geometry.Matrix) geometry.Matrix {
    return matrix.flipY();
}

/// Geometry 6.5, scale3d(scale, originX, originY, originZ): 1. result is the
/// current matrix's values. 2. Perform scale3dSelf() on result with the
/// arguments. 3. Return result.
pub fn call_scale3d(instance: *runtime.Instance, scale: webidl.Opt(f64), originX: webidl.Opt(f64), originY: webidl.Opt(f64), originZ: webidl.Opt(f64)) anyerror!*runtime.Instance {
    return createDOMMatrix(instance.ctx, numbers_scale3d(matrixOf(instance), scale, originX, originY, originZ));
}

pub fn numbers_scale3d(matrix: geometry.Matrix, scale: webidl.Opt(f64), originX: webidl.Opt(f64), originY: webidl.Opt(f64), originZ: webidl.Opt(f64)) geometry.Matrix {
    return matrix.scale3dSelf(scale.getOrDefault(1), originX.getOrDefault(0), originY.getOrDefault(0), originZ.getOrDefault(0));
}

/// Geometry 6.5, rotateAxisAngle(x, y, z, angle): rotateAxisAngleSelf() on a
/// copy.
pub fn call_rotateAxisAngle(instance: *runtime.Instance, x: webidl.Opt(f64), y: webidl.Opt(f64), z: webidl.Opt(f64), angle: webidl.Opt(f64)) anyerror!*runtime.Instance {
    return createDOMMatrix(instance.ctx, numbers_rotateAxisAngle(matrixOf(instance), x, y, z, angle));
}

pub fn numbers_rotateAxisAngle(matrix: geometry.Matrix, x: webidl.Opt(f64), y: webidl.Opt(f64), z: webidl.Opt(f64), angle: webidl.Opt(f64)) geometry.Matrix {
    return matrix.rotateAxisAngleSelf(x.getOrDefault(0), y.getOrDefault(0), z.getOrDefault(0), angle.getOrDefault(0));
}

/// Geometry 6.5, skewY(sy): skewYSelf() on a copy.
pub fn call_skewY(instance: *runtime.Instance, sy: webidl.Opt(f64)) anyerror!*runtime.Instance {
    return createDOMMatrix(instance.ctx, numbers_skewY(matrixOf(instance), sy));
}

pub fn numbers_skewY(matrix: geometry.Matrix, sy: webidl.Opt(f64)) geometry.Matrix {
    return matrix.skewYSelf(sy.getOrDefault(0));
}

/// Geometry 6.5, skewX(sx): skewXSelf() on a copy.
pub fn call_skewX(instance: *runtime.Instance, sx: webidl.Opt(f64)) anyerror!*runtime.Instance {
    return createDOMMatrix(instance.ctx, numbers_skewX(matrixOf(instance), sx));
}

pub fn numbers_skewX(matrix: geometry.Matrix, sx: webidl.Opt(f64)) geometry.Matrix {
    return matrix.skewXSelf(sx.getOrDefault(0));
}

/// Geometry 6.5, rotate(rotX, rotY, rotZ): rotateSelf() on a copy; rotY and
/// rotZ have no default - "missing" is what rotateSelf's steps 1-3 read.
pub fn call_rotate(instance: *runtime.Instance, rotX: webidl.Opt(f64), rotY: webidl.Opt(f64), rotZ: webidl.Opt(f64)) anyerror!*runtime.Instance {
    return createDOMMatrix(instance.ctx, numbers_rotate(matrixOf(instance), rotX, rotY, rotZ));
}

pub fn numbers_rotate(matrix: geometry.Matrix, rotX: webidl.Opt(f64), rotY: webidl.Opt(f64), rotZ: webidl.Opt(f64)) geometry.Matrix {
    return matrix.rotateSelf(rotX.getOrDefault(0), if (rotY.was_passed) rotY.value else null, if (rotZ.was_passed) rotZ.value else null);
}

/// Geometry 6.5, rotateFromVector(x, y): rotateFromVectorSelf() on a copy.
pub fn call_rotateFromVector(instance: *runtime.Instance, x: webidl.Opt(f64), y: webidl.Opt(f64)) anyerror!*runtime.Instance {
    return createDOMMatrix(instance.ctx, numbers_rotateFromVector(matrixOf(instance), x, y));
}

pub fn numbers_rotateFromVector(matrix: geometry.Matrix, x: webidl.Opt(f64), y: webidl.Opt(f64)) geometry.Matrix {
    return matrix.rotateFromVectorSelf(x.getOrDefault(0), y.getOrDefault(0));
}

/// Geometry 6.5, inverse(): invertSelf() on a copy.
pub fn call_inverse(instance: *runtime.Instance) anyerror!*runtime.Instance {
    return createDOMMatrix(instance.ctx, numbers_inverse(matrixOf(instance)));
}

pub fn numbers_inverse(matrix: geometry.Matrix) geometry.Matrix {
    return matrix.invertSelf();
}

/// Geometry 6.5, scale(scaleX, scaleY, scaleZ, originX, originY, originZ):
/// 1. If scaleY is missing, set scaleY to the value of scaleX. 2. result is
/// the current matrix's values. 3. Perform scaleSelf() on result with the
/// arguments (scaleSelf's own step 2 is the same default). 4. Return result.
pub fn call_scale(instance: *runtime.Instance, scaleX: webidl.Opt(f64), scaleY: webidl.Opt(f64), scaleZ: webidl.Opt(f64), originX: webidl.Opt(f64), originY: webidl.Opt(f64), originZ: webidl.Opt(f64)) anyerror!*runtime.Instance {
    return createDOMMatrix(instance.ctx, numbers_scale(matrixOf(instance), scaleX, scaleY, scaleZ, originX, originY, originZ));
}

pub fn numbers_scale(matrix: geometry.Matrix, scaleX: webidl.Opt(f64), scaleY: webidl.Opt(f64), scaleZ: webidl.Opt(f64), originX: webidl.Opt(f64), originY: webidl.Opt(f64), originZ: webidl.Opt(f64)) geometry.Matrix {
    return matrix.scaleSelf(scaleX.getOrDefault(1), if (scaleY.was_passed) scaleY.value else null, scaleZ.getOrDefault(1), originX.getOrDefault(0), originY.getOrDefault(0), originZ.getOrDefault(0));
}

/// Geometry 6.5, translate(tx, ty, tz): translateSelf() on a copy.
pub fn call_translate(instance: *runtime.Instance, tx: webidl.Opt(f64), ty: webidl.Opt(f64), tz: webidl.Opt(f64)) anyerror!*runtime.Instance {
    return createDOMMatrix(instance.ctx, numbers_translate(matrixOf(instance), tx, ty, tz));
}

pub fn numbers_translate(matrix: geometry.Matrix, tx: webidl.Opt(f64), ty: webidl.Opt(f64), tz: webidl.Opt(f64)) geometry.Matrix {
    return matrix.translateSelf(tx.getOrDefault(0), ty.getOrDefault(0), tz.getOrDefault(0));
}

/// Geometry 6.5, multiply(other): multiplySelf(other) on a copy. The
/// argument converts (and may throw its TypeError) before anything is made.
pub fn call_multiply(instance: *runtime.Instance, other: webidl.Opt(dictionaries.DOMMatrixInit)) anyerror!*runtime.Instance {
    const other_matrix = try matrixFromDictionary(other);
    return createDOMMatrix(instance.ctx, numbers_multiply(matrixOf(instance), other_matrix));
}

pub fn numbers_multiply(matrix: geometry.Matrix, other: geometry.Matrix) geometry.Matrix {
    return matrix.multiplySelf(other);
}

/// Geometry 6.5, scaleNonUniform(scaleX, scaleY): "Perform a scaleSelf()
/// transformation on result with the arguments scaleX, scaleY, 1, 0, 0, 0."
pub fn call_scaleNonUniform(instance: *runtime.Instance, scaleX: webidl.Opt(f64), scaleY: webidl.Opt(f64)) anyerror!*runtime.Instance {
    return createDOMMatrix(instance.ctx, numbers_scaleNonUniform(matrixOf(instance), scaleX, scaleY));
}

pub fn numbers_scaleNonUniform(matrix: geometry.Matrix, scaleX: webidl.Opt(f64), scaleY: webidl.Opt(f64)) geometry.Matrix {
    return matrix.scaleSelf(scaleX.getOrDefault(1), scaleY.getOrDefault(1), 1, 0, 0, 0);
}

pub fn serialize(instance: *runtime.Instance) anyerror!runtime.USVString {
    const state = instance.getState(State);
    const elements = [16]f64{
        state.own.m11, state.own.m12, state.own.m13, state.own.m14,
        state.own.m21, state.own.m22, state.own.m23, state.own.m24,
        state.own.m31, state.own.m32, state.own.m33, state.own.m34,
        state.own.m41, state.own.m42, state.own.m43, state.own.m44,
    };
    // 1. If one or more of m11 element through m44 element are a non-finite
    //    value, then throw an "InvalidStateError" DOMException.
    for (elements) |element| {
        if (!std.math.isFinite(element)) return error.InvalidStateError;
    }
    // 2. Let string be the empty string.
    const allocator = instance.ctx.allocator;
    var string: std.ArrayListUnmanaged(u8) = .empty;
    errdefer string.deinit(allocator);
    // 3. If is 2D is true: "matrix(" m11, m12, m21, m22, m41, m42 ")" - a
    //    CSS <matrix()>. 4. Otherwise: "matrix3d(" and all sixteen elements
    //    in column-major order, then ")".
    const two_d = [_]usize{ 0, 1, 4, 5, 12, 13 };
    const all = [_]usize{ 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15 };
    const order: []const usize = if (state.own.is2D) &two_d else &all;
    try string.appendSlice(allocator, if (state.own.is2D) "matrix(" else "matrix3d(");
    for (order, 0..) |index, i| {
        if (i > 0) try string.appendSlice(allocator, ", ");
        // ! ToString(element).
        var buffer: [32]u8 = undefined;
        try string.appendSlice(allocator, reflection.numberToString(&buffer, elements[index]));
    }
    try string.append(allocator, ')');
    return string.toOwnedSlice(allocator);
}

// ============================================================================
// Serializable objects (HTML 2.7.1; Geometry 7: DOMMatrixReadOnly is
// [Serializable])
// ============================================================================

/// Geometry 7, the serialization steps for DOMMatrixReadOnly and DOMMatrix,
/// given `value` and `serialized`:
/// 1. If value's is 2D is true: set serialized.[[M11]], [[M12]], [[M21]],
///    [[M22]], [[M41]] and [[M42]] to value's m11, m12, m21, m22, m41 and
///    m42 elements, and serialized.[[Is2D]] to true. (A 2D matrix's other
///    elements, -0 included, are not kept.)
/// 2. Otherwise: set serialized.[[M11]] to [[M44]] to value's m11 to m44
///    elements, and serialized.[[Is2D]] to false.
pub fn serializationSteps(value: *runtime.Instance, serialized: *runtime.SerializationRecord) !void {
    const matrix = matrixOf(value);
    try serialized.writeBool(matrix.is_2d);
    if (matrix.is_2d) {
        // Step 1.1-1.7.
        for ([_]usize{ geometry.index(1, 1), geometry.index(1, 2), geometry.index(2, 1), geometry.index(2, 2), geometry.index(4, 1), geometry.index(4, 2) }) |i| {
            try serialized.writeDouble(matrix.m[i]);
        }
    } else {
        // Step 2.1-2.17.
        for (matrix.m) |element| try serialized.writeDouble(element);
    }
}

/// Geometry 7, the deserialization steps for DOMMatrixReadOnly and
/// DOMMatrix, given `serialized` and `value`:
/// 1. If serialized.[[Is2D]] is true: set value's m11, m12, m21, m22, m41
///    and m42 elements to serialized's, m13, m14, m23, m24, m31, m32, m34
///    and m43 to 0, m33 and m44 to 1, and is 2D to true.
/// 2. Otherwise: set value's m11 to m44 elements to serialized's, and is 2D
///    to false.
pub fn deserializationSteps(serialized: *runtime.DeserializationRecord, value: *runtime.Instance, target_realm: runtime.Context) !void {
    _ = target_realm;
    if (try serialized.readBool()) {
        var six: [6]f64 = undefined;
        for (&six) |*element| element.* = try serialized.readDouble();
        setMatrix(value, geometry.Matrix.create2d(six));
    } else {
        var sixteen: [16]f64 = undefined;
        for (&sixteen) |*element| element.* = try serialized.readDouble();
        setMatrix(value, geometry.Matrix.create3d(sixteen));
    }
}
