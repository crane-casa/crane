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
const hot = invariant.hot;
const ffi = @import("ffi.zig");
const young_objects = @import("young_objects.zig");

const FunctionCallbackInfo = ffi.FunctionCallbackInfo;
const PropertyCallbackInfo = ffi.PropertyCallbackInfo;
const Isolate = ffi.Isolate;

/// A tagged value as V8's handles and frame slots hold it - `internal::Address`: a Smi, or a heap object's full
/// (uncompressed) address with its tag bit.
pub const Tagged = usize;

/// Compare every read with the C++ API's answer. Every build whose engine module is Debug.
pub const compared = builtin.mode == .debug;

/// The constant `name` of v8_layout.h.
fn constant(comptime name: []const u8) comptime_int {
    comptime {
        if (!@hasField(constants.Name, name)) @compileError("v8_layout.h has no constant " ++ name);
        return constants.list.values[@backingInt(@field(constants.Name, name))];
    }
}

/// What v8_layout.h lists, read once: its names as an enum's, where the compiler finds one without a walk. (The file was read from its beginning for
/// each of them: more than a second of the compiler's for each program, GitHub #2611.)
const constants = struct {
    const source = @embedFile("v8_layout.h");
    const Name = @Enum(u16, .exhaustive, &list.names, &std.simd.iota(u16, list.names.len));
    const list = read: {
        @setEvalBranchQuota(10_000);
        // A line of the list is the only one that begins with a C.
        var begins = places('\n') & (places('C') >> 1);
        const opening = places('(');
        const commas = places(',');
        var names: [@popCount(begins)][]const u8 = undefined;
        var values: [names.len]i128 = undefined;
        for (&names, &values) |*own, *value| {
            const name = next(opening, @ctz(begins)) + 1;
            const end = next(commas, name);
            own.* = source[name..end];
            value.* = std.fmt.parseInt(i128, source[end + 2 .. next(commas, end + 1)], 0) catch @compileError("v8_layout.h: " ++ own.* ++ "'s value is not an integer");
            begins &= begins - 1;
        }
        break :read .{ .names = names, .values = values };
    };

    const Places = @Int(.unsigned, source.len);

    /// Where `character` is in it, all at once: to go over its bytes one by one is most of what it costs to read it.
    fn places(comptime character: u8) Places {
        return @bitCast(@as(@Vector(source.len, u8), source.*) == @as(@Vector(source.len, u8), @splat(character)));
    }

    fn next(comptime of: Places, comptime from: usize) usize {
        return from + @ctz(of >> from);
    }
};

/// The range of a Smi: `PlatformSmiTagging::IsValidSmi`.
const Smi = @Int(.signed, constant("smi_value_bits"));

comptime {
    // A Smi's tag bits are zero, so a Smi is its value shifted and nothing else (`IntegralToSmi`).
    if (constant("smi_tag") != 0) @compileError("a Smi carries a tag: v8_layout.zig smiOf must add it");
    if (constant("tagged_field_size") != @sizeOf(u32)) @compileError("tagged fields are not compressed");
    if (constant("cpp_heap_pointer_handle_size") != @sizeOf(u32)) @compileError("a CppHeapPointerHandle is not 32 bits");
    if (constant("cage_base_alignment") != 1 << 32) @compileError("the cage base is not the upper half of an address");
}

/// A node's wrapper slot (engine.NodeWrapperSlot, a field of its NodeBase), as the anchor that holds its address types it.
/// One word: the address of the V8 handle that holds the wrapper, null when there is none.
pub const NodeSlot = extern struct { handle: ?*const Tagged };

/// What a node's wrapper points at, as v8_wrapper.cpp has it (NodeAnchor): on the agent's C++ heap, where nothing moves.
pub const NodeAnchor = extern struct {
    vtable: usize,
    /// The node's wrapper slot, or 0; of a spare anchor where V8's table of pointers has it, `entry_bit` in front.
    slot: usize,
    /// The wrapper's address while that is young: an odd number. Else how often the node is kept, or, of a spare one, the next.
    object: usize,

    pub const entry_bit: usize = constant("node_anchor_entry_bit");
    pub const entry_shift = 1;

    pub fn isYoung(self: *const NodeAnchor) callconv(hot) bool {
        return self.object & constant("heap_object_tag") != 0;
    }

    comptime {
        std.debug.assert(@offsetOf(NodeAnchor, "slot") == constant("node_anchor_slot_offset") and @offsetOf(NodeAnchor, "object") == constant("node_anchor_object_offset"));
    }
};

/// What an argument of type `Node?` is, as far as this file can tell.
pub const NodeArgument = union(enum) {
    /// null or undefined (WebIDL 3.2.19, a nullable type's conversion).
    none,
    /// A node's own wrapper: the node's wrapper slot.
    slot: *NodeSlot,
    /// Anything else, a missing argument too: the generic conversion's to answer.
    other,
};

/// What an argument is to a nullable or an optional parameter.
pub const Nullish = enum(c_int) { missing = 0, undefined = 1, null = 2, other = 3 };

/// What `v8_FunctionCallbackInfo_DebugReturnIs` compares the return slot with.
pub const ReturnKind = enum(c_int) { undefined = 0, null = 1, true = 2, false = 3, integer = 4, empty_string = 5 };

/// A layout with one constant a word out of place, for bind621_layout_test.zig: what these reads would give on a V8 that
/// moved it, had the static_assert not stopped the build. The comparison then says so in `noticed` instead of panicking.
pub const Moved = struct { constant: []const u8, noticed: *bool };

/// The V8 this build links, as `versionNumber` counts them.
pub const v8_version: u64 = constant("v8_version");

pub fn versionNumber(major: u64, minor: u64, build: u64, patch: u64) u64 {
    return major << 48 | minor << 32 | build << 16 | patch;
}

/// The isolate data slot of the innermost binding catch scope (catch_scope.zig).
pub const catch_scope_slot: u32 = constant("isolate_catch_scope_slot");
/// A v8::TryCatch's own bytes.
pub const TryCatchStorage = [@divExact(constant("try_catch_size"), @sizeOf(usize))]usize;
comptime {
    if (constant("try_catch_alignment") != @alignOf(TryCatchStorage)) @compileError("a TryCatch is not aligned as a word");
}

/// An iterator object's internal fields (iterator_objects.zig).
pub const iterator_target_field: u32 = constant("iterator_target_field");
pub const iterator_place_field: u32 = constant("iterator_place_field");

/// The fields of an observable array's handler (observable_array.zig): its list where it is an Array, its number, its Proxy, and the
/// values of a list that there is room for, `room` of them.
pub const observable_array_fields = struct {
    pub const list: u32 = constant("observable_array_list_field");
    pub const number: u32 = constant("observable_array_number_field");
    pub const proxy: u32 = constant("observable_array_proxy_field");
    pub const first_item: u32 = constant("observable_array_first_item_field");
    pub const room: u32 = constant("observable_array_room");
    pub const count: u32 = constant("observable_array_field_count");
};

/// How many pieces a text may be put together of, for `flatPieces`: `translate(${x}px, ${y}px)` has four or five.
pub const most_pieces = 8;

/// The reads; the adapter's are v8_layout.zig's, with nothing moved.
pub fn Reads(comptime moved: ?Moved) type {
    return struct {
        /// The constant `name`, where this layout has it.
        fn placed(comptime name: []const u8) comptime_int {
            comptime {
                const value = constant(name);
                const out_of_place = if (moved) |one| std.mem.eql(u8, one.constant, name) else false;
                if (!out_of_place) return value;
                // The parts of a pair as each other: past the second is another object.
                if (std.mem.eql(u8, name, "string_pair_first_offset")) return constant("string_pair_second_offset");
                if (std.mem.eql(u8, name, "string_pair_second_offset")) return constant("string_pair_first_offset");
                return value + (if (std.mem.endsWith(u8, name, "_index")) 1 else @sizeOf(Tagged));
            }
        }

        /// Each comparison's verdict: a difference is a panic.
        fn agree(same: bool, src: std.builtin.SourceLocation) callconv(hot) void {
            if (comptime moved) |one| {
                if (!same) one.noticed.* = true;
            } else invariant.assert(same, src);
        }

        const argc_index = placed("argc_index");
        const isolate_index = placed("isolate_index");
        const return_value_index = placed("return_value_index");
        const context_index = placed("context_index");
        const receiver_index = placed("receiver_index");
        const first_argument_index = placed("first_argument_index");

        const smi_shift = placed("smi_shift");
        const heap_object_tag = placed("heap_object_tag");

        // ============================================================================
        // Words
        // ============================================================================

        /// `info`'s frame: FunctionCallbackInfo's `values_`, the V8 stack frame it is a view of. Slots, not values: a collection
        /// rewrites them, so each use reads its slot again.
        fn frameOf(info: *const FunctionCallbackInfo) callconv(hot) [*]align(1) Tagged {
            return @ptrCast(@constCast(info));
        }

        /// The `T` that V8 - or v8_wrapper.cpp - keeps `offset` bytes after `address`.
        ///
        /// V8's headers add these addresses up and read them, and ask nothing of them first. A plain Zig pointer is asked twice
        /// at every step of a ReleaseSafe build - that it is not null, that it is aligned - which was 28 of the 79 instructions
        /// of `node.nodeType`'s callback, so the read is typed as what it is: of an address that is another program's word.
        /// Nothing decides less for it: what may be read is the tag's and the type's to say, a zero address faults at the read,
        /// and a build with Debug modules asks both questions. A pointer read as one - `load(*Isolate, ...)` - is typed, and
        /// used like any other.
        fn load(comptime T: type, address: usize, offset: usize) callconv(hot) T {
            const word = address +% offset;
            if (comptime compared and moved == null) invariant.assert(word != 0 and word % @alignOf(T) == 0, @src());
            return @as(*allowzero align(1) const T, @ptrFromInt(word)).*;
        }

        /// `Internals::HasHeapObjectTag`: the value is a heap object's address, not a Smi.
        fn isHeapObject(value: Tagged) callconv(hot) bool {
            return value & placed("heap_object_tag_mask") == heap_object_tag;
        }

        /// `Internals::ReadTaggedPointerField`: the object a compressed field names, in the cage the object itself is in
        /// (`GetPtrComprCageBaseFromOnHeapAddress`: the upper half of its address).
        fn taggedField(object: Tagged, offset: usize) callconv(hot) Tagged {
            const compressed = load(u32, object, offset -% heap_object_tag);
            return (object & ~@as(usize, placed("cage_base_alignment") - 1)) +% compressed;
        }

        /// `Internals::GetInstanceType`: what kind of object the heap object `object` is, from its map.
        fn instanceType(object: Tagged) callconv(hot) u16 {
            const map = taggedField(object, placed("object_map_offset"));
            return load(u16, map, placed("map_instance_type_offset") - heap_object_tag);
        }

        /// `Internals::GetRoot`: undefined, null, true and false, from the isolate's roots.
        fn root(isolate: *Isolate, comptime name: []const u8) callconv(hot) Tagged {
            return load(Tagged, @intFromPtr(isolate), placed("isolate_roots_offset") + placed(name ++ "_root_index") * @sizeOf(Tagged));
        }

        // ============================================================================
        // The call: v8-function-callback.h
        // ============================================================================

        /// `FunctionCallbackInfo::GetIsolate`.
        pub fn isolateOf(info: *const FunctionCallbackInfo) callconv(hot) *Isolate {
            const isolate = load(*Isolate, @intFromPtr(info), isolate_index * @sizeOf(Tagged));
            if (comptime compared) agree(FunctionCallbackInfo.v8_FunctionCallbackInfo_GetIsolate(info) == isolate, @src());
            return isolate;
        }

        /// `FunctionCallbackInfo::Length`: how many arguments the call passed.
        pub fn argumentCount(info: *const FunctionCallbackInfo) callconv(hot) c_int {
            const count: c_int = @truncate(@as(isize, @bitCast(frameOf(info)[argc_index])));
            if (comptime compared) agree(FunctionCallbackInfo.v8_FunctionCallbackInfo_Length(info) == count, @src());
            return count;
        }

        /// Whether the call runs in the realm whose context the Global `context` holds: `isolate->GetCurrentContext() ==
        /// context`. V8 keeps its context register in the call's frame (`kContextIndex`; builtins, Generate_CallApiCallbackImpl).
        /// For a function its builtins call that is the realm's own context, and one comparison says yes. For a call the
        /// optimizing compiler makes in place it is the CALLING function's (js-call-reducer.cc, ReduceCallApiFunction), which
        /// is one of its own when the function has captured locals: V8 says then.
        pub inline fn runsInContext(info: *const FunctionCallbackInfo, context: *const ffi.Context) bool {
            const location = load(usize, @intFromPtr(context), 0);
            if (location != 0 and frameOf(info)[placed("context_index")] == load(Tagged, location, 0)) {
                if (comptime compared) agree(ffi.v8_FunctionCallbackInfo_RunsInContext(info, context), @src());
                return true;
            }
            return ffi.v8_FunctionCallbackInfo_RunsInContext(info, context);
        }

        /// `Isolate::GetData` (v8-isolate.h; `Internals::GetEmbedderData`): the embedder data in `slot`.
        pub fn isolateData(isolate: *Isolate, comptime slot: u32) callconv(hot) ?*anyopaque {
            comptime std.debug.assert(slot < placed("isolate_embedder_data_slots"));
            const data = load(?*anyopaque, @intFromPtr(isolate), placed("isolate_embedder_data_offset") + slot * @sizeOf(usize));
            if (comptime compared) agree(ffi.v8_Isolate_GetData(isolate, slot) == data, @src());
            return data;
        }

        /// `Isolate::SetData` (`Internals::SetEmbedderData`).
        pub inline fn setIsolateData(isolate: *Isolate, comptime slot: u32, data: ?*anyopaque) void {
            comptime std.debug.assert(slot < placed("isolate_embedder_data_slots"));
            const word = @intFromPtr(isolate) +% placed("isolate_embedder_data_offset") + slot * @sizeOf(usize);
            @as(*allowzero align(1) ?*anyopaque, @ptrFromInt(word)).* = data;
            if (comptime compared) agree(ffi.v8_Isolate_GetData(isolate, slot) == data, @src());
        }

        /// `this`, by its compressed address: compared by a caller and never kept past a collection
        /// (context_manager.currentGlobal).
        pub inline fn receiverAddress(info: *const FunctionCallbackInfo) u32 {
            const receiver = frameOf(info)[receiver_index];
            if (comptime compared) agree(ffi.v8_FunctionCallbackInfo_DebugReceiver(info) == receiver, @src());
            return @truncate(receiver);
        }

        /// Argument `index`, which the call passed, by its compressed address (as `receiverAddress`); a Smi's own word, which is no
        /// heap object's, for one.
        pub inline fn argumentAddress(info: *const FunctionCallbackInfo, comptime index: c_int) u32 {
            if (comptime compared) agree(argumentAt(info, index) != null, @src());
            return @truncate(frameOf(info)[first_argument_index + index]);
        }

        /// The context V8 had in its context register as it made the frame, by its compressed address (as `receiverAddress`):
        /// the realm's own context for a function V8's builtins call; for one the optimizing compiler calls in place, the
        /// calling function's - a closure's, when it has one (js-call-reducer.cc ReduceCallApiFunction leaves the call its
        /// context input; builtins-x64.cc Generate_CallApiCallbackImpl pushes the register) - which is in the same realm, as
        /// it makes no such call across realms. So two calls with one context are in one realm, and one realm's calls may
        /// have many.
        pub inline fn contextAddress(info: *const FunctionCallbackInfo) u32 {
            const context = frameOf(info)[context_index];
            if (comptime compared) agree(isHeapObject(context) and ffi.v8_FunctionCallbackInfo_DebugIsInContext(info, context), @src());
            return @truncate(context);
        }

        /// The object V8 made for a construct call - `FunctionCallbackInfo::IsConstructCall`, `This` - or null for any other
        /// call: a tagged address, valid until the next thing that can collect.
        pub inline fn constructed(info: *const FunctionCallbackInfo) ?Tagged {
            const construct = frameOf(info)[placed("frame_type_index")] == placed("construct_frame_type") << smi_shift;
            if (comptime compared) agree(info.isConstructCall() == construct, @src());
            return if (construct) frameOf(info)[receiver_index] else null;
        }

        /// `FunctionCallbackInfo::This`, an object always (`receiverNodeSlot`): a tagged address, valid until the next thing that can
        /// collect.
        pub inline fn receiverObject(info: *const FunctionCallbackInfo) Tagged {
            return frameOf(info)[receiver_index];
        }

        /// Whether NewTarget of the construct call `info` (`constructed`) is the object that `handle` holds: `FunctionCallbackInfo::
        /// NewTarget`, which is in the slot before the first of the frame's others. False for an empty handle.
        pub inline fn newTargetIs(info: *const FunctionCallbackInfo, handle: *const anyopaque) bool {
            const location = load(usize, @intFromPtr(handle), 0);
            const target = load(Tagged, @intFromPtr(info), @bitCast(@as(isize, placed("new_target_index") * @sizeOf(Tagged))));
            const same = location != 0 and target == load(Tagged, location, 0);
            if (comptime compared) agree(ffi.v8_FunctionCallbackInfo_DebugNewTargetIs(info, handle) == same, @src());
            return same;
        }

        /// NewTarget of the construct call `info` as a handle, with none made: the frame's slot of it, as `argumentHandle`'s of an
        /// argument. `word` is the caller's and is the handle: BORROWED, for as long as both `word` and the call are there.
        pub inline fn newTargetHandle(info: *const FunctionCallbackInfo, word: *usize) *ffi.Value {
            word.* = @intFromPtr(info) +% @as(usize, @bitCast(@as(isize, placed("new_target_index") * @sizeOf(Tagged))));
            const handle: *ffi.Value = @ptrCast(word);
            if (comptime compared) agree(ffi.v8_FunctionCallbackInfo_DebugNewTargetIs(info, handle), @src());
            return handle;
        }

        /// The map of the heap object `object`, compressed (`Internals::kHeapObjectMapOffset`): the same number for two objects
        /// whose map is one, until a full collection moves it.
        pub fn mapOf(object: Tagged) callconv(hot) u32 {
            return load(u32, object, @as(usize, placed("object_map_offset")) -% heap_object_tag);
        }

        /// Whether the object a handle holds has the map of the heap object `object`: one constructor made both, of one realm,
        /// and nothing was done to either. False for an empty handle.
        pub inline fn sameMap(handle: *const anyopaque, object: Tagged) bool {
            const location = load(usize, @intFromPtr(handle), 0);
            if (location == 0) return false;
            return mapOf(load(Tagged, location, 0)) == mapOf(object);
        }

        /// The wrapper slot of the node `this` wraps, or null (`nodeSlotOf`). `FunctionCallbackInfo::This` is an object
        /// always: V8 converts an API function's receiver before it calls (v8_wrapper.cpp
        /// v8_FunctionCallbackInfo_LeanNodeReceiver says where).
        pub fn receiverNodeSlot(isolate: *Isolate, info: *const FunctionCallbackInfo) callconv(hot) ?*NodeSlot {
            const slot = nodeSlotOf(isolate, frameOf(info)[receiver_index]);
            if (comptime compared) {
                var out: ffi.LeanReceiver = undefined;
                agree(FunctionCallbackInfo.v8_FunctionCallbackInfo_LeanNodeReceiver(info, 0, &out) == @as(?*anyopaque, slot), @src());
            }
            return slot;
        }

        /// `receiverNodeSlot` of a call whose receiver V8 checked: the function's template has a v8::Signature, a node
        /// interface's template (interface.zig `signs_receivers`), so `this` was made from that template or an heir's. That is
        /// what `wrapperEntry`'s look at the object's map would say, and Blink's callbacks ask no more: their members have the
        /// same signature, and `ToWrappableUnsafe(info.This())` tests the pointer's tag alone.
        pub fn signedReceiverNodeSlot(isolate: *Isolate, info: *const FunctionCallbackInfo) callconv(hot) ?*NodeSlot {
            return signedNodeSlot(isolate, frameOf(info)[receiver_index]);
        }

        /// `signedReceiverNodeSlot` of the object itself.
        pub fn signedNodeSlot(isolate: *Isolate, object: Tagged) callconv(hot) ?*NodeSlot {
            const slot = nodeSlotOfEntry(ownEntry(isolate, object));
            if (comptime compared) agree(ffi.v8_Debug_NodeSlot(isolate, object) == @as(?*anyopaque, slot), @src());
            return slot;
        }

        // ============================================================================
        // A fast call: v8-fast-api-calls.h
        // ============================================================================

        /// The isolate a fast call is in: `FastApiCallbackOptions::isolate`, of the options at `options`.
        pub fn isolateOfFast(options: usize) callconv(hot) *Isolate {
            const isolate = load(*Isolate, options, placed("fast_options_isolate_offset"));
            if (comptime compared) agree(ffi.v8_Isolate_GetCurrent() == isolate, @src());
            return isolate;
        }

        /// The object the Local `local` is: its one word is the address of the slot the object is in, which V8's optimized code
        /// made on its stack for the call (turboshaft/assembler.h AdaptLocalArgument).
        pub fn objectOfLocal(local: usize) callconv(hot) Tagged {
            return load(Tagged, local, 0);
        }

        /// `FunctionCallbackInfo::operator[]`: argument `index`, or null when the call passed fewer.
        fn argumentAt(info: *const FunctionCallbackInfo, index: c_int) callconv(hot) ?Tagged {
            if (index < 0 or argumentCount(info) <= index) return null;
            const value = frameOf(info)[first_argument_index + @as(usize, @intCast(index))];
            if (comptime compared) agree(ffi.v8_FunctionCallbackInfo_DebugArgument(info, index) == value, @src());
            return value;
        }

        /// Argument `index` when it is a Smi (`Internals::SmiValue`); null for anything else - a missing argument, any other
        /// number, a value with a conversion to run - which the caller reads as before.
        pub fn smiArgument(info: *const FunctionCallbackInfo, index: c_int) callconv(hot) ?i32 {
            const integer = smiOf(argumentAt(info, index) orelse return null) orelse return null;
            if (comptime compared) {
                var answer: i32 = undefined;
                agree(ffi.v8_FunctionCallbackInfo_DebugArgumentInt32(info, index, &answer) and answer == integer, @src());
            }
            return integer;
        }

        /// The integer `value` is when it is a Smi (`Internals::HasHeapObjectTag`, `SmiValue`); null for a heap object's address.
        pub fn smiOf(value: Tagged) callconv(hot) ?i32 {
            if (value & ((1 << smi_shift) - 1) != 0) return null;
            return @as(i32, @bitCast(@as(u32, @truncate(value)))) >> smi_shift;
        }

        /// `Object::GetInternalField` of `this`: field `index`, the tagged half of its slot. For a call whose receiver V8 checked and
        /// whose objects' template has the field - an iterator's `next` - so that its type and its count are known.
        pub fn receiverField(info: *const FunctionCallbackInfo, comptime index: u32) callconv(hot) Tagged {
            const value = taggedField(frameOf(info)[receiver_index], placed("internal_fields_offset") + index * placed("internal_field_size"));
            if (comptime compared) agree(ffi.v8_FunctionCallbackInfo_DebugReceiverField(info, index) == value, @src());
            return value;
        }

        /// `receiverField` when that is a small integer and `this` an API object with `fields` internal fields, for a call that V8 asks no
        /// question of; null for any other `this`. An object of another template may have as many fields, with a number in that one: the
        /// caller finds out by what the number names.
        pub inline fn receiverNumber(info: *const FunctionCallbackInfo, comptime index: u32, comptime fields: u32) ?i32 {
            comptime std.debug.assert(index < fields);
            const object = frameOf(info)[receiver_index];
            if (!isHeapObject(object) or !isApiObject(object) or wordsOf(object) != comptime wordsWithFields(fields)) return null;
            return smiOf(receiverField(info, index));
        }

        /// `receiverField` of the object of a fast call (`objectOfLocal`), for whose map V8 compiled it.
        pub fn objectField(object: Tagged, comptime index: u32) callconv(hot) Tagged {
            return taggedField(object, placed("internal_fields_offset") + index * placed("internal_field_size"));
        }

        /// The object a handle holds, one that is not empty: its tagged address, valid until the next thing that can collect.
        pub inline fn objectOfHandle(handle: *const anyopaque) Tagged {
            return load(Tagged, load(usize, @intFromPtr(handle), 0), 0);
        }

        /// The items of the value `array`, compressed, when it is an Array of the map `map`, which is that of one that `v8::Array::New`
        /// makes of the items it is given (v8_Isolate_PlainArrayMap; 0 for none): so of one realm, with that realm's Array.prototype as
        /// its prototype, no property of its own but its items, and each of them there (V8's PACKED_ELEMENTS). Then `Array::Get` reads each
        /// from the one block they are in, and asks nobody. Null for any other value. In V8's heap: valid until the next
        /// thing that can collect.
        pub inline fn packedItems(isolate: *Isolate, array: Tagged, map: u32) ?[]align(1) const u32 {
            if (!isHeapObject(array) or map == 0 or mapOf(array) != map) return null;
            const items = itemsOf(array);
            if (comptime compared) for (0..@max(items.len, 1)) |i| {
                var length: u32 = 0;
                const item = ffi.v8_Debug_ArrayItem(isolate, array, @intCast(i), &length);
                agree(length == items.len and (i >= items.len or item == expand(array, items[i])), @src());
            };
            return items;
        }

        inline fn itemsOf(array: Tagged) []align(1) const u32 {
            const length = load(u32, array, placed("array_length_offset") -% heap_object_tag) >> smi_shift;
            const block = taggedField(array, placed("object_elements_offset"));
            return @as([*]align(1) const u32, @ptrFromInt(block +% (placed("elements_header_size") -% heap_object_tag)))[0..length];
        }

        /// What the word `compressed` of an object in `object`'s cage names (`taggedField`).
        pub inline fn expand(object: Tagged, compressed: u32) Tagged {
            return (object & ~@as(usize, placed("cage_base_alignment") - 1)) +% compressed;
        }

        /// `ReturnValue::Set` of what field `first + index` of `this` has (`returnReceiverField`), one of `room` that begin with `first`.
        pub inline fn returnReceiverItem(info: *const FunctionCallbackInfo, comptime first: u32, comptime room: u32, index: u32) void {
            invariant.assert(index < room, @src());
            const value = taggedField(frameOf(info)[receiver_index], placed("internal_fields_offset") + (first + index) * placed("internal_field_size"));
            if (comptime compared) agree(ffi.v8_FunctionCallbackInfo_DebugReceiverField(info, first + index) == value, @src());
            setReturn(info, value);
        }

        /// `ReturnValue::Set` of the item at `index` of the Array in field `field` of `this`, one of `packedItems`' kind whose items are
        /// all objects. False, and nothing set, past its end.
        pub inline fn returnPackedItem(isolate: *Isolate, info: *const FunctionCallbackInfo, comptime field: u32, index: u32) bool {
            const array = receiverField(info, field);
            const items = itemsOf(array);
            if (index >= items.len) return false;
            const item = expand(array, items[index]);
            if (comptime compared) {
                var length: u32 = 0;
                agree(ffi.v8_Debug_ArrayItem(isolate, array, index, &length) == item and length == items.len and isHeapObject(item), @src());
            }
            setReturn(info, item);
            return true;
        }

        /// `Object::SetInternalField` of `this` with the small integer `value`: the tagged half of field `index`'s slot, which the object's
        /// template has (`receiverField`). V8's collector has nothing to be told of a small integer.
        pub inline fn setReceiverField(info: *const FunctionCallbackInfo, comptime index: u32, value: Smi) void {
            setField(frameOf(info)[receiver_index], index, value);
            if (comptime compared) agree(smiOf(receiverField(info, index)) == value, @src());
        }

        /// `setReceiverField` of the object that is the call's result, whose template has the field.
        pub inline fn setReturnedField(info: *const FunctionCallbackInfo, comptime index: u32, value: Smi) void {
            const object = frameOf(info)[return_value_index];
            setField(object, index, value);
            if (comptime compared) agree(smiOf(objectField(object, index)) == value, @src());
        }

        fn setField(object: Tagged, comptime index: u32, value: Smi) callconv(hot) void {
            const word: *align(1) u32 = @ptrFromInt(object +% (placed("internal_fields_offset") + index * placed("internal_field_size") -% heap_object_tag));
            word.* = @bitCast(@as(i32, value) << smi_shift);
        }

        // ============================================================================
        // An object no collection has seen (young_objects.zig)
        // ============================================================================

        /// A name is a small integer below zero, which nothing else of the adapter's is that a last field has: a number object's last
        /// field has the page's number (number_objects.zig), and whoever follows one that looks like a name finds out.
        const name_mask: u32 = 0x8000_0001;
        const name_bits: u32 = 0x8000_0000;

        /// How many words `object`, an API object, has: its map says it, as of a held object (`heldOf`).
        inline fn wordsOf(object: Tagged) usize {
            return load(u8, taggedField(object, placed("object_map_offset")), placed("map_object_words_offset") - heap_object_tag);
        }

        /// How far from an API object's address its last field is, when it has `words` words and no property inside.
        inline fn lastField(words: usize) usize {
            return words * placed("tagged_field_size") -% (placed("internal_field_size") + heap_object_tag);
        }

        /// `Object::SetInternalField` of the last field that its template gives `object`, which has at least one, with the name `name`. V8's
        /// collector has nothing to be told of a small integer.
        pub inline fn setName(object: Tagged, name: u32) void {
            @as(*allowzero align(1) u32, @ptrFromInt(object +% lastField(wordsOf(object)))).* = ~(name << smi_shift | 1);
            if (comptime compared) agree(nameOf(object) == name, @src());
        }

        /// The name in the last field of `object`, an API object, or null: it has no field, or something else is there.
        pub inline fn nameOf(object: Tagged) ?u32 {
            const words = wordsOf(object);
            if (words < comptime wordsWithFields(1)) return null;
            const last = load(u32, object, lastField(words));
            return if (last & name_mask == name_bits) ~last >> smi_shift else null;
        }

        /// What a young collection knows of an object's page and of the object, which no public header says: read from 16.0.141.32
        /// (young_objects.zig `read_from`).
        /// - A page of the heap is 256 KB, and starts with the word of its flags; bit 3 says that a young collection is copying from it,
        ///   bit 4 that it copies there (src/heap/memory-chunk.h MemoryChunk::FROM_PAGE, TO_PAGE).
        /// - The map word of an object that was copied is a small integer: how far away the copy is, in steps of an object's alignment
        ///   (src/objects/map-word-inl.h MapWord::ToForwardingAddress). One that still has its map there is dead once the copying is
        ///   over (src/heap/scavenger.cc IsUnscavengedHeapObject).
        const page_bytes = 1 << 18;
        const from_page = 1 << 3;
        const to_page = 1 << 4;
        const object_alignment = 4;

        inline fn pageFlags(object: Tagged) usize {
            return load(usize, object & ~@as(usize, page_bytes - 1), 0);
        }

        /// Whether the heap object `object` is where a young collection copies from.
        pub inline fn isYoung(object: Tagged) bool {
            return pageFlags(object) & (from_page | to_page) != 0;
        }

        /// Where the heap object that was at `object` is now, or 0: it is dead. Inside a young collection that has copied all that lives
        /// and given back nothing.
        pub inline fn afterYoungCollection(object: Tagged) Tagged {
            if (pageFlags(object) & from_page == 0) return object;
            const map_word = load(u32, object, @as(usize, placed("object_map_offset")) -% heap_object_tag);
            if (map_word & heap_object_tag != 0) return 0;
            return object +% @as(usize, @bitCast(@as(isize, @as(i32, @bitCast(map_word)) >> smi_shift) * object_alignment));
        }

        // ============================================================================
        // An API object with no field, whole (young_nodes.zig)
        // ============================================================================

        /// What such an object is: its map, its properties, its elements, and where V8's table of pointers has its anchor.
        const Plain = @Vector(4, u32);
        const plain_words = @sizeOf(Plain) / @sizeOf(u32);
        comptime {
            std.debug.assert(constant("object_map_offset") == 0 and constant("object_cpp_heap_pointer_offset") == 3 * @sizeOf(u32) and wordsWithFields(0) == plain_words);
        }

        /// (An object's address is a multiple of four, and no more.)
        fn plainAt(address: usize) callconv(hot) *align(@sizeOf(u32)) Plain {
            return @ptrFromInt(address);
        }

        /// The block that V8 makes its young objects in: V8's LinearAllocationArea.
        const YoungArea = extern struct { start: usize, next: usize, end: usize };

        /// `Object::Clone` of the object that `prepared` holds, one that nothing wraps, and `Object::Wrap` of the copy with the anchor that
        /// V8's table has at `entry`: as V8's own compiled code makes an object, by moving the end of what it has made (its
        /// MainAllocator::AllocateFastUnaligned is the same). 0, with nothing done, for an object with a field, and when the block has no
        /// room for one more, which is also what V8 says when somebody counts or watches what is made (Heap::DisableInlineAllocation,
        /// AllocationObserver): it makes that one itself. Nothing collects.
        pub fn copyPlain(isolate: *Isolate, prepared: *const anyopaque, entry: u32) callconv(hot) Tagged {
            const area: *YoungArea = @ptrFromInt(@intFromPtr(isolate) + placed("isolate_young_area_offset"));
            const at = area.next;
            const object = objectOfHandle(prepared);
            if (area.end -% at < @sizeOf(Plain) or wordsOf(object) != plain_words) {
                @branchHint(.unlikely);
                return 0;
            }
            area.next = at + @sizeOf(Plain);
            var words = plainAt(object -% heap_object_tag).*;
            words[plain_words - 1] = entry;
            plainAt(at).* = words;
            return at + heap_object_tag;
        }

        /// `Object::Clone` alone, and of an object with fields as well, as `copyPlain` makes one. 0 also for an object that has properties or
        /// elements of its own: V8 copies those too.
        pub fn copyPrepared(isolate: *Isolate, prepared: *const anyopaque) callconv(hot) Tagged {
            const area: *YoungArea = @ptrFromInt(@intFromPtr(isolate) + placed("isolate_young_area_offset"));
            const at = area.next;
            const object = objectOfHandle(prepared);
            const from = object -% heap_object_tag;
            const words = plainAt(from).*;
            // (What stands for no properties and what stands for no elements are one object of V8's.)
            const bytes = wordsOf(object) * @sizeOf(u32);
            if (area.end -% at < bytes or words[1] != words[2]) {
                @branchHint(.unlikely);
                return 0;
            }
            area.next = at + bytes;
            plainAt(at).* = words;
            var done: usize = @sizeOf(Plain);
            while (done < bytes) : (done += placed("internal_field_size")) {
                @as(*align(@sizeOf(u32)) u64, @ptrFromInt(at + done)).* = @as(*align(@sizeOf(u32)) const u64, @ptrFromInt(from + done)).*;
            }
            return at + heap_object_tag;
        }

        /// `Object::Wrap` of `object`, an API object that nothing wraps, made a moment ago, with the anchor that V8's table has at `entry`.
        pub fn setTableEntry(object: Tagged, entry: u32) callconv(hot) void {
            @as(*align(@sizeOf(u32)) u32, @ptrFromInt(object +% (placed("object_cpp_heap_pointer_offset") - heap_object_tag))).* = entry;
        }

        /// Where V8's table of pointers has the anchor of `object`, an API object, living or dead: what `copyPlain` takes.
        pub fn tableEntryOf(object: Tagged) callconv(hot) u32 {
            return load(u32, object, placed("object_cpp_heap_pointer_offset") - heap_object_tag);
        }

        /// The first of `object`'s words, an API object's: its map, and what stands for its properties and its elements.
        pub const Shape = struct { map: u32, rest: u64 };
        pub fn shapeOf(object: Tagged) callconv(hot) Shape {
            const words: *align(@sizeOf(u32)) const extern struct { map: u32, rest: u64 align(@sizeOf(u32)) } = @ptrFromInt(object -% heap_object_tag);
            return .{ .map = words.map, .rest = words.rest };
        }

        /// The small integer that `value` is a Number of, or null: -0 is none, and NaN.
        pub inline fn smallInteger(value: f64) ?Smi {
            if (!(value >= std.math.minInt(Smi) and value <= std.math.maxInt(Smi))) return null;
            const whole: Smi = @intFromFloat(value);
            return if (@as(u64, @bitCast(@as(f64, @floatFromInt(whole)))) == @as(u64, @bitCast(value))) whole else null;
        }

        /// Argument `index` when it is a heap object: its tagged address, compared by a caller and never kept past a collection
        /// (string_caches.zig). Null for a Smi and for a missing argument.
        pub fn heapObjectArgument(info: *const FunctionCallbackInfo, index: c_int) callconv(hot) ?Tagged {
            const value = argumentAt(info, index) orelse return null;
            return if (isHeapObject(value)) value else null;
        }

        /// Argument `index` as a handle, with none made: a `Global<Value>` is one word, the address of the slot its object is in,
        /// and the call's frame is such a slot - V8 rewrites it at a collection as it rewrites a handle's. `word` is the
        /// caller's and is the handle: BORROWED, good for every `v8_*` function that reads a `*Value` and for as long as both
        /// `word` and the call are there. Never disposed, never moved from (v8_Global_TakeOver), never made weak: it owns nothing.
        /// The caller has checked that the call passed it.
        pub inline fn argumentHandle(info: *const FunctionCallbackInfo, index: c_int, word: *usize) *ffi.Value {
            if (comptime compared) agree(index >= 0 and index < argumentCount(info), @src());
            word.* = @intFromPtr(&frameOf(info)[first_argument_index + @as(usize, @intCast(index))]);
            const handle: *ffi.Value = @ptrCast(word);
            if (comptime compared) agree(ffi.v8_FunctionCallbackInfo_DebugArgumentIs(info, index, handle), @src());
            return handle;
        }

        /// Whether two handles hold the same object: `operator==(const Local<T>&, const Local<S>&)`, which compares what their
        /// slots hold (`HandleHelper::EqualHandles`). Each is a `Global<Value>`, a traced hold's cell or a frame's word: one
        /// word, its slot's address, and an object is in one place at a time, whichever slots name it. False when either is
        /// empty. For two objects: one number can be two values.
        pub inline fn sameObject(a: *const ffi.Value, b: *const ffi.Value) bool {
            const a_slot = load(usize, @intFromPtr(a), 0);
            const b_slot = load(usize, @intFromPtr(b), 0);
            return a_slot != 0 and b_slot != 0 and load(Tagged, a_slot, 0) == load(Tagged, b_slot, 0);
        }

        /// Whether the handle `value`, which is not empty, holds undefined (`Value::IsUndefined`), by its root.
        pub inline fn isUndefined(isolate: *Isolate, value: *const ffi.Value) bool {
            const answer = load(Tagged, load(usize, @intFromPtr(value), 0), 0) == root(isolate, "undefined");
            if (comptime compared) agree(ffi.v8_Value_IsUndefined(@constCast(value)) == answer, @src());
            return answer;
        }

        /// Whether the heap object `value` is a String (`Internals::GetInstanceType` below `kFirstNonstringType`).
        pub inline fn isString(value: Tagged) bool {
            return instanceType(value) < constant("first_nonstring_type");
        }

        /// The characters of argument `index` when it is a flat String of one-byte characters - Latin-1, in the String itself:
        /// what `String::ValueView` answers of one that is flat already. IN V8's HEAP, and the length whatever the object says:
        /// a caller checks it against its room and copies at once, before anything that can collect. Null for every other value,
        /// and for a String that is a pair of others, a piece of one, a link to one, external or two bytes a character.
        ///
        /// `Internals::IsExternalTwoByteString` and its siblings test the representation so: `GetInstanceType(obj) & mask == tag`,
        /// for a type below `kFirstNonstringType`.
        pub inline fn oneByteArgument(info: *const FunctionCallbackInfo, index: c_int) ?[]const u8 {
            const value = heapObjectArgument(info, index) orelse return null;
            if (!isFlatOneByte(value)) return null;
            const length = flatLength(value);
            const characters = flatCharacters(value);
            if (comptime compared) {
                const same = FunctionCallbackInfo.v8_FunctionCallbackInfo_ArgumentStringLength(info, index) == length and debugSameText(info, index, characters[0..length]);
                agree(same, @src());
                if (!same) return null;
            }
            return characters[0..length];
        }

        /// `oneByteArgument` of the value in the slot at `slot`: a place of the call's HandleScope that a read lent
        /// (ffi.MemberRead `.lent`).
        pub inline fn oneByteText(slot: usize) ?[]const u8 {
            const value = load(Tagged, slot, 0);
            if (!isHeapObject(value) or !isFlatOneByte(value)) return null;
            const characters = flatCharacters(value)[0..flatLength(value)];
            if (comptime compared) agree(debugIsText(slot, characters), @src());
            return characters;
        }

        /// `oneByteText` of what the handle `value` holds: a Global's word, or a frame's (`argumentHandle`), is its slot's
        /// address. Null for an empty handle too. The text is V8's, until anything that can collect.
        pub inline fn textOfHandle(value: *const ffi.Value) ?[]const u8 {
            const slot = load(usize, @intFromPtr(value), 0);
            return if (slot != 0) oneByteText(slot) else null;
        }

        /// The String in the slot at `slot` is `text`, one byte a character: past ASCII the API writes two, which nothing here compares.
        fn debugIsText(slot: usize, text: []const u8) bool {
            var word = slot;
            const string: *ffi.String = @ptrCast(&word);
            var buffer: [512]u8 = undefined;
            const length = ffi.v8_String_Utf8Length(string);
            if (length > buffer.len or length != text.len) return length >= text.len;
            return ffi.v8_String_WriteUtf8(string, &buffer, length) == length and std.mem.eql(u8, buffer[0..text.len], text);
        }

        /// `oneByteArgument`'s test of the heap object `value`, for a caller that has it (`heapObjectArgument`), and the two
        /// halves of its answer: of a String that passed, before anything that can collect.
        pub inline fn isFlatOneByte(value: Tagged) bool {
            // "Below kFirstNonstringType" and "of this representation" in one mask: the type is a power of two.
            comptime std.debug.assert(std.math.isPowerOfTwo(constant("first_nonstring_type")));
            const told_by: u16 = comptime ~@as(u16, constant("first_nonstring_type") - 1) | placed("string_representation_mask");
            return instanceType(value) & told_by == placed("string_sequential_one_byte");
        }

        /// The pieces of the heap object `value` when it is a String that is others, one behind the other (v8_layout.h,
        /// `string_pair_*`), as `a + b + c` leaves it: a pair whose second half is flat, and whose first half is flat or
        /// such a pair again. In order, at the end of `room`; each flat and one-byte by its own map, so that `flatLength` and
        /// `flatCharacters` read it, before anything that can collect. The second of two is empty in one that V8 has put
        /// together since. Null for any other value: one with more pieces than there is room for, or with a second half that
        /// is no flat text, is V8's to read.
        pub inline fn flatPieces(value: Tagged, room: *[most_pieces]Tagged) ?[]const Tagged {
            if (!isPair(value)) return null;
            var at = room.len;
            var before = value;
            while (true) {
                const behind = taggedField(before, placed("string_pair_second_offset"));
                if (at == 1 or !isFlatOneByte(behind)) return null;
                at -= 1;
                room[at] = behind;
                before = taggedField(before, placed("string_pair_first_offset"));
                if (isFlatOneByte(before)) break;
                if (!isPair(before)) return null;
            }
            room[at - 1] = before;
            const pieces = room[at - 1 ..];
            // The whole has its length too. (Its text is compared where it is read: string_caches.zig, compareArgument.)
            if (comptime compared) {
                var length: usize = 0;
                for (pieces) |piece| length += flatLength(piece);
                agree(length == flatLength(value), @src());
            }
            return pieces;
        }

        inline fn isPair(value: Tagged) bool {
            const told_by: u16 = comptime ~@as(u16, constant("first_nonstring_type") - 1) | placed("string_representation_mask");
            return instanceType(value) & told_by == placed("string_pair_one_byte");
        }

        pub inline fn flatLength(value: Tagged) u32 {
            return load(u32, value, placed("string_length_offset") - heap_object_tag);
        }

        pub inline fn flatCharacters(value: Tagged) [*]const u8 {
            return @ptrFromInt(value + (placed("string_characters_offset") - heap_object_tag));
        }

        /// The String argument `index` starts with `text`, as far as the comparison's buffer reaches; its length is known to be
        /// `text`'s. The API writes a String whole or not at all, and a character past ASCII as two bytes: neither is compared.
        fn debugSameText(info: *const FunctionCallbackInfo, index: c_int, text: []const u8) bool {
            var buffer: [512]u8 = undefined;
            var read: ffi.ArgumentRead = undefined;
            FunctionCallbackInfo.v8_FunctionCallbackInfo_ReadArgument(info, index, &read, &buffer, buffer.len);
            if (read.kind != .string) return false;
            return !read.fits or read.length != text.len or std.mem.eql(u8, buffer[0..text.len], text);
        }

        /// What argument `index` is to a nullable or an optional parameter: undefined and null by their roots
        /// (`Value::IsUndefined`, `IsNull`: QuickIsUndefined and QuickIsNull ask an oddball its kind; each kind has one root).
        pub fn nullishArgument(isolate: *Isolate, info: *const FunctionCallbackInfo, index: c_int) callconv(hot) Nullish {
            const value = argumentAt(info, index) orelse return .missing;
            const answer: Nullish = if (value == root(isolate, "undefined")) .undefined else if (value == root(isolate, "null")) .null else .other;
            if (comptime compared) agree(@min(ffi.v8_FunctionCallbackInfo_DebugArgumentKind(info, index), @backingInt(Nullish.other)) == @backingInt(answer), @src());
            return answer;
        }

        /// Argument `index` when it is a Boolean, by its root (`Value::IsTrue`, `IsFalse`).
        pub inline fn booleanArgument(isolate: *Isolate, info: *const FunctionCallbackInfo, index: c_int) ?bool {
            const value = argumentAt(info, index) orelse return null;
            const answer: ?bool = if (value == root(isolate, "true")) true else if (value == root(isolate, "false")) false else null;
            if (comptime compared) {
                const kind = ffi.v8_FunctionCallbackInfo_DebugArgumentKind(info, index);
                agree(kind == @as(c_int, if (answer) |boolean| boolean_kind + @as(c_int, @intFromBool(boolean)) else @backingInt(nullishArgument(isolate, info, index))), @src());
            }
            return answer;
        }
        /// `v8_FunctionCallbackInfo_DebugArgumentKind`'s false; true is one more, and `Nullish` has the values below it.
        const boolean_kind: c_int = @backingInt(Nullish.other) + 1;

        /// The platform object argument `index` is the own wrapper of (`wrappedOf`).
        pub inline fn wrappedArgument(isolate: *Isolate, info: *const FunctionCallbackInfo, index: c_int) Wrapped {
            return wrappedOf(isolate, heapObjectArgument(info, index) orelse return .none);
        }

        /// The platform object `value`, what `receiverField` read, is the own wrapper of.
        pub inline fn wrappedValue(isolate: *Isolate, value: Tagged) Wrapped {
            return if (isHeapObject(value)) wrappedOf(isolate, value) else .none;
        }

        /// The platform object the value in the slot at `slot` is the own wrapper of (`oneByteText` says which slot).
        pub inline fn lentWrapped(isolate: *Isolate, slot: usize) Wrapped {
            return wrappedValue(isolate, load(Tagged, slot, 0));
        }

        /// Argument `index`, for a parameter of type `Node?`.
        pub inline fn nodeArgument(isolate: *Isolate, info: *const FunctionCallbackInfo, comptime index: c_int) NodeArgument {
            if (argumentCount(info) <= index) return .other;
            const value = frameOf(info)[first_argument_index + index];
            if (comptime compared) agree(ffi.v8_FunctionCallbackInfo_DebugArgument(info, index) == value, @src());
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
        ///   and the pointer only when it is in range.
        fn nodeSlotOf(isolate: *Isolate, object: Tagged) callconv(hot) ?*NodeSlot {
            return nodeSlotOfEntry(wrapperEntry(isolate, object));
        }

        fn nodeSlotOfEntry(entry: usize) callconv(hot) ?*NodeSlot {
            const tag = placed("node_anchor_tag");
            const anchor = entryPointer(entry, tag, tag) orelse return null;
            return load(?*NodeSlot, anchor, placed("node_anchor_slot_offset"));
        }

        /// What a heap object is the own API wrapper of: a node, by its wrapper slot - null once its teardown severed it -
        /// another platform object, by what its wrapper names, or neither: an ordinary object, a function, a global, a proxy.
        pub const Wrapped = union(enum) { none, node: ?*NodeSlot, object: PlatformLink };

        /// Both kinds of anchor from one look at the pointer table: `instanceOfObject` in v8_wrapper.cpp, of an object that is
        /// no proxy, which unwraps under the one tag range and then the other. One that has no anchor yet has a name.
        inline fn wrappedOf(isolate: *Isolate, object: Tagged) Wrapped {
            const tag = placed("node_anchor_tag");
            const wrapped: Wrapped = wrapped: {
                if (!isApiObject(object)) break :wrapped .none;
                const index = anchorIndex(object);
                if (comptime young_objects.enabled) if (index == 0) {
                    const link = namedLink(isolate, object);
                    break :wrapped if (link.word != 0) .{ .object = link } else .none;
                };
                const entry = entryAt(isolate, index);
                if (entryPointer(entry, tag, tag)) |node| break :wrapped .{ .node = load(?*NodeSlot, node, placed("node_anchor_slot_offset")) };
                const anchor = entryPointer(entry, placed("platform_anchor_first_tag"), placed("platform_anchor_last_tag")) orelse break :wrapped .none;
                break :wrapped .{ .object = .{ .word = load(usize, anchor, placed("platform_anchor_link_offset")) } };
            };
            if (comptime compared) {
                agree(ffi.v8_Debug_NodeSlot(isolate, object) == @as(?*anyopaque, if (wrapped == .node) wrapped.node else null), @src());
                agree(ffi.v8_Debug_PlatformLink(isolate, object) == if (wrapped == .object) wrapped.object.word else 0, @src());
            }
            return wrapped;
        }

        /// What `this` is the own wrapper of.
        pub inline fn receiverWrapped(isolate: *Isolate, info: *const FunctionCallbackInfo) Wrapped {
            return wrappedOf(isolate, frameOf(info)[receiver_index]);
        }

        /// What a held object (held_objects.zig) is: the wrapper slot of the node it is of, and the number of its kind, 0 for one
        /// that the node does not keep.
        pub const Held = struct { slot: *NodeSlot, kind: u8 };

        /// What `this` is, when it is a held object; null for any other receiver.
        pub inline fn receiverHeld(isolate: *Isolate, info: *const FunctionCallbackInfo) ?Held {
            return heldOf(isolate, frameOf(info)[receiver_index]);
        }

        /// What the heap object `object` is, when it is a held object: an API object whose template has an interceptor and
        /// one internal field - or two, of a kept one - which no anchor wraps, and whose first field holds a node's own
        /// wrapper (`Object::GetInternalField`). Null for any other object. A kept one's second field is a Smi, whose low bits
        /// are the number of its kind (v8_wrapper.cpp setKeptField).
        ///
        /// Each test makes the next read lawful. The type: only an API object keeps a CppHeap pointer where one is read. No
        /// CppHeap pointer (Object::Wrap was never called): no other object of ours with an interceptor is without one but
        /// those a template made and nothing linked. The size: the field is there - an API object has nothing after its
        /// header but its fields, a template gives it no property of its own.
        pub inline fn heldOf(isolate: *Isolate, object: Tagged) ?Held {
            const held: ?Held = held: {
                if (instanceType(object) != placed("js_special_api_object_type")) break :held null;
                if (load(u32, object, placed("object_cpp_heap_pointer_offset") - heap_object_tag) != 0) break :held null;
                const words = load(u8, taggedField(object, placed("object_map_offset")), placed("map_object_words_offset") - heap_object_tag);
                const kept = words == comptime wordsWithFields(2);
                if (!kept and words != comptime wordsWithFields(1)) break :held null;
                const field = taggedField(object, placed("internal_fields_offset"));
                if (!isHeapObject(field)) break :held null;
                const slot = nodeSlotOf(isolate, field) orelse break :held null;
                if (!kept) break :held .{ .slot = slot, .kind = 0 };
                // (Of a list that is young, with an edge in its first field, the second has the name.)
                if (comptime young_objects.enabled) if (nameOf(object) != null) break :held null;
                break :held .{ .slot = slot, .kind = keptKind(object) };
            };
            if (comptime compared) {
                var kind: u32 = 0;
                agree(ffi.v8_Debug_HeldSlot(isolate, object, &kind) == @as(?*anyopaque, if (held) |is| is.slot else null), @src());
                agree(kind == if (held) |is| is.kind else 0, @src());
            }
            return held;
        }

        /// `receiverHeld` of a `this` that V8 checked for the v8::Signature of a member (`signedHeldOf`).
        pub inline fn signedReceiverHeld(isolate: *Isolate, info: *const FunctionCallbackInfo) ?Held {
            return signedHeldOf(isolate, frameOf(info)[receiver_index]);
        }

        /// `heldOf` of an object that V8 checked for the v8::Signature of a member of an interface that has held objects: it was made
        /// from the interface's template or from an heir's. Two questions are left: whether an anchor wraps it, and - an object
        /// that a constructor which throws was called for has neither - whether it has the fields. The first one has a
        /// platform object's own wrapper from before the object was handed out.
        pub inline fn signedHeldOf(isolate: *Isolate, object: Tagged) ?Held {
            const held: ?Held = held: {
                if (load(u32, object, placed("object_cpp_heap_pointer_offset") - heap_object_tag) != 0) break :held null;
                const words = load(u8, taggedField(object, placed("object_map_offset")), placed("map_object_words_offset") - heap_object_tag);
                const kept = words == comptime wordsWithFields(2);
                if (!kept and words != comptime wordsWithFields(1)) break :held null;
                const field = taggedField(object, placed("internal_fields_offset"));
                // The one field of an ordinary object of the interface's that is young has its name (held_objects.zig: such an interface
                // has no edges in fields).
                if (comptime young_objects.enabled) if (!kept and !isHeapObject(field)) break :held null;
                const slot = nodeSlotOfEntry(ownEntry(isolate, field)) orelse break :held null;
                if (!kept) break :held .{ .slot = slot, .kind = 0 };
                break :held .{ .slot = slot, .kind = keptKind(object) };
            };
            if (comptime compared) agree(std.meta.eql(held, heldOf(isolate, object)), @src());
            return held;
        }

        /// What an object that a node keeps for an isolated world is (held_objects.zig, "Isolated worlds"): that world's wrapper of
        /// the node, by its record, and the number of its kind.
        pub const HeldInWorld = struct { link: PlatformLink, kind: u8 };

        /// What `this` is, when it is such an object; null for any other receiver.
        pub fn receiverHeldInWorld(isolate: *Isolate, info: *const FunctionCallbackInfo) callconv(hot) ?HeldInWorld {
            return heldInWorldOf(isolate, frameOf(info)[receiver_index]);
        }

        /// What the heap object `object` is, when it is such an object: `heldOf`'s tests, of a kept one, and in the first field the
        /// wrapper that a record of a world's cache is of. So no object is what `heldOf` says and this: nothing that takes the
        /// page's kept objects takes a world's by mistake.
        pub fn heldInWorldOf(isolate: *Isolate, object: Tagged) callconv(hot) ?HeldInWorld {
            if (instanceType(object) != placed("js_special_api_object_type")) return null;
            if (load(u32, object, placed("object_cpp_heap_pointer_offset") - heap_object_tag) != 0) return null;
            const words = load(u8, taggedField(object, placed("object_map_offset")), placed("map_object_words_offset") - heap_object_tag);
            if (words != comptime wordsWithFields(2)) return null;
            const field = taggedField(object, placed("internal_fields_offset"));
            if (!isHeapObject(field) or !isApiObject(field)) return null;
            if (comptime young_objects.enabled) if (nameOf(object) != null) return null;
            const link = signedPlatformLink(isolate, field);
            return if (link.worldRecord() != null) .{ .link = link, .kind = keptKind(object) } else null;
        }

        /// The number of the kind of a kept object, in its second field.
        inline fn keptKind(object: Tagged) u8 {
            const second = load(u32, object, placed("internal_fields_offset") + placed("internal_field_size") - heap_object_tag);
            return @as(@Int(.unsigned, ffi.kept_kind_bits), @truncate(second >> smi_shift));
        }

        /// The size, as its map says it, of an API object with `fields` internal fields.
        fn wordsWithFields(comptime fields: usize) u8 {
            return @divExact(constant("internal_fields_offset") + fields * constant("internal_field_size"), constant("tagged_field_size"));
        }

        /// The CppHeap pointer table's entry for the API wrapper `object`; 0, which no tag's range has, for any other object.
        fn wrapperEntry(isolate: *Isolate, object: Tagged) callconv(hot) usize {
            return if (isApiObject(object)) ownEntry(isolate, object) else 0;
        }

        /// Whether the heap object `object` is an API object, by its type (`nodeSlotOf` says which).
        fn isApiObject(object: Tagged) callconv(hot) bool {
            const first_type: u32 = placed("first_js_api_object_type");
            const object_type: u32 = instanceType(object);
            if (object_type -% first_type > placed("last_js_api_object_type") - first_type) {
                @branchHint(.unlikely);
                if (object_type != placed("js_special_api_object_type")) return false;
            }
            return true;
        }

        /// `wrapperEntry` of an object that is known to have been made from an interface's template, so that its type is one of
        /// those two: a receiver V8 checked, an interceptor's holder, a wrapper the adapter keeps.
        fn ownEntry(isolate: *Isolate, object: Tagged) callconv(hot) usize {
            return entryAt(isolate, anchorIndex(object));
        }

        /// Where the anchor of `object`, an API object, is in the isolate's table of pointers into the C++ heap: its handle there is
        /// this, shifted. 0 for one that has none.
        fn anchorIndex(object: Tagged) callconv(hot) u32 {
            return load(u32, object, placed("object_cpp_heap_pointer_offset") - heap_object_tag) >> placed("cpp_heap_pointer_index_shift");
        }

        fn entryAt(isolate: *Isolate, index: u32) callconv(hot) usize {
            const table = load([*]const usize, @intFromPtr(isolate), placed("isolate_cpp_heap_pointer_table_offset"));
            return @atomicLoad(usize, &table[index], .monotonic);
        }

        /// The pointer in `entry` when its tag is in `[first, last]`, else null.
        ///
        /// A branch, where V8's header makes a conditional move and sends its answer through a volatile word, "Avoid DCE of the
        /// entry logic using volatile" (v8-sandbox.h, ReadCppHeapPointerField): a C++ caller reads through what it is given,
        /// null or not, so a compiler may take the test to have passed. Here there is no pointer but by way of the test. The
        /// word was six instructions of each receiver and each argument, and a load that waited for the store before it - on
        /// the one path that everything a member reads hangs from (lane bind621, GitHub #621).
        fn entryPointer(entry: usize, comptime first: u16, comptime last: u16) callconv(hot) ?usize {
            comptime std.debug.assert(first > 0);
            // The tag is shifted left by one; the low bit is the collector's mark.
            const actual_tag: u32 = @as(u16, @truncate(entry));
            const first_tag: u32 = @as(u32, first) << placed("cpp_heap_pointer_tag_shift");
            const last_tag: u32 = (@as(u32, last) << placed("cpp_heap_pointer_tag_shift")) + 1;
            if (actual_tag < first_tag or actual_tag > last_tag) return null;
            return entry >> placed("cpp_heap_pointer_payload_shift");
        }

        /// What a non-node platform object's wrapper names (v8_wrapper.cpp PlatformAnchor::link_): the wrapper cache's record of
        /// the wrapper, or - while no cache holds it - the instance itself, or nothing: a severed one, and no wrapper at all.
        pub const PlatformLink = struct {
            word: usize,

            const main_bit = placed("platform_link_main_record_bit");
            const world_bit = placed("platform_link_world_record_bit");

            /// The instance the wrapper reaches (`PlatformAnchor::instance`).
            pub fn instance(self: PlatformLink) callconv(hot) ?*align(@alignOf(usize)) anyopaque {
                if (self.isMainWorlds()) return load(*align(@alignOf(usize)) anyopaque, self.word, placed("wrapper_record_instance_offset") - main_bit);
                return self.otherInstance();
            }

            noinline fn otherInstance(self: PlatformLink) ?*align(@alignOf(usize)) anyopaque {
                if (self.word & world_bit != 0) return load(*align(@alignOf(usize)) anyopaque, self.word, placed("wrapper_record_instance_offset") - world_bit);
                return @ptrFromInt(self.word);
            }

            /// Whether the word names a main world's record, which is the one the object itself names
            /// (wrapper_cache.mainRecordOf): the wrapper is the object's main-world wrapper.
            pub fn isMainWorlds(self: PlatformLink) callconv(hot) bool {
                return self.word & main_bit != 0;
            }

            /// The record the word names when it is an isolated world's cache's (`Cell`), else null.
            pub fn worldRecord(self: PlatformLink) callconv(hot) ?*align(@alignOf(usize)) anyopaque {
                return if (self.word & world_bit != 0) @ptrFromInt(self.word - world_bit) else null;
            }

            /// Whether `record` - a main world's cache's - is this wrapper's.
            pub inline fn isRecord(self: PlatformLink, record: *const anyopaque) bool {
                return self.word == @intFromPtr(record) + main_bit;
            }
        };

        /// What `this` names when it is a non-node platform object's own wrapper.
        pub inline fn receiverPlatformLink(isolate: *Isolate, info: *const FunctionCallbackInfo) PlatformLink {
            const object = frameOf(info)[receiver_index];
            return if (isApiObject(object)) signedPlatformLink(isolate, object) else platformLinkOfEntry(isolate, object, 0);
        }

        /// `receiverPlatformLink` of a call whose receiver V8 checked (`signedReceiverNodeSlot`), for an interface whose objects
        /// are not nodes.
        pub fn signedReceiverPlatformLink(isolate: *Isolate, info: *const FunctionCallbackInfo) callconv(hot) PlatformLink {
            return signedPlatformLink(isolate, frameOf(info)[receiver_index]);
        }

        /// `signedReceiverPlatformLink` of the object itself.
        pub fn signedPlatformLink(isolate: *Isolate, object: Tagged) callconv(hot) PlatformLink {
            const index = anchorIndex(object);
            if (comptime young_objects.enabled) if (index == 0) return namedLink(isolate, object);
            return platformLinkOfEntry(isolate, object, entryAt(isolate, index));
        }

        /// What `object`, an API object with no anchor, names: a young object its record, by the name in its last field
        /// (young_objects.zig), and any other nothing. The object that was asked last - most reads are of a loop over one - is known
        /// by its address, in half the instructions of an anchor.
        fn namedLink(isolate: *Isolate, object: Tagged) callconv(hot) PlatformLink {
            const link: PlatformLink = .{ .word = young_objects.askedLast(isolate, object) orelse askedByName(isolate, object) };
            if (comptime compared) agree(ffi.v8_Debug_PlatformLink(isolate, object) == link.word, @src());
            return link;
        }

        /// Out of line: it is in every member of every interface whose objects are no nodes. A number, not a PlatformLink: that one
        /// is given back in memory, and a member with a place on its stack for it has the compiler's guard of that place around it,
        /// six instructions for every caller.
        noinline fn askedByName(isolate: *Isolate, object: Tagged) usize {
            return young_objects.askedByName(isolate, object, PlatformLink.main_bit);
        }

        /// What `object`, whose entry `entry` is, names.
        fn platformLinkOfEntry(isolate: *Isolate, object: Tagged, entry: usize) callconv(hot) PlatformLink {
            const link: PlatformLink = .{ .word = if (platformAnchorOf(entry)) |anchor| load(usize, anchor, placed("platform_anchor_link_offset")) else 0 };
            if (comptime compared) agree(ffi.v8_Debug_PlatformLink(isolate, object) == link.word, @src());
            return link;
        }

        /// The anchor of the non-node platform object whose own wrapper's entry `entry` is, or null (`platformAnchorOf` in
        /// v8_wrapper.cpp, of an object that is no proxy).
        fn platformAnchorOf(entry: usize) callconv(hot) ?usize {
            return entryPointer(entry, placed("platform_anchor_first_tag"), placed("platform_anchor_last_tag"));
        }

        // ============================================================================
        // An interceptor's call: v8-function-callback.h, PropertyCallbackInfo
        // ============================================================================

        /// `info`'s words: PropertyCallbackInfo's `args_`, slots a collection rewrites as a call's frame's are.
        inline fn propertyArgumentsOf(info: *const PropertyCallbackInfo) [*]align(1) Tagged {
            return @ptrCast(@constCast(info));
        }

        /// `PropertyCallbackInfo::GetIsolate`.
        pub inline fn isolateOfProperty(info: *const PropertyCallbackInfo) *Isolate {
            const isolate = load(*Isolate, @intFromPtr(info), placed("property_isolate_index") * @sizeOf(Tagged));
            if (comptime compared) agree(PropertyCallbackInfo.v8_PropertyCallbackInfo_GetIsolate(info) == isolate, @src());
            return isolate;
        }

        /// `PropertyCallbackInfo::Holder`: the object that has the interceptor - the list, for `heir[i]` too. It was made from the
        /// template that has it.
        inline fn holderOf(info: *const PropertyCallbackInfo) Tagged {
            const holder = propertyArgumentsOf(info)[placed("property_holder_index")];
            if (comptime compared) agree(ffi.v8_PropertyCallbackInfo_DebugHolder(info) == holder, @src());
            return holder;
        }

        /// What the holder names, for an interceptor of an interface whose objects are not nodes.
        pub inline fn holderPlatformLink(isolate: *Isolate, info: *const PropertyCallbackInfo) PlatformLink {
            return signedPlatformLink(isolate, holderOf(info));
        }

        /// The wrapper slot of the node the holder is the own wrapper of, for an interceptor of a node interface (a form's).
        pub inline fn holderNodeSlot(isolate: *Isolate, info: *const PropertyCallbackInfo) ?*NodeSlot {
            const holder = holderOf(info);
            const slot = nodeSlotOfEntry(ownEntry(isolate, holder));
            if (comptime compared) agree(ffi.v8_Debug_NodeSlot(isolate, holder) == @as(?*anyopaque, slot), @src());
            return slot;
        }

        /// The wrapper slot of the node that the holder is a kept object of (held_objects.zig), for an interceptor of such
        /// objects' own template.
        pub inline fn holderKeptSlot(isolate: *Isolate, info: *const PropertyCallbackInfo) ?*NodeSlot {
            const held = heldOf(isolate, holderOf(info)) orelse return null;
            return if (held.kind != 0) held.slot else null;
        }

        /// `holderKeptSlot` of an object that a node keeps for an isolated world.
        pub fn holderKeptInWorld(isolate: *Isolate, info: *const PropertyCallbackInfo) callconv(hot) ?HeldInWorld {
            return heldInWorldOf(isolate, holderOf(info));
        }

        /// The String a named interceptor is asked about: `property` is its `Local<Name>`, whose one word is the address of the
        /// slot it is in. The String's tagged address, compared by a caller and never kept past a collection, as
        /// `heapObjectArgument`'s is. Every named handler of the adapter's is kOnlyInterceptStrings: a Symbol never gets here.
        pub inline fn nameString(property: *const ffi.Name) Tagged {
            const value = load(Tagged, @intFromPtr(property), 0);
            if (comptime compared) agree(isHeapObject(value) and ffi.v8_Name_IsString(@constCast(property)), @src());
            return value;
        }

        /// The value a named interceptor's write is given, when it is a heap object: `value` is its `Local<Value>`, read as
        /// `nameString` reads the name. Null for a Smi.
        pub inline fn writtenObject(value: *const ffi.Value) ?Tagged {
            const written = load(Tagged, @intFromPtr(value), 0);
            return if (isHeapObject(written)) written else null;
        }

        /// The platform object the value an interceptor was given is the own wrapper of (`wrappedOf`): `value` is its
        /// `Local<Value>`, read as `writtenObject` reads it.
        pub inline fn wrappedLocal(isolate: *Isolate, value: *const ffi.Value) Wrapped {
            return wrappedOf(isolate, writtenObject(value) orelse return .none);
        }

        /// Whether `slot` - a node's wrapper slot, a record's wrapper: a TracedReference - has a wrapper.
        pub inline fn hasWrapper(slot: *const anyopaque) bool {
            return load(usize, @intFromPtr(slot), 0) != 0;
        }

        /// `returnNodeWrapper` of an interceptor's call: `ReturnValue::Set(BasicTracedReference)`.
        pub inline fn returnPropertyWrapper(info: *const PropertyCallbackInfo, slot: *const anyopaque) bool {
            const location = load(usize, @intFromPtr(slot), 0);
            if (location == 0) return false;
            setPropertyReturn(info, load(Tagged, location, 0));
            return true;
        }

        /// `ReturnValue::SetInternal` of an interceptor's call.
        inline fn setPropertyReturn(info: *const PropertyCallbackInfo, value: Tagged) void {
            propertyArgumentsOf(info)[placed("property_return_value_index")] = value;
            if (comptime compared) agree(ffi.v8_PropertyCallbackInfo_DebugReturnValue(info) == value, @src());
        }

        // ============================================================================
        // The result: v8-function-callback.h, ReturnValue
        // ============================================================================

        /// `ReturnValue::SetInternal`, with no static roots: the call's return slot holds `value`.
        fn setReturn(info: *const FunctionCallbackInfo, value: Tagged) callconv(hot) void {
            frameOf(info)[return_value_index] = value;
            if (comptime compared) agree(ffi.v8_FunctionCallbackInfo_DebugReturnValue(info) == value, @src());
        }

        fn compareReturn(info: *const FunctionCallbackInfo, kind: ReturnKind, integer: i64) callconv(hot) void {
            if (comptime compared) agree(ffi.v8_FunctionCallbackInfo_DebugReturnIs(info, kind, integer), @src());
        }

        /// `ReturnValue::Set` of argument `index`, which the call has.
        pub inline fn returnArgument(info: *const FunctionCallbackInfo, comptime index: c_int) void {
            if (comptime compared) agree(argumentCount(info) > index, @src());
            setReturn(info, frameOf(info)[first_argument_index + index]);
        }

        /// `ReturnValue::Set` of what field `index` of `this` has (`receiverField`).
        pub inline fn returnReceiverField(info: *const FunctionCallbackInfo, comptime index: u32) void {
            setReturn(info, receiverField(info, index));
        }

        /// The same, for a field that a wrapper has empty until something is kept there: false, and nothing set, where it has undefined.
        pub inline fn returnFullReceiverField(isolate: *Isolate, info: *const FunctionCallbackInfo, comptime index: u32) bool {
            const value = receiverField(info, index);
            if (value == root(isolate, "undefined")) return false;
            setReturn(info, value);
            return true;
        }

        /// `ReturnValue::Set` of what field `index` has of the object that `handle` holds, which its template gave it
        /// (`objectField`). False, and nothing set, for an empty handle.
        pub inline fn returnField(info: *const FunctionCallbackInfo, handle: *const anyopaque, comptime index: u32) bool {
            const location = load(usize, @intFromPtr(handle), 0);
            if (location == 0) return false;
            setReturn(info, objectField(load(Tagged, location, 0), index));
            return true;
        }

        /// `ReturnValue::Set` of `this`.
        pub inline fn returnReceiver(info: *const FunctionCallbackInfo) void {
            setReturn(info, frameOf(info)[receiver_index]);
        }

        /// `ReturnValue::Set(bool)`: the true or false root.
        pub fn returnBool(isolate: *Isolate, info: *const FunctionCallbackInfo, value: bool) callconv(hot) void {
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
        pub fn returnKeptString(info: *const FunctionCallbackInfo, strings: *const ffi.ResultStrings, slot: usize) callconv(hot) void {
            setReturn(info, load(Tagged, load(usize, @intFromPtr(strings), slot * @sizeOf(usize)), 0));
        }

        /// `returnKeptString` of an interceptor's call.
        pub inline fn returnKeptPropertyString(info: *const PropertyCallbackInfo, strings: *const ffi.ResultStrings, slot: usize) void {
            setPropertyReturn(info, load(Tagged, load(usize, @intFromPtr(strings), slot * @sizeOf(usize)), 0));
        }

        /// `returnEmptyString` of an interceptor's call.
        pub inline fn returnEmptyPropertyString(isolate: *Isolate, info: *const PropertyCallbackInfo) void {
            setPropertyReturn(info, root(isolate, "empty_string"));
        }

        /// `ReturnValue::Set` of an integer: a Smi where it fits (`Internals::IntegralToSmi`; every 8- and 16-bit value does,
        /// with no test), else the C++ API's, which makes a heap number.
        pub fn returnInteger(info: *const FunctionCallbackInfo, value: anytype) callconv(hot) void {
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

        /// `ReturnValue::Set(double)`: a Smi for a whole number one holds - but -0 - else the C++ API's heap number. The one
        /// allocation is the last thing the call does.
        pub inline fn returnNumber(info: *const FunctionCallbackInfo, value: f64) void {
            // NaN compares with nothing.
            if (value >= std.math.minInt(i32) and value <= std.math.maxInt(i32)) {
                const whole: i32 = @intFromFloat(value);
                if (@as(u64, @bitCast(@as(f64, @floatFromInt(whole)))) == @as(u64, @bitCast(value))) return returnInteger(info, whole);
            }
            FunctionCallbackInfo.v8_FunctionCallbackInfo_SetReturnValueDouble(info, value);
        }

        /// `ReturnValue::Set(const Global<S>&)`: the object the Global `value` holds - what every `v8_*` function that answers
        /// a `*Value` makes, and what a node's wrapper slot is read as (node_wrappers.wrapperOf). False, and nothing set, for
        /// a pointer that is no handle's address - null, or an allocator's poison - and for an empty handle.
        pub fn returnHandle(info: *const FunctionCallbackInfo, value: *const ffi.Value) callconv(hot) bool {
            if (@intFromPtr(value) -% 0x1000 > 0x0000_FFFF_FFFF_FFFF - 0x1000 or @intFromPtr(value) & 7 != 0) return false;
            return returnNodeWrapper(info, value);
        }

        /// `ReturnValue::Set(BasicTracedReference)` of a node's wrapper slot (engine.NodeWrapperSlot: a TracedReference, whose
        /// one word is the address of the V8 handle that holds the wrapper). False, and nothing set, for an empty slot: a node
        /// with no wrapper yet, which the caller's conversion makes.
        pub fn returnNodeWrapper(info: *const FunctionCallbackInfo, slot: *const anyopaque) callconv(hot) bool {
            const location = load(usize, @intFromPtr(slot), 0);
            if (location == 0) return false;
            setReturn(info, load(Tagged, location, 0));
            return true;
        }
    };
}
