//! A binding call's own words, read where V8 put them (lane bind621, GitHub #621).
//!
//! V8 calls an API function with a `FunctionCallbackInfo`: a view of the call's stack frame. Its accessors - the
//! isolate, the argument count, an argument, `this`, the return value - are V8_INLINE functions of V8's public headers,
//! one load or store each, and so are `Isolate::GetData` and `Object::Unwrap`. Blink's generated getters inline all of
//! them: `node.nodeType`'s callback in Chrome 160 is 24 instructions, with no call. Crane's bindings are Zig, and each
//! accessor was a C function of v8_wrapper.cpp: a call, a return, the arguments shuffled for it, and - Zig compiles the
//! C++ with its undefined-behaviour checks on - a null, an alignment and an overflow check for every pointer the
//! headers add up. `node.nodeType` spent 297 instructions outside V8 on that and what surrounds it.
//!
//! So this file reads the same words the same way, in Zig, where the compiler can inline them. It decides nothing: each
//! function here repeats ONE header function of the pinned V8, named beside it, step for step.
//!
//! What keeps it true to V8:
//! - every constant is v8_layout.h's, and v8_wrapper.cpp checks each against V8's headers with a static_assert: a V8
//!   whose layout moved does not compile (as Blink would be recompiled);
//! - a static_assert holds a number, not its meaning. In a build with Debug modules - every unit test, and the
//!   bug-finding WPT run - each read is compared with the C++ API's own answer (`compared`), and a difference is a
//!   panic. tests/v8/bind621_layout_test.zig calls every reader with each kind of value it can meet.
//!
//! The configuration these reads assume - pointer compression in one shared cage, no static roots, no packed maps,
//! indirect handles - is checked where the constants are (v8_wrapper.cpp, "v8_layout.h").
//!
//! Handles: none. Every function here reads or writes a word of the live call's frame, or of the isolate. A tagged value
//! (`Tagged`) it answers is a raw address: valid until the next thing that can collect, and never kept.

const std = @import("std");
const builtin = @import("builtin");
const invariant = @import("invariant");
const ffi = @import("ffi.zig");

const FunctionCallbackInfo = ffi.FunctionCallbackInfo;
const Isolate = ffi.Isolate;

/// A tagged value as V8's handles and frame slots hold it - `internal::Address`: a Smi, or a heap object's full
/// (uncompressed) address with its tag bit.
pub const Tagged = usize;

/// Compare every read with the C++ API's answer. Every build whose engine module is Debug.
pub const compared = builtin.mode == .debug;

/// The constant `name` of v8_layout.h.
fn constant(comptime name: []const u8) comptime_int {
    @setEvalBranchQuota(200_000);
    comptime {
        const source = @embedFile("v8_layout.h");
        const key = "(" ++ name ++ ", ";
        const at = std.mem.indexOf(u8, source, key) orelse @compileError("v8_layout.h has no constant " ++ name);
        const rest = source[at + key.len ..];
        const end = std.mem.indexOfScalar(u8, rest, ',') orelse @compileError("v8_layout.h: no value for " ++ name);
        return std.fmt.parseInt(u64, rest[0..end], 0) catch @compileError("v8_layout.h: " ++ name ++ "'s value is not an integer");
    }
}

const argc_index = constant("argc_index");
const isolate_index = constant("isolate_index");
const return_value_index = constant("return_value_index");
const receiver_index = constant("receiver_index");
const first_argument_index = constant("first_argument_index");

const smi_shift = constant("smi_shift");
const heap_object_tag = constant("heap_object_tag");

/// The range of a Smi: `PlatformSmiTagging::IsValidSmi`.
const Smi = @Int(.signed, constant("smi_value_bits"));

comptime {
    // A Smi's tag bits are zero, so a Smi is its value shifted and nothing else (`IntegralToSmi`).
    if (constant("smi_tag") != 0) @compileError("a Smi carries a tag: v8_layout.zig smiOf must add it");
    if (constant("tagged_field_size") != @sizeOf(u32)) @compileError("tagged fields are not compressed");
    if (constant("cpp_heap_pointer_handle_size") != @sizeOf(u32)) @compileError("a CppHeapPointerHandle is not 32 bits");
    if (constant("cage_base_alignment") != 1 << 32) @compileError("the cage base is not the upper half of an address");
}

// ============================================================================
// Words
// ============================================================================

/// `info`'s frame: FunctionCallbackInfo's `values_`, the V8 stack frame it is a view of. Slots, not values: a collection
/// rewrites them, so each use reads its slot again.
inline fn frameOf(info: *const FunctionCallbackInfo) [*]Tagged {
    return @ptrCast(@alignCast(@constCast(info)));
}

/// A field at `address` + `offset`.
inline fn field(comptime T: type, address: usize, offset: usize) *const T {
    return @ptrFromInt(address +% offset);
}

/// `Internals::HasHeapObjectTag`: the value is a heap object's address, not a Smi.
inline fn isHeapObject(value: Tagged) bool {
    return value & constant("heap_object_tag_mask") == heap_object_tag;
}

/// `Internals::ReadTaggedPointerField`: the object a compressed field names, in the cage the object itself is in
/// (`GetPtrComprCageBaseFromOnHeapAddress`: the upper half of its address).
inline fn taggedField(object: Tagged, offset: usize) Tagged {
    const compressed = field(u32, object, offset -% heap_object_tag).*;
    return (object & ~@as(usize, constant("cage_base_alignment") - 1)) +% compressed;
}

/// `Internals::GetInstanceType`: what kind of object the heap object `object` is, from its map.
inline fn instanceType(object: Tagged) u16 {
    const map = taggedField(object, constant("object_map_offset"));
    return field(u16, map, constant("map_instance_type_offset") - heap_object_tag).*;
}

/// `Internals::GetRoot`: undefined, null, true and false, from the isolate's roots.
inline fn root(isolate: *Isolate, comptime name: []const u8) Tagged {
    return field(Tagged, @intFromPtr(isolate), constant("isolate_roots_offset") + constant(name ++ "_root_index") * @sizeOf(Tagged)).*;
}

// ============================================================================
// The call: v8-function-callback.h
// ============================================================================

/// `FunctionCallbackInfo::GetIsolate`.
pub inline fn isolateOf(info: *const FunctionCallbackInfo) *Isolate {
    const isolate: *Isolate = @ptrFromInt(frameOf(info)[isolate_index]);
    if (comptime compared) invariant.assert(FunctionCallbackInfo.v8_FunctionCallbackInfo_GetIsolate(info) == isolate, @src());
    return isolate;
}

/// `FunctionCallbackInfo::Length`: how many arguments the call passed.
pub inline fn argumentCount(info: *const FunctionCallbackInfo) c_int {
    const count: c_int = @truncate(@as(isize, @bitCast(frameOf(info)[argc_index])));
    if (comptime compared) invariant.assert(FunctionCallbackInfo.v8_FunctionCallbackInfo_Length(info) == count, @src());
    return count;
}

/// `Isolate::GetData` (v8-isolate.h; `Internals::GetEmbedderData`): the embedder data in `slot`.
pub inline fn isolateData(isolate: *Isolate, comptime slot: u32) ?*anyopaque {
    comptime std.debug.assert(slot < constant("isolate_embedder_data_slots"));
    const data = field(?*anyopaque, @intFromPtr(isolate), constant("isolate_embedder_data_offset") + slot * @sizeOf(usize)).*;
    if (comptime compared) invariant.assert(ffi.v8_Isolate_GetData(isolate, slot) == data, @src());
    return data;
}

/// The wrapper slot of the node `this` wraps, or null (`nodeSlotOf`). `FunctionCallbackInfo::This` is an object
/// always: V8 converts an API function's receiver before it calls (v8_wrapper.cpp
/// v8_FunctionCallbackInfo_LeanNodeReceiver says where).
pub inline fn receiverNodeSlot(isolate: *Isolate, info: *const FunctionCallbackInfo) ?*anyopaque {
    const slot = nodeSlotOf(isolate, frameOf(info)[receiver_index]);
    if (comptime compared) {
        var out: ffi.LeanReceiver = undefined;
        invariant.assert(FunctionCallbackInfo.v8_FunctionCallbackInfo_LeanNodeReceiver(info, 0, &out) == slot, @src());
    }
    return slot;
}

/// Argument `index` when it is a Smi (`Internals::SmiValue`); null for anything else - a missing argument, any other
/// number, a value with a conversion to run - which the caller reads as before.
pub inline fn smiArgument(info: *const FunctionCallbackInfo, comptime index: c_int) ?i32 {
    if (argumentCount(info) <= index) return null;
    const value = frameOf(info)[first_argument_index + index];
    if (comptime compared) invariant.assert(ffi.v8_FunctionCallbackInfo_DebugArgument(info, index) == value, @src());
    if (value & ((1 << smi_shift) - 1) != 0) return null;
    const integer = @as(i32, @bitCast(@as(u32, @truncate(value)))) >> smi_shift;
    if (comptime compared) {
        var answer: i32 = undefined;
        invariant.assert(ffi.v8_FunctionCallbackInfo_DebugArgumentInt32(info, index, &answer) and answer == integer, @src());
    }
    return integer;
}

/// Argument `index` when it is a heap object: its tagged address, compared by a caller and never kept past a collection
/// (string_caches.zig). Null for a Smi and for a missing argument.
pub inline fn heapObjectArgument(info: *const FunctionCallbackInfo, index: c_int) ?Tagged {
    if (index < 0 or argumentCount(info) <= index) return null;
    const value = frameOf(info)[first_argument_index + @as(usize, @intCast(index))];
    if (comptime compared) invariant.assert(ffi.v8_FunctionCallbackInfo_DebugArgument(info, index) == value, @src());
    return if (isHeapObject(value)) value else null;
}

/// What an argument of type `Node?` is, as far as this file can tell.
pub const NodeArgument = union(enum) {
    /// null or undefined (WebIDL 3.2.19, a nullable type's conversion).
    none,
    /// A node's own wrapper: the node's wrapper slot.
    slot: *anyopaque,
    /// Anything else, a missing argument too: the generic conversion's to answer.
    other,
};

/// Argument `index`, for a parameter of type `Node?`.
pub inline fn nodeArgument(isolate: *Isolate, info: *const FunctionCallbackInfo, comptime index: c_int) NodeArgument {
    if (argumentCount(info) <= index) return .other;
    const value = frameOf(info)[first_argument_index + index];
    if (comptime compared) invariant.assert(ffi.v8_FunctionCallbackInfo_DebugArgument(info, index) == value, @src());
    if (value == root(isolate, "null") or value == root(isolate, "undefined")) return .none;
    if (!isHeapObject(value)) return .other;
    const slot = nodeSlotOf(isolate, value) orelse return .other;
    return .{ .slot = slot };
}

/// The wrapper slot of the node whose own API wrapper the heap object `object` is; null for any other object - an
/// ordinary one, a legacy platform object's proxy, an isolated world's wrapper, a wrapper whose node was torn down.
///
/// Two header functions:
/// - `v8::Object::IsApiWrapper`, for the object types a template's instance has (`Internals::CanHaveInternalField` names
///   them): `[kFirstJSApiObjectType, kLastJSApiObjectType]`, and `kJSSpecialApiObjectType` for a template with an
///   interceptor - a document, a form, a frame. The rest of IsApiWrapper's answer, a global object, is no node's wrapper.
///   The type comes first because `Object::Unwrap` is for API objects only: an ordinary object of a page's keeps its own
///   first property where an API object keeps its CppHeap pointer, and a number there is a handle of the page's choosing.
/// - `v8::Object::Unwrap<NodeAnchor>` under the node anchors' tag (`ReadCppHeapPointerField`, v8-sandbox.h): the
///   object's handle, the isolate's CppHeap pointer table, the entry, the entry's tag tested against the wanted range,
///   and the pointer only when it is in range. Through a volatile word, as there ("Avoid DCE of the entry logic").
inline fn nodeSlotOf(isolate: *Isolate, object: Tagged) ?*anyopaque {
    const first_type = constant("first_js_api_object_type");
    const object_type = instanceType(object);
    if (object_type -% @as(u16, first_type) > constant("last_js_api_object_type") - first_type and
        object_type != constant("js_special_api_object_type")) return null;

    const handle = field(u32, object, constant("object_cpp_heap_pointer_offset") - heap_object_tag).*;
    const index: usize = handle >> constant("cpp_heap_pointer_index_shift");
    const table = field([*]const usize, @intFromPtr(isolate), constant("isolate_cpp_heap_pointer_table_offset")).*;
    const entry = @atomicLoad(usize, &table[index], .monotonic);
    // The tag is shifted left by one; the low bit is the collector's mark. One tag wanted: first and last are it.
    const actual_tag: u32 = @as(u16, @truncate(entry));
    const first_tag: u32 = constant("node_anchor_tag") << constant("cpp_heap_pointer_tag_shift");
    const last_tag: u32 = first_tag + 1;
    var safe_entry: usize = undefined;
    const checked: *volatile usize = &safe_entry;
    checked.* = if (actual_tag >= first_tag and actual_tag <= last_tag) entry >> constant("cpp_heap_pointer_payload_shift") else 0;
    const anchor = checked.*;
    if (anchor == 0) return null;
    return field(?*anyopaque, anchor, constant("node_anchor_slot_offset")).*;
}

// ============================================================================
// The result: v8-function-callback.h, ReturnValue
// ============================================================================

/// `ReturnValue::SetInternal`, with no static roots: the call's return slot holds `value`.
inline fn setReturn(info: *const FunctionCallbackInfo, value: Tagged) void {
    frameOf(info)[return_value_index] = value;
    if (comptime compared) invariant.assert(ffi.v8_FunctionCallbackInfo_DebugReturnValue(info) == value, @src());
}

/// What `v8_FunctionCallbackInfo_DebugReturnIs` compares the return slot with.
pub const ReturnKind = enum(c_int) { undefined = 0, null = 1, true = 2, false = 3, integer = 4, empty_string = 5 };

inline fn compareReturn(info: *const FunctionCallbackInfo, kind: ReturnKind, integer: i64) void {
    if (comptime compared) invariant.assert(ffi.v8_FunctionCallbackInfo_DebugReturnIs(info, kind, integer), @src());
}

/// `ReturnValue::Set(bool)`: the true or false root.
pub inline fn returnBool(isolate: *Isolate, info: *const FunctionCallbackInfo, value: bool) void {
    setReturn(info, if (value) root(isolate, "true") else root(isolate, "false"));
    compareReturn(info, if (value) .true else .false, 0);
}

/// `ReturnValue::SetNull`.
pub inline fn returnNull(isolate: *Isolate, info: *const FunctionCallbackInfo) void {
    setReturn(info, root(isolate, "null"));
    compareReturn(info, .null, 0);
}

/// `ReturnValue::SetUndefined`.
pub inline fn returnUndefined(isolate: *Isolate, info: *const FunctionCallbackInfo) void {
    setReturn(info, root(isolate, "undefined"));
    compareReturn(info, .undefined, 0);
}

/// `ReturnValue::SetEmptyString`.
pub inline fn returnEmptyString(isolate: *Isolate, info: *const FunctionCallbackInfo) void {
    setReturn(info, root(isolate, "empty_string"));
    compareReturn(info, .empty_string, 0);
}

/// `ReturnValue::Set(const Global<S>&)` of the String `strings` keeps in `slot`, which it has (string_caches.zig
/// Results; v8_wrapper.cpp CraneResultStrings, an array of Global<String>, each one word: its handle's address).
pub inline fn returnKeptString(info: *const FunctionCallbackInfo, strings: *const ffi.ResultStrings, slot: usize) void {
    const globals: [*]const *const Tagged = @ptrCast(@alignCast(strings));
    setReturn(info, globals[slot].*);
}

/// `ReturnValue::Set` of an integer: a Smi where it fits (`Internals::IntegralToSmi`; every 8- and 16-bit value does,
/// with no test), else the C++ API's, which makes a heap number.
pub inline fn returnInteger(info: *const FunctionCallbackInfo, value: anytype) void {
    const T = @TypeOf(value);
    const wide: i64 = value;
    if (comptime std.math.maxInt(T) > std.math.maxInt(Smi) or std.math.minInt(T) < std.math.minInt(Smi)) {
        if (wide > std.math.maxInt(Smi) or wide < std.math.minInt(Smi)) {
            FunctionCallbackInfo.v8_FunctionCallbackInfo_SetReturnValueDouble(info, @floatFromInt(wide));
            return;
        }
    }
    setReturn(info, @as(usize, @bitCast(@as(isize, wide))) << smi_shift);
    compareReturn(info, .integer, wide);
}

/// `ReturnValue::Set(const Global<S>&)`: the object the Global `value` holds - what every `v8_*` function that answers
/// a `*Value` makes, and what a node's wrapper slot is read as (node_wrappers.wrapperOf). False, and nothing set, for
/// a pointer that is no handle's address - null, or an allocator's poison - and for an empty handle.
pub inline fn returnHandle(info: *const FunctionCallbackInfo, value: *const ffi.Value) bool {
    if (@intFromPtr(value) -% 0x1000 > 0x0000_FFFF_FFFF_FFFF - 0x1000 or @intFromPtr(value) & 7 != 0) return false;
    return returnNodeWrapper(info, value);
}

/// `ReturnValue::Set(BasicTracedReference)` of a node's wrapper slot (engine.NodeWrapperSlot: a TracedReference, whose
/// one word is the address of the V8 handle that holds the wrapper). False, and nothing set, for an empty slot: a node
/// with no wrapper yet, which the caller's conversion makes.
pub inline fn returnNodeWrapper(info: *const FunctionCallbackInfo, slot: *const anyopaque) bool {
    const location = @as(*const ?*const Tagged, @ptrCast(@alignCast(slot))).* orelse return false;
    setReturn(info, location.*);
    return true;
}
