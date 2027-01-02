//! V8 JavaScript Engine FFI Bindings
//!
//! This module provides Zig bindings to the V8 C++ API for JavaScript execution.
//! All types and functions here map directly to V8's public API.
//!
//! **TYPE SAFETY NOTE**: All `anyopaque` usage in this file is LEGITIMATE and should
//! NOT be refactored. This is an FFI boundary where C interop requires opaque pointers.
//! See docs/type-safety.md for details.
//!
//! Reference: https://v8.github.io/api/head/

const std = @import("std");
const hot = @import("invariant").hot;
/// RUNTIME_V8_FLAGS: the flags v8_Isolate_New starts V8 with (startForIsolate).
const snapshot_loader = @import("snapshot_loader.zig");

/// V8 Isolate - Represents an isolated instance of the V8 JavaScript engine
pub const Isolate = opaque {};

/// V8 Context - Represents a JavaScript execution context
pub const Context = opaque {};

/// V8 MicrotaskQueue - Per-context queue for microtask execution
pub const MicrotaskQueue = opaque {};

/// V8 Value - Base type for all JavaScript values
pub const Value = opaque {};

/// V8 Object - JavaScript object
pub const Object = opaque {};

/// V8 String - JavaScript string
pub const String = opaque {};

/// V8 Name - Base type for String and Symbol (used in property accessors)
pub const Name = opaque {};

/// V8 Symbol - JavaScript symbol
pub const Symbol = opaque {};

/// V8 Number - JavaScript number
pub const Number = opaque {};

/// V8 Boolean - JavaScript boolean
pub const Boolean = opaque {};

/// V8 Array - JavaScript array
pub const Array = opaque {};

/// V8 Function - JavaScript function
pub const Function = opaque {};

/// V8 Promise - JavaScript Promise object
pub const Promise = opaque {};

/// V8 PromiseResolver - Creates and resolves/rejects Promises
pub const PromiseResolver = opaque {};

/// V8 ArrayBuffer - JavaScript ArrayBuffer object
pub const ArrayBuffer = opaque {};

/// V8 FunctionTemplate - Template for creating JavaScript functions
pub const FunctionTemplate = opaque {};

/// V8 ObjectTemplate - Template for creating JavaScript objects
pub const ObjectTemplate = opaque {};

/// V8 Template - Base template type
pub const Template = opaque {};

/// V8 External - Wraps C++ pointers for storage in V8
pub const External = opaque {};

/// V8 Script - Compiled JavaScript code
pub const Script = opaque {};

/// V8 Module - ES Module
pub const Module = opaque {};

/// Property attributes (flags for property descriptors)
/// These match V8's PropertyAttribute enum
pub const PropertyAttribute = struct {
    pub const None: c_int = 0;
    pub const ReadOnly: c_int = 1 << 0;
    pub const DontEnum: c_int = 1 << 1;
    pub const DontDelete: c_int = 1 << 2;
};

/// What `v8_FunctionCallbackInfo_ReadArgument` read of an argument, with no
/// handle: the C++ side's `ArgumentRead`, field for field (perf3 phase 1b,
/// call_frame.zig).
pub const ArgumentRead = extern struct {
    kind: Kind,
    /// A string's UTF-8 (WTF-8) length in bytes: what was written when
    /// `fits`, else what a buffer must hold
    /// (`v8_FunctionCallbackInfo_ReadArgumentString`).
    length: i32,
    /// A Number's value.
    number: f64,
    /// ToBoolean of the value, whatever its kind (it runs no script).
    boolean: bool,
    /// The whole string is in the buffer.
    fits: bool,
    /// An object's internal field 0, its instance (through a legacy platform
    /// object's proxy, as `this` is read); null when it has none, and for a
    /// function. A wrapper has no other field (lane v8up A0).
    instance: ?*anyopaque,

    pub const Kind = enum(i32) {
        missing = 0,
        undefined = 1,
        null = 2,
        boolean = 3,
        number = 4,
        string = 5,
        object = 6,
        /// A Symbol, a BigInt: the general conversion decides.
        other = 7,
        _,
    };
};

/// sizeof the C++ side's ArgumentRead: a test pins `ArgumentRead`'s layout
/// against it (tests/v8/v8up_a0_wrapper_field_test.zig).
pub extern fn v8_ArgumentRead_Size() usize;

// ---- lane bind621 (GitHub #621): a binding call's words read in place ----

pub const v8_layout = @import("v8_layout.zig");

/// The C++ API's own answers, which v8_layout.zig compares its reads with in
/// a build with Debug modules (v8_wrapper.cpp, "v8_layout.h"). Tagged values,
/// no handles.
pub extern fn v8_FunctionCallbackInfo_DebugArgument(info: *const FunctionCallbackInfo, index: c_int) usize;
pub extern fn v8_FunctionCallbackInfo_DebugNewTargetIs(info: *const FunctionCallbackInfo, handle: *const anyopaque) bool;
pub extern fn v8_FunctionCallbackInfo_DebugArgumentInt32(info: *const FunctionCallbackInfo, index: c_int, out: *i32) bool;
/// Whether the call runs in the realm whose context `context` holds (v8_layout.zig runsInContext).
pub extern fn v8_FunctionCallbackInfo_RunsInContext(info: *const FunctionCallbackInfo, context: *const Context) bool;
/// v8_layout.Nullish's values, then 4 for false and 5 for true.
pub extern fn v8_FunctionCallbackInfo_DebugArgumentKind(info: *const FunctionCallbackInfo, index: c_int) c_int;
pub extern fn v8_FunctionCallbackInfo_DebugArgumentIs(info: *const FunctionCallbackInfo, index: c_int, handle: *Value) bool;
pub extern fn v8_FunctionCallbackInfo_DebugReturnValue(info: *const FunctionCallbackInfo) usize;
pub extern fn v8_FunctionCallbackInfo_DebugReturnIs(info: *const FunctionCallbackInfo, kind: v8_layout.ReturnKind, integer: i64) bool;
pub extern fn v8_PropertyCallbackInfo_DebugHolder(info: *const PropertyCallbackInfo) usize;
pub extern fn v8_PropertyCallbackInfo_DebugReturnValue(info: *const PropertyCallbackInfo) usize;
pub extern fn v8_Debug_NodeSlot(isolate: *Isolate, address: usize) ?*anyopaque;
pub extern fn v8_Debug_PlatformLink(isolate: *Isolate, address: usize) usize;
pub extern fn v8_Debug_ArrayItem(isolate: *Isolate, address: usize, index: u32, length: *u32) usize;
pub extern fn v8_Debug_HeldSlot(isolate: *Isolate, address: usize, kind: *u32) ?*anyopaque;
/// How many bits of a kept object's second field are the number of its kind (v8_wrapper.cpp kKeptKindBits).
pub const kept_kind_bits = 4;
/// Held objects (held_objects.zig): the call returns a copy of `prepared` that keeps its argument `argument`.
pub extern fn v8_FunctionCallbackInfo_ReturnHeld(info: *const FunctionCallbackInfo, prepared: *Object, argument: c_int) void;
/// `v8_FunctionCallbackInfo_ReturnHeld` for a call in `context` whose `this` is that context's global; false, and
/// nothing returned, for any other.
pub extern fn v8_FunctionCallbackInfo_ReturnHeldInRealm(info: *const FunctionCallbackInfo, context: *Context, prepared: *Object, argument: c_int) bool;
/// The call returns a copy of `prepared` that keeps its `this`, held for that node by the traced hold `cell`, empty now,
/// or by a new one: the hold, the node's; null, and nothing returned, without memory.
pub extern fn v8_FunctionCallbackInfo_ReturnKept(info: *const FunctionCallbackInfo, prepared: *Object, cell: ?*anyopaque, kind: u32) ?*anyopaque;
/// An isolated world's wrapper of the node that `cell` is a record of, its world's cache's: a copy of `prepared`, with the anchor of
/// a holder of nodes, held by the record from here, whose bits are `bits` (world_node_wrap.zig). It may collect before that.
pub extern fn v8_PlatformWrapper_MakeForWorld(isolate: *Isolate, prepared: *const Object, cell: *WrapperCell, bits: u32) void;
/// `v8_FunctionCallbackInfo_ReturnKept` for a caller that has the node's wrapper, `wrapper` (BORROWED: read before anything is
/// allocated), and no call: the object, OWNED, and in `cell` the hold that keeps it, the one it had or a new one. Null, with
/// nothing changed, where that one returns nothing.
pub extern fn v8_Object_NewKept(isolate: *Isolate, prepared: *Object, wrapper: *Object, cell: *?*anyopaque, kind: u32) ?*Object;
/// A new held object of `prepared`'s kind, of the platform object whose wrapper `wrapper` is (BORROWED: read before
/// anything is allocated). OWNED; null for an empty one.
pub extern fn v8_Object_NewHeld(isolate: *Isolate, prepared: *Object, wrapper: *Object) ?*Object;
/// The instance of the node that `object`, a held object, is of; null for any other object.
pub extern fn v8_Object_HeldInstance(isolate: *Isolate, object: *Object) ?*anyopaque;
pub extern fn v8_PropertyCallbackInfo_HolderHeldInstance(info: *const PropertyCallbackInfo) ?*anyopaque;

/// string_caches.zig: the Strings an agent passes to DOM members and is given
/// back (v8_wrapper.cpp, "string_caches.zig").
pub const ArgumentKeys = extern struct {
    used: u32 = 0,
    keys: [256]u32 = @splat(0),
};
pub const ResultStrings = opaque {};
pub extern fn v8_ArgumentKeys_Size() usize;
/// False for an isolate with no record: its collections would not empty them.
pub extern fn v8_Isolate_SetArgumentKeys(isolate: *Isolate, keys: ?*ArgumentKeys) bool;
/// OWNED: deleted on the isolate's thread before it is disposed.
pub extern fn v8_ResultStrings_New() ?*ResultStrings;
pub extern fn v8_ResultStrings_Delete(strings: *ResultStrings) void;
pub extern fn v8_ResultStrings_Clear(strings: *ResultStrings) void;
pub extern fn v8_ResultStrings_Keep(strings: *ResultStrings, slot: c_int, info: *const FunctionCallbackInfo) bool;
pub extern fn v8_ResultStrings_KeepProperty(strings: *ResultStrings, slot: c_int, info: *const PropertyCallbackInfo) bool;
/// The String of `bytes` - `length` of them, one for each of its code units
/// with `ascii`, else UTF-8 - made and kept in `slot`. False when it cannot be
/// made: the slot is then empty.
pub extern fn v8_ResultStrings_KeepText(strings: *ResultStrings, slot: c_int, isolate: *Isolate, bytes: [*]const u8, length: c_int, ascii: bool) bool;
/// The property's value: `length` bytes of UTF-8 as a new String, `one_byte` when all of them are ASCII.
pub extern fn v8_PropertyCallbackInfo_SetReturnString(info: *const PropertyCallbackInfo, bytes: [*]const u8, length: c_int, one_byte: bool) void;
/// Whether the interceptor's holder has an own property `name`, asked of V8 with no interceptor.
pub extern fn v8_PropertyCallbackInfo_HolderHasOwn(info: *const PropertyCallbackInfo, name: *const Name) bool;
/// Whether the holder or its prototype chain has the property `name`, with no interceptor asked.
pub extern fn v8_PropertyCallbackInfo_HolderHasReal(info: *const PropertyCallbackInfo, name: *const Name) bool;
pub extern fn v8_PropertyCallbackInfo_DebugReturnIsText(info: *const PropertyCallbackInfo, bytes: [*]const u8, length: c_int) bool;
pub extern fn v8_FunctionCallbackInfo_DebugReturnIsText(info: *const FunctionCallbackInfo, bytes: [*]const u8, length: c_int) bool;

/// Record `entry` (context_manager.ContextEntry) as the context's realm, for
/// v8_FunctionCallbackInfo_CurrentGlobalEntry and the reads below. The registry
/// keeps it alive for as long as the context can run script.
pub extern fn v8_Context_SetRealmEntry(context: *Context, entry: *anyopaque) void;
/// Keep `origin`, any bytes, in a context whose realm ends
/// (protocol_realms.keepOrigin); null: an origin every object's is the same as.
pub extern fn v8_Context_KeepEndedOrigin(context: *Context, origin: ?[*]const u8, len: usize) void;
/// What the last calls that asked said of their contexts: one's context and the entry it names as its realm
/// (context_manager.callRealm); one Window member's receiver, its context and the entry that names, when the receiver was
/// that realm's own global (currentGlobal) - apart, as a Window member's context is its realm's own and another call's is
/// often a function's; and one member's that made an element of a tag's name, all its frame says: its receiver, its context
/// and the name, with the node the receiver is the wrapper of, that node's realm's open table and the tag
/// (direct_members.Made); beside those what the last namespace and name came to (`Named`); and the last `new Image()`
/// (`Image`). Objects by their compressed addresses, 0
/// for none; an argument, which may be a small integer, `no_object` for none. The isolate's; emptied as each collection begins,
/// a young one too, and when a context of the isolate is given its realm, is detached from its global or takes over
/// another's. Null for an isolate createAgent did not make.
pub const LastCall = extern struct {
    context: u32 = 0,
    global: u32 = 0,
    entry: ?*anyopaque = null,
    global_entry: ?*anyopaque = null,
    global_context: u32 = 0,
    made: Made = .{},
    named: Named = .{},
    image: Image = .{},

    /// What no argument's word is: a heap object's address has more bits than this one, and a small integer's word has not this one.
    pub const no_object: u32 = 1;

    /// The two Strings a member that makes an element of a namespace and a name was given last, and the place of that name
    /// (dom.CallText.ElementPlace).
    pub const Named = extern struct {
        space: u32 = no_object,
        name: u32 = no_object,
        place: u32 = 0,
        unused: u32 = 0,
    };

    pub const Made = extern struct {
        receiver: u32 = 0,
        context: u32 = 0,
        name: u32 = no_object,
        tag: u32 = 0,
        /// BORROWED, both: `receiver` is 0 from before either goes (node_wrappers.nodeDestroyed, plain_node_wrap.Table.leave).
        node: ?*const anyopaque = null,
        table: ?*anyopaque = null,
    };

    /// A realm's `Image`, called before with nothing special about NewTarget (legacy_factory_functions.zig `learnImage`): the map of
    /// the object V8 makes for such a call, that realm's Window and its open table of node wrappers.
    pub const Image = extern struct {
        map: u32 = 0,
        unused: u32 = 0,
        /// BORROWED, both: `map` is 0 from before the realm lets go of either (plain_node_wrap.Table.leave).
        window: ?*anyopaque = null,
        table: ?*anyopaque = null,
    };

    comptime {
        // v8_wrapper.cpp says the same of its side.
        if (@sizeOf(LastCall) != 104 or @offsetOf(LastCall, "made") != 32 or @offsetOf(LastCall, "named") != 64 or @offsetOf(LastCall, "image") != 80) @compileError("ffi.LastCall is not laid out as v8_wrapper.cpp's");
    }
};
pub extern fn v8_Isolate_LastCall(isolate: *Isolate) ?*LastCall;
pub extern fn v8_FunctionCallbackInfo_DebugReceiver(info: *const FunctionCallbackInfo) usize;
/// Internal field `index` of `this`, as the API reads it. Debug comparisons only.
pub extern fn v8_FunctionCallbackInfo_DebugReceiverField(info: *const FunctionCallbackInfo, index: u32) usize;
/// Whether `context` is V8's current context or one of a function of its realm. Debug comparisons only.
pub extern fn v8_FunctionCallbackInfo_DebugIsInContext(info: *const FunctionCallbackInfo, context: usize) bool;
/// The entry `context` names as its realm, the context script runs in now names, and the realm a script function was made in
/// does; null for a context no realm was registered for, for no context, and for a value that is no script function.
/// BORROWED, with no handle made; context_manager.zig reads them (`realmOf`, `currentRealm`, `scriptFunctionRealm`), as an
/// entry outlives its realm. `isolate` must be current.
pub extern fn v8_Context_RealmEntry(isolate: *Isolate, context: *Context) ?*anyopaque;
pub extern fn v8_Isolate_CurrentRealmEntry(isolate: *Isolate) ?*anyopaque;
pub extern fn v8_Isolate_IncumbentRealmEntry(isolate: *Isolate) ?*anyopaque;
pub extern fn v8_Isolate_EnteredRealmEntry(isolate: *Isolate) ?*anyopaque;
/// The key the realm of the context script runs in now has (v8_Context_GetRawAddress); 0 for no context.
pub extern fn v8_Isolate_CurrentRealmKey(isolate: *Isolate) usize;
pub extern fn v8_Value_ScriptFunctionRealmEntry(isolate: *Isolate, value: *Value) ?*anyopaque;
/// v8_TracedHold_New for a callback value, and its v8_Value_ScriptFunctionRealmEntry, in one call.
pub extern fn v8_TracedHold_NewCallback(isolate: *Isolate, source: *Value, script_realm: *?*anyopaque) ?*anyopaque;
/// Argument `index`, which the call passed: whether it is an object, and whether it is callable.
pub extern fn v8_FunctionCallbackInfo_ArgumentIsObject(info: *const FunctionCallbackInfo, index: c_int) bool;
pub extern fn v8_FunctionCallbackInfo_ArgumentIsCallable(info: *const FunctionCallbackInfo, index: c_int) bool;

// ---- end of lane bind621's block ----

/// FunctionCallbackInfo - Encapsulates information about a function call from JavaScript
/// What v8_FunctionCallbackInfo_LeanNodeReceiver reads besides the receiver
/// (v8_wrapper.cpp CraneLeanReceiver): the callback's isolate and the
/// embedder data in the slot it was asked for.
pub const LeanReceiver = extern struct {
    isolate: *Isolate,
    storage: ?*anyopaque,
};

pub const FunctionCallbackInfo = opaque {
    /// Get the V8 isolate for this callback
    pub extern fn v8_FunctionCallbackInfo_GetIsolate(self: *const FunctionCallbackInfo) *Isolate;

    /// Get the number of arguments passed to the function
    pub extern fn v8_FunctionCallbackInfo_Length(self: *const FunctionCallbackInfo) c_int;

    /// Get the argument at the specified index
    pub extern fn v8_FunctionCallbackInfo_GetArgument(self: *const FunctionCallbackInfo, index: c_int) *Value;

    /// Get the 'this' object for the function call
    pub extern fn v8_FunctionCallbackInfo_This(self: *const FunctionCallbackInfo) *Object;

    /// Give the receiver of a setter the property `name`, with the value the
    /// setter was called with: what an assignment to a name nothing on the
    /// receiver's prototype chain has does (v8_wrapper.cpp).
    pub extern fn v8_FunctionCallbackInfo_CreateOnReceiver(self: *const FunctionCallbackInfo, name: [*]const u8, length: usize) void;

    /// The instance the receiver reaches (v8_Object_Instance's rule: its
    /// platform anchor's, looked through the Location proxy; a
    /// node's; a realm's global's field); null for a receiver that is no
    /// wrapper, a severed one, or one that is not an object. Makes no handle.
    /// The brand check is the instance's state ancestry (`conv.implements`).
    pub extern fn v8_FunctionCallbackInfo_ThisInstance(self: *const FunctionCallbackInfo) ?*anyopaque;

    /// The receiver's node wrapper slot (Object::Unwrap under the node
    /// anchors' tag, the anchor's slot), for a member of a node interface;
    /// null for a receiver that is no node wrapper or one severed. Makes no
    /// handle.
    pub extern fn v8_FunctionCallbackInfo_ThisNodeSlot(self: *const FunctionCallbackInfo) ?*anyopaque;

    /// The lean member path's one adapter call (lane lean1, GitHub #621):
    /// the callback's isolate and its embedder data in `data_slot` (the
    /// adapter's IsolateTemplates) into `out`, and the receiver's node
    /// wrapper slot when `this` is a node's own API wrapper; null for any
    /// other receiver - the Location proxy, an isolated
    /// world's wrapper, a plain object, a severed anchor - which the generic
    /// callback reads instead. Makes no handle.
    pub extern fn v8_FunctionCallbackInfo_LeanNodeReceiver(self: *const FunctionCallbackInfo, data_slot: c_int, out: *LeanReceiver) ?*anyopaque;

    /// Window's window, self and frames on the getter's own global: when
    /// `this` is the current context's global, it is set as the return value
    /// and the context's Crane id (v8_Context_GetRawAddress's number, the key
    /// of context_manager's realm registry) is answered; 0 for any other
    /// receiver. An id, NOT an allocation - nothing to free (the exception to
    /// "every v8_* call returning a pointer allocates", hence a usize). No
    /// handle: Locals in the callback's own HandleScope.
    pub extern fn v8_FunctionCallbackInfo_ReturnThisIfCurrentGlobal(self: *const FunctionCallbackInfo) usize;

    /// When `this` is the current context's global, that context's realm in
    /// Crane's registry (v8_Context_SetRealmEntry); null for any other
    /// receiver. BORROWED - the registry's own pointer, not an allocation. No
    /// handle: Locals in the callback's own HandleScope.
    pub extern fn v8_FunctionCallbackInfo_CurrentGlobalEntry(self: *const FunctionCallbackInfo) ?*anyopaque;

    /// A primitive return value, written into the return slot: no handle.
    pub extern fn v8_FunctionCallbackInfo_SetReturnValueDouble(self: *const FunctionCallbackInfo, value: f64) void;
    pub extern fn v8_FunctionCallbackInfo_SetReturnValueInt32(self: *const FunctionCallbackInfo, value: i32) void;
    pub extern fn v8_FunctionCallbackInfo_SetReturnValueUint32(self: *const FunctionCallbackInfo, value: u32) void;
    pub extern fn v8_FunctionCallbackInfo_SetReturnValueBool(self: *const FunctionCallbackInfo, value: bool) void;

    /// Check if this is a constructor call (called with 'new')
    pub extern fn v8_FunctionCallbackInfo_IsConstructCall(self: *const FunctionCallbackInfo) bool;

    /// Get the holder object (the object on which the function is defined)
    pub extern fn v8_FunctionCallbackInfo_Holder(self: *const FunctionCallbackInfo) *Object;

    /// Set the return value for the function (takes Global<Value>* - DEPRECATED)
    /// DEPRECATED: Use v8_FunctionCallbackInfo_SetReturnValueLocal for Local values
    pub extern fn v8_FunctionCallbackInfo_SetReturnValue(self: *const FunctionCallbackInfo, value: *Value) void;

    /// Set the return value from a Local<Value> internal pointer
    /// This accepts the raw pointer from Local values (from v8_Global_Get, v8_Number_New, etc.)
    pub extern fn v8_FunctionCallbackInfo_SetReturnValueLocal(self: *const FunctionCallbackInfo, local_ptr: ?*anyopaque) void;

    /// Set the return value from a Global<Value>* handle
    /// This properly converts the Global to a Local before setting.
    /// Use this for values from v8_String_NewFromUtf8, v8_Number_New, etc. which return Global handles.
    pub extern fn v8_FunctionCallbackInfo_SetReturnValueGlobal(self: *const FunctionCallbackInfo, global_ptr: ?*anyopaque) void;

    /// Get data associated with the function template
    pub extern fn v8_FunctionCallbackInfo_Data(self: *const FunctionCallbackInfo) *Value;

    /// The function template's data as an unsigned 32-bit integer, read with
    /// no handle; maxInt(u32) when it is not one.
    pub extern fn v8_FunctionCallbackInfo_DataUint32(self: *const FunctionCallbackInfo) u32;

    /// Get the creation context of the target function being called.
    /// This is critical for cross-realm support: when calling
    /// other.SomeInterface.prototype.method.call(obj), we need the context
    /// where 'method' was instantiated (the iframe's context).
    pub extern fn v8_FunctionCallbackInfo_GetFunctionCreationContext(self: *const FunctionCallbackInfo) ?*Context;

    /// The call's isolate and argument count, read from the call's own frame
    /// (v8_layout.zig, lane bind621): no call across the FFI.
    pub fn getIsolate(self: *const FunctionCallbackInfo) callconv(hot) *Isolate {
        return v8_layout.isolateOf(self);
    }

    pub fn length(self: *const FunctionCallbackInfo) callconv(hot) c_int {
        return v8_layout.argumentCount(self);
    }

    pub fn get(self: *const FunctionCallbackInfo, index: c_int) callconv(hot) *Value {
        return v8_FunctionCallbackInfo_GetArgument(self, index);
    }

    pub inline fn getThis(self: *const FunctionCallbackInfo) *Object {
        return v8_FunctionCallbackInfo_This(self);
    }

    pub inline fn isConstructCall(self: *const FunctionCallbackInfo) bool {
        return v8_FunctionCallbackInfo_IsConstructCall(self);
    }

    pub inline fn getHolder(self: *const FunctionCallbackInfo) *Object {
        return v8_FunctionCallbackInfo_Holder(self);
    }

    pub fn setReturnValue(self: *const FunctionCallbackInfo, value: *Value) callconv(hot) void {
        // Use the Global variant - our FFI functions (v8_String_NewFromUtf8, v8_Number_New, etc.)
        // return Global<T>* handles, not Local<Value> internal pointers.
        // The Global variant properly converts Global to Local before setting.
        //
        // IMPORTANT: The value MUST be a Global<Value>* (from v8_String_NewFromUtf8, etc.)
        // NOT a Local pointer (from v8_Global_Get). If you're getting crashes here,
        // check that all code paths returning to setReturnValue go through proper
        // Global handle creation.
        //
        // The handle's object is set into the call's return slot here
        // (v8_layout.zig, lane bind621); null, an address no handle has, and an
        // empty handle are the C++ function's, which answers undefined.
        if (v8_layout.returnHandle(self, value)) return;
        v8_FunctionCallbackInfo_SetReturnValueGlobal(self, @ptrCast(value));
    }

    pub inline fn getData(self: *const FunctionCallbackInfo) *Value {
        return v8_FunctionCallbackInfo_Data(self);
    }

    /// Get the creation context of the target function being called.
    /// For cross-realm support: returns the context where the method was instantiated.
    pub inline fn getFunctionCreationContext(self: *const FunctionCallbackInfo) ?*Context {
        return v8_FunctionCallbackInfo_GetFunctionCreationContext(self);
    }

    /// A string result, `length` bytes of ASCII (`one_byte`) or well-formed
    /// UTF-8, made in the callback's own HandleScope and set into the return
    /// slot: no handle (perf3 phase 1b). Undefined when V8 refuses the length.
    pub extern fn v8_FunctionCallbackInfo_SetReturnString(self: *const FunctionCallbackInfo, bytes: [*]const u8, length: c_int, one_byte: bool) void;

    /// A null result: the root, no handle.
    pub extern fn v8_FunctionCallbackInfo_SetReturnNull(self: *const FunctionCallbackInfo) void;

    /// Argument `index`, read with no handle (`ArgumentRead`): a String's
    /// WTF-8 into `buffer` when it fits.
    pub extern fn v8_FunctionCallbackInfo_ReadArgument(self: *const FunctionCallbackInfo, index: c_int, out: *ArgumentRead, buffer: [*]u8, capacity: c_int) void;

    /// Argument `index`, which is no String, converted to one by ToString,
    /// which may run script, and read as `ReadArgument` reads a String. Null
    /// where it fit `buffer`; else the String, OWNED by the caller
    /// (v8_String_Dispose), whose length `out` says. Null with `out.kind`
    /// `.missing` where ToString threw: the exception is pending.
    pub extern fn v8_FunctionCallbackInfo_ReadArgumentToString(self: *const FunctionCallbackInfo, index: c_int, out: *ArgumentRead, buffer: [*]u8, capacity: c_int) ?*String;

    /// Argument `index`'s length in code units when it is a String, else -1.
    pub extern fn v8_FunctionCallbackInfo_ArgumentStringLength(self: *const FunctionCallbackInfo, index: c_int) c_int;

    /// A String argument too long for ReadArgument's buffer, whole, into
    /// `buffer` of `length` bytes; the bytes written, or -1.
    pub extern fn v8_FunctionCallbackInfo_ReadArgumentString(self: *const FunctionCallbackInfo, index: c_int, buffer: [*]u8, length: c_int) c_int;

    /// Get the NewTarget for constructor calls.
    /// Returns the function that was called with 'new', which may be different from
    /// the constructor when subclassing (Reflect.construct) or using bound functions.
    /// Returns null for non-construct calls.
    pub extern fn v8_FunctionCallbackInfo_NewTarget(self: *const FunctionCallbackInfo) ?*Value;

    /// Get the NewTarget value for this constructor call.
    /// For cross-realm constructor support per WebIDL §3.7.2:
    /// - Objects should be created in GetFunctionRealm(NewTarget) realm
    /// - Returns null for non-construct calls
    pub inline fn getNewTarget(self: *const FunctionCallbackInfo) ?*Value {
        return v8_FunctionCallbackInfo_NewTarget(self);
    }

    /// What the receiver V8 made for a construct call was given as its
    /// prototype (v8_wrapper.cpp).
    pub const ReceiverPrototype = enum(c_int) {
        /// NewTarget's `prototype`.
        from_new_target = 0,
        /// %Object.prototype%, NewTarget's `prototype` being no object.
        no_object = 1,
        /// Unknown: an exception is pending.
        threw = 2,
        _,
    };

    /// `ReceiverPrototype` of this construct call. `realm`: with `no_object`,
    /// GetFunctionRealm(NewTarget), OWNED (v8_Context_Dispose); null
    /// otherwise.
    pub extern fn v8_FunctionCallbackInfo_ReceiverPrototype(self: *const FunctionCallbackInfo, realm: *?*Context) ReceiverPrototype;
};

/// PropertyCallbackInfo - Encapsulates information about a property access from JavaScript
pub const PropertyCallbackInfo = opaque {
    /// Get the V8 isolate for this callback
    pub extern fn v8_PropertyCallbackInfo_GetIsolate(self: *const PropertyCallbackInfo) *Isolate;

    /// The object that has the interceptor or accessor - WebIDL's O. V8 >= 14
    /// gives a property callback no receiver (PropertyCallbackInfo::This() is
    /// gone, 24eb3c4ba35); v8_wrapper.cpp v8_PropertyCallbackInfo_Holder says
    /// why the holder is what the algorithms ask for.
    pub extern fn v8_PropertyCallbackInfo_Holder(self: *const PropertyCallbackInfo) ?*Object;

    /// The instance of the object that has the interceptor (V8's HolderV2) -
    /// WebIDL's O for an indexed [[Get]] or [[HasProperty]], the list for
    /// `heir[i]` too - by v8_Object_Instance's rule, or null when it reaches
    /// none. Makes no handle (the C++ side says why that matters).
    pub extern fn v8_PropertyCallbackInfo_HolderInstance(self: *const PropertyCallbackInfo) ?*anyopaque;

    /// Whether the return value set so far is undefined. Makes no handle.
    pub extern fn v8_PropertyCallbackInfo_ReturnValueIsUndefined(self: *const PropertyCallbackInfo) bool;

    /// A query interceptor's answer, the property's attributes: a Smi in the
    /// return slot, no handle.
    pub extern fn v8_PropertyCallbackInfo_SetReturnValueInt32(self: *const PropertyCallbackInfo, value: i32) void;

    /// A deleter interceptor's answer, what `delete` evaluates to: a
    /// boolean in the return slot, no handle.
    pub extern fn v8_PropertyCallbackInfo_SetReturnValueBool(self: *const PropertyCallbackInfo, value: bool) void;

    /// Set the return value for the getter
    pub extern fn v8_PropertyCallbackInfo_SetReturnValue(self: *const PropertyCallbackInfo, value: *Value) void;

    /// Set return value to undefined (for prototype property access)
    pub extern fn v8_PropertyCallbackInfo_SetUndefined(self: *const PropertyCallbackInfo) void;

    /// Get data associated with the accessor
    pub extern fn v8_PropertyCallbackInfo_Data(self: *const PropertyCallbackInfo) *Value;

    /// Whether a setter, definer or deleter interceptor should throw (strict
    /// mode). Only those ask: the C++ side reads the info as the
    /// PropertyCallbackInfo<Boolean> V8 >= 14 passes them, the only kind it
    /// answers for (a Value one says false in strict mode too).
    pub extern fn v8_PropertyCallbackInfo_ShouldThrowOnError(self: *const PropertyCallbackInfo) bool;

    pub fn getIsolate(self: *const PropertyCallbackInfo) callconv(hot) *Isolate {
        return v8_PropertyCallbackInfo_GetIsolate(self);
    }

    pub inline fn getHolder(self: *const PropertyCallbackInfo) ?*Object {
        return v8_PropertyCallbackInfo_Holder(self);
    }

    pub inline fn holderInstance(self: *const PropertyCallbackInfo) ?*anyopaque {
        return v8_PropertyCallbackInfo_HolderInstance(self);
    }

    pub inline fn returnValueIsUndefined(self: *const PropertyCallbackInfo) bool {
        return v8_PropertyCallbackInfo_ReturnValueIsUndefined(self);
    }

    pub inline fn setReturnValueInt32(self: *const PropertyCallbackInfo, value: i32) void {
        v8_PropertyCallbackInfo_SetReturnValueInt32(self, value);
    }

    pub inline fn setReturnValueBool(self: *const PropertyCallbackInfo, value: bool) void {
        v8_PropertyCallbackInfo_SetReturnValueBool(self, value);
    }

    pub fn setReturnValue(self: *const PropertyCallbackInfo, value: *Value) callconv(hot) void {
        v8_PropertyCallbackInfo_SetReturnValue(self, value);
    }

    pub inline fn setUndefined(self: *const PropertyCallbackInfo) void {
        v8_PropertyCallbackInfo_SetUndefined(self);
    }

    pub inline fn getData(self: *const PropertyCallbackInfo) *Value {
        return v8_PropertyCallbackInfo_Data(self);
    }

    /// Check if errors should throw (indicates strict mode)
    /// Returns true if we're in strict mode and should throw TypeError on failure
    pub inline fn shouldThrowOnError(self: *const PropertyCallbackInfo) bool {
        return v8_PropertyCallbackInfo_ShouldThrowOnError(self);
    }
};

/// Function callback signature for V8 function calls
pub const FunctionCallback = *const fn (*const FunctionCallbackInfo) callconv(.c) void;

/// Getter callback signature for V8 property access (uses Name for modern V8 API)
pub const AccessorGetterCallback = *const fn (
    property_name: *Name,
    info: *const PropertyCallbackInfo,
) callconv(.c) void;

/// Setter callback signature for V8 property modification (uses Name for modern V8 API)
pub const AccessorSetterCallback = *const fn (
    property_name: *Name,
    value: *Value,
    info: *const PropertyCallbackInfoBoolean,
) callconv(.c) void;

/// The info of a setter or definer: V8 >= 14 types it PropertyCallbackInfo<Boolean>
/// (the setter's answer is a boolean; it was <void> before, crbug 348660658).
pub const PropertyCallbackInfoBoolean = opaque {
    pub extern fn v8_PropertyCallbackInfo_Boolean_GetIsolate(self: *const PropertyCallbackInfoBoolean) *Isolate;

    /// Check if errors should throw (indicates strict mode)
    /// Returns true if we're in strict mode and should throw TypeError on failure
    pub extern fn v8_PropertyCallbackInfo_Boolean_ShouldThrowOnError(self: *const PropertyCallbackInfoBoolean) bool;

    /// The object being set or defined on (v8_PropertyCallbackInfo_Holder says why).
    pub extern fn v8_PropertyCallbackInfo_Boolean_Holder(self: *const PropertyCallbackInfoBoolean) ?*Object;

    /// A definer or setter interceptor's "return false" (WebIDL 3.9.3):
    /// Object.defineProperty's TypeError, Reflect.defineProperty's false.
    pub extern fn v8_PropertyCallbackInfo_Boolean_SetFalse(self: *const PropertyCallbackInfoBoolean) void;

    pub fn getIsolate(self: *const PropertyCallbackInfoBoolean) callconv(hot) *Isolate {
        return v8_PropertyCallbackInfo_Boolean_GetIsolate(self);
    }

    pub inline fn getHolder(self: *const PropertyCallbackInfoBoolean) ?*Object {
        return v8_PropertyCallbackInfo_Boolean_Holder(self);
    }

    pub inline fn setFalse(self: *const PropertyCallbackInfoBoolean) void {
        v8_PropertyCallbackInfo_Boolean_SetFalse(self);
    }

    /// Check if errors should throw (indicates strict mode)
    /// Returns true if we're in strict mode and should throw TypeError on failure
    pub inline fn shouldThrowOnError(self: *const PropertyCallbackInfoBoolean) bool {
        return v8_PropertyCallbackInfo_Boolean_ShouldThrowOnError(self);
    }
};

// ============================================================================
// Named Property Handler Callbacks
// ============================================================================

/// Called when JavaScript accesses a named property (e.g., obj.propertyName or obj['propertyName'])
/// Should set the return value if the property exists, or do nothing to continue the lookup chain
pub const NamedPropertyGetterCallback = *const fn (
    property: *Name,
    info: *const PropertyCallbackInfo,
) callconv(.c) Intercepted;

/// Called when JavaScript sets a named property (e.g., obj.propertyName = value)
/// Should set a return value to indicate success/failure
pub const NamedPropertySetterCallback = *const fn (
    property: *Name,
    value: *Value,
    info: *const PropertyCallbackInfo,
) callconv(.c) Intercepted;

/// Called to check if a named property exists on the object
/// Should return an integer attribute value, or do nothing if property doesn't exist
pub const NamedPropertyQueryCallback = *const fn (
    property: *Name,
    info: *const PropertyCallbackInfo,
) callconv(.c) Intercepted;

/// Called when JavaScript deletes a named property (e.g., delete obj.propertyName)
/// Should set return value to true if deletion succeeds, false if it fails
pub const NamedPropertyDeleterCallback = *const fn (
    property: *Name,
    info: *const PropertyCallbackInfo,
) callconv(.c) Intercepted;

/// Called when JavaScript enumerates object properties (e.g., for...in loop, Object.keys())
/// Should set return value to an array of property names
pub const NamedPropertyEnumeratorCallback = *const fn (
    info: *const PropertyCallbackInfo,
) callconv(.c) void;

/// Called when JavaScript accesses an indexed property (e.g., obj[0], obj[1])
/// Should set the return value if the index exists, or do nothing to continue the lookup chain
pub const IndexedPropertyGetterCallback = *const fn (
    index: u32,
    info: *const PropertyCallbackInfo,
) callconv(.c) Intercepted;

/// Indexed property setter callback with Intercepted return type
/// Called when JavaScript sets an indexed property (e.g., obj[0] = value)
/// Return Intercepted::kYes if the set was handled (or rejected with exception)
/// Return Intercepted::kNo to let V8 continue normal property setting
pub const IndexedPropertySetterCallbackIntercepted = *const fn (
    index: u32,
    value: *Value,
    info: *const PropertyCallbackInfo,
) callconv(.c) Intercepted;

// ============================================================================
// V8 API Function Declarations
// ============================================================================

// ObjectTemplate functions
pub extern fn v8_ObjectTemplate_New(isolate: *Isolate) *ObjectTemplate;
pub extern fn v8_ObjectTemplate_NewInstance(self: *ObjectTemplate, context: *Context) ?*Object;
pub extern fn v8_ObjectTemplate_SetInternalFieldCount(self: *ObjectTemplate, count: c_int) void;

// Function::NewInstance - Create object via constructor (sets up prototype chain properly)
pub extern fn v8_Function_NewInstance(function: *Function, context: *Context, argc: c_int, argv: ?[*]*Value) ?*Object;

/// Mark the object template's prototype as immutable.
/// This makes Object.setPrototypeOf(obj, newProto) throw TypeError
/// when newProto !== Object.getPrototypeOf(obj).
/// Required for WebIDL global objects (Window, WorkerGlobalScope).
pub extern fn v8_ObjectTemplate_SetImmutableProto(self: *ObjectTemplate) void;

/// Mark objects created from this template as undetectable.
/// Per ECMA-262, objects with [[IsHTMLDDA]] internal slot are "undetectable":
/// - typeof returns "undefined"
/// - == null and == undefined return true
/// - ToBoolean returns false
/// This is used for document.all (HTMLAllCollection).
/// Spec: https://tc39.es/ecma262/#sec-IsHTMLDDA-internal-slot
pub extern fn v8_ObjectTemplate_MarkAsUndetectable(self: *ObjectTemplate) void;

/// Mark the template's instances code-like ([[HostDefinedIsCodeLike]], TC39
/// Dynamic Code Brand Checks): eval/Function hand them to the code generation
/// callback as code (is_code_like). TrustedScript's instances are.
pub extern fn v8_ObjectTemplate_SetCodeLike(self: *ObjectTemplate) void;

/// Set a call-as-function handler on an ObjectTemplate.
/// This allows instances to be called like functions.
/// Required for objects marked as undetectable (like document.all).
/// The callback is invoked when instances are called with ().
pub extern fn v8_ObjectTemplate_SetCallAsFunctionHandler(
    self: *ObjectTemplate,
    callback: FunctionCallback,
    data: ?*anyopaque,
) void;

pub extern fn v8_ObjectTemplate_Set(
    self: *ObjectTemplate,
    name: *String,
    value: *Value,
) void;

/// %Symbol.iterator% as %Array.prototype.values% (non-enumerable), resolved
/// from the context each object is instantiated in.
pub extern fn v8_ObjectTemplate_SetIteratorToArrayValues(self: *ObjectTemplate) void;
pub extern fn v8_ObjectTemplate_SetValueIteratorToArrayMethods(self: *ObjectTemplate) void;

pub extern fn v8_ObjectTemplate_SetWithAttributes(
    self: *ObjectTemplate,
    name: *Name,
    value: *Value,
    attributes: c_int,
) void;

/// Set a FunctionTemplate property on the ObjectTemplate with attributes.
/// Used by GlobalTemplateRegistry to attach interface constructors to the global template.
/// This is the correct way to attach FunctionTemplates (vs SetWithAttributes which expects Values).
pub extern fn v8_ObjectTemplate_SetFunctionTemplate(
    self: *ObjectTemplate,
    name: *String,
    func_tpl: *FunctionTemplate,
    attributes: c_int,
) void;

pub extern fn v8_ObjectTemplate_SetAccessor(
    self: *ObjectTemplate,
    name: *String,
    getter: ?AccessorGetterCallback,
    setter: ?AccessorSetterCallback,
    data: ?*Value,
) void;

/// CSSOM 6.6.2's CSS property attributes: `count` accessors on `self`, the
/// i-th named names[i] (lengths[i] bytes), all sharing `getter`, the setter
/// setters[i * setter_step], each function's data the Integer first + i
/// (v8_wrapper.cpp).
pub extern fn v8_ObjectTemplate_SetIndexedAccessorProperties(
    self: *ObjectTemplate,
    names: [*]const [*]const u8,
    lengths: [*]const usize,
    first: usize,
    count: usize,
    getter: FunctionCallback,
    setters: [*]const FunctionCallback,
    setter_step: usize,
) void;

/// Set a named property handler on the ObjectTemplate
/// This intercepts all property access operations that aren't explicitly defined
pub extern fn v8_ObjectTemplate_SetNamedPropertyHandler(
    self: *ObjectTemplate,
    getter: ?NamedPropertyGetterCallback,
    setter: ?NamedPropertySetterCallback,
    query: ?NamedPropertyQueryCallback,
    deleter: ?NamedPropertyDeleterCallback,
    enumerator: ?NamedPropertyEnumeratorCallback,
    data: ?*Value,
) void;

/// Named property query callback with Intercepted return type
/// Returns Intercepted::kYes if property exists, Intercepted::kNo otherwise
pub const NamedPropertyQueryCallbackIntercepted = *const fn (
    property: *Name,
    info: *const PropertyCallbackInfo,
) callconv(.c) Intercepted;

/// Named property descriptor callback with Intercepted return type
/// Should set return value to a property descriptor object with value/writable/enumerable/configurable
/// Returns Intercepted::kYes if property exists and descriptor was set, Intercepted::kNo otherwise
pub const NamedPropertyDescriptorCallback = *const fn (
    property: *Name,
    info: *const PropertyCallbackInfo,
) callconv(.c) Intercepted;

/// V8 PropertyHandlerFlags for named property handlers
/// Must match v8-template.h PropertyHandlerFlags enum values
/// These are bit flags that can be combined (e.g., kNonMasking | kOnlyInterceptStrings = 3)
pub const PropertyHandlerFlags = enum(c_int) {
    kNone = 0,
    kNonMasking = 1, // 1 << 0 = 1 - Only intercept properties not on prototype
    kOnlyInterceptStrings = 2, // 1 << 1 = 2 - Only intercept string keys (not symbols)
    kNonMaskingAndOnlyInterceptStrings = 3, // kNonMasking | kOnlyInterceptStrings
    kHasNoSideEffect = 4, // 1 << 2 = 4
};

/// Set a named property handler with full support for legacy platform objects
/// This enables proper behavior for:
/// - obj.name (getter)
/// - Object.getOwnPropertyDescriptor(obj, name) (descriptor)
/// - Reflect.ownKeys(obj) (enumerator)
/// - 'name' in obj (query)
pub extern fn v8_ObjectTemplate_SetNamedPropertyHandlerFull(
    self: *ObjectTemplate,
    getter: ?NamedPropertyGetterCallback,
    setter: ?NamedPropertySetterCallback,
    query: ?NamedPropertyQueryCallbackIntercepted,
    deleter: ?NamedPropertyDeleterCallback,
    enumerator: ?NamedPropertyEnumeratorCallback,
    descriptor: ?NamedPropertyDescriptorCallback,
    flags: PropertyHandlerFlags,
) void;

pub const NamedPropertyDefinerCallback = *const fn (
    property: *Name,
    desc: *const PropertyDescriptor,
    info: *const PropertyCallbackInfoBoolean,
) callconv(.c) Intercepted;

pub extern fn v8_ObjectTemplate_SetNamedPropertyHandlerWithDefiner(
    self: *ObjectTemplate,
    getter: ?NamedPropertyGetterCallback,
    setter: ?NamedPropertySetterCallback,
    query: ?NamedPropertyQueryCallbackIntercepted,
    deleter: ?NamedPropertyDeleterCallback,
    enumerator: ?NamedPropertyEnumeratorCallback,
    definer: ?NamedPropertyDefinerCallback,
    descriptor: ?NamedPropertyDescriptorCallback,
    flags: PropertyHandlerFlags,
) void;

/// Set an indexed property handler on the ObjectTemplate
/// This intercepts indexed property access (e.g., obj[0], obj[1], etc.)
pub extern fn v8_ObjectTemplate_SetIndexedPropertyHandler(
    self: *ObjectTemplate,
    getter: IndexedPropertyGetterCallback,
) void;

/// Indexed property enumerator callback for Reflect.ownKeys and for...in enumeration
/// Should return an array of indices that exist on the object
pub const IndexedPropertyEnumeratorCallback = *const fn (
    info: *const PropertyCallbackInfo,
) callconv(.c) void;

/// V8's v8::Intercepted, which every interceptor callback returns by value:
/// kNo = not intercepted, V8 continues the ordinary lookup; kYes = intercepted,
/// the return value (or the exception) is the answer. V8's own definition at
/// 15.7 (include/v8-template.h): `enum class Intercepted : uint32_t { kNo = 1,
/// kYes = 0 }` - V8 8f35dec9947 (2026-01-30) changed it from 13.1's
/// `uint8_t { kNo = 0, kYes = 1 }` so that kNo is the IC's
/// kNotInterceptedSentinel. With 13.1's values every "not mine" read as
/// "intercepted, undefined" (`new Document().implementation` was undefined
/// behind Document's masking named interceptor). Pinned against V8's by
/// v8_Intercepted_Value / _Size (tests/v8/v8up_interceptor_contract_test.zig).
pub const Intercepted = enum(u32) {
    kNo = 1,
    kYes = 0,
};

/// V8's own v8::Intercepted: the value of kYes (`yes`) or kNo, and the enum's
/// size - the pin for `Intercepted` above (v8_wrapper.cpp).
pub extern fn v8_Intercepted_Value(yes: bool) u32;
pub extern fn v8_Intercepted_Size() usize;

/// Indexed property query callback for Object.getOwnPropertyDescriptor attribute queries
/// Should return property attributes (None=0, ReadOnly=1, DontEnum=2, DontDelete=4)
/// Return value via info.GetReturnValue().Set(v8::Integer::New(isolate, attributes))
/// Returns Intercepted::kYes if property exists, Intercepted::kNo otherwise
pub const IndexedPropertyQueryCallback = *const fn (
    index: u32,
    info: *const PropertyCallbackInfo,
) callconv(.c) Intercepted;

/// Indexed property descriptor callback for Object.getOwnPropertyDescriptor
/// Should set return value to a property descriptor object with value/writable/enumerable/configurable
/// Returns Intercepted::kYes if property exists and descriptor was set, Intercepted::kNo otherwise
pub const IndexedPropertyDescriptorCallback = *const fn (
    index: u32,
    info: *const PropertyCallbackInfo,
) callconv(.c) Intercepted;

/// Set an indexed property handler with enumerator support on the ObjectTemplate
/// This intercepts indexed property access and enables Reflect.ownKeys enumeration
pub extern fn v8_ObjectTemplate_SetIndexedPropertyHandlerWithEnumerator(
    self: *ObjectTemplate,
    getter: IndexedPropertyGetterCallback,
    enumerator: IndexedPropertyEnumeratorCallback,
) void;

/// Set an indexed property handler with full support (getter, setter, query, enumerator, descriptor)
/// This enables proper behavior for:
/// - obj[index] (getter)
/// - obj[index] = value (setter - throws TypeError in strict mode if read-only)
/// - Object.getOwnPropertyDescriptor(obj, index) (descriptor)
/// - Reflect.ownKeys(obj) (enumerator)
/// - 'index' in obj (query)
pub extern fn v8_ObjectTemplate_SetIndexedPropertyHandlerFull(
    self: *ObjectTemplate,
    getter: IndexedPropertyGetterCallback,
    setter: ?IndexedPropertySetterCallbackIntercepted,
    query: ?IndexedPropertyQueryCallback,
    enumerator: ?IndexedPropertyEnumeratorCallback,
    descriptor: ?IndexedPropertyDescriptorCallback,
) void;

/// V8 PropertyDescriptor - represents a property descriptor from Object.defineProperty
/// This is an opaque type; use helper functions to extract fields
pub const PropertyDescriptor = opaque {};

/// Indexed property definer callback for Object.defineProperty() interception
/// This handles [[DefineOwnProperty]] per WebIDL spec
/// Returns Intercepted::kYes if the define was handled, Intercepted::kNo otherwise
pub const IndexedPropertyDefinerCallback = *const fn (
    index: u32,
    desc: *const PropertyDescriptor,
    info: *const PropertyCallbackInfoBoolean,
) callconv(.c) Intercepted;

/// Check if PropertyDescriptor is an accessor descriptor (has get or set)
pub extern fn v8_PropertyDescriptor_IsAccessorDescriptor(desc: *const PropertyDescriptor) bool;

/// Check if PropertyDescriptor is a data descriptor (has value)
pub extern fn v8_PropertyDescriptor_IsDataDescriptor(desc: *const PropertyDescriptor) bool;

/// Get the value from a data PropertyDescriptor (returns null if not present)
pub extern fn v8_PropertyDescriptor_GetValue(desc: *const PropertyDescriptor) ?*Value;

/// Check if PropertyDescriptor has a configurable field specified
pub extern fn v8_PropertyDescriptor_HasConfigurable(desc: *const PropertyDescriptor) bool;

/// Get the configurable value from PropertyDescriptor (only valid if HasConfigurable returns true)
pub extern fn v8_PropertyDescriptor_Configurable(desc: *const PropertyDescriptor) bool;

/// Check if PropertyDescriptor has an enumerable field specified
pub extern fn v8_PropertyDescriptor_HasEnumerable(desc: *const PropertyDescriptor) bool;

/// Get the enumerable value from PropertyDescriptor (only valid if HasEnumerable returns true)
pub extern fn v8_PropertyDescriptor_Enumerable(desc: *const PropertyDescriptor) bool;

/// Check if PropertyDescriptor has a writable field specified
pub extern fn v8_PropertyDescriptor_HasWritable(desc: *const PropertyDescriptor) bool;

/// Get the writable value from PropertyDescriptor (only valid if HasWritable returns true)
pub extern fn v8_PropertyDescriptor_Writable(desc: *const PropertyDescriptor) bool;

/// Set indexed property handler with definer support for [[DefineOwnProperty]]
/// This enables proper behavior for:
/// - obj[index] (getter)
/// - obj[index] = value (setter) - throws TypeError in strict mode if no setter defined
/// - Object.defineProperty(obj, index, desc) (definer) - handles [[DefineOwnProperty]]
/// - Object.getOwnPropertyDescriptor(obj, index) (descriptor)
/// - Reflect.ownKeys(obj) (enumerator)
/// - 'index' in obj (query)
pub extern fn v8_ObjectTemplate_SetIndexedPropertyHandlerWithDefiner(
    self: *ObjectTemplate,
    getter: IndexedPropertyGetterCallback,
    setter: ?IndexedPropertySetterCallbackIntercepted,
    query: ?IndexedPropertyQueryCallback,
    deleter: ?IndexedPropertyDeleterCallback,
    enumerator: ?IndexedPropertyEnumeratorCallback,
    definer: ?IndexedPropertyDefinerCallback,
    descriptor: ?IndexedPropertyDescriptorCallback,
) void;

/// `v8_ObjectTemplate_SetIndexedPropertyHandlerWithDefiner` of a list, with what list_arrays.zig answers.
pub extern fn v8_ObjectTemplate_SetIndexedPropertyHandlerOfList(
    self: *ObjectTemplate,
    getter: IndexedPropertyGetterCallback,
    setter: ?IndexedPropertySetterCallbackIntercepted,
    query: ?IndexedPropertyQueryCallback,
    deleter: ?IndexedPropertyDeleterCallback,
    enumerator: ?IndexedPropertyEnumeratorCallback,
    definer: ?IndexedPropertyDefinerCallback,
    descriptor: ?IndexedPropertyDescriptorCallback,
    index_of: ?IndexedPropertyIndexOfCallback,
    iterable_to_list: ?IndexedPropertyIterableToListCallback,
) void;

/// v8::IndexedPropertyIndexOfCallback: the first index in `[start, end)` whose property is `value`, or 2^32 - 1; `length` comes as
/// what script read and goes as how many properties the object answered for.
pub const IndexedPropertyIndexOfCallback = *const fn (value: *const Value, start: u32, end: u32, length: *u32, info: *const PropertyCallbackInfo) callconv(.c) u32;

/// v8::IndexedPropertyIterableToListCallback: returns an Array of all the object's indexed properties, or throws.
pub const IndexedPropertyIterableToListCallback = *const fn (info: *const PropertyCallbackInfo) callconv(.c) void;

/// The return value is an Array of the call's realm with the `length` items of the holder; of as many as its `length` says for
/// `length` -1. `wrappers` names where the wrappers of items from an index on are, at most `room` of them, and stops before one it
/// has none for: that item is read as script reads it. It may make the first one's, and names that one alone then.
pub extern fn v8_PropertyCallbackInfo_ReturnList(
    info: *const PropertyCallbackInfo,
    length: i64,
    wrappers: ?*const fn (info: *const PropertyCallbackInfo, from: u32, places: [*]*const anyopaque, room: u32) callconv(.c) u32,
) void;

/// Called for `delete obj[index]` (WebIDL 3.9.4 [[Delete]] step 1): sets a
/// boolean return value (setReturnValueBool) and answers kYes, or kNo for an
/// ordinary delete.
pub const IndexedPropertyDeleterCallback = *const fn (
    index: u32,
    info: *const PropertyCallbackInfo,
) callconv(.c) Intercepted;

/// WebIDL 3.9.7 named property visibility algorithm steps 2 and 4-5, for an
/// interceptor's holder (O): bit 0 - O has a real own property named
/// `units` (UTF-16, `count` code units); bit 1 - a prototype on its chain
/// does. Interceptors' properties count for neither.
pub extern fn v8_LegacyPlatformObject_NamedPropertyState(info: *const anyopaque, units: [*]const u16, count: c_int) u8;

// ============================================================================
// OLD API REMOVED - See unified API below
// ============================================================================

// ============================================================================
// Unified V8 C API - MixedCase Naming Convention
// All functions use Global<T>* handles for cross-scope persistence
// ============================================================================

// Platform initialization

/// v8_Platform_Start's answer.
pub const PlatformStart = enum(c_int) {
    /// v8_Platform_Dispose ran: V8 cannot start again in this process.
    disposed = -2,
    /// V8 had started with other flags, which stay in effect: the caller's
    /// are NOT, since V8's flags freeze when it starts. The caller reports it.
    started_with_other_flags = -1,
    /// V8 had started, with the caller's flags, or the caller named none.
    already_started = 0,
    /// This call started V8, with the caller's flags applied first.
    started_now = 1,
};

/// Start V8 - `flags` (null: none), ICU's default locale (the platform's
/// preferred language: snapshot_loader.icuDefaultLocale), then its platform
/// - unless it has started: exactly once per process, from any thread, by
/// whichever caller is first. A caller that comes while the start is under
/// way waits for it, so every caller returns with V8 started. V8 itself
/// FATALs on a second or concurrent start (13.1.203 src/init/v8.cc
/// AdvanceStartupState). The locale is a fact of every start, never a
/// caller's choice: ICU's default is the process's (v8_wrapper.cpp
/// setIcuDefaultLocale). The platform is asked only while V8 has not
/// started: once it has, the C side only compares the flags and ignores the
/// locale (and every v8_Isolate_New comes here).
pub fn v8_Platform_Start(flags: ?[*:0]const u8) PlatformStart {
    if (v8_Platform_IsInitialized()) return v8_Platform_StartWithDefaultLocale(flags, null);
    var tag: snapshot_loader.LocaleTag = undefined;
    return v8_Platform_StartWithDefaultLocale(flags, snapshot_loader.icuDefaultLocale(&tag));
}
/// v8_Platform_Start's C side: `default_locale` is a BCP 47 tag, null for
/// ICU's own default.
extern fn v8_Platform_StartWithDefaultLocale(flags: ?[*:0]const u8, default_locale: ?[*:0]const u8) PlatformStart;
/// The engine protocol's initializeBeforeThreadCreation: V8's platform -
/// and the memory protection key of its thread isolation - made on the
/// calling thread, first in a process's main, before it creates any thread;
/// V8 starts later (v8_Platform_Start). Nothing once a platform exists.
pub extern fn v8_Platform_InitializeBeforeThreadCreation() void;
/// The engine protocol's holdThreads: V8's worker threads take nothing while `held`,
/// and none is made.
pub extern fn v8_Platform_HoldWorkers(held: bool) void;
/// engine.EngineOptions.most_threads. Nothing once V8 has started.
pub extern fn v8_Platform_LimitWorkers(most: u32) void;
/// tests/v8 only: whether one of V8's worker threads has asked for the rate of the processor's clock.
pub extern fn v8_test_Platform_ClockRateAsked() bool;
/// tests/v8 only: keeps every worker thread of V8's busy, as other work of the machine may, until they are freed. The caller frees them.
pub extern fn v8_test_Platform_OccupyWorkers() *OccupiedWorkers;
pub extern fn v8_test_Platform_FreeWorkers(all: *OccupiedWorkers) void;
pub const OccupiedWorkers = opaque {};
/// tests/v8 only: how many jobs and tasks V8's worker threads have been given since the process began.
pub extern fn v8_test_Platform_GivenToWorkers() usize;
/// tests/v8 only: how much waits for the first of V8's worker threads.
pub extern fn v8_test_Platform_WaitingForWorkers() usize;
/// `isolate`, the current one, has its random number generator from here on, and
/// whether it had none before (engine.agentCopied).
pub extern fn v8_Isolate_MakeRandomNumbers(isolate: *Isolate) bool;
/// Whether V8 runs, or will run, with thread isolation: only on a platform
/// made by v8_Platform_InitializeBeforeThreadCreation, where libplatform
/// could allocate a memory protection key (x86-64 Linux with PKU).
pub extern fn v8_Platform_HasThreadIsolation() bool;
/// The flags V8's start applied ("" for none), or null before it started.
/// Lives as long as the process.
pub extern fn v8_Platform_StartFlags() ?[*:0]const u8;
/// V8 started the way a process starts it, unless something has started it
/// (startForIsolate, below).
pub fn v8_Platform_Initialize() void {
    _ = startForIsolate();
}
pub extern fn v8_Platform_Dispose() void;

/// Set V8 command-line flags from a string
///
/// Must be called BEFORE V8 starts for flags to take effect; after, V8
/// refuses them fatally. Prefer v8_Platform_Start(flags), which sets them as
/// part of the start, so no other thread's start can come between.
/// Example: "--hash-seed=0" for deterministic hashing (helps with snapshots)
pub extern fn v8_SetFlagsFromString(flags: [*:0]const u8) void;
/// How many times v8_SetFlagsFromString has set flags in this process (a
/// start's own flags are not counted). Diagnostics only.
pub extern fn v8_Platform_FlagWrites() i64;
/// v8::V8::GetVersion: the linked V8's version ("13.1.203.24"), a static
/// string V8 owns - never freed.
pub extern fn v8_V8_GetVersion() [*:0]const u8;

// Isolate management

/// The C entries that make an isolate. Every caller reaches them through
/// v8_Isolate_New and v8_Isolate_NewFromSnapshot below, which start V8
/// first.
const isolate_entries = struct {
    extern fn v8_Isolate_New() ?*Isolate;
    extern fn v8_Isolate_NewFromSnapshot(snapshot_data: [*]const u8, snapshot_size: c_int, external_references: ?[*]const isize) ?*Isolate;
    extern fn v8_Isolate_NewWithOptions(options: ?*const IsolateOptions) ?*Isolate;
    extern fn v8_Isolate_NewFromSnapshotWithOptions(snapshot_data: [*]const u8, snapshot_size: c_int, external_references: ?[*]const isize, options: ?*const IsolateOptions) ?*Isolate;
};

/// What an agent asks of its isolate before it initializes (v8_wrapper.cpp
/// CraneIsolateOptions): engine.AgentOptions.random_seed and .clock, and the
/// build's limit for the young generation (young_generation.zig). The
/// default - nothing seeded, no clock, no ceiling - is an isolate exactly as
/// v8_Isolate_New makes one.
pub const IsolateOptions = extern struct {
    /// Whether `random_seed` seeds the isolate's random number generator,
    /// and so each context's Math.random (craneEntropySource).
    seeded: bool = false,
    random_seed: u64 = 0,
    /// The host's wall clock Date reads in this isolate (ns since the
    /// epoch); null: V8's platform's. `clock_context` is BORROWED until the
    /// isolate is disposed.
    clock_context: ?*anyopaque = null,
    clock_wall_now: ?*const fn (context: ?*anyopaque) callconv(.c) i64 = null,
    /// The isolate's ResourceConstraints max_young_generation_size_in_bytes
    /// (young_generation.zig computes it from the build's limit,
    /// -Dv8-young-generation-mb); 0: none, V8's own ceiling.
    max_young_generation_bytes: usize = 0,
    /// The isolate's ResourceConstraints max_old_generation_size_in_bytes:
    /// the agent's memory limit (engine.AgentOptions.memory_limit; GH #418);
    /// 0: none, V8's own ceiling.
    max_old_generation_bytes: usize = 0,
};

/// v8_Isolate_New, with `options` applied before the isolate initializes.
/// OWNED: v8_Isolate_Dispose.
pub fn v8_Isolate_NewWithOptions(options: *const IsolateOptions) ?*Isolate {
    if (!startForIsolate()) return null;
    return isolate_entries.v8_Isolate_NewWithOptions(options);
}

/// v8_Isolate_NewFromSnapshot, with `options` applied before the isolate
/// initializes. `snapshot_data` BORROWED until the isolate is disposed, as
/// there. OWNED: v8_Isolate_Dispose.
pub fn v8_Isolate_NewFromSnapshotWithOptions(
    snapshot_data: [*]const u8,
    snapshot_size: c_int,
    external_references: ?[*]const isize,
    options: *const IsolateOptions,
) ?*Isolate {
    if (!startForIsolate()) return null;
    return isolate_entries.v8_Isolate_NewFromSnapshotWithOptions(snapshot_data, snapshot_size, external_references, options);
}

/// V8 started the way a process starts it - with the runtime flags,
/// snapshot_loader.RUNTIME_V8_FLAGS, as engine.initializeEngine applies
/// them - for a caller that makes an isolate before anything started V8: a
/// test, a tool. A later initializeEngine then finds the flags it asks for,
/// and which flags a test runs with does not depend on which test made its
/// process's first isolate. When V8 has started, with whatever flags,
/// nothing is done: this caller needs an isolate, not particular flags.
/// False only once V8 was disposed.
fn startForIsolate() bool {
    return v8_Platform_Start(snapshot_loader.RUNTIME_V8_FLAGS) != .disposed;
}

/// A new isolate, V8 started first if nothing has started it
/// (startForIsolate). OWNED: v8_Isolate_Dispose.
pub fn v8_Isolate_New() ?*Isolate {
    if (!startForIsolate()) return null;
    return isolate_entries.v8_Isolate_New();
}
pub extern fn v8_Isolate_Dispose(isolate: *Isolate) void;

/// What the process's live isolates' read-only heap came from, as seen by an
/// isolate that would restore `blob` (null: V8's built-in snapshot). V8 keeps
/// ONE read-only heap per process, made by the first live isolate from its
/// snapshot (v8_wrapper.cpp, g_read_only_heap): a restore from a blob that did
/// not make it is refused (v8_Isolate_NewFromSnapshot answers null).
pub const ReadOnlyHeapOrigin = enum(c_int) {
    /// No isolate is alive: the next one makes the heap.
    none = 0,
    /// From the same snapshot.
    same = 1,
    /// From V8's built-in snapshot, and `blob` is Crane's.
    builtin = 2,
    /// From another blob than `blob` (Crane's, when `blob` is null).
    other_blob = 3,
    _,
};
extern fn v8_Process_ReadOnlyHeapOrigin(blob: ?[*]const u8, blob_size: c_int) c_int;
/// The origin of the live isolates' read-only heap for `blob`: for a
/// message, and for tests - another thread may change it at once.
pub fn readOnlyHeapOrigin(blob: ?[]const u8) ReadOnlyHeapOrigin {
    return @fromBackingInt(@intCast(v8_Process_ReadOnlyHeapOrigin(if (blob) |b| b.ptr else null, if (blob) |b| @intCast(b.len) else 0)));
}
/// How many isolates made through these entries are alive in the process,
/// for tests that must make the process's first isolate.
pub extern fn v8_Process_LiveIsolates() usize;
/// Whether `isolate` was restored from a snapshot (v8_Isolate_NewFromSnapshot).
pub extern fn v8_Isolate_IsFromSnapshot(isolate: *Isolate) bool;
/// Isolate::GetDataFromSnapshotOnce<FunctionTemplate>(index): the template
/// the snapshot generator attached at `index`
/// (`v8_SnapshotCreator_AddFunctionTemplate`), OWNED - or null when the blob
/// has none there, or it was taken already (V8 forgets it once taken). On
/// the isolate's thread; enters the isolate itself.
pub extern fn v8_Isolate_TakeFunctionTemplateFromSnapshot(isolate: *Isolate, index: usize) ?*FunctionTemplate;
/// The bytes V8 restores `isolate` from (its StartupData's data) and their
/// size; null, size 0, for an isolate made afresh. For tests.
pub extern fn v8_Isolate_SnapshotBlob(isolate: *Isolate, out_size: *usize) ?[*]const u8;
/// How many of `isolate`'s JSON (and default-export) modules wait for
/// evaluation - the adapter's per-isolate record holds their parsed values
/// until then. For tests.
pub extern fn v8_Isolate_PendingSyntheticModuleCount(isolate: *Isolate) usize;
/// `isolate`'s null, BORROWED for the isolate's life (its record keeps it):
/// never disposed by the caller. Null for the snapshot creator's isolate.
pub extern fn v8_Isolate_BorrowedNull(isolate: *Isolate) ?*Value;
pub extern fn v8_Isolate_Enter(isolate: *Isolate) void;
pub extern fn v8_Isolate_Exit(isolate: *Isolate) void;
pub extern fn v8_Isolate_GetCurrentContext(isolate: *Isolate) ?*Context;
pub extern fn v8_Isolate_GetEnteredOrMicrotaskContext(isolate: *Isolate) ?*Context;
pub extern fn v8_Isolate_GetCurrent() ?*Isolate;

/// V8's own heap accounting, for telling a leak apart from an unreturned
/// reservation. See the C++ side for why resident memory alone cannot.
/// Live `Global<String>` handles: created minus disposed.
///
/// Each is a C++ heap allocation plus a slot in V8's global handle table, which
/// sits OUTSIDE `used_heap_size` - so leaking them is invisible to
/// `GetHeapStatistics` and plainly visible in RSS.
pub extern fn v8_Debug_LiveStringGlobals() i64;

/// Live `Global<Context>` handles: created by `v8_Isolate_GetCurrentContext`
/// minus disposed. Flat across a create/discard loop means contexts are not
/// leaking per element, whatever the cumulative creation count says.
pub extern fn v8_Debug_LiveContextGlobals() i64;

/// Live `Global<Object>` handles from the per-element entry points.
pub extern fn v8_Debug_LiveObjectGlobals() i64;

/// Live weak-arm records: `v8_Global_SetWeak` calls minus arms ended.
///
/// Each record holds a raw pointer to the `Global<T>` it was armed on, so it
/// must not outlive that handle - the arm ends at `v8_Global_ClearWeak` or at
/// the handle's disposal, whichever comes first. This counter is what makes that
/// rule checkable; see `tests/v8/weak_callback_ownership_test.zig`.
pub extern fn v8_Debug_LiveWeakCallbackData() i64;

/// Per-entry-point Global<Object> creation counts, indexed 0..5.
pub extern fn v8_Debug_ObjSrc(i: c_int) i64;

/// Every `Global<T>` handed to Zig, CUMULATIVE creations - not a live count.
/// 139 of the 158 allocation sites funnel through `trackHandle`, so this covers
/// nearly all of them. Read it as a rate: N per element on a create-and-discard
/// loop is N leaked per element.
///
/// Always 0 unless the wrapper is built with -DCRANE_TRACK_GLOBALS=1, and only
/// gc_bench is. A test asserting that nothing leaked wants
/// `v8_Isolate_GetGlobalHandleBytes`, which every build has.
pub extern fn v8_Debug_CreatedGlobals() i64;

pub extern fn v8_Isolate_GetHeapUsage(
    isolate: *Isolate,
    used: ?*usize,
    total: ?*usize,
    external: ?*usize,
) void;
/// `isolate`'s full collections so far (mark-compacts), their longest pause
/// and the 95th percentile of the most recent 1,024, in microseconds - a pause
/// being the GC prologue to the GC epilogue (v8_wrapper.cpp GCPauses). All 0
/// for a null isolate or one the adapter did not make. In every build.
pub extern fn v8_Debug_FullGCPauses(isolate: ?*Isolate, count: *u64, max_us: *u64, p95_us: *u64) void;
/// Those of `isolate`'s full collections that V8 began by the clock, for a page
/// that allocates little (v8_wrapper.cpp isMemoryReducer). 0 but in the builds
/// that test Crane.
pub extern fn v8_Debug_FullGCsByTheClock(isolate: ?*Isolate) u64;
/// `isolate`'s young-generation collections so far - scavenges and minor
/// mark-sweeps, counted at their prologue (v8_wrapper.cpp GCPauses::
/// minor_count). 0 for a null isolate or one the adapter did not make.
pub extern fn v8_Debug_MinorGCCount(isolate: ?*Isolate) u64;
/// Which collection of `isolate`'s was the last to begin, a young or a full
/// one: 0 before the first. On the isolate's thread.
pub extern fn v8_Isolate_CollectionSerial(isolate: *Isolate) u32;
/// The reactions `isolate` made as one function over an instance of its
/// reaction holder template (v8_Promise_React, lane str652): the tests'
/// engaged count. 0 for a null
/// isolate or one the adapter did not make.
pub extern fn v8_Debug_ReactionCallables(isolate: ?*Isolate) u64;
/// The dictionaries `isolate` made from a cached template
/// (v8_Object_NewDictionary, lane str652): the tests' engaged count. 0 for a
/// null isolate or one the adapter did not make.
pub extern fn v8_Debug_DictionaryTemplateObjects(isolate: ?*Isolate) u64;
/// The global handles V8 counts for `isolate` in a place of its own (GitHub
/// #802): v8_wrapper.cpp countHandlesApart. For tests.
pub extern fn v8_Debug_GlobalHandleCounter(isolate: *Isolate) c_int;
/// B1b's engaged counts (lane str652): the reaction functions `isolate` made,
/// the reactions that re-armed a pooled one, the pooled holders let go.
pub extern fn v8_Debug_ReactionFunctionsMade(isolate: ?*Isolate) u64;
pub extern fn v8_Debug_ReactionsRearmed(isolate: ?*Isolate) u64;
pub extern fn v8_Debug_ReactionPoolReleased(isolate: ?*Isolate) u64;
/// The pooled holders `isolate`'s realms keep now (B1b): at most
/// realm_finalizers.ReactionPool.cap a live realm, none of an ended realm's.
pub extern fn v8_Debug_ReactionPoolLive(isolate: ?*Isolate) u64;

/// One member's value for v8_Object_NewDictionary (v8_wrapper.cpp
/// CraneDictionaryValue): `kind` 0 undefined, 1 null, 2 boolean, 3 number, 4
/// `handle` (BORROWED).
pub const DictionaryValue = extern struct {
    kind: u32,
    boolean: u32 = 0,
    number: f64 = 0,
    handle: ?*Value = null,
};

/// One member's name, UTF-8 (v8_wrapper.cpp CraneDictionaryName).
pub const DictionaryName = extern struct {
    ptr: [*]const u8,
    len: usize,
};

/// WebIDL 3.2.17 for a dictionary whose present members are `names` with
/// `values`, in `context`, from the isolate's DictionaryTemplate for that
/// name list (lane str652): a new Global the caller owns, or null when the
/// list is not one it takes (more than 8 names, a repeated, empty, long or
/// index-like name) or the isolate keeps templates for 64 lists already -
/// the caller's generic path then makes it.
pub extern fn v8_Object_NewDictionary(context: *Context, names: [*]const DictionaryName, count: usize, values: [*]const DictionaryValue) ?*Value;
/// A dictionary's names, made once from the binding's constant for them
/// (engine.DictionaryShape; v8_wrapper.cpp CraneDictionaryShape).
pub const DictionaryShape = @import("engine").DictionaryShape;
/// A new promise of `context` in a cell of `isolate`'s hold slab
/// (engine.HeldPromise), which is returned, and in `promise`, a Global the
/// caller owns. Null when V8 could not make it (it is terminating).
pub extern fn v8_HeldPromise_New(isolate: *Isolate, context: *Context, promise: *?*Value) ?*anyopaque;
/// The promise in `hold` resolved with a new object of `context`, its realm:
/// `shape`'s members with `values`. The hold is over as this begins, whatever
/// it answers; false when V8 is terminating. A hold the collector emptied has
/// nothing to resolve.
pub extern fn v8_HeldPromise_ResolveWithDictionary(isolate: *Isolate, hold: *anyopaque, context: *Context, shape: *const DictionaryShape, values: [*]const DictionaryValue) bool;
/// `hold`'s promise as a Global the caller owns, and the hold over; null when
/// the collector had emptied it.
pub extern fn v8_HeldPromise_Take(isolate: *Isolate, hold: *anyopaque) ?*PromiseResolver;
/// A new promise of `context` resolved with such an object, a Global the
/// caller owns; null when V8 is terminating.
pub extern fn v8_Promise_ResolvedWithDictionary(isolate: *Isolate, context: *Context, shape: *const DictionaryShape, values: [*]const DictionaryValue) ?*Value;
/// `isolate`'s node anchors and where its full collections' atomic pauses go
/// (v8_wrapper.cpp GCPhaseStats); mirrors CraneNodeAnchorStats. Each `_max`
/// is the largest of one full collection so far.
pub const NodeAnchorStats = extern struct {
    /// Node anchors that name a node: their wrapper may live.
    registered: u64 = 0,
    /// Anchors whose wrapper a scavenge dropped, of a node or of any other
    /// platform object, waiting for the next wrap of their kind.
    dropped_waiting: u64 = 0,
    /// Anchors made on the C++ heap so far, and wraps that took one whose
    /// wrapper a scavenge had dropped instead.
    made: u64 = 0,
    reused: u64 = 0,
    /// Node wrappers made in one entry (v8_NodeWrapper_MakePlain) so far,
    /// and other platform objects' (v8_PlatformWrapper_MakePlain).
    plain_node_wraps: u64 = 0,
    plain_object_wraps: u64 = 0,
    /// Those of them freed without their destruction chain
    /// (wrapper_cache.zig `endsPlainly`).
    plain_object_ends: u64 = 0,
    plain_object_runs: u64 = 0,
    /// Wrappers of nodes that got a handle of V8's (young_nodes.zig), in the
    /// builds that test.
    node_handles: u64 = 0,
    /// Those that were made and linked by calls of V8's, and not in one step,
    /// in the builds that test.
    node_wraps_here: u64 = 0,
    /// The anchors' weak processing (NodeWrapperRegistry::ProcessWeak): its
    /// walk over the slots, and the slots.
    weak_ns_max: u64 = 0,
    weak_slots_max: u64 = 0,
    /// The atomic pause's phases as V8 reports them (metrics::Recorder's
    /// GarbageCollectionFullCycle): the whole heap's, then the C++ heap's.
    /// gc_bench's build only (v8_wrapper.cpp CRANE_GC_PHASE_METRICS); 0 in
    /// every other.
    atomic_us_max: i64 = 0,
    atomic_mark_us_max: i64 = 0,
    atomic_weak_us_max: i64 = 0,
    atomic_compact_us_max: i64 = 0,
    atomic_sweep_us_max: i64 = 0,
    cpp_us_max: i64 = 0,
    cpp_mark_us_max: i64 = 0,
    cpp_weak_us_max: i64 = 0,
    cpp_compact_us_max: i64 = 0,
    cpp_sweep_us_max: i64 = 0,
};
/// All 0 for a null isolate or one the adapter did not make. On the
/// isolate's thread.
pub extern fn v8_Debug_NodeAnchorStats(isolate: ?*Isolate, out: *NodeAnchorStats) void;
/// The bytes V8 holds as external memory for the CppHeapPointerTable entries
/// of node wrappers dropped since the last full collection began: 8 a
/// wrapper, reported at the agent's drain and taken back in a full
/// collection's prologue (v8_wrapper.cpp `reportDroppedTableEntries`). 0 for
/// a null isolate or one the adapter did not make.
pub extern fn v8_Debug_NodeWrapperTableBytes(isolate: ?*Isolate) u64;
/// Bytes of V8's global handle table in use - every live `Global<T>`, counted
/// by V8 and updated as each is created or reset. In every build: the measure
/// for a test asserting that an operation leaves no handle behind.
pub extern fn v8_Isolate_GetGlobalHandleBytes(isolate: *Isolate) usize;

/// The bytes of every block V8's global handle table holds for `isolate`, in
/// use or not: it never falls while the isolate lives (V8 frees a block only
/// with the table), so it is the most Globals alive at one moment so far, to
/// the next block of 256.
pub extern fn v8_Isolate_GetGlobalHandleCapacityBytes(isolate: *Isolate) usize;
/// Whether `isolate` has a C++ heap (cppgc): every isolate v8_wrapper.cpp
/// makes has one (the wrapper redesign's P3, IsolateData::cpp_heap).
pub extern fn v8_Isolate_HasCppHeap(isolate: *Isolate) bool;
/// The bytes of the objects on `isolate`'s C++ heap (its allocated object
/// size, read from counters - nothing is swept); 0 with no heap. The
/// diagnostics tier's `cpp_heap_used_bytes`.
pub extern fn v8_Isolate_CppHeapUsedBytes(isolate: *Isolate) usize;
/// `sizeof(cppgc::Member<T>)` as v8_wrapper.cpp is compiled: 4 with the
/// archive's CPPGC_POINTER_COMPRESSION. For tests/v8/cpp_heap_test.zig.
pub extern fn v8_test_CppgcMemberSize() usize;
/// How many C++ heaps the process has alive (cppgc's heap registry; each
/// heap registers when made and unregisters when freed). TEST-ONLY, and a
/// V8-INTERNAL read: cppgc::internal::HeapRegistry::GetRegisteredHeapsForTesting,
/// exported by the archive but not in include/, declared in v8_wrapper.cpp as
/// 13.1.203's src/heap/cppgc/process-heap.h has it - pinned to that version
/// (IsolateData::cpp_heap's static_assert). Unlocked, for a test that has its
/// process to itself (build.zig v8_alone).
pub extern fn v8_test_CppgcLiveHeaps() usize;
/// tests/v8/cpp_heap_test.zig's probe on an isolate's C++ heap: a holder
/// rooted by a cppgc::Persistent holding a leaf through a cppgc::Member
/// (v8_wrapper.cpp says what it answers).
pub const CppHeapProbe = opaque {};
/// What the probe saw; mirrors v8_wrapper.cpp's CraneCppHeapProbeState.
pub const CppHeapProbeState = extern struct {
    holder_alive: bool,
    leaf_alive: bool,
    /// The holder's Member reads back the leaf it was given.
    member_matches: bool,
    /// The holder's Trace calls; those on another thread than the probe's;
    /// those outside a mark-compact's GC prologue..epilogue.
    traces: u32,
    traces_off_thread: u32,
    traces_outside_pause: u32,
};
/// The probe, made on the agent's thread with its isolate entered; null when
/// the isolate has no C++ heap. OWNED: v8_test_CppHeapProbe_Delete, before
/// the agent ends.
pub extern fn v8_test_CppHeapProbe_New(isolate: *Isolate) ?*CppHeapProbe;
/// A full collection of the probe's isolate, with no conservative stack scan.
pub extern fn v8_test_CppHeapProbe_Collect(probe: *CppHeapProbe) void;
/// The holder is rooted no more.
pub extern fn v8_test_CppHeapProbe_DropRoot(probe: *CppHeapProbe) void;
pub extern fn v8_test_CppHeapProbe_State(probe: *CppHeapProbe, out: *CppHeapProbeState) void;
pub extern fn v8_test_CppHeapProbe_Delete(probe: *CppHeapProbe) void;
/// Native contexts alive in the heap, and how many of those V8 counts as
/// detached. A page whose contexts outlive it shows here exactly.
pub extern fn v8_Isolate_GetContextCounts(
    isolate: *Isolate,
    native_contexts: ?*usize,
    detached_contexts: ?*usize,
) void;
pub extern fn v8_Isolate_ThrowException(isolate: *Isolate, exception: *Value) void;
/// `v8_Isolate_ThrowException` of an exception that was made for it a moment ago, by a member that a script called: its own `stack` says
/// where it was thrown, and V8 makes no message that says it again.
pub extern fn v8_Isolate_ThrowMade(isolate: *Isolate, exception: *Value) void;
/// A v8::ExternalMemoryAccounter: one agent's report of the host memory its
/// objects keep alive (external_memory.zig), on the C++ heap. Made with
/// `_New`, moved with `_Update`, ended with `_Delete` (which takes back what
/// is still reported).
pub const ExternalMemoryAccounter = opaque {};
pub extern fn v8_ExternalMemoryAccounter_New() ?*ExternalMemoryAccounter;
/// ExternalMemoryAccounter::Update: the external memory the isolate's
/// objects keep alive changed by `change_in_bytes`. A rise past V8's
/// re-check step checks its allocation limits and may start incremental
/// marking, or collect, before it returns (V8 15.7 Heap::UpdateExternalMemory);
/// a fall never does. On the isolate's thread, with it entered.
pub extern fn v8_ExternalMemoryAccounter_Update(accounter: *ExternalMemoryAccounter, isolate: *Isolate, change_in_bytes: i64) void;
/// `v8_ExternalMemoryAccounter_Update` with NO drain of the agent's
/// finalizer queue after it: the report inside a callback (lane mem1;
/// external_memory.zig `reportInCallback`). What a collection it starts or
/// finishes queues runs by the fresh rule at the next binding return. On the
/// isolate's thread, with it entered; ask `v8_Isolate_InCallbackReportOpen`
/// first.
pub extern fn v8_ExternalMemoryAccounter_UpdateNoDrain(accounter: *ExternalMemoryAccounter, isolate: *Isolate, change_in_bytes: i64) void;
/// Whether the report inside a callback may be made at this binding's
/// return: no finalizer running, no exception pending.
pub extern fn v8_Isolate_InCallbackReportOpen(isolate: *Isolate) bool;
/// ExternalMemoryAccounter::Decrease of `bytes` and nothing else: it starts
/// no collection and runs no finalizer, so it may be called inside a
/// collection's pause (external_memory.zig `endOfMarking`).
pub extern fn v8_ExternalMemoryAccounter_Decrease(accounter: *ExternalMemoryAccounter, isolate: *Isolate, bytes: u64) void;
/// ExternalMemoryAccounter::Decrease of `reported` (what the accounter still
/// reports), then the accounter freed. On the isolate's thread, entered.
pub extern fn v8_ExternalMemoryAccounter_Delete(accounter: *ExternalMemoryAccounter, isolate: *Isolate, reported: u64) void;
/// Every byte of external memory V8 counts toward its collections - backing
/// stores and what the host reported (HeapStatistics' external is backing
/// stores alone). Starts nothing.
pub extern fn v8_Isolate_GetExternalMemory(isolate: *Isolate) usize;

// Isolate embedder data (for storing per-isolate state)
pub extern fn v8_Isolate_SetData(isolate: *Isolate, slot: c_int, data: ?*anyopaque) void;
pub extern fn v8_Isolate_GetData(isolate: *Isolate, slot: c_int) ?*anyopaque;

// Garbage collection (for WHATWG TestUtils Standard)
// NOTE: Only for testing, not for production use
pub extern fn v8_Isolate_RequestGarbageCollection(isolate: *Isolate) void;
/// The collection v8_Isolate_RequestGarbageCollection makes, WITHOUT its
/// drain: for a collection asked for while a DOM algorithm is on the agent's
/// stack (engine.requestGarbageCollection), whose finalizers the agent's
/// queue owes to the outermost binding exit (DeferredTeardown.
/// oweRequestedCollection; `v8_Isolate_RunEveryQueuedFinalizer`). On the
/// isolate's thread.
pub extern fn v8_Isolate_RequestGarbageCollectionOwing(isolate: *Isolate) void;
/// An agent's last finalizers: those queued run now, and the heap is collected
/// - as v8_Isolate_RequestGarbageCollection collects it - only while one is
/// still armed. A Debug build collects with none armed too, and stops the
/// process where that finds a finalizer. For the agent's end
/// (protocol_agents.endAgent), on the isolate's thread, the isolate entered.
pub extern fn v8_Isolate_RunLastFinalizers(isolate: *Isolate) void;

// Context management
pub extern fn v8_Context_New(isolate: *Isolate) ?*Context;
pub extern fn v8_Context_NewWithGlobalTemplate(isolate: *Isolate, global_template: *ObjectTemplate, microtask_queue: ?*MicrotaskQueue) ?*Context;
/// Create a context using a FunctionTemplate's InstanceTemplate as the global.
/// This ensures that the global object inherits from the FunctionTemplate's prototype,
/// which is necessary for cross-realm Window support.
pub extern fn v8_Context_NewWithGlobalConstructor(isolate: *Isolate, global_constructor: *FunctionTemplate) ?*Context;
pub extern fn v8_Context_Dispose(context: *Context) void;
pub extern fn v8_Context_Enter(context: *Context) void;
pub extern fn v8_Context_Exit(context: *Context) void;
/// `steps(data)` with `context` entered in a handle scope, both on the call's own stack; false when nothing ran (lane str652).
pub extern fn v8_Context_Run(isolate: *Isolate, context: *Context, steps: *const fn (?*anyopaque) callconv(.c) void, data: ?*anyopaque) bool;

// Context disposal functions (Chrome-style lifecycle management)
/// Detach the global object from the context.
/// Per Chrome's WindowProxy lifecycle, this is called during navigation to break
/// the link between the context and its global proxy.
pub extern fn v8_Context_DetachGlobal(context: *Context) void;

/// Isolate::ContextDisposedNotification, as Blink sends it when a frame's
/// context goes (V8GCForContextDispose::NotifyContextDisposed):
/// `has_dependants` is false for a main frame's context (kNoDependants: V8
/// resets its allocation limits and tells its memory reducer) and true for a
/// child frame's (kSomeDependants: a young collection by task). It collects
/// nothing by itself. `disposed`, the context being disposed and still alive,
/// is entered for the call, as Blink's DisposeContext is inside it: V8 takes
/// the current context for the disposed one, and aborts its WebAssembly
/// compilations. Nothing is sent for a context the collector already took.
pub extern fn v8_Isolate_ContextDisposedNotification(isolate: *Isolate, disposed: *Context, has_dependants: bool) void;
/// `isolate`'s context disposals so far, by what V8 was told: a main frame's
/// (no dependants) and a child frame's. A diagnostic for tests; 0 for an
/// isolate the adapter did not make.
pub extern fn v8_Debug_ContextDisposals(isolate: ?*Isolate, main_frame: *u64, child_frame: *u64) void;
/// navigation_collection.zig: a navigation replaced a main frame's document
/// of `isolate`; its next engine-task step looks at the heap. On the
/// isolate's thread.
pub extern fn v8_Isolate_OweNavigationCollection(isolate: *Isolate) void;
/// Whether that was owed - and it is not any more. One field of the
/// isolate's record, no lock: asked at every engine-task step.
pub extern fn v8_Isolate_TakeNavigationCollectionOwed(isolate: *Isolate) bool;
/// Whether the full collection that runs, or the last one that did, was to
/// take all that can be had: somebody asked for it - a client, a script's
/// gc(), a host short of memory - and V8's own ones never are. No V8 call: a
/// weak handle's first pass may ask.
pub extern fn v8_Isolate_CollectsAll(isolate: *Isolate) bool;
/// The same, once for each such collection.
pub extern fn v8_Isolate_TakeCollectsAll(isolate: *Isolate) bool;
/// v8::MemoryPressureLevel.
pub const MemoryPressureLevel = enum(c_int) { none = 0, moderate = 1, critical = 2 };
/// Isolate::MemoryPressureNotification, the signal Blink sends when the
/// system is short of memory (BlinkIsolatesPressureListener::OnReleaseMemory):
/// on the isolate's thread, moderate starts an incremental collection that
/// reduces the footprint, and critical collects everything before it returns.
/// Before a critical notice the isolate's background optimizing compiles are
/// ended, waiting for the running ones, so that no compile job keeps a page
/// alive through the collection (v8_wrapper.cpp endConcurrentCompiles, GitHub
/// #546).
pub extern fn v8_Isolate_MemoryPressureNotification(isolate: *Isolate, level: MemoryPressureLevel) void;
/// `v8_Isolate_MemoryPressureNotification` WITHOUT the drain after it: for a
/// critical notice while a DOM algorithm is on the agent's stack, whose
/// finalizers the agent's queue owes to the outermost binding exit
/// (DeferredTeardown.oweRequestedCollection). On the isolate's thread.
pub extern fn v8_Isolate_MemoryPressureNotificationOwing(isolate: *Isolate, level: MemoryPressureLevel) void;
/// How many times a critical notice, or a requested collection
/// (`v8_Isolate_RequestGarbageCollection`, `...Owing`), began to end `isolate`'s
/// background compiles; it is counted before the wait. Any thread. A diagnostic for
/// tests: one that holds a compile job lets it go once the count moves.
pub extern fn v8_Debug_ConcurrentCompileEnds(isolate: *Isolate) u64;

pub extern fn v8_Context_Global(context: *Context) ?*Object;
/// The context's registry key: a never-reused id kept in its embedder data,
/// stable across compacting GCs (despite the name, not an address - see the
/// C++ side). Opaque; compare for equality only.
pub extern fn v8_Context_GetRawAddress(context: *Context) ?*anyopaque;
pub extern fn v8_Context_SetSecurityToken(context: *Context, token: *Value) void;
pub extern fn v8_Context_GetSecurityToken(context: *Context) ?*Value;
/// Give `to` the security token of `from` (both BORROWED); makes no handle.
pub extern fn v8_Context_InheritSecurityToken(to: *Context, from: *Context) void;
pub extern fn v8_Context_UseDefaultSecurityToken(context: *Context) void;
pub extern fn v8_Context_AllowCodeGenerationFromStrings(context: *Context, allow: bool) void;
pub extern fn v8_Context_GetMicrotaskQueue(context: *Context) ?*MicrotaskQueue;
pub extern fn v8_Context_NewFromSnapshotAtWithMicrotaskQueue(isolate: *Isolate, context_index: usize, microtask_queue: ?*MicrotaskQueue) ?*Context;
pub extern fn v8_Context_NewWithMicrotaskQueue(isolate: *Isolate, microtask_queue: ?*MicrotaskQueue) ?*Context;

// String management
pub extern fn v8_String_NewFromUtf8(isolate: *Isolate, data: [*]const u8, length: c_int) ?*String;
pub extern fn v8_String_Utf8Length(str: *String) c_int;
pub extern fn v8_String_WriteUtf8(str: *String, buffer: [*]u8, length: c_int) c_int;
pub extern fn v8_String_Dispose(str: *String) void;
pub extern fn v8_String_Empty(isolate: *Isolate) ?*String;

// Value operations
pub extern fn v8_Value_IsUndefined(value: *Value) bool;
/// What an `any` is to the rest of Crane (runtime.JSValue's kinds); v8_wrapper.cpp
/// answers with these numbers.
pub const AnyKind = enum(c_int) { by_handle = 0, undefined = 1, null = 2, false = 3, true = 4, number = 5, string = 6 };
/// `value`'s kind, asked in one call; `number` is it, for a number.
pub extern fn v8_Value_AnyKind(isolate: *Isolate, value: *Value, number: *f64) AnyKind;
pub extern fn v8_Value_IsNull(value: *Value) bool;
pub extern fn v8_Value_IsNullOrUndefined(value: *Value) bool;
pub extern fn v8_Value_IsBoolean(value: *Value) bool;
pub extern fn v8_Value_IsNumber(value: *Value) bool;
pub extern fn v8_Value_IsString(value: *Value) bool;
pub extern fn v8_Value_IsSymbol(value: *Value) bool;
pub extern fn v8_Value_IsBigInt(value: *Value) bool;

// Symbol operations
pub extern fn v8_Symbol_GetToStringTag(isolate: *Isolate) ?*Symbol;
pub extern fn v8_Symbol_GetIterator(isolate: *Isolate) ?*Symbol;
pub extern fn v8_Symbol_GetAsyncIterator(isolate: *Isolate) ?*Symbol;
pub extern fn v8_Symbol_GetUnscopables(isolate: *Isolate) ?*Symbol;
pub extern fn v8_Symbol_Dispose(symbol: *Symbol) void;

// ============================================================================
// Value Type Checking
// ============================================================================
//
// All these functions take Global<Value>* handles (the pointer type matches *Value
// in Zig's perspective). The C++ implementations dereference the Global to get
// a Local<Value> and then perform type checking.

/// ECMAScript Type(`value`) as the integer of engine.ValueType. No context
/// needed; the isolate is current.
pub extern fn v8_Value_TypeOf(value: *Value) i32;
pub extern fn v8_Value_IsObject(value: *Value) bool;
pub extern fn v8_Value_IsFunction(value: *Value) bool;
/// ECMAScript IsConstructor: an object with [[Construct]]; false otherwise.
pub extern fn v8_Value_IsConstructor(value: *Value) bool;

pub extern fn v8_Value_IsArray(value: *Value) bool;
pub extern fn v8_Value_IsArrayBuffer(value: *Value) bool;
/// IsSharedArrayBuffer(V): a SharedArrayBuffer (never a view over one).
pub extern fn v8_Value_IsSharedArrayBuffer(value: *Value) bool;
/// IsFixedLengthArrayBuffer(V) is false, for V an ArrayBuffer or a
/// SharedArrayBuffer: a resizable or growable one (false for anything else).
pub extern fn v8_Value_IsResizableBuffer(value: *Value) bool;
pub extern fn v8_Value_IsArrayBufferView(value: *Value) bool;
pub extern fn v8_Value_IsDate(value: *Value) bool;

// Date operations
pub extern fn v8_Value_IsDate_Local(value_ptr: *anyopaque) bool;
pub extern fn v8_Date_New(isolate: *Isolate, context: *Context, time: f64) ?*Value;
pub extern fn v8_Date_ValueOf(date_value: *Value) f64;

// RegExp operations
pub extern fn v8_Value_IsRegExp(value: *Value) bool;
pub extern fn v8_RegExp_GetSource(regexp: *Value) ?*String;
pub extern fn v8_RegExp_GetFlags(regexp: *Value) c_int;
pub extern fn v8_RegExp_New(isolate: *Isolate, context: *Context, pattern: *String, flags: c_int) ?*Value;

// ArrayBuffer operations (for structuredClone)
pub extern fn v8_ArrayBuffer_IsDetachedValue(value: *Value) bool;
pub extern fn v8_ArrayBuffer_GetByteLength_Value(value: *Value) usize;
pub extern fn v8_ArrayBuffer_GetData_Value(value: *Value) ?*anyopaque;
pub extern fn v8_ArrayBuffer_NewWithData(isolate: *Isolate, context: *Context, data: ?*anyopaque, byte_length: usize) ?*Value;

// Map operations (for structuredClone)
pub extern fn v8_Value_IsMap(value: *Value) bool;
pub extern fn v8_Map_GetSize(value: *Value) usize;
pub extern fn v8_Map_AsArray(value: *Value) ?*Array;
pub extern fn v8_Map_New(isolate: *Isolate) ?*Value;
pub extern fn v8_Map_Set(map: *Value, key: *Value, value: *Value) bool;

// Set operations (for structuredClone)
pub extern fn v8_Value_IsSet(value: *Value) bool;
pub extern fn v8_Set_GetSize(value: *Value) usize;
pub extern fn v8_Set_AsArray(value: *Value) ?*Array;
pub extern fn v8_Set_New(isolate: *Isolate) ?*Value;
pub extern fn v8_Set_Add(set: *Value, value: *Value) bool;

// Structured Clone (using V8 ValueSerializer/ValueDeserializer)
// Performs a full structured clone, handling circular references, Date, RegExp, Map, Set, etc.
pub extern fn v8_Value_StructuredClone(value: *Value) ?*Value;

// Structured Clone with Transfer - clones value and transfers ArrayBuffers
// Per HTML spec StructuredSerializeWithTransfer, this:
// - Transfers ArrayBuffers from source to clone (original gets detached)
// - Throws DataCloneError if duplicate ArrayBuffers in transfer list
// - Throws DataCloneError if transfer list contains non-ArrayBuffer
// Parameters:
//   value: The value to clone
//   transfer_list: Array of Value* (ArrayBuffers) to transfer
//   transfer_count: Number of items in transfer_list
//   error_code: Pointer to receive error code (0=success, 1=DataCloneError, 2=other,
//               3=a TypeError is pending: a buffer that cannot be detached)
pub extern fn v8_Value_StructuredCloneWithTransfer(
    value: *Value,
    transfer_list: [*]*Value,
    transfer_count: usize,
    error_code: *c_int,
) ?*Value;

// Cross-Isolate Structured Clone (for Worker transfer)
// These functions support transferring ArrayBuffers between V8 isolates.
// Unlike v8_Value_StructuredCloneWithTransfer (which serializes+deserializes in the same isolate),
// these functions separate the serialize and deserialize steps for cross-isolate transfer.

/// Data structure for ArrayBuffer transfer (passed across isolate boundary)
pub const ArrayBufferTransferData = extern struct {
    data: ?*anyopaque,
    size: usize,
};

/// Serialize a V8 value with ArrayBuffer transfer, returning raw bytes.
/// This copies ArrayBuffer data, serializes the value, then detaches original ArrayBuffers.
/// Parameters:
///   value: The value to serialize
///   transfer_list: Array of ArrayBuffer Value* to transfer
///   transfer_count: Number of ArrayBuffers to transfer
///   out_size: OUTPUT - Size of serialized data
///   out_arraybuffer_data: OUTPUT - Array of ArrayBufferTransferData (caller provides, transfer_count
///     entries): on success each transferred buffer's copied bytes, OWNED by the caller
///     (v8_Free_ArrayBufferTransferData); after a failure every entry is null - the copies are
///     freed inside, and there is nothing to free
///   error_code: OUTPUT - 0=success, 1=DataCloneError, 2=other error, 3=a
///     TypeError is pending (a buffer that cannot be detached - nothing was
///     detached)
/// Returns: Pointer to serialized data (caller must free with v8_Free_SerializedBuffer)
pub extern fn v8_Value_SerializeWithTransfer_CrossIsolate(
    value: *Value,
    transfer_list: [*]*Value,
    transfer_count: usize,
    out_size: *usize,
    out_arraybuffer_data: [*]ArrayBufferTransferData,
    error_code: *c_int,
) ?[*]u8;

/// HTML StructuredSerializeWithTransfer: the same bytes as
/// `v8_Value_SerializeWithTransfer_CrossIsolate`, with the spec's exceptions.
/// error_code 3 means an exception is PENDING - a "DataCloneError"
/// DOMException, whatever script threw during serialization, or the
/// TypeError for a transferred buffer that cannot be detached (a
/// WebAssembly.Memory's; nothing was detached) - so the caller
/// returns `error.ExceptionPending` rather than throwing a second one. Code 1 (a
/// bad transfer list) has thrown nothing. Free the result with
/// `v8_Free_SerializedBuffer`; `v8_Value_DeserializeWithTransfer_CrossIsolate`
/// reads it.
///
/// `host` (nullable): how a platform object is serialized - its interface's
/// serialization steps (HostObjectSteps.write). With none, every platform
/// object throws DataCloneError.
///
/// `options`: forStorage (a WebAssembly.Module then throws DataCloneError),
/// and who says the current realm's agent cluster, which a module's record
/// keeps.
pub extern fn v8_Value_StructuredSerializeWithTransfer(
    value: *Value,
    transfer_list: [*]*Value,
    transfer_count: usize,
    out_size: *usize,
    out_arraybuffer_data: [*]ArrayBufferTransferData,
    error_code: *c_int,
    host: ?*const HostObjectSteps,
    options: *const StructuredSerializeOptions,
) ?[*]u8;

/// What a realm says of its memory's sharing: its agent cluster (the host's
/// HostHooks.agentClusterOf; 0 when the host keeps none), and whether its
/// settings object has the cross-origin isolated capability.
pub const RealmSharing = extern struct {
    agent_cluster: u64,
    cross_origin_isolated: bool,
};

/// Who answers it, called when a value of the message is a SharedArrayBuffer
/// or a WebAssembly.Module - once a message at the most, and not at all for
/// any other (GitHub #851). `ask` runs no script. `data` is BORROWED for the
/// call the options are given to. None: nothing is known.
pub const RealmSharingAsk = extern struct {
    ask: ?*const fn (data: ?*const anyopaque, sharing: *RealmSharing) callconv(.c) void = null,
    data: ?*const anyopaque = null,
};

/// What a structured serialization needs beyond the value: HTML's
/// forStorage, and what the current realm shares.
pub const StructuredSerializeOptions = extern struct {
    for_storage: bool,
    sharing: RealmSharingAsk = .{},
};

/// Adapter-owned shared_ptr<BackingStore> sidecar. Never a V8 handle.
pub const SharedMemory = opaque {};
pub extern fn v8_SharedMemory_Retain(memory: *SharedMemory) void;
pub extern fn v8_SharedMemory_Release(memory: *SharedMemory) void;
pub extern fn v8_test_SharedMemory_RefCount(memory: *const SharedMemory) usize;

/// Success transfers one sidecar reference through out_shared_memory; failure
/// leaves it null and releases every store retained during serialization.
pub extern fn v8_Value_StructuredSerializeWithSharedMemory(
    value: *Value,
    transfer_list: [*]*Value,
    transfer_count: usize,
    out_size: *usize,
    out_arraybuffer_data: [*]ArrayBufferTransferData,
    error_code: *c_int,
    host: ?*const HostObjectSteps,
    options: *const StructuredSerializeOptions,
    out_shared_memory: *?*SharedMemory,
) ?[*]u8;

/// The sidecar is BORROWED for deserialization; the resulting objects take
/// their own backing-store references. Target isolation and cluster are
/// checked, as `sharing` says them.
pub extern fn v8_Value_DeserializeWithSharedMemory(
    serialized_data: [*]const u8,
    serialized_size: usize,
    arraybuffer_data: [*]const ArrayBufferTransferData,
    arraybuffer_count: usize,
    error_code: *c_int,
    host: ?*const HostObjectSteps,
    sharing: *const RealmSharingAsk,
    shared_memory: ?*const SharedMemory,
) ?*Value;

/// Deserialize V8 structured clone data with ArrayBuffer transfer.
/// This is called in the DESTINATION isolate to recreate values.
/// Parameters:
///   serialized_data: The serialized bytes from v8_Value_SerializeWithTransfer_CrossIsolate
///   serialized_size: Size of serialized data
///   arraybuffer_data: Array of ArrayBuffer data to recreate
///   arraybuffer_count: Number of ArrayBuffers to recreate
///   error_code: OUTPUT - 0=success, 1=DataCloneError, 2=other error
///   host: nullable - how a platform object is deserialized (its interface's
///         deserialization steps, HostObjectSteps.read); with none, a
///         serialized platform object fails
/// Nothing is asked of the target realm's agent cluster: a stored record holds
/// no module and no shared memory.
/// Returns: Global<Value>* to the deserialized value in current isolate
pub extern fn v8_Value_DeserializeWithTransfer_CrossIsolate(
    serialized_data: [*]const u8,
    serialized_size: usize,
    arraybuffer_data: [*]const ArrayBufferTransferData,
    arraybuffer_count: usize,
    error_code: *c_int,
    host: ?*const HostObjectSteps,
) ?*Value;

/// Free serialized buffer from v8_Value_SerializeWithTransfer_CrossIsolate
pub extern fn v8_Free_SerializedBuffer(buffer: [*]u8) void;

/// Free ArrayBuffer transfer data (the copied data from source isolate)
pub extern fn v8_Free_ArrayBufferTransferData(data: [*]ArrayBufferTransferData, count: usize) void;

// ---- lane: serializable ----
/// V8's ValueSerializer and ValueDeserializer, as a HostObjectSteps callback
/// sees them: only to write or read the platform object it was given.
pub const ValueSerializer = opaque {};
pub const ValueDeserializer = opaque {};

/// The host's half of structured serialization for platform objects (HTML
/// 2.7.1): V8's serializer delegate calls `write` for each platform object
/// (its wrapper, BORROWED), its deserializer delegate calls `read` where one
/// was written. `write` returns false, and `read` null, with an exception
/// pending. `read` returns the new object's wrapper as a Global the caller
/// disposes. `refuse` throws the "DataCloneError" DOMException for a value that
/// V8 itself cannot clone, `length` bytes of UTF-8 its message (BORROWED).
/// `data` is handed back to all three.
pub const HostObjectSteps = extern struct {
    write: *const fn (data: ?*anyopaque, object: *Value, serializer: *ValueSerializer) callconv(.c) bool,
    read: *const fn (data: ?*anyopaque, deserializer: *ValueDeserializer) callconv(.c) ?*Value,
    data: ?*anyopaque,
    refuse: *const fn (data: ?*anyopaque, message: [*]const u8, length: usize) callconv(.c) void,
};

// The primitives HostObjectSteps write and read a record with - only inside
// `write` / `read`. WriteValue / ReadValue are HTML's sub-serialization and
// sub-deserialization: the same serializer, the same memory. ReadValue's
// result is OWNED; ReadRawBytes' bytes are BORROWED until the
// deserialization ends. A false or null result leaves an exception pending
// (WriteValue, ReadValue) or means the record ended early (the reads).
pub extern fn v8_ValueSerializer_WriteUint32(serializer: *ValueSerializer, value: u32) void;
pub extern fn v8_ValueSerializer_WriteUint64(serializer: *ValueSerializer, value: u64) void;
pub extern fn v8_ValueSerializer_WriteDouble(serializer: *ValueSerializer, value: f64) void;
pub extern fn v8_ValueSerializer_WriteRawBytes(serializer: *ValueSerializer, source: ?*const anyopaque, length: usize) void;
pub extern fn v8_ValueSerializer_WriteValue(serializer: *ValueSerializer, value: *Value) bool;
pub extern fn v8_ValueDeserializer_ReadUint32(deserializer: *ValueDeserializer, value: *u32) bool;
pub extern fn v8_ValueDeserializer_ReadUint64(deserializer: *ValueDeserializer, value: *u64) bool;
pub extern fn v8_ValueDeserializer_ReadDouble(deserializer: *ValueDeserializer, value: *f64) bool;
pub extern fn v8_ValueDeserializer_ReadRawBytes(deserializer: *ValueDeserializer, length: usize, data: *?*const anyopaque) bool;
pub extern fn v8_ValueDeserializer_ReadValue(deserializer: *ValueDeserializer) ?*Value;
/// Abort a deserialization with `message`, running no script (V8
/// deserializes inside a DisallowJavascriptExecutionScope); the caller of the
/// deserialization reports the failure.
pub extern fn v8_ThrowDeserializationError(message: [*]const u8, length: usize) void;
// ---- end lane: serializable ----

// Local-handle versions (take raw internal pointer from Local<Value>)
pub extern fn v8_Value_IsObject_Local(value_ptr: *anyopaque) bool;
pub extern fn v8_Value_IsFunction_Local(value_ptr: *anyopaque) bool;
pub extern fn v8_Value_IsArray_Local(value_ptr: *anyopaque) bool;
pub extern fn v8_Value_IsNullOrUndefined_Local(value_ptr: *anyopaque) bool;
pub extern fn v8_Value_IsSymbol_Local(value_ptr: *anyopaque) bool;
pub extern fn v8_Value_IsString_Local(value_ptr: *anyopaque) bool;
pub extern fn v8_Value_ToString_Local(value_ptr: *anyopaque, context: *Context) ?*String;
pub extern fn v8_Value_IsPromise(value: *Value) bool;

/// Check if a value has [[IsHTMLDDA]] internal slot (document.all).
/// Per ECMA-262, these "undetectable" objects are falsy despite being objects.
/// Used for WebIDL this-value validation - document.all should throw TypeError
/// when used as 'this' for incompatible operations.
pub extern fn v8_Value_IsUndetectable(value: *Value) bool;

/// Version for Local handle internal pointers (raw V8 tagged pointer)
pub extern fn v8_Value_IsUndetectable_Local(value_ptr: *anyopaque) bool;

/// Check if a value is a bound function (created via Function.prototype.bind).
/// Used for implementing GetFunctionRealm algorithm per ECMA-262 §7.3.22.
pub extern fn v8_Value_IsBoundFunction(value: *Value) bool;

pub extern fn v8_Value_BooleanValue(value: *Value, isolate: *Isolate) bool;
pub extern fn v8_Value_NumberValue(value: *Value, context: *Context) f64;
pub extern fn v8_Value_Int32Value(value: *Value, context: *Context) i32;
/// ToInt32 (WebIDL `long`). False when ToNumber threw; the exception is left
/// pending, so a native callback returning at once rethrows it to script.
pub extern fn v8_Value_ToInt32(value: *Value, context: *Context, out: *i32) bool;
pub extern fn v8_Value_ToNumber(value: *Value, context: *Context, out: *f64) bool;
/// ToNumeric (ECMA-262 7.1.3): returns an owned Global holding a Number or BigInt,
/// or null with the exception left pending.
pub extern fn v8_Value_ToNumeric(value: *Value, context: *Context) ?*Value;
/// ToBigInt (ECMA-262 7.1.15): returns an owned Global holding a BigInt,
/// or null with the exception left pending.
pub extern fn v8_Value_ToBigInt(value: *Value, context: *Context) ?*Value;
pub extern fn v8_Value_Uint32Value(value: *Value, context: *Context) u32;
pub extern fn v8_Value_IntegerValue(value: *Value, context: *Context) i64;
pub extern fn v8_Value_ToString(value: *Value, context: *Context) ?*String;
pub extern fn v8_Value_StrictEquals(value1: *Value, value2: *Value) bool;
/// Lane evt657 (GitHub #657): whether two handles - a Global or a traced
/// hold's cell, read alike - hold the same object: 1 the same, 0 two
/// different objects, -1 not two objects (or an empty handle), which the
/// caller answers another way. A HandleScope of its own on `isolate`, which
/// must be current; no context needed, no handle made for the caller.
pub extern fn v8_Value_SameObject(isolate: *Isolate, a: *Value, b: *Value) c_int;
pub extern fn v8_Value_Dispose(value: *Value) void;

// Name Functions
pub extern fn v8_Name_IsString(name: *Name) bool;

// String Functions (for raw pointers from callbacks)
pub extern fn v8_String_Utf8Length_Raw(str: *const String) c_int;
pub extern fn v8_String_WriteUtf8_Raw(str: *const String, buffer: [*]u8, length: c_int) c_int;
/// A property key's WTF-8 in ONE pass when it fits `buffer` (lane qperf1,
/// GitHub #551): 1 and its byte count in `length`; else 0 and the byte
/// count it needs in `length` (write it with v8_String_WriteUtf8_Raw).
pub extern fn v8_String_ReadWtf8_Raw(str: *const String, buffer: [*]u8, capacity: c_int, length: *c_int) c_int;

// Number value extraction for raw pointers (from callbacks/anyopaque)
pub extern fn v8_Value_NumberValue_Raw(value: *const anyopaque) f64;

// String value extraction for raw pointers (from callbacks/anyopaque)
// Returns -1 if not a string, otherwise UTF-8 byte length
pub extern fn v8_Value_StringLength_Raw(value: *const anyopaque) c_int;
// Writes UTF-8 to buffer, returns bytes written
pub extern fn v8_Value_StringWriteUtf8_Raw(value: *const anyopaque, buffer: [*]u8, buffer_len: c_int) c_int;

// Object operations
pub extern fn v8_Object_New(isolate: *Isolate) ?*Object;
pub extern fn v8_Object_NewWithNullPrototype(context: *Context) ?*Object;

/// Create a plain object {} in a specific context (for cross-realm support).
/// The object's prototype will be the target context's Object.prototype,
/// which is essential for correct cross-realm toJSON behavior per WebIDL spec.
///
/// Example: When calling other.DOMRectReadOnly.prototype.toJSON.call(rect),
/// the result object must have other's Object.prototype, not the caller's.
pub extern fn v8_Object_NewInContext(context: *Context) ?*Object;

/// One value of a list made for script (v8_wrapper.cpp ListItem): a handle, borrowed, or a text a String is made of.
pub const ListItem = extern struct {
    data: ?*const anyopaque,
    length: u32 = 0,
    kind: Kind,

    /// `latin1` is a text of one byte a character, as ASCII is.
    pub const Kind = enum(u32) { handle = 0, latin1 = 1, utf8 = 2 };

    pub fn ofHandle(value: *const Value) ListItem {
        return .{ .data = value, .kind = .handle };
    }

    /// `ascii`: whether every byte of `bytes` is ASCII; else they are well-formed UTF-8.
    pub fn ofText(bytes: []const u8, ascii: bool) ListItem {
        return .{ .data = bytes.ptr, .length = @intCast(bytes.len), .kind = if (ascii) .latin1 else .utf8 };
    }

    /// A ByteString's: a character for each byte (WebIDL 3.2.11).
    pub fn ofBytes(bytes: []const u8) ListItem {
        return ofText(bytes, true);
    }
};
/// A new Array of `context`'s realm that holds `items`: owned. Null when a text is longer than a String can be.
pub extern fn v8_Array_FromItems(context: *Context, items: [*]const ListItem, count: usize) ?*Array;
/// The same of the call's realm, as its result; false, and nothing set, for none.
/// The most bytes of a typed array that V8 has in its own heap (typed_array_max_size_in_heap), and so the room for them.
pub const argument_bytes_room = 64;
pub extern fn v8_FunctionCallbackInfo_ArgumentBytes(info: *const FunctionCallbackInfo, index: c_int, room: *[argument_bytes_room]u8, length: *usize) ?[*]const u8;
pub extern fn v8_FunctionCallbackInfo_ArgumentCharacters(info: *const FunctionCallbackInfo, index: c_int, length: *usize) ?[*]const u8;
/// Argument `index`, a String, in UTF-8, each lone surrogate as U+FFFD, in a new Uint8Array, as the call's result; and the first argument so
/// into the second, a Uint8Array, with an object of `shape` that says what was read and what was written. False, with nothing done, for
/// other values (v8_wrapper.cpp).
pub extern fn v8_FunctionCallbackInfo_SetReturnUtf8(info: *const FunctionCallbackInfo, index: c_int) bool;
/// `bytes`, `most_few_bytes` at most, in a new Uint8Array as the call's result. False, and nothing set, where the engine has none on its heap.
pub extern fn v8_FunctionCallbackInfo_SetReturnFewBytes(info: *const FunctionCallbackInfo, bytes: [*]const u8, length: usize) bool;
pub const most_few_bytes = 64;
pub extern fn v8_FunctionCallbackInfo_SetReturnUtf8Into(info: *const FunctionCallbackInfo, shape: *const DictionaryShape) bool;
pub extern fn v8_FunctionCallbackInfo_SetReturnList(info: *const FunctionCallbackInfo, items: [*]const ListItem, count: usize) bool;
/// The same of an interceptor's enumerator: the keys it answers with.
pub extern fn v8_PropertyCallbackInfo_SetReturnList(info: *const PropertyCallbackInfo, items: [*]const ListItem, count: usize) bool;
/// A new Array of `count` objects as the call's result, of the function's realm: `wrap(data, i)` gives the wrapper of each in turn,
/// BORROWED until the next is asked for. False, with nothing set, where one is null: the wrappers it was given are kept for the rest of
/// the callback, by handles of the callback's own scope.
pub extern fn v8_FunctionCallbackInfo_SetReturnObjects(info: *const FunctionCallbackInfo, count: i32, wrap: *const fn (data: ?*anyopaque, index: i32) callconv(.c) ?*Value, data: ?*anyopaque) bool;

/// Create an array [] in a specific context (for cross-realm support).
/// The array's prototype will be the target context's Array.prototype.
pub extern fn v8_Array_NewInContext(context: *Context, length: c_int) ?*Array;

pub extern fn v8_Object_Set(object: *Object, context: *Context, key: *Value, value: *Value) bool;
pub extern fn v8_Object_Delete(object: *Object, context: *Context, key: *Value) bool;
pub extern fn v8_Object_CreateDataProperty(object: *Object, context: *Context, key: *String, value: *Value) bool;
pub extern fn v8_Object_Get(object: *Object, context: *Context, key: *Value) ?*Value;
/// One member of a dictionary type, as `v8_Dictionary_Read` reads it: the
/// C++ side's DictionaryMember, field for field.
pub const DictionaryMember = extern struct {
    /// Its identifier, `length` bytes of UTF-8 for the process's life.
    name: [*]const u8,
    length: i32,
    kind: Kind,
    /// The read stops after this member when it is present: its conversion
    /// can run script or still fail, and the next member's Get must not run
    /// before it, or then never. Any other member present is certain to
    /// convert, so the read goes on past it.
    last: bool,
    /// A required member: the read stops at it when it is undefined.
    required: bool,
    /// Its conversion runs no script, whatever the value: an interface's, which
    /// looks at what the object is. Members that are data are read ahead of it:
    /// nobody can see that (v8_wrapper.cpp "WHAT AN OPTIONS OBJECT GIVES").
    quiet: bool,

    pub const Kind = enum(u8) {
        /// ToBoolean of the value: MemberRead `.false`, `.true` or `.null`.
        boolean = 0,
        /// ToNumber of the value: `.number`, `.null` or `.refused`.
        number = 1,
        /// The value itself: `.value` or `.null` with an OWNED handle.
        value = 2,
        /// A callback function type's (WebIDL 3.2.19 step 1): the value
        /// itself when IsCallable says yes - `.value`, OWNED - and `.refused`
        /// when it says no, at which the read stops. A null stops it too,
        /// `.null` with an OWNED handle: the member's type decides it.
        callback = 3,
        /// An `any`: every value is its own conversion (3.2.1), so the read
        /// goes on. `.null`, `.false`, `.true` or `.number` with no handle;
        /// anything else `.string` or `.value` with an OWNED one.
        any = 4,
    };
};

/// A dictionary type's members, its inherited dictionaries' first
/// (`conversions.DictionaryTable`). Its address, constant for the process,
/// names the type: the isolate keeps the member keys by it.
pub const Dictionary = extern struct {
    members: [*]const DictionaryMember,
    count: i32,
};

/// What `v8_Dictionary_Read` read of one member: the C++ side's MemberRead.
pub const MemberRead = extern struct {
    value: extern union {
        /// `.number`: ToNumber of the value.
        number: f64,
        /// `.value`, `.string`, and a `.null` of a member of `Kind.value` or
        /// `Kind.callback`: OWNED.
        handle: *Value,
        /// `.lent`: the value's place in the call's HandleScope, which makes
        /// this very word a handle of it for as long as the call.
        lent: usize,
    },
    state: State,

    pub const State = enum(i32) {
        undefined = 0,
        null = 1,
        false = 2,
        true = 3,
        number = 4,
        value = 5,
        /// A Symbol or a BigInt where a number is read, a value that is not
        /// callable where a function is: nothing ran, nothing is pending (the
        /// caller's TypeError, as `conversions.toNumber`'s).
        refused = 6,
        /// The Get or the ToNumber threw: the exception is pending.
        threw = 7,
        /// A String, of a member of `Kind.any`: its handle, OWNED.
        string = 8,
        /// Of `v8_FunctionCallbackInfo_ReadPlainDictionary` alone.
        lent = 9,
    };
};

/// What `v8_Dictionary_Read` answers for a value that is no object.
pub const dictionary_is_undefined: c_int = -1;
pub const dictionary_is_null: c_int = -2;
pub const dictionary_is_refused: c_int = -3;

/// sizeof and field offsets of the C++ side's three structs, for the test
/// that pins this file's against them.
pub extern fn v8_Dictionary_Layout(out: *[9]usize) void;

/// WebIDL 3.2.18 step 4 for `value`: members `first` on of `dictionary`, in
/// order, each with one Get, into `reads` - up to the first member the
/// caller has to convert before the next may be read (one marked `last`), or
/// that ends the conversion (a Get that threw, a refused number or function,
/// a required member that is undefined). Returns the index after the last
/// member read, or one of the answers above, having read nothing.
pub extern fn v8_Dictionary_Read(isolate: *Isolate, value: *Value, context: *Context, dictionary: *const Dictionary, first: c_int, reads: [*]MemberRead) c_int;
/// `v8_Dictionary_Read` of argument `index` of the call `info`, in the
/// current context: no handle of the argument is made.
pub extern fn v8_FunctionCallbackInfo_ReadDictionary(info: *const FunctionCallbackInfo, index: c_int, dictionary: *const Dictionary, first: c_int, reads: [*]MemberRead) c_int;
/// All members of `dictionary` at once, for a caller that has done nothing yet: from argument `index` when it is undefined,
/// null or a plain object whose every member converts for certain and with nothing of the page's run - a boolean, a number
/// from a primitive, an `any`. False otherwise, and nobody can tell that anything was asked. No handle to dispose is made.
pub extern fn v8_FunctionCallbackInfo_ReadPlainDictionary(info: *const FunctionCallbackInfo, index: c_int, dictionary: *const Dictionary, reads: [*]MemberRead) bool;

/// Where the two texts of a pair are among the texts of one read, and how long
/// each is: v8_wrapper.cpp's PairRead.
pub const PairRead = extern struct {
    name: u32,
    name_length: u32,
    value: u32,
    value_length: u32,
};
/// Argument `index` of the call `info`, a plain object's own properties in their
/// order or a plain array's pairs, as texts of ASCII (v8_wrapper.cpp "PAIRS OF
/// TEXTS"): how many, their texts in `text`, `size` bytes of the caller's, and
/// `pairs` says where, `most` at most; `listed`: they are the array's. Below zero,
/// with nothing done that anybody can tell, for any other value: a step of its
/// reading may run script, or it has more. No handle is left.
pub extern fn v8_FunctionCallbackInfo_ReadPairs(info: *const FunctionCallbackInfo, index: c_int, text: [*]u8, size: u32, pairs: [*]PairRead, most: u32, listed: *bool) c_int;
/// The same of `value`, BORROWED.
pub extern fn v8_Value_ReadPairs(isolate: *Isolate, value: *const Value, text: [*]u8, size: u32, pairs: [*]PairRead, most: u32, listed: *bool) c_int;
/// Argument `index` of the call `info`, a plain array of texts of ASCII or of small integers: how many, each the `name` of one of `texts`. Below zero,
/// with nothing done that anybody can tell, for any other value, as for `v8_FunctionCallbackInfo_ReadPairs`.
pub extern fn v8_FunctionCallbackInfo_ReadTexts(info: *const FunctionCallbackInfo, index: c_int, text: [*]u8, size: u32, texts: [*]PairRead, most: u32) c_int;
/// The clone of a platform object for `v8_Value_ClonePlainData`: `make` answers its wrapper, the wrapper cache's, BORROWED, or null when it has none this way. It runs
/// no script.
pub const PlatformClone = extern struct {
    data: ?*anyopaque,
    make: *const fn (data: ?*anyopaque, object: *const Value) callconv(.c) ?*const Value,
};
/// The clone of `value` that structuredClone gives in the current context, where it is plain data through and through (v8_wrapper.cpp "PLAIN DATA, CLONED WHERE IT
/// IS"): OWNED. Null for any other value, with nothing done that anybody can tell and nothing thrown.
pub extern fn v8_Value_ClonePlainData(isolate: *Isolate, value: *const Value, platform: *const PlatformClone) ?*Value;
/// How many clones `isolate` made so (tests).
pub extern fn v8_Debug_PlainClones(isolate: *Isolate) u64;
/// How many objects and arrays `isolate` read so (tests).
pub extern fn v8_Debug_PlainPairsRead(isolate: *Isolate) u64;
/// Whether a page that goes over argument `index` of the call `info` is given the pairs that the object has whose wrapper it is: `entries` is its
/// interface's member of that name, and `iterators` are the objects that it gives (v8_wrapper.cpp "GOING OVER A PLATFORM OBJECT"). Nothing of a
/// page's runs, and no handle is left; it may collect.
pub extern fn v8_FunctionCallbackInfo_ArgumentIteratesAsMade(info: *const FunctionCallbackInfo, index: c_int, entries: *const MemberFunction, iterators: *const IteratorInterface) bool;
/// The same of `value`, BORROWED.
pub extern fn v8_Value_IteratesAsMade(isolate: *Isolate, value: *const Value, entries: *const MemberFunction, iterators: *const IteratorInterface) bool;
/// The reads `isolate` made (v8_Dictionary_Read and
/// v8_FunctionCallbackInfo_ReadDictionary; tests: one for a whole dictionary).
pub extern fn v8_Debug_DictionaryReads(isolate: *Isolate) u64;
/// The members `isolate` asked an object for one at a time (tests, in the
/// builds that count: none for a plain object, but the first of a small type).
pub extern fn v8_Debug_DictionaryMemberGets(isolate: *Isolate) u64;
/// The members `isolate` read where a plain object has them (tests, in the
/// builds that count: every one that such an object gives, but for one beyond
/// the first twelve, or a number that is no small integer on the way that
/// makes handles).
pub extern fn v8_Debug_DictionaryMembersInPlace(isolate: *Isolate) u64;
/// The shapes of options objects `isolate` learned (tests: one for the objects
/// made alike, between two collections).
pub extern fn v8_Debug_DictionaryShapesLearned(isolate: *Isolate) u64;
/// The dictionary member keys `isolate` made (tests: a key is made once).
pub extern fn v8_Debug_DictionaryKeysMade(isolate: *Isolate) u64;
pub extern fn v8_Object_HasOwnProperty(object: *Object, context: *Context, key: *Value) bool;
/// ECMAScript HasOwnProperty(O, P) with its throw reported: 1 or 0, or -1 when
/// [[GetOwnProperty]] threw (the exception left pending) or the key is no Name.
pub extern fn v8_Object_HasOwnPropertyOrThrow(object: *Object, context: *Context, key: *Value) c_int;
/// The bytes an AllowSharedBufferSource holds: an ArrayBuffer's (none when
/// detached), a SharedArrayBuffer's, or a view's window over either. False
/// when `value` is none of those. The pointer is valid until script next runs
/// or the buffer is detached.
pub extern fn v8_AllowSharedBufferSource_Bytes(value: *Value, data: *?*anyopaque, byte_length: *usize) bool;
/// The bytes a buffer source over a NON-shared buffer holds: an ArrayBuffer's
/// (none when detached) or a view's window over an ArrayBuffer. False for a
/// SharedArrayBuffer, a view over one, and anything else. Valid until script
/// next runs or the buffer is detached.
pub extern fn v8_BufferSource_UnsharedBytes(value: *Value, data: *?*anyopaque, byte_length: *usize) bool;
pub extern fn v8_Object_GetOwnPropertyDescriptor(object: *Object, context: *Context, key: *Value) ?*Value;

/// The accessor `name` of `prototype` answers from the object from now on (kept_answers.zig). The keeper is a Global of the caller's own; null, and the accessor
/// is as it was, where a step of it failed.
pub extern fn v8_Prototype_AnswerFromObject(isolate: *Isolate, context: *Context, prototype: *Object, name: [*]const u8, name_length: c_int) ?*Function;
/// `keeper`, which `v8_Prototype_AnswerFromObject` gave, puts `answer` on `object`. False where it did not.
pub extern fn v8_Object_KeepAnswer(isolate: *Isolate, context: *Context, keeper: *Function, object: *Object, answer: *Value) bool;
/// The id of the script that those functions are of, for `inspector_own_script.hide`; 0 where the agent has none of them.
pub extern fn v8_KeptAnswers_ScriptId(isolate: *Isolate) c_int;
pub extern fn v8_Object_GetOwnPropertyNames(context: *Context, obj: *Object) ?*Array;
pub extern fn v8_Object_GetOwnPropertyNamesAsStrings(context: *Context, obj: *Object) ?*Array;
pub extern fn v8_Object_GetOwnPropertySymbols(context: *Context, obj: *Object) ?*Array;
pub extern fn v8_Object_GetPropertyNames(context: *Context, obj: *Object) ?*Array;
/// Internal fields: a realm's global keeps one, field 0, its instance
/// (realm_global.zig); no other wrapper's instance is in one since lane wrap1
/// b2 - a platform object's is its anchor's (v8_Object_Instance), and the
/// fields its interface's template may give it hold its traced edges
/// (v8_Object_SetTracedField).
/// `value` may be null: clearing field 0 is how a discarded Window is severed
/// from its global proxy (realm_global.clearInstance).
pub extern fn v8_Object_SetAlignedPointerInInternalField(object: *Object, index: c_int, value: ?*anyopaque) void;
/// Whether the object is a realm's global - its proxy, or the hidden global
/// object behind it, or V8's copy of a navigated-away one's - whose internal
/// field 0 is its instance: V8's instance type says it, never a count of
/// fields (v8_wrapper.cpp isRealmGlobal).
pub extern fn v8_Object_IsRealmGlobal(object: *Object) bool;
/// The object's internal field count - of the Location proxy,
/// its target's.
pub extern fn v8_Object_InternalFieldCount(object: *Object) c_int;
/// The aligned pointer in internal field `index` (a proxy's target's), or
/// null when the object has no such field. A field read and nothing else:
/// the instance a wrapper reaches is v8_Object_Instance.
pub extern fn v8_Object_GetAlignedPointerFromInternalField(object: *Object, index: c_int) ?*anyopaque;
/// The instance `object` reaches, or null - the binding's ONE read of a
/// platform object's instance (v8_wrapper.cpp instanceOfObject; Blink's
/// ToAnyScriptWrappable): looked through the Location proxy to
/// its target, a non-node platform object's PlatformAnchor (Object::Unwrap
/// under the platform anchors' tags; null once severed), a node's NodeAnchor
/// (its slot's node), or a realm's global's internal field 0. Null for any
/// other object. The isolate is the current one.
pub extern fn v8_Object_Instance(object: *Object) ?*anyopaque;
/// THE LINK (platform_anchor.zig `bind`; Blink's V8DOMWrapper::SetNativeInfo):
/// `box`'s object - through the Location proxy, its target -
/// reaches `instance` from here, by a new anchor on `isolate`'s C++ heap that
/// the object is Wrapped with (v8::Object::Wrap): a HolderAnchor when
/// `holds_nodes` (once the realm's cache has taken the wrapper, a collection
/// that marks it calls the record's `trace_holder`: the wrapper redesign's
/// P6), a PlatformAnchor otherwise. An object that has an internal field (a
/// realm's global) has the instance written there. False, with nothing bound,
/// for an object that is no API object.
pub extern fn v8_PlatformObject_Bind(isolate: *Isolate, box: *Object, instance: *anyopaque, holds_nodes: bool) bool;
/// `box`'s object reaches no instance from here (platform_anchor.zig `sever`;
/// Blink's V8DOMWrapper::ClearNativeInfo): its anchor is severed - or its
/// internal field 0 cleared, where it has one. Nothing for an object never
/// bound, and nothing for a wrapper its realm's cache holds (the cache severs
/// that one with its record: v8_WrapperCell_Detach). The isolate is the
/// current one.
pub extern fn v8_PlatformObject_Sever(box: *Object) void;

/// The wrapper cache's record of one non-node wrapper as v8_wrapper.cpp reads
/// it (CraneWrapperCell): wrapper_cache.zig's `Cell`.
pub const WrapperCell = opaque {};
/// The realm's cache takes the wrapper in `box` (wrapper_cache.zig `set`):
/// `cell`'s reference becomes a droppable v8::TracedReference to it and the
/// wrapper's anchor names `cell`. False, with nothing changed, when the
/// object has no platform anchor of its own instance to attach (a realm's
/// global, a plain object) or the isolate has no weak processing for it: the
/// cache then holds the wrapper by a weak Global.
/// `main_world`: `cell` is a main world's record, no isolated world's.
pub extern fn v8_WrapperCell_Attach(isolate: *Isolate, box: *Object, cell: *WrapperCell, main_world: bool) bool;
/// The cache lets go of the wrapper `cell` holds, outside a collection: its
/// handle is Reset - a traced reference, or an in-place weak Global with its
/// arm - and the wrapper's anchor stops naming `cell` - it
/// reaches the instance itself again when `keep_link`, nothing otherwise
/// (severed). Nothing for an empty reference. On `isolate`'s thread; it is
/// entered for the call if it is not current.
pub extern fn v8_WrapperCell_Detach(isolate: *Isolate, cell: *WrapperCell, keep_link: bool) void;
/// The object of `cell`, a young one's record (young_objects.zig), gets its anchor
/// - which traces what it holds when `holds_nodes` - with its entry in V8's
/// pointer table, and is held by a droppable traced reference (`traced`: the
/// record is of that kind from here) or by a weak handle. Nothing collects. On
/// `isolate`'s thread; it is entered for the call if it is not current.
pub extern fn v8_WrapperCell_Settle(isolate: *Isolate, cell: *WrapperCell, holds_nodes: bool, traced: bool) void;
/// `cell`, a record with a weak handle that names its wrapper's anchor, holds the
/// wrapper by a droppable traced reference from here. False for an empty handle.
/// As v8_WrapperCell_Settle for the rest.
pub extern fn v8_WrapperCell_ToTraced(isolate: *Isolate, cell: *WrapperCell) bool;
/// `isolate`'s caches have young objects from here (young_objects.zig, whose
/// structs these are): its collections ask `hooks`, and `shared` is filled with
/// what the caches read and write in the isolate's record. False for an isolate
/// with no record.
pub extern fn v8_Isolate_SetYoungObjects(isolate: *Isolate, hooks: *const @import("young_objects.zig").Hooks, shared: *@import("young_objects.zig").Shared) bool;
/// They ask nothing any more, and no object is young.
pub extern fn v8_Isolate_EndYoungObjects(isolate: *Isolate) void;
/// The next young collection asks about the agent's young objects. It may
/// collect. False when nothing can be made for it.
pub extern fn v8_YoungObjects_Arm(isolate: *Isolate) bool;
/// Every object of the agent's has its anchor and its handle, and the next one
/// is young again.
pub extern fn v8_YoungObjects_SettleAll(isolate: *Isolate) void;
/// The tagged address of a copy of `prepared`'s object, which the next young
/// collection asks about, good until the next thing that can collect; 0 when
/// none would ask. It may collect.
pub extern fn v8_YoungObjects_Copy(isolate: *Isolate, prepared: *const Object) usize;
/// The young collection under way found the wrappers of `cells`, `n` records with
/// no anchor, dead: they have left their objects (wrapper_cache.zig `diedInRow`),
/// and wait on the agent's queue from here. `share` bytes leave the figure. No
/// call of V8's.
pub extern fn v8_YoungObjects_Died(isolate: *Isolate, cells: [*]const *WrapperCell, n: usize, share: usize) void;
/// Builds whose adapter is Debug: a weak handle of V8's in `shadow`, a word of
/// the caller's, beside the object of `cell`, a young one's record; its end; and
/// whether V8 says by it that the object is at `address`, or - 0 - dead.
pub extern fn v8_YoungObjects_Shadow(isolate: *Isolate, cell: *WrapperCell, shadow: *usize) void;
pub extern fn v8_YoungObjects_Unshadow(shadow: *usize) void;
pub extern fn v8_YoungObjects_ShadowIs(shadow: *const usize, address: usize) bool;
/// The cache holds `cell`'s wrapper strongly from here (`strong`: a strong
/// handle beside the record's reference, kept by the isolate's record), or
/// no more. On `isolate`'s thread; it is entered for the call if it is not
/// current.
pub extern fn v8_WrapperCell_SetStrong(isolate: *Isolate, cell: *WrapperCell, strong: bool) void;
/// The wrappers `isolate`'s caches hold strongly by a handle beside their
/// record's reference, and the places kept for them. For tests.
pub extern fn v8_test_WrapperCells_Strong(isolate: *Isolate, places: ?*u64) u64;
/// The wrapper caches' steps inside `isolate`'s collections, installed
/// once per isolate: `weak(data)` in a full collection's atomic pause after
/// its marking, `dropped(data, cell)` when a young-generation collection
/// dropped `cell`'s wrapper (its reference Reset, its anchor severed),
/// `reset(data, full)` when a collection is over. No V8 call from any but
/// v8_Isolate_QueueDeadWrappers and v8_Isolate_QueueResetWrappers. False for an isolate with
/// no record or no anchors' registry (node_wrappers.prepareHolderTracing
/// makes it).
pub extern fn v8_Isolate_SetPlatformWrapperHooks(
    isolate: *Isolate,
    data: ?*anyopaque,
    weak: *const fn (?*anyopaque) callconv(.c) void,
    /// Answers the bytes the record's object put into the agent's figure, a
    /// multiple of 8, which leave it (v8_Isolate_NoteWrapperDead), and one
    /// more when the record's finalizer is to be queued.
    dropped: *const fn (?*anyopaque, *WrapperCell) callconv(.c) usize,
    changed: *const fn (?*anyopaque, *WrapperCell) callconv(.c) void,
    /// The finalizer of a record whose wrapper died, called with the record.
    finalize: WeakCallbackFn,
    /// It for the first of `n` waiting records whose objects have nothing to
    /// end: how many of `words`, from the first on, it ended, once it has put
    /// them into the order it likes. A word is a
    /// record's address, or - its low bit set - what is no record of a
    /// cache's. It runs no script, no collection and no other finalizer. All
    /// were queued by `collection` (its serial), and `waiting` that it queued
    /// are left, these with them. `innermost` is not 0 inside a callback: when
    /// the innermost one began, on the agent's callback clock, and an object
    /// that was made before that is not ended.
    end_plainly: *const fn (?*anyopaque, words: [*]usize, n: usize, collection: u32, waiting: usize, innermost: u32) callconv(.c) usize,
    /// A run of the queued finalizers is over, outside any collection: how
    /// many objects ended plainly in it (`plain_object_ends`).
    drained: *const fn (?*anyopaque) callconv(.c) u64,
    /// `dropped` for the `n` records whose addresses `words` are, which go on
    /// the agent's queue with the answer, their bytes: a young collection
    /// dropped their wrappers, and is at its end. Null: nobody is to be told.
    died: ?*const fn (?*anyopaque, words: [*]const usize, n: usize) callconv(.c) usize,
    /// A collection, `full` or young, is over: V8 emptied the weak handles of
    /// the records whose wrappers it found dead, and says no more of them.
    reset: ?*const fn (?*anyopaque, full: bool) callconv(.c) void,
) bool;
/// Unwrapped-owner trace hook (lane rc9): invoked inside NodeWrapperRegistry::
/// Trace during every full collection's atomic pause so unwrapped platform
/// objects holding TracedHold values survive until wrapped.
pub extern fn v8_Isolate_SetUnwrappedTracedHook(
    isolate: *Isolate,
    trace_unwrapped: ?*const fn (?*anyopaque, ?*anyopaque, ?*anyopaque) callconv(.c) void,
) void;
/// The realm's cache takes the wrapper in `box` by a weak handle
/// (wrapper_cache.zig `heldByWeakHandle`): `cell`'s word becomes a v8::Global
/// of the wrapper, in place and weak at once (`box` still holds the
/// wrapper), and the wrapper's anchor and `cell` name each other. False, with
/// nothing changed, as v8_WrapperCell_Attach.
pub extern fn v8_WrapperCell_AttachWeak(isolate: *Isolate, box: *Object, cell: *WrapperCell, main_world: bool) bool;
/// A copy of `prepared`'s object (v8_Context_PreparedObject) becomes the
/// wrapper of the object that `cell` is for, a record just taken from its pool
/// (wrapper_cache.zig `takeCell`): anchored (`holds_nodes`: by an anchor that
/// traces the nodes it holds), held by the record alone - by a weak handle or by
/// a droppable traced reference, as `bits` (`Cell.Bits`) says - and `held` bytes
/// told of what the object holds. The rest of the record is written with it,
/// `bits` last. The copy may collect, before the record names anything. It
/// cannot fail: the isolate wrapped one of the interface before.
pub extern fn v8_PlatformWrapper_MakePlain(isolate: *Isolate, prepared: *const Object, cell: *WrapperCell, bits: u32, holds_nodes: bool, held: usize) void;
/// The same for the object V8 made for the construct call `info` is; `made`: `Cell.fresh`.
pub extern fn v8_PlatformWrapper_TakeReceiver(info: *const FunctionCallbackInfo, cell: *WrapperCell, made: u32, bits: u32, holds_nodes: bool, held: usize) void;
/// `cell`'s traced reference becomes a v8::Global of the same wrapper, in
/// place: the binding changed the wrapper. Weak at once when `arm`,
/// strong otherwise. False for an empty reference.
pub extern fn v8_WrapperCell_ToWeakHandle(isolate: *Isolate, cell: *WrapperCell, arm: bool) bool;
/// The in-place Global of `cell` is weak from here, with no callback: V8
/// empties it in the collection that finds the wrapper dead.
pub extern fn v8_WrapperCell_ArmWeak(cell: *WrapperCell) void;
/// The in-place Global of `cell` stops being weak: the cache holds the
/// wrapper strongly (the caller sets the record's strong bit).
pub extern fn v8_WrapperCell_Disarm(cell: *WrapperCell) void;
/// `n` records whose wrappers a collection took join `isolate`'s finalizer
/// queue: the caches' finalizer (v8_Isolate_SetPlatformWrapperHooks) runs for
/// each at the agent's next safe point, as a collected weak Global's does.
/// Callable inside a collection. Nothing for an isolate with no record.
pub extern fn v8_Isolate_QueueDeadWrappers(isolate: *Isolate, cells: [*]const *WrapperCell, n: usize) void;
/// `n` records whose weak handles the collection now at its end emptied, a
/// `young` one or a full one, join `isolate`'s finalizer queue, as those of
/// v8_Isolate_QueueDeadWrappers. What anchor one still named is severed: the
/// next wrap's after a young collection.
pub extern fn v8_Isolate_QueueResetWrappers(isolate: *Isolate, cells: [*]const *WrapperCell, n: usize, young: bool) void;
/// Every finalizer on `isolate`'s queue that is `finalize` and that `belongs`
/// claims leaves the queue uncalled; `taken` is then called with each one's
/// user data, oldest first (a realm's cache at its end).
pub extern fn v8_Isolate_TakeQueuedFinalizers(
    isolate: *Isolate,
    finalize: WeakCallbackFn,
    belongs: *const fn (?*anyopaque, ?*anyopaque) callconv(.c) bool,
    taken: *const fn (?*anyopaque, ?*anyopaque) callconv(.c) void,
    context: ?*anyopaque,
) void;
/// The realm's cache took a wrapper whose instance holds `bytes` of host
/// memory: they join the agent's figure of the instances behind its live
/// non-node wrappers, which V8 is told at the agent's next safe point once
/// 128 KB wait (v8_wrapper.cpp, "What the instances behind non-node wrappers
/// hold"). No V8 call here.
pub extern fn v8_Isolate_NoteWrappedInstance(isolate: *Isolate, bytes: usize) void;
/// A collection found dead the wrapper of a record that put `bytes` into that
/// figure: they leave it. Found by a young collection they stay in what V8
/// is told, as dead, until the agent's next full collection (as the object
/// behind a dropped wrapper stays on Blink's heap); a full collection tells
/// V8 for all its dead at the end of its weak processing. No V8 call here.
pub extern fn v8_Isolate_NoteWrapperDead(isolate: *Isolate, bytes: usize) void;
/// A record that put `bytes` into that figure is freed with its wrapper not
/// found dead (a remove, its realm's end): they leave the figure, and V8's
/// count at the agent's next safe point. No V8 call here.
pub extern fn v8_Isolate_NoteInstanceGone(isolate: *Isolate, bytes: usize) void;
/// The figure itself - what the instances behind the agent's live non-node
/// wrappers hold - or, with `reported`, what V8 holds of it now as external
/// memory. Diagnostics and tests.
pub extern fn v8_Debug_WrappedInstanceBytes(isolate: ?*Isolate, reported: bool) u64;
/// What V8 is still told for the instances whose wrapper died since the
/// agent's last full collection (they left the figure at their death).
/// Diagnostics and tests.
pub extern fn v8_Debug_WrappedInstanceDeadBytes(isolate: ?*Isolate) u64;
pub extern fn v8_Object_Dispose(obj: *Object) void;
pub extern fn v8_Object_DefineProperty(object: *Object, context: *Context, key: *Value, value: *Value, writable: bool, enumerable: bool, configurable: bool) bool;

/// A function the binding installs on each realm's objects - a [Global]
/// interface's members, a namespace's, a static one, an iterator's - as WebIDL
/// 3.7.6 makes it: a built-in function with its name and length that is no
/// constructor. The C++ side's MemberFunction, field for field. Its address,
/// constant for the process, names it: the isolate makes its template once
/// and every realm its function from that (`v8_Context_MemberFunction`), so
/// nothing here may say which realms have it.
pub const MemberFunction = extern struct {
    callback: FunctionCallback,
    /// The property's identifier: the function's name, after "get " or "set "
    /// for an attribute's.
    name: [*]const u8,
    /// A getter's: the private property of the holder V8 reads instead of
    /// calling it (`v8_Object_DefineAccessor`).
    cache_key: ?[*]const u8,
    name_length: i32,
    cache_key_length: i32,
    length: i32,
    kind: Kind,
    /// False: V8 runs WebIDL's security check on the receiver first
    /// (cross_origin.zig).
    accepts_any_receiver: bool,

    pub const Kind = enum(u8) {
        operation = 0,
        getter = 1,
        setter = 2,
        /// A legacy factory function: a constructor, with a `prototype`.
        constructor = 3,
    };

    pub const Description = struct {
        kind: Kind,
        name: []const u8,
        callback: FunctionCallback,
        length: i32 = 0,
        accepts_any_receiver: bool = true,
        cache_key: ?[]const u8 = null,
    };

    /// The process's one constant for `description`.
    pub fn of(comptime description: Description) *const MemberFunction {
        return &struct {
            const member: MemberFunction = .{
                .callback = description.callback,
                .name = description.name.ptr,
                .cache_key = if (description.cache_key) |key| key.ptr else null,
                .name_length = description.name.len,
                .cache_key_length = if (description.cache_key) |key| key.len else 0,
                .length = description.length,
                .kind = description.kind,
                .accepts_any_receiver = description.accepts_any_receiver,
            };
        }.member;
    }
};
/// The iterator objects of one interface's iterable, setlike or maplike
/// declaration: the C++ side's IteratorInterface, field for field. Its address,
/// constant for the process, names them (iterator_objects.zig).
pub const IteratorInterface = extern struct {
    next: FunctionCallback,
    /// "<Interface> Iterator", the class string.
    tag: [*]const u8,
    tag_length: i32,
    /// What its iterator prototype object inherits from.
    parent: Parent,

    pub const Parent = enum(u32) { iterator = 0, set_iterator = 1, map_iterator = 2 };
};
/// A new iterator object of `interface` over `target` (BORROWED; `this` for
/// null) at `place`, as the call's result; false, and nothing set, for none.
pub extern fn v8_FunctionCallbackInfo_SetReturnIterator(info: *const FunctionCallbackInfo, interface: *const IteratorInterface, target: ?*const Value, place: f64) bool;
/// `this`, an iterator object: its place, and the instance its target wraps,
/// null for one that is gone and for an iterator that ended
/// (`v8_FunctionCallbackInfo_EndIterator`).
pub extern fn v8_FunctionCallbackInfo_ReadIterator(info: *const FunctionCallbackInfo, place: *f64) ?*anyopaque;
/// `this`, an iterator object, lets go of its target.
pub extern fn v8_FunctionCallbackInfo_EndIterator(info: *const FunctionCallbackInfo) void;
/// `{ value, done: false }` as the call's result, a step of `this`: `key`,
/// `value`, or an Array of both - one value twice when they are one item - and
/// `this` is at `place` from here on; below zero, that is the caller's to
/// write. False, and nothing set, for a text V8 makes no String of.
pub extern fn v8_FunctionCallbackInfo_SetReturnStep(info: *const FunctionCallbackInfo, key: ?*const ListItem, value: ?*const ListItem, place: f64) bool;
/// `{ value: undefined, done: true }` as the call's result, the end of a walk:
/// a new object, a copy of the one the current realm prepared.
pub extern fn v8_FunctionCallbackInfo_SetReturnEnd(info: *const FunctionCallbackInfo) void;
/// The call's first argument, a callable, called with « `value`, `key`, this »
/// and the second argument for its `this`. False when it threw, which is the
/// call's exception from there on, or - `made` false - when V8 made no String
/// of a text.
pub extern fn v8_FunctionCallbackInfo_CallForPair(info: *const FunctionCallbackInfo, value: *const ListItem, key: *const ListItem, made: *bool) bool;
/// `v8_FunctionCallbackInfo_CallForPair` for each pair of `pairs`, an Array of
/// keys each followed by its value, until one throws.
pub extern fn v8_FunctionCallbackInfo_ForEachTaken(info: *const FunctionCallbackInfo, pairs: *Array) void;
/// `next` of an iterator whose target is such an Array.
pub extern fn v8_Iterator_NextOfTaken(info: *const FunctionCallbackInfo) callconv(.c) void;

/// `context`'s function for `member`: one a context. OWNED; null on failure.
pub extern fn v8_Context_MemberFunction(context: *Context, member: *const MemberFunction) ?*Function;
/// Define operation `member` on `object`: a data property holding `context`'s
/// function for it, with `attributes` (PropertyAttribute).
pub extern fn v8_Object_DefineOperation(object: *Object, context: *Context, member: *const MemberFunction, attributes: c_int) bool;
/// Define an attribute on `object`: an accessor property of `getter`'s name
/// whose functions are `context`'s for `getter` and `setter` (null:
/// undefined), visible to Object.getOwnPropertyDescriptor, with `attributes`.
pub extern fn v8_Object_DefineAccessor(object: *Object, context: *Context, getter: *const MemberFunction, setter: ?*const MemberFunction, attributes: c_int) bool;
/// The same two for every object that is made from `object_template` (BORROWED).
pub extern fn v8_ObjectTemplate_DefineOperation(object_template: *ObjectTemplate, member: *const MemberFunction, attributes: c_int) void;
pub extern fn v8_ObjectTemplate_DefineAccessor(object_template: *ObjectTemplate, getter: *const MemberFunction, setter: ?*const MemberFunction, attributes: c_int) void;
/// sizeof and offsets of the C++ side's MemberFunction, for the test that
/// pins this file's against them.
pub extern fn v8_MemberFunction_Layout(out: *[8]usize) void;
/// The FunctionTemplates the binding asked `isolate` for, those of
/// `v8_FunctionTemplate_New` and of member functions (tests: a second realm
/// asks for none).
pub extern fn v8_Debug_FunctionTemplatesMade(isolate: *Isolate) u64;

pub extern fn v8_Object_SetPrototype(object: *Object, context: *Context, prototype: *Value) bool;
/// Set the prototype using the newer V2 API that works properly with global objects
pub extern fn v8_Object_SetPrototypeV2(object: *Object, context: *Context, prototype: *Value) bool;
pub extern fn v8_Object_GetPrototype(object: *Object) ?*Value;
/// The prototype script sees: skips a global proxy's hidden JSGlobalObject.
pub extern fn v8_Object_GetPrototypeV2(object: *Object) ?*Value;

pub const AccessorNameGetterCallback = *const fn (property: *Name, info: *const PropertyCallbackInfo) callconv(.c) void;

/// %Error.prototype% of `context` - the realm's intrinsic. Caller owns it.
pub extern fn v8_Context_ErrorPrototype(context: *Context) ?*Object;
/// %AsyncIteratorPrototype% of `context` - the realm's intrinsic, by V8's own
/// name for it (no script is evaluated), kept per context. Caller owns it.
pub extern fn v8_Context_AsyncIteratorPrototype(isolate: *Isolate, context: *Context) ?*Value;
/// Whether two module handles name the same module.
pub extern fn v8_Module_Equals(a: *Module, b: *Module) bool;

pub extern fn v8_Object_SetLazyDataProperty(
    object: *Object,
    context: *Context,
    name: *Name,
    getter: AccessorNameGetterCallback,
    data: ?*Value,
) void;

/// `name` (UTF-8, internalized) as a lazy data property of every object V8
/// makes from `template` - a context's global, made from Window's instance
/// template: its first read calls `getter`, whose result replaces it as an
/// ordinary data property; writable, configurable, not enumerable (WebIDL
/// 3.7's interface object property). `index` is the property's data, read
/// back with `v8_PropertyCallbackInfo_DataInt32`. Blink installs every
/// exposed construct of a global this way, once per isolate
/// (IDLMemberInstaller::InstallExposedConstructs, Chromium
/// platform/bindings/idl_member_installer.cc). On the isolate's thread, the
/// isolate entered.
pub extern fn v8_ObjectTemplate_SetLazyDataPropertyIndexed(
    template: *ObjectTemplate,
    name: [*]const u8,
    name_len: c_int,
    getter: AccessorNameGetterCallback,
    index: i32,
) void;

/// The same on one object - a global made already (the per-realm
/// overload: a construct only some realms expose). False when V8 refused it.
pub extern fn v8_Object_SetLazyDataPropertyIndexed(
    object: *Object,
    context: *Context,
    name: [*]const u8,
    name_len: c_int,
    getter: AccessorNameGetterCallback,
    index: i32,
) bool;

/// The int32 a lazy data property's getter was given as its data
/// (`v8_ObjectTemplate_SetLazyDataPropertyIndexed`), or `fallback` when its
/// data is not one. No handle is made.
pub extern fn v8_PropertyCallbackInfo_DataInt32(info: *const PropertyCallbackInfo, fallback: i32) i32;

pub extern fn v8_Object_PreventExtensions(object: *Object, context: *Context) bool;
pub extern fn v8_Object_Has(context: *Context, obj: *Object, key: [*:0]const u8) bool;
pub extern fn v8_Object_GetPropertyWithSymbol(context: *Context, obj: *Object, symbol: *Symbol) ?*Value;

/// Create a property descriptor object for Object.getOwnPropertyDescriptor
/// Returns an object like: { value: <value>, writable: <bool>, enumerable: <bool>, configurable: <bool> }
/// This is the format expected by V8 when returning from descriptor callbacks
pub extern fn v8_CreateDataPropertyDescriptor(
    context: *Context,
    value: *Value,
    writable: bool,
    enumerable: bool,
    configurable: bool,
) ?*Object;

// Array operations
pub extern fn v8_Array_New(isolate: *Isolate, length: c_int) *Array;
pub extern fn v8_Array_Length(arr: *Array) u32;
pub extern fn v8_Array_Get(context: *Context, arr: *Array, index: u32) ?*Value;
/// CreateDataProperty(arr, index, value) - defines the element, never a [[Set]]
/// (no Array.prototype setter runs): for arrays the engine builds.
pub extern fn v8_Array_Set(arr: *Array, context: *Context, index: u32, value: *Value) bool;
/// arr.length = length (ArraySetLength: the elements past it deleted), making
/// no handle. False if it could not be written.
pub extern fn v8_Array_SetLength(arr: *Array, context: *Context, length: u32) bool;
/// Object.freeze(object). False if it could not be frozen.
pub extern fn v8_Object_Freeze(object: *Object, context: *Context) bool;
pub extern fn v8_Array_Dispose(arr: *Array) void;

// Script compilation and execution
pub extern fn v8_Script_Compile(context: *Context, source: *String) ?*Script;
/// Compile a script with source origin information (for error messages and source maps)
pub extern fn v8_Script_CompileWithOrigin(context: *Context, source: *String, resource_name: *String) ?*Script;
pub extern fn v8_Script_Run(context: *Context, script: *Script) ?*Value;
pub extern fn v8_Script_Dispose(script: *Script) void;

// ============================================================================
// V8 Exception Handling with TryCatch
// ============================================================================
//
// These types and functions provide detailed exception information when V8
// operations fail. The "_Safe" variants wrap operations with TryCatch to
// capture error messages, stack traces, and source location information.

/// V8 error information extracted from exceptions
/// Captures detailed exception data including message, stack trace, and source location.
/// All string fields are heap-allocated and must be freed via v8_FreeErrorInfo.
pub const V8ErrorInfo = extern struct {
    /// Whether an error occurred
    has_error: bool,
    /// Exception message (heap-allocated, null-terminated)
    message: ?[*:0]u8,
    /// Stack trace string (heap-allocated, null-terminated, may be null)
    stack_trace: ?[*:0]u8,
    /// Line number where error occurred (-1 if unknown)
    line_number: c_int,
    /// Column number where error occurred (-1 if unknown)
    column_number: c_int,
    /// Source line text (heap-allocated, null-terminated, may be null)
    source_line: ?[*:0]u8,
    /// Resource name/URL (heap-allocated, null-terminated, may be null)
    resource_name: ?[*:0]u8,
    /// The thrown value (Global<Value>*), or null when none was captured.
    /// OWNED BY THIS STRUCT: `v8_FreeErrorInfo` disposes it. A caller that
    /// needs the value after freeing the info must copy it into its own Global
    /// first (`v8_Global_Get` + `v8_Value_ToGlobal`).
    exception: ?*Value,
    /// The script that threw was compiled with muted errors (HTML "report an
    /// exception" steps 3-4); false when V8 names no script.
    muted: bool,
    /// The script that threw (v8::ScriptOrigin::ScriptId; 0: none is known), and
    /// the stack there, a Global<StackTrace> of this struct's: V8 takes one of
    /// any thrown value while a client has Runtime enabled. For the inspector
    /// (v8_Inspector_ExceptionThrown).
    script_id: c_int,
    thrown_at: ?*anyopaque,

    /// Get the message as a Zig slice
    pub fn getMessage(self: *const V8ErrorInfo) ?[]const u8 {
        if (self.message) |msg| {
            return std.mem.sliceTo(msg, 0);
        }
        return null;
    }

    /// Get the stack trace as a Zig slice
    pub fn getStackTrace(self: *const V8ErrorInfo) ?[]const u8 {
        if (self.stack_trace) |st| {
            return std.mem.sliceTo(st, 0);
        }
        return null;
    }

    /// Get the source line as a Zig slice
    pub fn getSourceLine(self: *const V8ErrorInfo) ?[]const u8 {
        if (self.source_line) |sl| {
            return std.mem.sliceTo(sl, 0);
        }
        return null;
    }

    /// Get the resource name as a Zig slice
    pub fn getResourceName(self: *const V8ErrorInfo) ?[]const u8 {
        if (self.resource_name) |rn| {
            return std.mem.sliceTo(rn, 0);
        }
        return null;
    }
};

/// Free a V8ErrorInfo structure, its strings and its `exception` Global
pub extern fn v8_FreeErrorInfo(info: ?*V8ErrorInfo) void;
/// What v8_Inspector_ExceptionThrown reads of `info`, for a report that is made later: the
/// script that threw and the stack there, and nothing else. Free it with v8_FreeErrorInfo.
pub extern fn v8_ErrorInfo_KeepSite(isolate: *Isolate, info: *const V8ErrorInfo) *V8ErrorInfo;

/// "Extract error information" for a thrown value that did not come through a
/// TryCatch (a rejected module evaluation promise, a stored parse error).
/// Returns a new info - free with v8_FreeErrorInfo - whose `exception` is a
/// fresh Global of the value, or null when given nothing to work with.
pub extern fn v8_Exception_GetErrorInfo(context: *Context, exception: *Value) ?*V8ErrorInfo;

/// Result of safe script compilation
pub const V8ScriptCompileResult = extern struct {
    /// Compiled script (null if compilation failed)
    script: ?*Script,
    /// Error information (null if compilation succeeded)
    error_info: ?*V8ErrorInfo,
    /// V8 had the text compiled, from a script of the same URL, place and
    /// host-defined options.
    compiled_before: bool,
};

/// Result of safe script execution
pub const V8ScriptRunResult = extern struct {
    /// Execution result value (null if execution failed)
    value: ?*Value,
    /// Error information (null if execution succeeded)
    error_info: ?*V8ErrorInfo,
};

/// Result of safe function calls
pub const V8FunctionCallResult = extern struct {
    /// Return value (null if call failed)
    value: ?*Value,
    /// Error information (null if call succeeded)
    error_info: ?*V8ErrorInfo,
};

/// Result of safe module compilation
pub const V8ModuleCompileResult = extern struct {
    /// Compiled module (null if compilation failed)
    module: ?*Module,
    /// Error information (null if compilation succeeded)
    error_info: ?*V8ErrorInfo,
    /// As V8ScriptCompileResult's.
    compiled_before: bool,
};

/// Result of safe module evaluation
pub const V8ModuleEvaluateResult = extern struct {
    /// Evaluation result value (null if evaluation failed)
    value: ?*Value,
    /// Error information (null if evaluation succeeded)
    error_info: ?*V8ErrorInfo,
};

/// Result of safe ToString conversion (WebIDL § 3.2.1 compliant)
pub const V8ToStringResult = extern struct {
    value: ?*String,
    exception: ?*Value,
};

pub extern fn v8_Value_ToString_Safe(value: *Value, context: *Context) *V8ToStringResult;
pub extern fn v8_FreeToStringResult(result: ?*V8ToStringResult) void;

/// Compile a script with TryCatch error handling
/// Returns both the compiled script (on success) and detailed error info (on failure).
/// Caller must free the result with v8_FreeScriptCompileResult.
pub extern fn v8_Script_Compile_Safe(context: *Context, source: *String) *V8ScriptCompileResult;

/// Compile a script with origin and TryCatch error handling
pub extern fn v8_Script_CompileWithOrigin_Safe(context: *Context, source: *String, resource_name: *String) *V8ScriptCompileResult;

/// Free a V8ScriptCompileResult (does not free the script if non-null)
pub extern fn v8_FreeScriptCompileResult(result: ?*V8ScriptCompileResult) void;

/// Run a compiled script with TryCatch error handling
/// Returns both the result value (on success) and detailed error info (on failure).
/// Caller must free the result with v8_FreeScriptRunResult.
pub extern fn v8_Script_Run_Safe(context: *Context, script: *Script) *V8ScriptRunResult;

/// Free a V8ScriptRunResult (does not free the value if non-null)
pub extern fn v8_FreeScriptRunResult(result: ?*V8ScriptRunResult) void;

/// Call a JavaScript function with TryCatch error handling
/// Returns both the return value (on success) and detailed error info (on failure).
/// Caller must free the result with v8_FreeFunctionCallResult.
pub extern fn v8_Function_Call_Safe(
    function: *Value,
    context: *Context,
    recv: ?*Value,
    argc: c_int,
    argv: ?[*]*Value,
) *V8FunctionCallResult;

/// Call a function with receiver and TryCatch error handling
pub extern fn v8_Function_CallWithReceiver_Safe(
    context: *Context,
    function: *Function,
    receiver: ?*Value,
    argc: c_int,
    argv: ?[*]*Value,
) *V8FunctionCallResult;

/// Free a V8FunctionCallResult (does not free the value if non-null)
pub extern fn v8_FreeFunctionCallResult(result: ?*V8FunctionCallResult) void;

/// Call `function` with `recv` (null = undefined) under a TryCatch and return
/// the COMPLETION: the result with `threw.* == false`, or the thrown VALUE
/// with `threw.* == true` - caught, not left pending. Null (with `threw`
/// true) only when `function` is not callable or the isolate is terminating.
/// A non-null result is a new Global<Value>* the caller owns.
/// Run `body(data)` under a TryCatch. Returns whether it threw; the thrown
/// value (the caller owns it) is in `exception.*` and the exception is
/// cleared. A terminating isolate is rethrown and reports false.
pub extern fn v8_RunCatching(isolate: *Isolate, body: *const fn (?*anyopaque) callconv(.c) void, data: ?*anyopaque, exception: *?*Value) bool;

/// A binding catch scope - what a [CEReactions] member's dispatch runs in
/// (Blink's CEReactionsScope holds a TryCatch the same way): an exception the
/// dispatch leaves pending is held by the scope, where
/// `v8_WithBindingExceptionSetAside` can set it aside, and rethrown when it ends.
/// The scope is catch_scope.zig's: this constructs its TryCatch in `storage`.
pub extern fn v8_TryCatch_Begin(storage: *TryCatchStorage, isolate: *Isolate) void;
/// The end of the TryCatch in `storage`: what it caught is thrown again.
pub extern fn v8_TryCatch_End(storage: *TryCatchStorage) void;
pub const TryCatchStorage = @import("v8_layout_reads.zig").TryCatchStorage;

/// Run `steps(data)` with what the innermost binding catch scope holds set
/// aside, then pending again in that scope; whatever the steps leave pending
/// is cleared. 0: ran. 1: ran, and a termination began inside the steps (it
/// stays in force; what was set aside is dropped with the script it ends).
/// -1: an exception is pending outside any binding catch scope (left pending;
/// the steps did not run). -2: the isolate is terminating (the steps did not
/// run).
pub extern fn v8_WithBindingExceptionSetAside(isolate: *Isolate, steps: *const fn (?*anyopaque) callconv(.c) void, data: ?*anyopaque) c_int;

pub extern fn v8_Function_CallCatching(
    context: *Context,
    function: *Value,
    recv: ?*Value,
    argc: c_int,
    argv: ?[*]const *Value,
    threw: *bool,
) ?*Value;

/// v8_Function_CallCatching for a Call that invokes no callback (the iterator
/// protocol of a WebIDL conversion): no kAuto microtask checkpoint follows it
/// at call depth 0 (v8_wrapper.cpp, NativeStepScope).
pub extern fn v8_Function_CallCatchingNativeStep(
    context: *Context,
    function: *Value,
    recv: ?*Value,
    argc: c_int,
    argv: ?[*]const *Value,
    threw: *bool,
) ?*Value;

/// Get(object, key) under a TryCatch: the value with `threw.* == false`, or the
/// thrown value with `threw.* == true`, caught rather than left pending. Null
/// with `threw` true only when there is nothing to report. A non-null result
/// is a new Global<Value>* the caller owns.
pub extern fn v8_Object_GetCatching(
    context: *Context,
    object: *Value,
    key: [*]const u8,
    key_len: c_int,
    threw: *bool,
) ?*Value;

/// GitHub #659, #948 (protocol_conversions.zig `createSequence`): whether
/// `value` is an Array whose iteration is the default one - its prototype the
/// current realm's initial Array.prototype, V8's ArrayIteratorLookupChain
/// protector intact - so a by-index read is what its iterator does.
pub extern fn v8_Sequence_IteratesByDefault(value: *Value) bool;
/// The length of an Array (0 for anything else).
pub extern fn v8_Sequence_ArrayLength(array: *Value) u32;
/// What a step of an Array's iterator came to (v8_wrapper.cpp ArrayStep).
pub const ArrayStep = enum(u8) { item, over, threw };
/// The step of `array`'s iterator at `index`: the length, and past it `over` and null; else [[Get]](array, index) under a
/// TryCatch - the item, or `threw` and what was thrown, null when there is nothing to report. A non-null result is a new
/// Global<Value>* the caller owns.
pub extern fn v8_Sequence_ArrayStepCatching(context: *Context, array: *Value, index: u32, step: *ArrayStep) ?*Value;
/// Debug builds: every index below the length is an own data property.
pub extern fn v8_Sequence_DebugOwnDataElements(context: *Context, array: *Value) bool;

/// A second, independently owned Global for the same value. Null for null/empty.
pub extern fn v8_Global_Clone(global: ?*Value) ?*Value;

/// The value `global` holds, MOVED into a Global of the caller's own: no V8
/// handle is made, and `global` is left empty, still its owner's to dispose.
/// Null for null/empty. engine.keepCallbackFunction's (and
/// keepCallbackInterface's) move.
pub extern fn v8_Global_TakeOver(global: ?*CallbackGlobal) ?*Value;

/// The Global the binding made for a borrowed callback value: a type of its own, so that a handle that is no Global - an
/// argument's, whose word names the call's frame (v8_layout.argumentHandle) - can be given neither to
/// v8_Global_TakeOver, which moves from it, nor to v8_Global_DisposeCallbackValue, which frees it.
/// interface.callbackGlobal makes every one.
pub const CallbackGlobal = opaque {};

/// The binding's Global for a callback-function value, when its call is over:
/// deleted at once when a take emptied it, disposed otherwise.
pub extern fn v8_Global_DisposeCallbackValue(global: ?*CallbackGlobal) void;

/// Tests: how many Globals carry a realm tag, and whether `global` does.
pub extern fn v8_Debug_RealmTaggedHandleCount() usize;
pub extern fn v8_Debug_IsRealmTagged(global: ?*Value) bool;
/// How many weakened tagged handles the current isolate's detached realms'
/// stores keep (v8_wrapper.cpp IsolateData::retained_tags). For tests.
pub extern fn v8_Debug_RetainedTagHandleCount() usize;
/// How many of the current isolate's weakened tagged handles were disposed
/// while it was not the current isolate. For tests.
pub extern fn v8_Debug_RetainedTagMisses() usize;
/// The wrapper class id on a Global's node: the ledger's kind (low byte) and
/// the map flags (0x8000 armed, 0x4000 realm-tagged). For tests.
pub extern fn v8_Debug_HandleClassId(handle: ?*anyopaque) u16;
/// Write a Global's node class id. For tests.
pub extern fn v8_Debug_SetHandleClassId(handle: ?*anyopaque, class_id: u16) void;
/// The address of a Global's node in V8's global-handle table. For tests.
pub extern fn v8_Debug_HandleNode(handle: ?*anyopaque) ?*anyopaque;

/// Run `body(data)` with V8's automatic microtask execution suppressed
/// (Isolate::SuppressMicrotaskExecutionScope, held on the C++ stack).
pub extern fn v8_RunWithMicrotasksSuppressed(
    isolate: *Isolate,
    body: *const fn (?*anyopaque) callconv(.c) void,
    data: ?*anyopaque,
) void;

/// promise.[[PromiseIsHandled]] = true (WebIDL "mark as handled"). No-op for a non-promise.
pub extern fn v8_Promise_MarkAsHandled(promise: ?*Value) void;

/// ArrayBufferView kinds; the order is shared with v8_wrapper.cpp (CraneViewKind).
/// A new kind is appended: float16 came after data_view.
pub const ViewKind = enum(c_int) {
    int8,
    uint8,
    uint8_clamped,
    int16,
    uint16,
    int32,
    uint32,
    float32,
    float64,
    bigint64,
    biguint64,
    data_view,
    float16,

    /// Element size from the typed array constructors table (1 for DataView).
    pub fn elementSize(self: ViewKind) usize {
        return switch (self) {
            .int8, .uint8, .uint8_clamped, .data_view => 1,
            .int16, .uint16, .float16 => 2,
            .int32, .uint32, .float32 => 4,
            .float64, .bigint64, .biguint64 => 8,
        };
    }
};

pub const ViewInfo = extern struct {
    kind: ViewKind,
    byte_offset: usize,
    byte_length: usize,
    /// [[ArrayLength]], or the byte length for a DataView.
    length: usize,
    buffer_byte_length: usize,
    buffer_detached: bool,
    buffer_shared: bool,
    /// IsFixedLengthArrayBuffer([[ViewedArrayBuffer]]) is false: a resizable
    /// ArrayBuffer or a growable SharedArrayBuffer.
    buffer_resizable: bool,
};

/// Describe an ArrayBufferView. False when `view` is not one of a known kind.
pub extern fn v8_ArrayBufferView_Describe(view: *Value, out: *ViewInfo) bool;
/// view.[[ViewedArrayBuffer]] as a new owned Global.
pub extern fn v8_ArrayBufferView_Buffer(view: *Value) ?*Value;
/// Construct(ctor-of-kind, « buffer, byteOffset, length »); `length` in
/// elements (bytes for a DataView). New owned Global, or null when it does not fit.
pub extern fn v8_ArrayBufferView_New(kind: ViewKind, buffer: *Value, byte_offset: usize, length: usize) ?*Value;
/// AllocateArrayBuffer(%ArrayBuffer%, byteLength). New owned Global, or null on failure.
pub extern fn v8_ArrayBuffer_Allocate(byte_length: usize) ?*Value;
/// A new one with a copy of the bytes. Null where there is no memory for them.
pub extern fn v8_ArrayBuffer_OfBytes(bytes: [*]const u8, length: usize) ?*Value;
/// Streams § 8.3 CanTransferArrayBuffer(O).
pub extern fn v8_ArrayBuffer_CanTransfer(buffer: *Value) bool;
/// Streams § 8.3 TransferArrayBuffer(O): detach and return a new owned
/// ArrayBuffer over the same data block; null when it cannot be transferred.
pub extern fn v8_ArrayBuffer_Transfer(buffer: *Value) ?*Value;
/// Data pointer and byte length; false when detached or not an ArrayBuffer.
pub extern fn v8_ArrayBuffer_Bytes(buffer: *Value, data: *?*anyopaque, byte_length: *usize) bool;

/// HTML "queue a microtask" on the isolate's own queue; `callback` owns `data`.
pub const ZigMicrotaskCallback = *const fn (data: ?*anyopaque) callconv(.c) void;
pub extern fn v8_Isolate_QueueMicrotask(isolate: *Isolate, callback: ZigMicrotaskCallback, data: ?*anyopaque) void;

/// Settlement callback for `v8_Promise_React`: `value` is a new Global<Value>* the
/// callee owns, `rejected` says which way the promise settled.
pub const ZigReactionCallback = *const fn (data: ?*anyopaque, value: ?*Value, rejected: bool) callconv(.c) void;

/// WebIDL "react to" `promise`: `callback(data, value, rejected)` runs exactly
/// once, when the promise settles - unless the reaction was disarmed first
/// (`v8_Reaction_Disarm(holder)`). False (and no call, ever) if `promise` is
/// not a promise. The derived promise is marked handled. `holder_out`
/// receives the reaction's holder - the [[data]] of its one function, both
/// onFulfilled and onRejected (v8_wrapper.cpp, lane str652) - as a new
/// STRONG Global the caller owns (weaken or dispose it: strong, it keeps the
/// realm alive). The steps run in `context`'s realm. `kept` (BORROWED), an
/// object the steps run on: the holder keeps it until the steps have run.
pub extern fn v8_Promise_React(
    context: *Context,
    promise: *Value,
    kept: ?*Value,
    callback: ZigReactionCallback,
    data: ?*anyopaque,
    holder_out: *?*Value,
) bool;

/// PerformPromiseThen(`promise`, F, undefined, a new capability), F a native
/// function that returns undefined: the capability's promise, a new Global the
/// caller owns. Null when `promise` is no promise.
pub extern fn v8_Promise_ThenUndefined(context: *Context, promise: *Value) ?*Value;

/// Disarm a reaction (`v8_Promise_React`'s holder): a job that still runs its
/// function - another realm's promise settling after the reaction's realm
/// ended - does nothing. An empty handle is left alone. No script, no
/// checkpoint.
pub extern fn v8_Reaction_Disarm(holder: *Value) void;

/// `v8_Promise_React` with a function its realm's pool kept (batch B1b):
/// `holder` (BORROWED) - a reaction holder of `context`'s realm whose
/// reaction ended by its own settlement - re-armed with `callback(data)`,
/// its function reacting to `promise`. False - `callback` never runs - when
/// the holder is empty, still armed or no holder, or the reaction could not
/// be attached: the caller makes a new function.
pub extern fn v8_Promise_ReactAgain(
    context: *Context,
    promise: *Value,
    kept: ?*Value,
    holder: *Value,
    callback: ZigReactionCallback,
    data: ?*anyopaque,
) bool;

/// A settled reaction's holder made ready for its realm's pool: weak with no
/// finalizer.
pub extern fn v8_Reaction_Pool(holder: *Value) void;

/// A pooled holder let go (disposed and counted).
pub extern fn v8_Reaction_PoolRelease(holder: *Value) void;

/// `array[index] = undefined` in the array's own creation context: how a
/// reaction's holder or an asynchronous iterator's state is disarmed. `array`
/// BORROWED; an empty handle or a non-array is left alone. Runs no script.
pub extern fn v8_Array_ClearElement(array: *Value, index: u32) void;

/// Get the [[BoundTargetFunction]] of a bound function.
/// Used for implementing GetFunctionRealm algorithm per ECMA-262 §7.3.22.
/// Returns null if the value is not a bound function.
pub extern fn v8_BoundFunction_GetBoundTargetFunction(func: *Function) ?*Function;

/// Get the creation context (realm) of a function.
/// This is the context where the function was instantiated, which is critical
/// for cross-realm constructor support per WebIDL §3.7.2.
pub extern fn v8_Function_GetCreationContext(func: *Function) ?*Context;

/// Compile an ES module with TryCatch error handling
/// Returns both the compiled module (on success) and detailed error info (on failure).
/// Caller must free the result with v8_FreeModuleCompileResult.
pub extern fn v8_Module_Compile_Safe(
    context: *Context,
    source: *String,
    resource_name: ?*String,
) *V8ModuleCompileResult;

/// Free a V8ModuleCompileResult (does not free the module if non-null)
pub extern fn v8_FreeModuleCompileResult(result: ?*V8ModuleCompileResult) void;

/// Evaluate a module with TryCatch error handling
/// Returns both the result value (on success) and detailed error info (on failure).
/// Caller must free the result with v8_FreeModuleEvaluateResult.
pub extern fn v8_Module_Evaluate_Safe(context: *Context, module: *Module) *V8ModuleEvaluateResult;

/// Free a V8ModuleEvaluateResult (does not free the value if non-null)
pub extern fn v8_FreeModuleEvaluateResult(result: ?*V8ModuleEvaluateResult) void;

// ============================================================================
// ES Module API
// ============================================================================

/// Module status values
/// Spec: https://tc39.es/ecma262/#sec-moduleevaluation
pub const ModuleStatus = enum(c_int) {
    Uninstantiated = 0,
    Instantiating = 1,
    Instantiated = 2,
    Evaluating = 3,
    Evaluated = 4,
    Errored = 5,
};

/// Compile source code as an ES Module
/// Returns null on compilation error (syntax error, etc.)
///
/// @param context - V8 context for compilation
/// @param source - Module source code as V8 String
/// @param resource_name - Module specifier/URL (for error messages and source maps)
/// @return Global<Module>* or null on error
pub extern fn v8_Module_Compile(
    context: *Context,
    source: *String,
    resource_name: ?*String,
) ?*Module;

/// Get the number of import requests in a module
/// Used to iterate over module's import statements.
///
/// @param module - The compiled module
/// @return Number of imports
pub extern fn v8_Module_GetModuleRequestsLength(module: *Module) c_int;

/// Get the module specifier (import path) at the given index
/// Caller must free the returned string with v8_FreeString.
///
/// @param module - The compiled module
/// @param index - Import index (0 to GetModuleRequestsLength-1)
/// @return Import specifier string (owned by caller) or null
pub extern fn v8_Module_GetModuleRequest(module: *Module, index: c_int) ?[*:0]u8;

/// Free a string allocated by v8_Module_GetModuleRequest
pub extern fn v8_FreeString(str: ?[*:0]u8) void;

/// The "type" import attribute of the module request at `index`, or null.
/// Free a non-null result with v8_FreeString. `status.*` is 0 (no type),
/// 1 (type returned), -1 (the request names an attribute other than "type",
/// which the host must reject) or -2 (index out of range).
pub extern fn v8_Module_GetModuleRequestType(module: *Module, index: c_int, status: *c_int) ?[*:0]u8;

/// Create a JSON module script's record: parse `source` as JSON and wrap the
/// value in a synthetic module whose only export is "default".
/// Returns the module (dispose with v8_Module_Dispose) or null with
/// `out_error.*` set (free with v8_FreeErrorInfo; its `exception` is the
/// SyntaxError JSON.parse threw).
pub extern fn v8_Module_CreateJsonModule(
    context: *Context,
    source: [*]const u8,
    source_len: c_int,
    name: [*]const u8,
    name_len: c_int,
    out_error: *?*V8ErrorInfo,
) ?*Module;
/// ECMA-262 CreateDefaultExportSyntheticModule: a synthetic module whose only
/// export, "default", is `value` once evaluated. Dispose with v8_Module_Dispose.
pub extern fn v8_Module_CreateDefaultExportSyntheticModule(context: *Context, value: *Value, name: [*]const u8, name_len: c_int) ?*Module;

/// Get the module's current status
///
/// @param module - The module to query
/// @return ModuleStatus value
pub extern fn v8_Module_GetStatus(module: *Module) c_int;

/// Evaluate the module (execute top-level code)
/// The module must be instantiated first.
/// Returns the module's completion value, or null on error.
///
/// @param context - V8 context
/// @param module - The instantiated module
/// @return Evaluation result value, or null on error
pub extern fn v8_Module_Evaluate(context: *Context, module: *Module) ?*Value;

/// Get the module's exception (if status is Errored)
/// Only valid when GetStatus returns ModuleStatus.Errored.
///
/// @param module - The errored module
/// @return Exception value, or null if not errored
pub extern fn v8_Module_GetException(module: *Module) ?*Value;

/// Get the module's namespace object (exports)
/// Returns an object with the module's exported bindings.
///
/// @param module - The evaluated module
/// @return Namespace object, or null if not yet evaluated
pub extern fn v8_Module_GetModuleNamespace(module: *Module) ?*Object;

/// Get the module's identity hash (for use as map key)
/// This is a stable identifier for the module instance.
///
/// @param module - The module
/// @return Hash value suitable for use in hash maps
pub extern fn v8_Module_GetIdentityHash(module: *Module) c_int;

/// Dispose a module handle
///
/// @param module - The module to dispose
pub extern fn v8_Module_Dispose(module: *Module) void;

/// Check if a module or any of its dependencies has top-level await
///
/// Per TC39 TLA spec, this returns true if the module graph contains
/// any async module (i.e., module with top-level await).
/// Must be called after module instantiation.
///
/// @param module - Compiled and instantiated module handle
/// @return true if the module or any dependency has TLA
pub extern fn v8_Module_IsGraphAsync(module: *Module) bool;

// ============================================================================
// Dynamic Import (import() expression) Support
// ============================================================================

/// Resolve a dynamic import promise with a module namespace
///
/// Called from Zig when module loading succeeds.
///
/// @param context - V8 Context* from callback
/// @param resolver - V8 PromiseResolver* from callback
/// @param module_namespace - V8 Object* (module namespace from v8_Module_GetModuleNamespace)
pub extern fn v8_DynamicImport_Resolve(
    context: *anyopaque,
    resolver: *anyopaque,
    module_namespace: *Object,
) void;

/// Reject a dynamic import promise with `value` (a Global<Value>* the caller
/// keeps), consuming `context` and `resolver` like Resolve and Reject.
pub extern fn v8_DynamicImport_RejectWithValue(
    context: *anyopaque,
    resolver: *anyopaque,
    value: ?*Value,
) void;

/// Reject a dynamic import promise with an error
///
/// Called from Zig when module loading fails.
///
/// @param context - V8 Context* from callback
/// @param resolver - V8 PromiseResolver* from callback
/// @param error_message - Error message string
/// @param error_message_len - Length of error message
pub extern fn v8_DynamicImport_Reject(
    context: *anyopaque,
    resolver: *anyopaque,
    error_message: [*]const u8,
    error_message_len: c_int,
) void;

/// Let go of a dynamic import's `context` and `resolver` without settling its
/// promise (engine.discardDynamicImport), consuming both like Resolve and
/// Reject. Runs no script and needs no entered context.
pub extern fn v8_DynamicImport_Discard(context: *anyopaque, resolver: *anyopaque) void;

// ShadowRealm support

/// The process's HostCreateShadowRealmContextCallback dispatcher: invoked
/// when JavaScript code executes `new ShadowRealm()` in an isolate that
/// enabled ShadowRealms, with the initiator context (a Global<Context>*,
/// readable during the call). Returns a Global<Context>* to the new
/// ShadowRealm context, or null - the C++ side then throws a TypeError if
/// nothing is pending.
pub const ShadowRealmContextDispatch = *const fn (initiator_context: ?*anyopaque) callconv(.c) ?*anyopaque;

/// Set the process's ShadowRealm dispatcher: once, while the process starts
/// (engine.initializeEngine), before any agent's thread runs.
pub extern fn v8_SetShadowRealmContextDispatcher(dispatch: ShadowRealmContextDispatch) void;

/// Let `isolate` make ShadowRealms, through the process's dispatcher.
pub extern fn v8_Isolate_EnableShadowRealms(isolate: *Isolate) void;

/// Create a Global<Context>* handle from a Context*
///
/// This is used when Zig needs to pass a context back to C++ as a Global handle.
/// The returned handle is tracked and will be cleaned up on isolate disposal.
///
/// @param isolate - V8 Isolate
/// @param context - Local context pointer (from v8_Context_New* functions)
/// @return Global<Context>* that the caller owns, or null on failure
pub extern fn v8_Context_GlobalHandle_New(isolate: *Isolate, context: *Context) ?*anyopaque;

/// Dispose a Global<Context>* handle
///
/// @param handle - Global<Context>* to dispose
pub extern fn v8_Context_GlobalHandle_Dispose(handle: ?*anyopaque) void;

// Exception handling
pub extern fn v8_Exception_TypeError(message: *String) ?*Value;
pub extern fn v8_Exception_RangeError(message: *String) ?*Value;
pub extern fn v8_Exception_SyntaxError(message: *String) ?*Value;
pub extern fn v8_Exception_Error(message: *String) ?*Value;
pub extern fn v8_TryCatch_Exception(context: *Context) ?*Value;

// Cross-realm exception handling
// These functions support throwing exceptions from a specific context/realm.
// Per WebIDL spec, when a method throws TypeError for invalid `this`, the
// TypeError must come from the method's realm (where it was defined), not
// the caller's realm.

/// Get the context in which an object was created (for cross-realm support).
/// Returns null if the object's creation context is unavailable.
pub extern fn v8_Object_GetCreationContext(obj: *Object) ?*Context;

/// Get the context in which an object was created (raw pointer version).
/// Used in callbacks where we have raw Local<Object> pointers, not Global handles.
/// Returns null if the object's creation context is unavailable.
pub extern fn v8_Object_GetCreationContext_Raw(obj_ptr: *const anyopaque) ?*Context;

/// Create TypeError in a specific context (for cross-realm errors).
/// This enters the context before creating the error, ensuring the
/// TypeError constructor comes from the correct realm.
pub extern fn v8_Exception_TypeErrorInContext(context: *Context, message: *String) ?*Value;

/// Create RangeError in a specific context (for cross-realm errors).
pub extern fn v8_Exception_RangeErrorInContext(context: *Context, message: *String) ?*Value;

/// Create SyntaxError in a specific context (for cross-realm errors).
pub extern fn v8_Exception_SyntaxErrorInContext(context: *Context, message: *String) ?*Value;

/// Create Error in a specific context (for cross-realm errors).
pub extern fn v8_Exception_ErrorInContext(context: *Context, message: *String) ?*Value;

/// The `stack` of a DOMException that the browser makes: an own property of `wrapper` from the stack as it is now, in `context`'s realm
/// (v8::Exception::CaptureStackTrace; Blink V8ThrowDOMException::AttachStackProperty). Both BORROWED.
pub extern fn v8_PlatformWrapper_CaptureStack(isolate: *Isolate, context: *Context, wrapper: *Value) void;
/// The calls that led to the construct call `info`, for the exception that it makes: COUNTED, the caller's. Null when there are none to tell
/// of (v8_wrapper.cpp, "WHERE A SCRIPT MADE AN EXCEPTION").
pub extern fn v8_FunctionCallbackInfo_TakeTrace(info: *const FunctionCallbackInfo) ?*@import("runtime").ScriptTrace;
/// v8_wrapper.cpp's CraneExceptionTexts, field for field: what the `stack` of an exception is made of, BORROWED.
pub const ExceptionTexts = extern struct {
    name: [*]const u8,
    name_length: usize,
    message: [*]const u8,
    message_length: usize,
    trace: ?*const @import("runtime").ScriptTrace,
};
/// Who says that of a platform object's instance: false for one that is no exception.
pub extern fn v8_Isolate_SetExceptionTexts(isolate: *Isolate, texts: *const fn (instance: *anyopaque, texts: *ExceptionTexts) callconv(.c) bool) void;
/// `context`'s Error.prototype has the accessor `stack` from here: once a realm, before its first script.
pub extern fn v8_Realm_InstallErrorStack(isolate: *Isolate, context: *Context) void;
/// Tests: the traces that V8 made for exceptions of `isolate`'s scripts (0), the exceptions that took one that was there (1), and the traces
/// that live (2).
pub extern fn v8_Debug_ScriptTraces(isolate: *Isolate, which: c_int) u64;

/// Get the creation context of an object's prototype.
/// This walks up the prototype chain to find the context where the method/property
/// was defined, which is needed for cross-realm error handling.
pub extern fn v8_Object_GetPrototypeCreationContext(obj: *Object) ?*Context;

// Special values
pub extern fn v8_Undefined(isolate: *Isolate) ?*Value;
pub extern fn v8_Null(isolate: *Isolate) ?*Value;

// Boolean creation
pub extern fn v8_Boolean_New(isolate: *Isolate, value: bool) ?*Value;

// Value persistence - convert Local to Global
/// Persist a Local value to a Global handle.
/// Takes a Local<Value> internal pointer and creates a tracked Global<Value>*.
/// Use this to safely store/return values that came from Local handles.
pub extern fn v8_Value_Persist(isolate: *Isolate, local_ptr: ?*anyopaque) ?*Value;

// Number creation
pub extern fn v8_Number_New(isolate: *Isolate, value: f64) *Number;
pub extern fn v8_Integer_New(isolate: *Isolate, value: i32) *Number;

// FunctionTemplate (for namespace and interface bindings)
pub extern fn v8_FunctionTemplate_New(isolate: *Isolate, callback: ?FunctionCallback, data: ?*Value) ?*FunctionTemplate;
/// Who says which instance stands for the objects of the `kinds` interfaces that have no state: `instance`, of the realm whose entry
/// it is given (v8_Context_RealmEntry). BORROWED, or null.
pub extern fn v8_Isolate_SetStatelessInstances(isolate: *Isolate, kinds: u16, instance: *const fn (isolate: *Isolate, realm_entry: *anyopaque, number: u16) callconv(.c) ?*anyopaque) void;
/// What the first field of an object with nothing beside it says, less the number of its interface (v8_wrapper.cpp kStatelessMark).
pub const stateless_mark: i32 = 0x57A700;
/// Who makes the instance that an object of numbers becomes the wrapper of (number_objects.zig), of one of the `kinds` interfaces that
/// are numbered after those with no state: `instance`, given the object, OWNED, and its numbers. BORROWED, or null.
pub extern fn v8_Isolate_SetNumberObjects(isolate: *Isolate, kinds: u16, described: [*]const @import("number_objects.zig").Described, instance: *const fn (isolate: *Isolate, realm_entry: *anyopaque, kind: u16, object: *Object, numbers: *const [@import("number_objects.zig").most]f64) callconv(.c) ?*anyopaque) void;
/// The return value is a copy of `prepared`, a realm's prepared object of an interface, by the weak handle v8_Context_PreparedObject made.
pub extern fn v8_FunctionCallbackInfo_ReturnCopy(info: *const FunctionCallbackInfo, prepared: *const Object) void;
/// Internal field `field` of `this`, which its template has, is the call's argument `index` from here. False, with nothing done, when that is
/// no Number.
pub extern fn v8_FunctionCallbackInfo_SetNumber(info: *const FunctionCallbackInfo, field: u32, index: u32) bool;
/// The same of the object that is the call's result, with `number`.
pub extern fn v8_FunctionCallbackInfo_SetReturnedNumber(info: *const FunctionCallbackInfo, field: u32, number: f64) void;
/// The numbers that `this` is, and of which interface; 0, with nothing written, for any other object.
pub extern fn v8_FunctionCallbackInfo_ReceiverNumbers(info: *const FunctionCallbackInfo, numbers: *[@import("number_objects.zig").most]f64) u16;
/// The numbers that argument `index` of the call has as an Array, each a Number and the Array iterated as every one is, unless a page changed
/// that: how many there are, copied to `numbers`, which has room for `most`; -1 for any other argument, with nothing done.
pub extern fn v8_FunctionCallbackInfo_ArrayNumbers(info: *const FunctionCallbackInfo, index: c_int, numbers: [*]f64, most: u32) i32;
/// The numbers of argument `index`, when it is an object of numbers whose attributes a page has not changed: each that a dictionary would
/// have asked it for is one of them, or what its interface says of every such object. The number of its interface, or 0 with nothing done.
pub extern fn v8_FunctionCallbackInfo_ArgumentNumbers(info: *const FunctionCallbackInfo, index: c_int, numbers: *[@import("number_objects.zig").most]f64) u16;
/// Field `field` of `this` has the Number `number`. (It allocates.)
pub extern fn v8_FunctionCallbackInfo_SetReceiverNumber(info: *const FunctionCallbackInfo, field: u32, number: f64) void;
/// The realm that made `this`, an object: its context's entry (context_manager.zig `hosted`), or null.
pub extern fn v8_FunctionCallbackInfo_ReceiverRealm(info: *const FunctionCallbackInfo) ?*anyopaque;
/// A new object of the call's realm, its result: `shape`'s members with `values`. False, and nothing set, for none.
pub extern fn v8_FunctionCallbackInfo_SetReturnShaped(info: *const FunctionCallbackInfo, shape: *const DictionaryShape, values: [*]const DictionaryValue) bool;
/// The same object of `context`'s realm: owned, or null.
pub extern fn v8_Object_NewShaped(context: *Context, shape: *const DictionaryShape, values: [*]const DictionaryValue) ?*Value;
/// The value of the HeapNumber at the tagged address `number`. Makes no handle, and may be called in a fast call.
pub extern fn v8_HeapNumber_Value(number: usize) f64;
/// The number of the interface that `object` is of when it is one of theirs, and 0 for any other.
pub extern fn v8_Object_StatelessNumber(isolate: *Isolate, object: *Object) u16;
/// The object V8 made for the construct call `info`, of the interface numbered `number` of them, is whole, and script's.
pub extern fn v8_FunctionCallbackInfo_GiveStateless(info: *const FunctionCallbackInfo, number: u16) void;
/// What a member's fast call answers with (v8_wrapper.cpp fastCallOf).
pub const FastAnswer = enum(u8) { boolean = 0, int32 = 1, uint32 = 2, number = 3 };

/// One function of a member's - an attribute's getter or setter, an operation - as its template is made (v8_wrapper.cpp
/// TemplateFunction).
pub const TemplateFunction = extern struct {
    callback: FunctionCallback,
    /// FunctionTemplate::SetAcceptAnyReceiver: false runs WebIDL's security check.
    accepts_any_receiver: bool = true,
    fast_answer: FastAnswer = .boolean,
    /// The template V8 checks `this` against before it calls, the function's v8::Signature (signatureOf): it refuses an object
    /// made from neither it nor a template that inherits from it with a TypeError. Null for none.
    receiver: ?*FunctionTemplate = null,
    /// What V8's optimized code calls in place of `callback` (fastCallOf): `fn (receiver: usize, options: usize) callconv(.c)`
    /// the answer. Null for none.
    fast: ?*const anyopaque = null,
};

/// What a member's function is beside the addresses in its TemplateFunction, in one word that a call hands over in a register
/// (binding_plumbing.zig registerAttribute, registerMethod).
///
/// A TemplateFunction is written there, on the stack. As the constant that it is where each member is registered it has addresses in it, and
/// the system writes every page of such constants when a process starts: 5,500 functions' were 190 kB of what each crane held on a Mac, for
/// templates that a start from the snapshot makes none of (GitHub #916).
pub const FunctionKind = packed struct(u16) {
    accepts_any_receiver: bool = true,
    /// Whether the function has a v8::Signature, its interface's template (TemplateFunction.receiver).
    signed: bool = false,
    _: u6 = 0,
    fast_answer: FastAnswer = .boolean,
};

pub extern fn v8_FunctionTemplate_GetFunction(function_template: *FunctionTemplate, context: *Context) ?*Function;
pub extern fn v8_FunctionTemplate_Dispose(tpl: *FunctionTemplate) void;
pub extern fn v8_FunctionTemplate_SetClassName(tpl: *FunctionTemplate, name: *String) void;
/// Returns a NEWLY ALLOCATED handle, despite V8's own `InstanceTemplate()`
/// returning a borrowed `Local`. Dispose it with `v8_ObjectTemplate_Dispose`.
pub extern fn v8_FunctionTemplate_InstanceTemplate(tpl: *FunctionTemplate) *ObjectTemplate;

/// Release a handle from `v8_FunctionTemplate_InstanceTemplate`.
pub extern fn v8_ObjectTemplate_Dispose(tpl: *ObjectTemplate) void;
pub extern fn v8_FunctionTemplate_PrototypeTemplate(tpl: *FunctionTemplate) *ObjectTemplate;
/// A new wrapper object for an instance of the interface whose constructor
/// template is `template`, in `context`: its instance template's NewInstance
/// there, whose [[Prototype]] is the realm's interface prototype object (V8
/// instantiates the template's function once per context: the realm's
/// interface object; v8_wrapper.cpp says why). No name, no lookup, no script.
/// One call and one Global, the wrapper's, OWNED (v8_Object_Dispose); null
/// when the instance cannot be made. A realm whose interface objects are
/// built on first read builds this interface's first
/// (template_registry.wrapInstanceAsV8Object). A copy of the realm's prepared
/// object of the interface, which `interface_index` - its registration index
/// in this isolate (isolate_templates.Registered) - finds in the context.
pub extern fn v8_FunctionTemplate_NewWrapper(template: *FunctionTemplate, context: *Context, interface_index: u16) ?*Object;
/// Make `context`'s prepared object of `template`, whose registration index
/// is `interface_index`: the second template of the interface whose own is
/// `own`, for its objects with no native half (held_objects.zig), an heir of
/// that one. Its [[Prototype]] is the realm's interface prototype object, as
/// theirs is. False when it could not be made.
pub extern fn v8_FunctionTemplate_PrepareHeir(template: *FunctionTemplate, own: *FunctionTemplate, context: *Context, interface_index: u16) bool;
/// Give `template`, such an heir whose objects are lists, the `length` that
/// `own`'s prototype template has: V8 makes an Array of a list in one call only
/// where the two are one (v8_wrapper.cpp says where it asks).
pub extern fn v8_FunctionTemplate_TakeLength(template: *FunctionTemplate, own: *FunctionTemplate) void;
/// The prepared objects `isolate`'s realms have made: one a realm for each
/// interface it wraps an object of (tests). 0 for an isolate the adapter did
/// not make.
pub extern fn v8_Debug_PreparedObjects(isolate: ?*Isolate) u64;
/// The Uint8Arrays of a few bytes that the binding made on V8's own heap in
/// `isolate` (v8_FunctionCallbackInfo_SetReturnUtf8), in the builds that
/// test alone.
pub extern fn v8_Debug_ArraysOnHeap(isolate: ?*Isolate) u64;

/// The members and constructs that were put on the isolate's objects by a call
/// each (v8_wrapper.cpp IsolateData.members_defined); 0 for null.
pub extern fn v8_Debug_MembersDefined(isolate: ?*Isolate) u64;

pub extern fn v8_FunctionTemplate_Inherit(tpl: *FunctionTemplate, parent: *FunctionTemplate) void;
pub extern fn v8_FunctionTemplate_SetLength(tpl: *FunctionTemplate, length: c_int) void;

/// Check if an object is an instance of this FunctionTemplate.
/// Used for [LegacyLenientThis] attribute checking per WebIDL §4.3.10.
pub extern fn v8_FunctionTemplate_HasInstance(tpl: *FunctionTemplate, object: *Object) bool;

/// Mark this function template as having a read-only "prototype" property.
/// This also removes the legacy "arguments" and "caller" properties, making
/// the function behave like a strict mode ES6+ function.
/// Call this for WebIDL interface constructors.
pub extern fn v8_FunctionTemplate_ReadOnlyPrototype(tpl: *FunctionTemplate) void;

/// Remove the "prototype" property from functions created by this template.
/// Use for methods and getters which should not have a prototype property.
/// This also removes "arguments" and "caller".
pub extern fn v8_FunctionTemplate_RemovePrototype(tpl: *FunctionTemplate) void;

/// Set a call handler on a FunctionTemplate.
/// This is required for objects marked as undetectable (like document.all)
/// because V8 requires undetectable objects to be callable.
/// The callback is invoked when instances are called like functions.
pub extern fn v8_FunctionTemplate_SetCallHandler(
    tpl: *FunctionTemplate,
    callback: FunctionCallback,
    data: ?*anyopaque,
) void;

// Function
pub extern fn v8_Function_Dispose(fn_ptr: *Function) void;

/// Set the name of a function
/// This is used to set the .name property on functions for WebIDL compliance
pub extern fn v8_Function_SetName(func: *Function, name: *String) void;

/// Call a JavaScript function from native code
///
/// This enables Zig to invoke JavaScript callbacks, essential for Streams API.
///
/// @param function - The JavaScript function to call
/// @param context - The V8 context in which to execute
/// @param recv - The 'this' value (use v8_Undefined for no 'this')
/// @param argc - Number of arguments
/// @param argv - Array of argument values
/// @return Return value from function, or null if exception occurred
pub extern fn v8_Function_Call(
    function: *Function,
    context: *Context,
    recv: *Value,
    argc: c_int,
    argv: [*]*Value,
) ?*Value;

/// Call a JavaScript function with custom receiver ('this' binding)
///
/// Similar to v8_Function_Call but allows specifying custom 'this' value.
/// Used for calling iterator.next() with iterator as 'this'.
///
/// @param context - The V8 context
/// @param function - The function to call
/// @param receiver - The 'this' value (null = undefined)
/// @param argc - Number of arguments
/// @param argv - Array of argument values
/// @return Return value, or null if exception occurred
pub extern fn v8_Function_CallWithReceiver(
    context: *Context,
    function: *Function,
    receiver: ?*Value,
    argc: c_int,
    argv: ?[*]*Value,
) ?*Value;

// ============================================================================
// Promise API (Phase 2: Runtime Callback Infrastructure)
// ============================================================================

/// Create a new Promise resolver
pub extern fn v8_PromiseResolver_New(context: *Context) ?*PromiseResolver;

/// Get Promise from resolver
pub extern fn v8_PromiseResolver_GetPromise(resolver: *PromiseResolver) ?*Promise;

/// Resolve a Promise with a value
pub extern fn v8_PromiseResolver_Resolve(
    resolver: *PromiseResolver,
    context: *Context,
    value: *Value,
) bool;

/// Reject a Promise with a reason
pub extern fn v8_PromiseResolver_Reject(
    resolver: *PromiseResolver,
    context: *Context,
    reason: *Value,
) bool;

/// Chain a .then() handler to a Promise
pub extern fn v8_Promise_Then(
    promise: *Promise,
    context: *Context,
    on_fulfilled: ?*Function,
    on_rejected: ?*Function,
) ?*Promise;

/// Chain a .catch() handler to a Promise
pub extern fn v8_Promise_Catch(
    promise: *Promise,
    context: *Context,
    on_rejected: *Function,
) ?*Promise;

/// Dispose a Promise
pub extern fn v8_Promise_Dispose(promise: *Promise) void;

/// Get the state of a Promise
/// Returns: 0 = Pending, 1 = Fulfilled, 2 = Rejected
pub extern fn v8_Promise_State(promise: *Promise) c_int;

/// Get the result of a settled Promise (fulfilled value or rejection reason)
/// Returns null if the promise is still pending
pub extern fn v8_Promise_Result(promise: *Promise) ?*Value;

/// Dispose a PromiseResolver
pub extern fn v8_PromiseResolver_Dispose(resolver: *PromiseResolver) void;

/// Create a JavaScript function that resolves a PromiseResolver
///
/// Returns a Function that, when called, will resolve the PromiseResolver
/// with the first argument passed to it. Used for chaining Promises.
pub extern fn v8_PromiseResolver_CreateResolveHandler(
    context: *Context,
    resolver: *PromiseResolver,
) ?*Function;

/// Create a JavaScript function that rejects a PromiseResolver
///
/// Returns a Function that, when called, will reject the PromiseResolver
/// with the first argument passed to it. Used for chaining Promises.
pub extern fn v8_PromiseResolver_CreateRejectHandler(
    context: *Context,
    resolver: *PromiseResolver,
) ?*Function;

// ============================================================================
// Zig Callback Bridge for Promise Handlers
// ============================================================================

/// Callback type for Zig promise fulfillment handler
/// Called when a V8 Promise fulfills
/// Arguments:
///   - context: The context pointer passed when creating the handler
///   - value: The fulfillment value (as a V8 Global<Value>*), or null for undefined
pub const ZigPromiseFulfillCallback = *const fn (context: ?*anyopaque, value: ?*anyopaque) callconv(.c) void;

/// Callback type for Zig promise rejection handler
/// Called when a V8 Promise rejects
/// Arguments:
///   - context: The context pointer passed when creating the handler
///   - reason: The rejection reason (as a V8 Global<Value>*), or null for undefined
pub const ZigPromiseRejectCallback = *const fn (context: ?*anyopaque, reason: ?*anyopaque) callconv(.c) void;

/// Create a V8 Function that invokes a Zig fulfill callback when called
///
/// When the returned function is called (e.g., from Promise.then()), it will:
/// 1. Extract the first argument (or undefined)
/// 2. Call the Zig fulfill_callback with the context and argument
///
/// @param context - V8 Context
/// @param fulfill_callback - Zig function to call on fulfillment
/// @param fulfill_context - Context pointer to pass to Zig callback
/// @return Global<Function>* that invokes the Zig callback, or null on failure
pub extern fn v8_CreateZigFulfillHandler(
    context: *Context,
    fulfill_callback: ZigPromiseFulfillCallback,
    fulfill_context: ?*anyopaque,
) ?*Function;

/// Create a V8 Function that invokes a Zig reject callback when called
///
/// When the returned function is called (e.g., from Promise.catch()), it will:
/// 1. Extract the first argument (rejection reason, or undefined)
/// 2. Call the Zig reject_callback with the context and reason
///
/// @param context - V8 Context
/// @param reject_callback - Zig function to call on rejection
/// @param reject_context - Context pointer to pass to Zig callback
/// @return Global<Function>* that invokes the Zig callback, or null on failure
pub extern fn v8_CreateZigRejectHandler(
    context: *Context,
    reject_callback: ZigPromiseRejectCallback,
    reject_context: ?*anyopaque,
) ?*Function;

/// Dispose a Zig callback handler function
///
/// Frees the V8 Global<Function> and associated callback data.
/// Must be called when the handler is no longer needed.
pub extern fn v8_DisposeZigCallbackHandler(handler: *Function) void;

// ============================================================================
// ArrayBuffer API (Phase 4: Runtime Infrastructure)
// ============================================================================

/// Create a new ArrayBuffer
///
/// Allocates a V8 ArrayBuffer with the specified byte length.
/// Caller must call v8_ArrayBuffer_Dispose when done.
///
/// @param isolate - The V8 isolate
/// @param byte_length - Size of the buffer in bytes
/// @return New ArrayBuffer, or null if allocation failed
pub extern fn v8_ArrayBuffer_New(isolate: *Isolate, byte_length: usize) ?*ArrayBuffer;

/// Get ArrayBuffer backing store pointer
///
/// Returns a pointer to the raw memory backing the ArrayBuffer.
/// Valid only while the ArrayBuffer is not detached.
///
/// @param buffer - The ArrayBuffer
/// @return Pointer to backing store, or null if detached
pub extern fn v8_ArrayBuffer_Data(buffer: *ArrayBuffer) ?*anyopaque;

/// Get ArrayBuffer byte length
///
/// @param buffer - The ArrayBuffer
/// @return Size of the buffer in bytes
pub extern fn v8_ArrayBuffer_ByteLength(buffer: *ArrayBuffer) usize;

/// Check if ArrayBuffer is detached
///
/// A detached ArrayBuffer has had its backing store transferred away
/// and can no longer be used.
///
/// @param buffer - The ArrayBuffer
/// @return true if detached, false otherwise
pub extern fn v8_ArrayBuffer_IsDetached(buffer: *ArrayBuffer) bool;

/// Detach an ArrayBuffer
///
/// Transfers ownership of the backing store, making the ArrayBuffer unusable.
/// Used for transferable ArrayBuffers in postMessage and structured clone.
///
/// @param buffer - The ArrayBuffer to detach
pub extern fn v8_ArrayBuffer_Detach(buffer: *ArrayBuffer) void;

/// Dispose ArrayBuffer
///
/// Releases the V8 ArrayBuffer handle.
/// Must be called to avoid memory leaks.
///
/// @param buffer - The ArrayBuffer to dispose
pub extern fn v8_ArrayBuffer_Dispose(buffer: *ArrayBuffer) void;

// ============================================================================
// TypedArray API (Phase 4: ArrayBufferView Introspection)
// ============================================================================

/// TypedArray - Base type for all typed arrays
pub const TypedArray = opaque {};

/// Check if a Value is a Uint8Array
pub extern fn v8_Value_IsUint8Array(value: *Value) bool;

/// Check if a Value is an Int8Array
pub extern fn v8_Value_IsInt8Array(value: *Value) bool;

/// Check if a Value is a Uint16Array
pub extern fn v8_Value_IsUint16Array(value: *Value) bool;

/// Check if a Value is an Int16Array
pub extern fn v8_Value_IsInt16Array(value: *Value) bool;

/// Check if a Value is a Uint32Array
pub extern fn v8_Value_IsUint32Array(value: *Value) bool;

/// Check if a Value is an Int32Array
pub extern fn v8_Value_IsInt32Array(value: *Value) bool;

/// Check if a Value is a Float16Array
pub extern fn v8_Value_IsFloat16Array(value: *Value) bool;

/// Check if a Value is a Float32Array
pub extern fn v8_Value_IsFloat32Array(value: *Value) bool;

/// Check if a Value is a Float64Array
pub extern fn v8_Value_IsFloat64Array(value: *Value) bool;

/// Check if a Value is a Uint8ClampedArray
pub extern fn v8_Value_IsUint8ClampedArray(value: *Value) bool;

/// Check if a Value is a BigInt64Array
pub extern fn v8_Value_IsBigInt64Array(value: *Value) bool;

/// Check if a Value is a BigUint64Array
pub extern fn v8_Value_IsBigUint64Array(value: *Value) bool;

/// Check if a Value is any TypedArray
pub extern fn v8_Value_IsTypedArray(value: *Value) bool;

/// Check if a Value is a DataView
pub extern fn v8_Value_IsDataView(value: *Value) bool;

/// Get the byte length of a TypedArray view
///
/// @param typed_array - The TypedArray Value
/// @return Byte length of the view, or 0 if invalid/detached
pub extern fn v8_TypedArray_ByteLength(typed_array: *Value) usize;

/// Get the byte offset of a TypedArray view
///
/// Returns the offset from the start of the underlying ArrayBuffer.
///
/// @param typed_array - The TypedArray Value
/// @return Byte offset, or 0 if invalid
pub extern fn v8_TypedArray_ByteOffset(typed_array: *Value) usize;

/// Get the element count of a TypedArray
///
/// Returns the number of elements (not bytes).
/// ByteLength = Length * ElementSize.
///
/// @param typed_array - The TypedArray Value
/// @return Element count, or 0 if invalid
pub extern fn v8_TypedArray_Length(typed_array: *Value) usize;

// ============================================================================
// TypedArray Construction
// ============================================================================

/// Create a Uint8Array view over an ArrayBuffer
///
/// @param isolate - V8 isolate
/// @param buffer - The ArrayBuffer to view
/// @param byte_offset - Offset into the buffer
/// @param length - Number of elements (bytes for Uint8Array)
/// @return Global handle to new Uint8Array, or null on error
pub extern fn v8_Uint8Array_New(isolate: *Isolate, buffer: *ArrayBuffer, byte_offset: usize, length: usize) ?*Value;

/// Create an Int8Array view over an ArrayBuffer
pub extern fn v8_Int8Array_New(isolate: *Isolate, buffer: *ArrayBuffer, byte_offset: usize, length: usize) ?*Value;

/// Create a Uint8ClampedArray view over an ArrayBuffer
pub extern fn v8_Uint8ClampedArray_New(isolate: *Isolate, buffer: *ArrayBuffer, byte_offset: usize, length: usize) ?*Value;

/// Create a Uint16Array view over an ArrayBuffer
pub extern fn v8_Uint16Array_New(isolate: *Isolate, buffer: *ArrayBuffer, byte_offset: usize, length: usize) ?*Value;

/// Create an Int16Array view over an ArrayBuffer
pub extern fn v8_Int16Array_New(isolate: *Isolate, buffer: *ArrayBuffer, byte_offset: usize, length: usize) ?*Value;

/// Create a Uint32Array view over an ArrayBuffer
pub extern fn v8_Uint32Array_New(isolate: *Isolate, buffer: *ArrayBuffer, byte_offset: usize, length: usize) ?*Value;

/// Create an Int32Array view over an ArrayBuffer
pub extern fn v8_Int32Array_New(isolate: *Isolate, buffer: *ArrayBuffer, byte_offset: usize, length: usize) ?*Value;

/// Create a Float32Array view over an ArrayBuffer
pub extern fn v8_Float32Array_New(isolate: *Isolate, buffer: *ArrayBuffer, byte_offset: usize, length: usize) ?*Value;

/// Create a Float64Array view over an ArrayBuffer
pub extern fn v8_Float64Array_New(isolate: *Isolate, buffer: *ArrayBuffer, byte_offset: usize, length: usize) ?*Value;

/// Create a BigInt64Array view over an ArrayBuffer
pub extern fn v8_BigInt64Array_New(isolate: *Isolate, buffer: *ArrayBuffer, byte_offset: usize, length: usize) ?*Value;

/// Create a BigUint64Array view over an ArrayBuffer
pub extern fn v8_BigUint64Array_New(isolate: *Isolate, buffer: *ArrayBuffer, byte_offset: usize, length: usize) ?*Value;

/// Create a DataView over an ArrayBuffer
pub extern fn v8_DataView_New(isolate: *Isolate, buffer: *ArrayBuffer, byte_offset: usize, byte_length: usize) ?*Value;

// ============================================================================
// Microtask Functions (Event Loop Integration)
// ============================================================================

/// Microtasks policy for isolate
pub const MicrotasksPolicy = enum(c_int) {
    /// Microtasks must be explicitly run via PerformMicrotaskCheckpoint
    Explicit = 0,
    /// Microtasks run automatically at the end of each MicrotasksScope
    Scoped = 1,
    /// Microtasks run automatically (deprecated, use Scoped)
    Auto = 2,
};

/// Enqueue a microtask callback
///
/// The callback will be invoked with the provided data pointer.
/// Caller is responsible for managing the lifetime of data.
///
/// Callback signature: void (*callback)(void* data)
pub extern fn v8_Isolate_EnqueueMicrotask(
    isolate: *Isolate,
    callback: ?*const anyopaque, // Function pointer passed as opaque
    data: ?*anyopaque,
) void;

/// Perform a microtask checkpoint
///
/// Runs all pending microtasks to completion.
pub extern fn v8_Isolate_PerformMicrotaskCheckpoint(isolate: *Isolate) void;

/// [window_agent_microtask_queues] One similar-origin window agent's
/// microtask queue, as the adapter holds it (v8_wrapper.cpp
/// WindowAgentQueueHolder: a cppgc::Persistent, made and deleted on the
/// isolate's thread, deleted before the isolate is disposed).
pub const WindowAgentQueueHolder = opaque {};
pub extern fn v8_WindowAgentQueue_New(isolate: *Isolate) ?*WindowAgentQueueHolder;
/// The queue the holder keeps, BORROWED while the holder lives.
pub extern fn v8_WindowAgentQueue_Get(holder: *WindowAgentQueueHolder) ?*MicrotaskQueue;
pub extern fn v8_WindowAgentQueue_Delete(holder: *WindowAgentQueueHolder) void;
/// MicrotaskQueue::PerformCheckpoint, for any of the isolate's queues.
pub extern fn v8_MicrotaskQueue_PerformCheckpoint(isolate: *Isolate, queue: *MicrotaskQueue) void;
pub extern fn v8_MicrotaskQueue_IsRunningMicrotasks(queue: *MicrotaskQueue) bool;

/// v8_wrapper.cpp HostMicrotaskRun: what the adapter knows of the last
/// microtask it gave one of V8's queues for the host's
/// (protocol_agents.MicrotaskQueueState).
pub const HostMicrotaskRun = extern struct {
    /// How many microtasks had entered V8's queue when it was given that one,
    /// itself among them; -1 when no host microtask may join it any more.
    entered: isize = -1,
    /// The queue's last checkpoint has run its microtasks: until its completed
    /// callbacks return, V8 says that it still runs them.
    drained: bool = false,
};
/// How V8's queue was told of a host microtask.
pub const HostMicrotaskQueued = enum(c_int) {
    /// It was not: v8_MicrotaskQueue_EnqueueFunction's function is none it takes.
    refused = 0,
    /// It joined the last run: nothing was queued in V8.
    joined = 1,
    /// By a microtask of V8's own, which runs `callback(data)`.
    started = 2,
};
/// A host microtask queued in `queue` (null: the isolate's own) after all that
/// is in it.
pub extern fn v8_MicrotaskQueue_EnqueueHost(isolate: *Isolate, queue: ?*MicrotaskQueue, run: *HostMicrotaskRun, callback: *const fn (?*anyopaque) callconv(.c) void, data: ?*anyopaque) HostMicrotaskQueued;
/// The rest of a run of the current isolate's, below the microtask of V8's
/// that it is: `run_next(data)`, which runs one and answers whether another is
/// left, until none is or execution terminates.
pub extern fn v8_Isolate_RunHostMicrotasks(run_next: *const fn (?*anyopaque) callconv(.c) bool, data: ?*anyopaque) void;

/// A Global<Value> kept inside a record of the adapter's own, not in a box:
/// one word, null for an empty one. Its address is a `*Value` for the calls
/// that borrow one. Never weak, never tagged with a realm.
pub const GlobalSlot = extern struct {
    location: ?*anyopaque = null,

    pub fn asValue(self: *GlobalSlot) *Value {
        return @ptrCast(self);
    }

    pub fn isEmpty(self: GlobalSlot) bool {
        return self.location == null;
    }

    /// Let go of what it holds, if anything.
    pub fn reset(self: *GlobalSlot) void {
        if (self.location != null) v8_GlobalSlot_Reset(self);
    }
};
extern fn v8_GlobalSlot_Reset(slot: *GlobalSlot) void;
/// v8_MicrotaskQueue_EnqueueHost for a record whose `slot` gets a hold of its
/// own of `function` (BORROWED), when it is a function of a script's code made
/// in `realm`. Refused, and nothing was done, when it is not.
pub extern fn v8_MicrotaskQueue_EnqueueFunction(isolate: *Isolate, queue: ?*MicrotaskQueue, run: *HostMicrotaskRun, function: *const Value, realm: *Context, slot: *GlobalSlot, callback: *const fn (?*anyopaque) callconv(.c) void, data: ?*anyopaque) HostMicrotaskQueued;
pub extern fn v8_MicrotaskQueue_AddMicrotasksCompletedCallback(queue: *MicrotaskQueue, callback: *const fn (*Isolate, ?*anyopaque) callconv(.c) void, data: ?*anyopaque) void;
pub extern fn v8_MicrotaskQueue_RemoveMicrotasksCompletedCallback(queue: *MicrotaskQueue, callback: *const fn (*Isolate, ?*anyopaque) callconv(.c) void, data: ?*anyopaque) void;
/// The current context's queue; null with no context current, or one whose
/// global was detached.
pub extern fn v8_Isolate_CurrentContextMicrotaskQueue(isolate: *Isolate) ?*MicrotaskQueue;
/// Whether a checkpoint of any of the isolate's queues runs now - the
/// default's or a window agent's (the isolate's record lists them).
pub extern fn v8_Isolate_AnyMicrotaskQueueRunning(isolate: *Isolate) bool;
/// The host's checkpoint gate in one call: no adapter suppression scope
/// (NativeStepScope, v8_RunWithMicrotasksSuppressed, the callback call
/// helpers) is open, and no queue of the isolate runs a checkpoint.
pub extern fn v8_Isolate_HostCheckpointAllowed(isolate: *Isolate) bool;

/// Between two tasks of the agent: V8's young collection has its turn when the young generation is as full as V8's own rule has it
/// (v8_wrapper.cpp "YOUNG COLLECTIONS BETWEEN TASKS").
pub extern fn v8_Isolate_YoungCollectionWhenFull(isolate: *Isolate) void;

/// Run one foreground task V8 has posted to the platform for `isolate`, if
/// one is due. Returns whether a task ran. Never blocks; call with `isolate`
/// entered.
/// OWNED sink on success only. All callbacks are thread-safe.
pub extern fn v8_Isolate_AttachForegroundTaskSink(isolate: *Isolate, sink: *anyopaque, wake: *const fn (?*anyopaque) callconv(.c) void, release: *const fn (?*anyopaque) callconv(.c) void) bool;
pub extern fn v8_Isolate_CloseForegroundTasks(isolate: *Isolate) void;
pub extern fn v8_Isolate_NextForegroundTaskDelay(isolate: *Isolate, nanoseconds: *u64) bool;
/// Between two tasks of the agent, its isolate entered: V8's young collection now, when what the agent's objects hold has grown to
/// `most` bytes since the last collection (young_rounds.zig). `grown`: how much of that its nodes are. Whether V8 had a task of one
/// waiting, which ran, and does nothing while V8 marks for a full one.
pub extern fn v8_Isolate_RunYoungCollection(isolate: *Isolate, grown: usize, most: usize) bool;
/// Each collection of the isolate is told to `hooks`, which are copied, with `agent`, from here (young_rounds.zig); to nobody with null.
/// Where to read what the agent's objects that are no nodes hold which were made since the last one, BORROWED for the isolate's life; null
/// for an isolate with no record.
pub extern fn v8_Isolate_SetRoundHooks(isolate: *Isolate, hooks: ?*const @import("young_rounds.zig").Hooks, agent: ?*anyopaque) ?*const usize;
/// That figure (tests).
/// v8_wrapper.cpp CraneInSandboxAllocator::Rest. Any thread, started or not.
pub extern fn v8_SandboxAllocator_Rest() void;
pub extern fn v8_Isolate_BufferCount(isolate: *Isolate) ?*@import("young_rounds.zig").Buffers;
pub extern fn v8_Isolate_YoungInstanceBytes(isolate: *Isolate) usize;
/// How many wrappers of the agent's objects, nodes and others, its young collections have dropped since the last full one began.
pub extern fn v8_Isolate_DroppedSinceFull(isolate: *Isolate) u64;
/// Whether V8's task of a young collection waits for the agent (tests).
pub extern fn v8_Debug_KeepsYoungCollection(isolate: *Isolate) bool;
/// How often V8 was asked how full its young generation is, counted in the builds that test alone.
pub extern fn v8_Debug_YoungGenerationAsked(isolate: *Isolate) u64;
/// Test-only shared_ptr<TaskRunner>, safe to post after the isolate is gone.
pub const TestTaskRunner = opaque {};
pub extern fn v8_test_ForegroundTaskRunner(isolate: *Isolate) ?*TestTaskRunner;
pub extern fn v8_test_TaskRunner_Release(runner: *TestTaskRunner) void;
pub extern fn v8_test_TaskRunner_Post(runner: *TestTaskRunner, run: *const fn (?*anyopaque) callconv(.c) void, drop: *const fn (?*anyopaque) callconv(.c) void, data: ?*anyopaque, delay_seconds: f64) void;

/// One platform task V8 posted for `isolate`, if one is due, then one slice
/// of the agent's queued finalizers (at most 5 ms): whether either ran.
pub extern fn v8_Platform_PumpMessageLoop(isolate: *Isolate) bool;
/// One platform task alone: what a collection it finished queued waits for
/// the slice the caller runs after its tasks
/// (`v8_Isolate_RunFinalizerSliceBetweenTasks`). Whether a task ran.
pub extern fn v8_Platform_RunPlatformTask(isolate: *Isolate) bool;
/// Whether V8 has background work for `isolate` that will post a foreground
/// task when it ends (d8's CompleteMessageLoop waits on it).
pub extern fn v8_Isolate_HasPendingBackgroundTasks(isolate: *Isolate) bool;

/// Whether `Atomics.wait()` may block on `isolate` - HTML's [[CanBlock]] for
/// the agent it hosts. V8's default is true.
pub extern fn v8_Isolate_SetAllowAtomicsWait(isolate: *Isolate, allow: bool) void;

/// Write a heap snapshot of `isolate` to `path` as DevTools JSON. Diagnosis
/// only: it walks the whole heap.
pub extern fn v8_Debug_WriteHeapSnapshot(isolate: *Isolate, path: [*:0]const u8) bool;

/// How many private symbols `isolate`'s API registry holds (the table
/// Private::ForApi registers each name in, which V8 never prunes), read from
/// a heap snapshot; -1 when the snapshot names no such root. Diagnosis and
/// tests only: it walks the whole heap, collecting first (GitHub #693).
pub extern fn v8_Debug_ApiPrivateSymbolCount(isolate: *Isolate) i64;

// ============================================================================
// Isolated worlds' per-realm entries (lane wld693, GitHub #693)
// ============================================================================

/// The kinds of edge a realm hangs on another realm's object, each under one
/// fixed private key whose name lives in v8_wrapper.cpp (CraneRealmEntryKind)
/// - no name crosses the FFI - with one entry per realm in its value, found
/// by the entry's creation context (protocol_worlds.zig).
pub const RealmEntryKind = enum(c_int) {
    /// On an object's wrapper in its relevant realm: its wrapper in each
    /// other realm of its page ("crane:world:wrappers").
    world_wrappers = 0,
    /// On a promise or a FrozenArray's array: the promise or frozen array
    /// each world realm reads for it ("crane:world-mirrors").
    world_mirrors = 1,
};
/// `holder`'s entry of `kind` made in `realm`, OWNED; null when none.
pub extern fn v8_Object_RealmEntryGet(holder: *Value, kind: RealmEntryKind, realm: *Context) ?*Value;
/// `value` (an object) becomes `holder`'s entry of `kind` for the realm it
/// was made in: added, or in place of that realm's entry. An edge, never a
/// root; the list is made in `holder`'s creation context.
pub extern fn v8_Object_RealmEntrySet(holder: *Value, kind: RealmEntryKind, value: *Value) void;
/// `holder`'s entries of `kind` made in `realm` are taken off; the private
/// property goes with the last of them.
pub extern fn v8_Object_RealmEntryDelete(holder: *Value, kind: RealmEntryKind, realm: *Context) void;

/// Set the microtasks policy for the isolate
pub extern fn v8_Isolate_SetMicrotasksPolicy(isolate: *Isolate, policy: c_int) void;

// ============================================================================
// Promise Rejection Tracking
// ============================================================================

/// Promise reject event types (from V8 PromiseRejectEvent enum)
pub const PromiseRejectEvent = enum(c_int) {
    /// Promise rejected, no handler attached
    kPromiseRejectWithNoHandler = 0,
    /// Handler added to previously-rejected promise (rejectionhandled event)
    kPromiseHandlerAddedAfterReject = 1,
    /// Promise rejected after already resolved (usually ignored)
    kPromiseRejectAfterResolved = 2,
    /// Promise resolved after already resolved (usually ignored)
    kPromiseResolveAfterResolved = 3,
};

/// promise.[[PromiseIsHandled]]. False for a non-promise. Takes a Global.
pub extern fn v8_Promise_HasHandler(promise: ?*Value) bool;

/// Call `callback(isolate, data)` after every microtask checkpoint on the
/// isolate's default queue, automatic and explicit alike.
pub extern fn v8_Isolate_AddMicrotasksCompletedCallback(
    isolate: *Isolate,
    callback: *const fn (*Isolate, ?*anyopaque) callconv(.c) void,
    data: ?*anyopaque,
) void;

pub extern fn v8_Isolate_RemoveMicrotasksCompletedCallback(
    isolate: *Isolate,
    callback: *const fn (*Isolate, ?*anyopaque) callconv(.c) void,
    data: ?*anyopaque,
) void;

// ============================================================================
// External - Wrap C pointers for storage in V8
// ============================================================================

/// Create a new External value that wraps a C pointer
///
/// External values allow you to store arbitrary C pointers in V8 objects.
/// This is commonly used for callback user data.
///
/// Arguments:
///   isolate: The V8 isolate
///   value: Pointer to wrap (can be any C pointer)
///
/// Returns: External value, or null on failure
pub extern fn v8_External_New(isolate: *Isolate, value: ?*anyopaque) ?*External;

/// Extract the wrapped pointer from an External value
///
/// Arguments:
///   external: The External value
///
/// Returns: The wrapped pointer
pub extern fn v8_External_Value(external: *External) ?*anyopaque;

/// Dispose of an External value
pub extern fn v8_External_Dispose(external: *External) void;

// ============================================================================
// Weak Callbacks / Finalizers
// ============================================================================

/// Weak callback type for finalizers
///
/// Called when a V8 object is garbage collected. Used to clean up associated
/// native resources (like CallbackUserData).
///
/// Parameters:
///   data: User data pointer passed to SetWeak
///   length_in_bytes: Size estimate (unused in our case)
pub const WeakCallbackFn = *const fn (data: ?*anyopaque, length_in_bytes: usize) callconv(.c) void;

/// Make a Global handle weak with a FIRST-PASS callback.
///
/// When the V8 object is garbage collected, `callback(data)` runs inside the
/// collection - V8's first pass, after the handle is Reset - where no V8 API
/// may be called ("No v8 other api calls may be called in the first
/// callback", v8-weak-callback-info.h): other handles of the same collection
/// may still hold the 0xCA11 zap value. Bookkeeping only. Anything that
/// touches the engine - an instance's teardown above all - is a finalizer:
/// `v8_Global_SetWeakFinalizer`.
///
/// Note: The handle can be any Global<T>* since they're all opaque pointers
pub extern fn v8_Global_SetWeak(
    handle: *anyopaque,
    data: ?*anyopaque,
    callback: WeakCallbackFn,
) void;

/// Make a Global handle weak with a finalizer that runs after the collection.
///
/// `unlink(data)` (optional) runs in V8's first pass, under the same rule as
/// v8_Global_SetWeak's callback - no V8 API - so that nothing can reach what
/// is being finalized: the wrapper cache drops its entry there. `finalize(data)`
/// NEVER runs inside the collector, V8's second pass included: both passes run
/// under DisallowJSObjectModification on V8 15.7 (a write to a JS object there
/// is a fatal CHECK). The first pass queues the finalizer on its agent, which
/// runs it at the agent's next safe point - `v8_Platform_PumpMessageLoop`,
/// after the task it ran and before the event loop's microtask checkpoint;
/// `v8_Isolate_RequestGarbageCollection` /
/// `v8_Isolate_MemoryPressureNotification`, before a forced collection
/// returns; or, inside a task, a binding's return into script at
/// DOM-algorithm depth zero (`v8_Isolate_RunQueuedFinalizers`) - where it
/// may do any engine work, in the order V8's first pass found the objects
/// dead. Disposing the handle before then cancels `finalize`; an agent's end
/// runs what is queued or armed (v8_Isolate_RunLastFinalizers), and v8_Isolate_Dispose
/// drops the rest uncalled (v8_wrapper.cpp `runQueuedFinalizers`, "Why the
/// first pass queues").
pub extern fn v8_Global_SetWeakFinalizer(
    handle: *anyopaque,
    data: ?*anyopaque,
    unlink: ?WeakCallbackFn,
    finalize: WeakCallbackFn,
) void;

/// Whether this thread is inside V8's first-pass weak callbacks - for tests
/// that a finalizer runs after the collection, never inside it.
pub extern fn v8_Debug_InFirstPassWeakCallback() bool;

/// Makes `count` handles in the scope that is open and answers how many are
/// open now, for tests of the scopes the adapter opens for native steps.
pub extern fn v8_Debug_LeaveHandles(isolate: *Isolate, count: c_int) c_int;

/// The isolate's continuation-preserved embedder data, set and read by tests
/// that every host microtask has what it was queued with. Null: undefined.
pub extern fn v8_Debug_SetContinuationData(isolate: *Isolate, value: ?*Value) void;
/// OWNED: v8_Global_Dispose.
pub extern fn v8_Debug_ContinuationData(isolate: *Isolate) ?*Value;
/// Whether an exception waits on `isolate` for somebody to take it: for tests
/// that one microtask leaves none to the next.
pub extern fn v8_Debug_HasPendingException(isolate: *Isolate) bool;

/// The bytes `isolate`'s heap has committed to the space V8 names `name`
/// ("new_space", "old_space", ...: Isolate::GetHeapSpaceStatistics'
/// space_size), 0 for no such space. Counters only. For tests of the heap's
/// configuration (the young generation's ceiling).
pub extern fn v8_Debug_HeapSpaceCommittedBytes(isolate: *Isolate, name: [*:0]const u8) usize;

/// How many finalizers of `isolate`'s agent wait for a later slice of its safe
/// point than the one under way.
pub extern fn v8_Isolate_FinalizersWaiting(isolate: *Isolate) usize;

/// Finalizers a collection's first pass has queued on `isolate`'s agent and
/// its safe point has not run yet, not counting cancelled ones (tests).
pub extern fn v8_Debug_QueuedFinalizers(isolate: *Isolate) usize;

/// What a slice of an agent's queued finalizers may take (v8_wrapper.cpp
/// "The finalizers' slices", lane finpace1). The defaults are the
/// adapter's: a binding's return into script runs at most `in_script_ns`,
/// then none until `gap_ns` has passed (the queue skips `skip_exits` binding
/// exits between two looks at the clock); a pump between tasks runs at most
/// `task_ns`. `max_records` (tests only; 0: none) ends a slice after that
/// many records whatever the time.
pub const FinalizerSlicing = extern struct {
    in_script_ns: i64 = 500 * std.time.ns_per_us,
    gap_ns: i64 = 250 * std.time.ns_per_us,
    task_ns: i64 = 5 * std.time.ns_per_ms,
    max_records: u32 = 0,
    skip_exits: u32 = 32,
};

/// Set `isolate`'s slicing (tests only: a slice of a known size; the
/// defaults again with `.{}`). On the isolate's thread.
pub extern fn v8_test_SetFinalizerSlicing(isolate: *Isolate, slicing: *const FinalizerSlicing) void;

/// What the last collection of `isolate` found dead ends in another order,
/// which `seed`, not 0, draws (tests only). On the isolate's thread.
pub extern fn v8_test_ShuffleFinalizers(isolate: *Isolate, seed: u64) void;

/// How `isolate`'s queued finalizers have run, in slices (tests,
/// diagnostics; v8_wrapper.cpp CraneFinalizerSliceStats mirrors it).
pub const FinalizerSliceStats = extern struct {
    /// Slices a binding's return into script ran (at depth zero, or the
    /// fresh ones inside a callback), and the longest, in ns.
    in_script_slices: u64,
    longest_in_script_ns: u64,
    /// Slices a pump between tasks ran, and the longest.
    task_slices: u64,
    longest_task_ns: u64,
    /// Drains that ran every finalizer: a requested collection, a critical
    /// memory-pressure signal.
    full_drains: u64,
    /// Safe points that ran every record an earlier collection had queued
    /// (the bound), and the most records one of them ran.
    forced_finishes: u64,
    forced_records_max: u64,
    /// The most records an earlier collection queued that a slice left
    /// waiting where it could have run them: 0 while the bound holds.
    older_left_max: u64,
    /// Records the latest collection that queued any queued and that wait
    /// now, and records of earlier collections that wait now.
    latest_batch: u64,
    older_waiting: u64,
    /// Finalizers that ran at a binding's return into a callback's script
    /// because the agent had passed a depth-zero safe point since their
    /// collection (v8_wrapper.cpp `IsolateData::cleared_epoch`; lane
    /// finpile1).
    cleared_in_callback: u64,
    /// Weak records alive now: armed on a handle, or queued with their
    /// finalizer still to run (v8_wrapper.cpp `IsolateData::weak_records`).
    weak_records: u64,
    /// The agent's last rounds that collected its heap, a finalizer still
    /// armed (`v8_Isolate_RunLastFinalizers`).
    last_collections: u64,
    /// Records a look at such a return took off their list, to run one or to
    /// ask when its object was made (v8_Isolate_RunFreshFinalizers).
    looked_in_callback: u64,
};

comptime {
    std.debug.assert(@sizeOf(FinalizerSliceStats) == 14 * @sizeOf(u64));
}

/// `isolate`'s FinalizerSliceStats now; all 0 for an isolate with no record.
pub extern fn v8_Debug_FinalizerSlices(isolate: *Isolate, out: *FinalizerSliceStats) void;

/// Whether what a full collection's end of marking predicted dead may be
/// settled now: no finalizer that collection, or one before it, queued
/// still waits - a dead holder's reference goes with its finalizer. False
/// owes the settle: the drain that runs the last of them owes the node
/// wrappers' drain again, whose end asks again (external_memory.zig
/// `releasesDone`). On the isolate's thread.
pub extern fn v8_Isolate_PredictionSettleOpen(isolate: *Isolate) bool;

/// Where `isolate`'s collections say that finalizers wait: `word`, a byte
/// of the agent's - what its deferred teardown queue owes
/// (runtime.gc.DeferredTeardown.owedWord) - that stays valid until this is
/// called again, and two bits of it: `mask`, "finalizers wait", and
/// `fresh_mask`, "some have not been looked at by a callback's exit". The
/// first pass stores the bits and calls nothing; a drain that leaves none waiting
/// clears them. Null withdraws it: the agent's end, before its queue can go.
/// On the isolate's thread.
pub extern fn v8_Isolate_SetFinalizersOwed(isolate: *Isolate, word: ?*u8, mask: u8, fresh_mask: u8, batch_mask: u8) void;

/// The stamp of the object a queued finalizer is for, asked by
/// `v8_Isolate_RunFreshFinalizers` of each one it looks at: `finalize` and
/// `data` as the finalizer was armed. 0: never fresh.
pub const FreshStampFn = *const fn (finalize: WeakCallbackFn, data: ?*anyopaque) callconv(.c) u32;

/// The agent's safe point INSIDE A CALLBACK: a binding returned into the
/// script of the innermost callback invocation on the stack
/// (finalizer_safe_point.zig). Of the finalizers no callback's exit has
/// looked at yet, and those that waited for an outer callback: one stamped
/// (`stamp_of`) at or after `innermost` runs now; one stamped at or after
/// `outermost` waits where it is; every other joins those that wait for
/// depth zero - for one slice, oldest first: what it had no time for stays
/// owed a look. `waiting` gets the newest stamp left waiting (0: none), and
/// `skip` the binding exits the queue may let pass before it asks again (a
/// slice ran out of time, or its pacing gap runs). False when nothing was
/// looked at because this is no place to run a finalizer (as
/// `v8_Isolate_RunQueuedFinalizerSlice`) or the pacing gap runs. On the
/// isolate's thread, the isolate entered.
pub extern fn v8_Isolate_RunFreshFinalizers(isolate: *Isolate, innermost: u32, outermost: u32, stamp_of: FreshStampFn, waiting: *u32, skip: *u32) bool;

/// The agent's safe point for queued finalizers INSIDE a task: a binding
/// returned into script at DOM-algorithm depth zero and the agent's queue
/// owes finalizers (finalizer_safe_point.zig). Runs a SLICE of them
/// (v8_wrapper.cpp "The finalizers' slices": at most 500 us, then none for
/// the pacing gap, unless a collection queued more). False when some still
/// wait: the slice ran out of time, its pacing gap runs (`skip`: the
/// binding exits the queue may let pass before it asks again), a finalizer
/// is already on the stack (no drain runs beneath itself), or the returning
/// binding left an exception pending, which a finalizer's engine work would
/// clear. On the isolate's thread, the isolate entered.
pub extern fn v8_Isolate_RunQueuedFinalizerSlice(isolate: *Isolate, skip: *u32) bool;

/// Tests: the depth-zero safe point as it was before the slices - EVERY
/// queued finalizer runs, under the same two rules. False when they still
/// wait.
pub extern fn v8_Isolate_RunQueuedFinalizers(isolate: *Isolate) bool;

/// The agent's queue owes a WHOLE drain (DeferredTeardown.Owed.whole: a
/// collection asked for inside a DOM algorithm found these dead) and a
/// binding returned into script at DOM-algorithm depth zero: the depth-zero
/// safe point (every record queued so far is cleared, as at
/// `v8_Isolate_RunQueuedFinalizerSlice`), then EVERY queued finalizer and the
/// node wrappers' releases - no slice, no pacing - under the slice's two
/// rules: not beneath a running finalizer, not with the returning binding's
/// exception pending. False when they still wait. On the isolate's thread,
/// the isolate entered.
pub extern fn v8_Isolate_RunEveryQueuedFinalizer(isolate: *Isolate) bool;

/// A slice of the agent's queued finalizers between tasks: at most 5 ms
/// (Chrome's IncrementalSweepTask). Whether it made progress. The event
/// loop's pump calls it after the platform tasks of its turn
/// (event_loop.zig pumpPlatformTasks). On the isolate's thread, the isolate
/// entered.
pub extern fn v8_Isolate_RunFinalizerSliceBetweenTasks(isolate: *Isolate) bool;

/// One platform task WITHOUT the agent's safe point: what a collection it
/// finished queued stays queued. For tests of the finalizer queue only; the engine
/// pumps with `v8_Platform_PumpMessageLoop`.
pub extern fn v8_Debug_PumpMessageLoopHoldingFinalizers(isolate: *Isolate) bool;

/// A full collection WITHOUT the agent's safe point after it - V8's own
/// collection of last resort (Heap::CollectAllAvailableGarbage), whose second
/// pass runs before it returns: what it found dead stays queued. For tests of
/// the finalizer queue only; the engine collects with
/// `v8_Isolate_RequestGarbageCollection`.
pub extern fn v8_Debug_CollectHoldingFinalizers(isolate: *Isolate) void;

// ---- Node wrappers on the agent's C++ heap (the wrapper redesign's P4;
// node_wrappers.zig, v8_wrapper.cpp "Node wrappers on the agent's C++ heap") ----

/// The isolate's node wrapper registry (node_wrappers.Registry), or null
/// before its first node wrap and for an isolate v8_wrapper.cpp did not make.
pub extern fn v8_Isolate_NodeWrappers(isolate: *Isolate) ?*anyopaque;

/// The isolate's record takes `registry` over, and its node anchors'
/// registry is made on its C++ heap: `collected` is told the slot of each
/// node wrapper whose anchor a collection found dead (in its atomic pause:
/// it writes the slot empty and records the release), `dropped` of each a young
/// collection drops, its slot emptied (whether the release was recorded there
/// too, and did not go in place), `drain` releases what was recorded (after the
/// collection; `in_script`, a step of it, and says whether more is left for
/// another: `v8_Isolate_OweNodeWrappersDrain`), `end` is the registry's end at the
/// start of v8_Isolate_Dispose, `instance_of` the instance of the node whose
/// slot it is given (a node wrapper's unwrap). False for an isolate with no
/// record or no C++ heap.
pub extern fn v8_Isolate_SetNodeWrappers(
    isolate: *Isolate,
    registry: *anyopaque,
    collected: *const fn (registry: ?*anyopaque, slot: ?*anyopaque) callconv(.c) void,
    dropped: *const fn (registry: ?*anyopaque, slot: ?*anyopaque) callconv(.c) void,
    drain: *const fn (registry: ?*anyopaque, in_script: bool) callconv(.c) bool,
    end: *const fn (registry: ?*anyopaque) callconv(.c) void,
    instance_of: *const fn (slot: ?*anyopaque) callconv(.c) ?*anyopaque,
) bool;
/// The next binding exit runs another step of the releases that the last one
/// left (`v8_Isolate_SetNodeWrappers`'s `drain`). Only stores.
pub extern fn v8_Isolate_OweNodeWrappersDrain(isolate: *Isolate) void;
/// After `v8_Isolate_SetNodeWrappers` took the isolate's registry: where a
/// young collection leaves the slots of the node wrappers it drops (`dropped`,
/// the registry's: node_wrappers.DroppedSlots), who makes room there for one
/// more - inside the collection - and who asks their nodes at its end (V8's
/// epilogue callback). Neither calls V8. A slot there is no room for, and one
/// of a collection with no callbacks (V8 runs it inside another's), goes to
/// `v8_Isolate_SetNodeWrappers`'s `dropped` by itself.
pub extern fn v8_Isolate_SetDroppedSlots(
    isolate: *Isolate,
    dropped: *anyopaque,
    make_room: *const fn (registry: ?*anyopaque) callconv(.c) void,
    judge: *const fn (registry: ?*anyopaque) callconv(.c) void,
) void;

/// Whether `box`'s object is an API object a node's anchor can be Wrapped
/// onto (the binding's wrappers always are).
pub extern fn v8_NodeWrapper_Wrappable(isolate: *Isolate, box: *Object) bool;

/// The node wrap's steps 3-6 (design 4.2): an anchor for the empty node slot
/// `slot`, the wrapper `box` holds (no internal field) Wrapped with it, the
/// slot made a TracedReference to it - `droppable`: one V8 may reclaim in a
/// young-generation collection while the wrapper is an unmodified API object
/// nothing reaches; else a root there - the anchor registered. `box` stays
/// the caller's: it holds the wrapper strongly until the caller disposes it.
pub extern fn v8_NodeWrapper_Attach(isolate: *Isolate, box: *Object, slot: *anyopaque, droppable: bool) void;
/// A copy of `prepared`'s object (v8_Context_PreparedObject) becomes the
/// wrapper of the node whose empty slot `slot` is: droppable, anchored, held
/// by the slot alone when this returns - no Global is made. The isolate has
/// wrapped a node before (its anchors' registry stands). It cannot fail.
pub extern fn v8_NodeWrapper_MakePlain(isolate: *Isolate, prepared: *const Object, slot: *anyopaque) void;
/// `v8_NodeWrapper_MakePlain` in a callback V8 called, whose handle scope has
/// the one handle it makes.
pub extern fn v8_NodeWrapper_MakePlainInCallback(isolate: *Isolate, prepared: *const Object, slot: *anyopaque) void;

/// The registry's half of the agent's young wrappers of nodes (young_nodes.zig `Hooks`), after `v8_Isolate_SetNodeWrappers`; `shared` is
/// what it reads and writes of the isolate's record from here.
pub extern fn v8_Isolate_SetYoungNodes(isolate: *Isolate, hooks: *const @import("young_nodes.zig").Hooks, shared: *@import("young_nodes.zig").Shared) bool;
/// `v8_NodeWrapper_MakePlain` of a wrapper that has no handle until a collection finds it alive: `young` is its anchor, or null when it
/// has its handle all the same. False, with nothing done, when no young collection would ask about it. Every step may collect.
pub extern fn v8_NodeWrapper_MakeYoung(isolate: *Isolate, prepared: *const Object, slot: *anyopaque, young: *?*@import("v8_layout.zig").NodeAnchor) bool;
/// The wrappers of `anchors`, `n` of them, have their handles from here; nothing for one that has it. Nothing collects.
pub extern fn v8_NodeWrappers_Settle(isolate: *Isolate, anchors: [*]const *@import("v8_layout.zig").NodeAnchor, n: usize) void;
/// Debug builds: a weak handle of V8's in `shadow`, of the wrapper that the node's `slot` holds (`v8_YoungObjects_Unshadow` ends it).
pub extern fn v8_NodeWrapper_Shadow(isolate: *Isolate, slot: *anyopaque, shadow: *usize) void;
/// Debug builds: whether the object at `address` is a young one, and what `Object::Clone` makes of `prepared`'s, of which nobody has changed
/// anything yet.
pub extern fn v8_Debug_IsCopy(isolate: *Isolate, prepared: *const Object, address: usize) bool;
/// `v8_NodeWrapper_TakeReceiver` as `v8_NodeWrapper_MakeYoung`.
pub extern fn v8_NodeWrapper_TakeYoung(info: *const FunctionCallbackInfo, slot: *anyopaque, young: *?*@import("v8_layout.zig").NodeAnchor) bool;
/// Debug builds: whether the object at `address` is the young wrapper of the node whose slot is `slot` and, with `prepared`, a copy of its
/// object.
pub extern fn v8_Debug_IsYoungWrapper(isolate: *Isolate, prepared: ?*const Object, address: usize, slot: *anyopaque) bool;

/// The object V8 made for the construct call `info` is the wrapper of the node whose empty slot `slot` is (plain_node_wrap.takeReceiver).
pub extern fn v8_NodeWrapper_TakeReceiver(info: *const FunctionCallbackInfo, slot: *anyopaque) void;

/// The wrapper that `slot` holds gets the prototype of that object, and is the construct call's result.
pub extern fn v8_NodeWrapper_ReturnWithReceiversPrototype(info: *const FunctionCallbackInfo, slot: *const anyopaque) void;
/// The prepared object `context`'s realm keeps of the interface with
/// registration index `interface_index`, by a WEAK handle: OWNED
/// (v8_Object_Dispose), empty once the collector took the context. Null when
/// the realm has made none.
pub extern fn v8_Context_PreparedObject(context: *Context, interface_index: u16) ?*Object;
/// The non-empty traced reference `slot` - a node's slot, or a wrapper cache
/// record's word - is made again as a default TracedReference (`keep`): young-
/// generation collections keep its wrapper from here
/// (engine.keepWrapperInYoungCollections); or, `keep` false, as a droppable
/// one again. On the isolate's thread, outside a collection.
pub extern fn v8_NodeWrapper_KeepInYoungCollections(isolate: *Isolate, slot: *anyopaque, keep: bool) void;

/// A traced root for a kept node's wrapper (a cppgc::Persistent on its
/// anchor), OWNED until v8_NodeWrapper_Unroot; null for an empty slot.
pub extern fn v8_NodeWrapper_Root(isolate: *Isolate, slot: *anyopaque) ?*anyopaque;

/// The root v8_NodeWrapper_Root made goes.
pub extern fn v8_NodeWrapper_Unroot(root: *anyopaque) void;

/// End the slot's wrapper outside a collection: its anchor lets go of the
/// slot (the wrapper reaches no node from here) and the slot is Reset, empty.
pub extern fn v8_NodeWrapper_End(isolate: ?*Isolate, slot: *anyopaque) void;

/// The agent's end: every live anchor lets go of its slot, which is Reset,
/// and `ended` is told each slot.
pub extern fn v8_NodeWrappers_EndAll(
    isolate: *Isolate,
    registry: *anyopaque,
    ended: *const fn (registry: ?*anyopaque, slot: ?*anyopaque) callconv(.c) void,
) void;

/// tests/v8/node_anchor_test.zig: what v8_test_NodeWrapper_Probe saw of the
/// wrapper in a node slot; mirrors v8_wrapper.cpp's CraneNodeWrapperProbe.
pub const NodeWrapperProbe = extern struct {
    has_wrapper: bool,
    api_wrapper: bool,
    internal_fields: i32,
    anchor: ?*anyopaque,
    anchor_slot: ?*anyopaque,
    registered_anchors: u64,
    anchor_capacity: u64,
};
pub extern fn v8_test_NodeWrapper_Probe(isolate: *Isolate, slot: *anyopaque, out: *NodeWrapperProbe) void;

/// tests/v8: `callback(data)` at the end of every full collection of
/// `isolate`, until v8_test_FullGCEpilogueProbe_Delete.
pub const FullGCEpilogueProbe = opaque {};
pub extern fn v8_test_FullGCEpilogueProbe_New(isolate: *Isolate, callback: *const fn (?*anyopaque) callconv(.c) void, data: ?*anyopaque) *FullGCEpilogueProbe;
pub extern fn v8_test_FullGCEpilogueProbe_Delete(probe: *FullGCEpilogueProbe) void;

/// tests/v8: a full collection with no conservative stack scan and no safe
/// point at its end (what it collected waits for the agent's next one).
pub extern fn v8_test_Isolate_CollectWithoutDrain(isolate: *Isolate) void;

/// tests/v8: a full collection WITH the conservative scan of the stack (a
/// frame's word that holds an anchor's address keeps the anchor) and no safe
/// point at its end.
pub extern fn v8_test_Isolate_CollectScanningStack(isolate: *Isolate) void;

/// tests/v8/wrap1_platform_anchor_test.zig: a weak look at the platform
/// anchor of the wrapper `handle` holds (a wrapper cache's borrowed handle);
/// null for an object with none. OWNED: v8_test_PlatformAnchorWatch_Delete.
pub const PlatformAnchorWatch = opaque {};
pub extern fn v8_test_PlatformAnchorWatch_New(isolate: *Isolate, handle: *Object) ?*PlatformAnchorWatch;
/// The anchor's address, or 0 once a collection took it.
pub extern fn v8_test_PlatformAnchorWatch_Address(watch: *PlatformAnchorWatch) usize;
/// -1: a collection took the anchor; 0: it names nothing (severed); 1: an
/// instance; 2: a wrapper cache's record.
pub extern fn v8_test_PlatformAnchorWatch_Names(watch: *PlatformAnchorWatch) c_int;
pub extern fn v8_test_PlatformAnchorWatch_Delete(watch: *PlatformAnchorWatch) void;

/// tests/v8: the node wrappers V8 dropped in `isolate`'s young-generation
/// collections so far (the EmbedderRootsHandler's ResetRoot, design 4.11).
pub extern fn v8_test_NodeWrappers_Dropped(isolate: *Isolate) u64;

/// tests/v8: how many times V8 called `isolate`'s roots handler's
/// TryResetRoot - from any thread - so far. It answers false and touches no
/// node (v8_wrapper.cpp NodeWrapperRootsHandler).
pub extern fn v8_test_NodeWrappers_TryResetRootCalls(isolate: *Isolate) u64;

/// tests/v8: what the handler's TryResetRoot answers, asked from the calling
/// thread, whichever it is.
pub extern fn v8_test_NodeWrappers_TryResetRoot(isolate: *Isolate) bool;

/// tests/v8: what the roots handler asks at every dropped wrapper, and stops
/// the process on: whether the caller runs on `isolate`'s own thread. From any
/// thread.
pub extern fn v8_test_NodeWrappers_OnTheirThread(isolate: *Isolate) bool;

/// A node's wrapper dropped as a young-generation collection drops one it
/// found unreachable and unmodified, with no collection run
/// (NodeWrapperRootsHandler::ResetRoot). The wrapper must be unreachable from
/// script. False for an empty slot.
pub extern fn v8_test_NodeWrapper_DropAsYoung(isolate: *Isolate, slot: *anyopaque) bool;

/// tests/v8: at least `n` young-generation collections of `isolate`
/// (entered), by filling its young generation with unreachable arrays.
pub extern fn v8_test_Isolate_MinorGC(isolate: *Isolate, n: u32) void;
/// tests/v8/every_allocation.zig: `isolate`'s young generation (entered)
/// emptied, and filled again but for its last `room` bytes: the first
/// allocation they are too few for begins a young collection. Whole words;
/// false when `room` cannot be reached.
pub extern fn v8_test_Isolate_LeaveYoung(isolate: *Isolate, room: u32) bool;
/// engine.collectAtPlace and tests/v8/every_allocation.zig: `isolate`, the
/// current one, collects at the `place`th place from here on where the adapter
/// asks V8 for memory (collects.h) - everything, or its young generation - and
/// with 0 at none. How many places were left to the one that it was told
/// before: 0 when that one has come, and always in a build that has no places.
pub extern fn v8_Isolate_CollectAt(isolate: *Isolate, place: u32, full: bool) u32;
/// The same, and V8 begins to mark for a full collection there, beside the page's script.
pub extern fn v8_test_Isolate_MarkAt(isolate: *Isolate, place: u32) u32;
/// Such a place: where the adapter makes an object on V8's heap without asking V8 (young_objects.takeCopy). Nothing in a build that has none.
pub extern fn v8_Isolate_Place(isolate: *Isolate) void;
/// tests/v8/wr8_anchor_free_test.zig: a full collection V8 does not force
/// (critical memory pressure), after which the C++ heap sweeps lazily; whether
/// the C++ heap is still collecting when it returns.
pub extern fn v8_test_Isolate_CollectUnforced(isolate: *Isolate) bool;
/// tests/v8/wr8_anchor_free_test.zig: the bytes of the objects alive on the
/// isolate's C++ heap, object by object (cppgc's detailed statistics; it
/// finishes a running sweep and gives back the allocation buffers first).
pub extern fn v8_test_CppHeap_LiveBytes(isolate: ?*Isolate) usize;

/// tests/v8: whether V8 drops in a scavenge an unreachable object made from
/// `tpl`'s instance template - with `prototype` set as its prototype when
/// given, a private property when `add_private`, and script's `apply(object)`
/// when given (then the job's end: ClearKeptObjects) - Wrapped with a
/// C++-heap object and held by a droppable TracedReference only. 1 dropped,
/// 0 kept, -1 inconclusive.
pub extern fn v8_test_NodeTemplateWrapperDroppable(isolate: *Isolate, context: *Context, tpl: *FunctionTemplate, prototype: ?*Object, add_private: bool, apply: ?*Value) c_int;

// ---- The walk (the wrapper redesign's P5, design 4.4; node_wrappers.zig
// "The walk") ----

/// The walk's callbacks, beside the node wrappers' (v8_Isolate_SetNodeWrappers
/// first), in the isolate's record: `trace_anchor(registry, slot, visitor)`
/// from a node anchor's Trace in a collection's atomic pause (the record
/// found as the current isolate's, checked); `trace_keeps(registry,
/// visitor)` from the anchors' registry's Trace in a collection's atomic
/// pause - the kept nodes' trees; `marked(registry)` at the end of each
/// marking, from its weak processing - the per-collection sets end;
/// `check` (null unless -Dv8-wrapper-trace-check) in the same weak processing
/// before any slot is emptied, with the slots of the live and of the dead
/// anchors. False for an isolate with no record.
pub extern fn v8_Isolate_SetNodeWrapperTracing(
    isolate: *Isolate,
    trace_anchor: *const fn (registry: ?*anyopaque, slot: ?*anyopaque, visitor: ?*anyopaque) callconv(.c) void,
    trace_keeps: *const fn (registry: ?*anyopaque, visitor: ?*anyopaque) callconv(.c) void,
    marked: *const fn (registry: ?*anyopaque) callconv(.c) void,
    check: ?*const fn (registry: ?*anyopaque, live: ?[*]const ?*anyopaque, live_len: usize, dead: ?[*]const ?*anyopaque, dead_len: usize) callconv(.c) void,
    trace_holder: *const fn (registry: ?*anyopaque, instance: ?*anyopaque, generation: u64, visitor: ?*anyopaque) callconv(.c) void,
) bool;

/// engine.traceNodeWrapper on V8: `visitor` (a cppgc::Visitor in a
/// collection's atomic pause, the walk's) traces the TracedReference in the
/// non-empty node slot `slot` - Blink's ScriptWrappable::Trace of its
/// `wrapper_`.
pub extern fn v8_NodeTracer_TraceSlot(visitor: *anyopaque, slot: *anyopaque) void;

/// engine.TracedHold on V8 (v8_wrapper.cpp, "engine.TracedHold"): a cell of
/// the current isolate's hold slab with one TracedReference<Value> of
/// `source`'s value (BORROWED) - no root in a full collection, a root in a
/// young one - or null.
pub extern fn v8_TracedHold_New(source: *Value) ?*anyopaque;
/// The hold ends: on the agent's thread, outside a collection - or after its
/// agent's end, when it only gives its cell back.
pub extern fn v8_TracedHold_Dispose(hold: ?*anyopaque) void;
/// Whether the hold reads no value: a full collection in which nothing
/// traced it took it (written empty in that collection's pause), or its
/// agent ended.
pub extern fn v8_TracedHold_IsEmpty(hold: ?*anyopaque) bool;
pub extern fn v8_TracedHold_WasCollected(hold: ?*anyopaque) bool;
/// engine.traceHeld: the visitor of a collection's atomic pause keeps the
/// hold's value, and the hold's cell is stamped with that collection's
/// number - what its pause's sweep reads.
pub extern fn v8_Tracer_TraceHeld(visitor: *anyopaque, hold: ?*anyopaque) void;
/// tests/v8: `isolate`'s hold slab - cells in use, chunks mapped, and the
/// references its sweeps wrote empty so far.
pub extern fn v8_test_TracedHolds_Stats(isolate: *Isolate, live: ?*u64, chunks: ?*u64, swept: ?*u64) void;
/// tests/v8: how many cells a chunk of a hold slab has.
pub extern fn v8_test_TracedHolds_ChunkCells() u32;

/// tests/v8: the MarkingType newAgentCppHeap gives every agent's C++ heap
/// (cppgc::Heap::MarkingType: 0 kAtomic, 1 kIncremental, 2
/// kIncrementalAndConcurrent) - kAtomic, which keeps every C++ Trace, and so
/// the walk, inside the atomic pause.
pub extern fn v8_test_AgentCppHeapMarkingSupport() u8;

/// tests/v8: start V8's incremental marking on `isolate` (entered), as a
/// moderate memory pressure notification does (13.1 Heap::
/// CheckMemoryPressure), and answer whether its C++ heap is marking now
/// (cppgc::subtle::HeapState::IsMarking).
pub extern fn v8_test_Isolate_StartIncrementalMarking(isolate: *Isolate) bool;

/// tests/v8: whether `isolate`'s C++ heap is marking now.
pub extern fn v8_test_Isolate_CppHeapIsMarking(isolate: *Isolate) bool;

/// tests/v8: `isolate`'s concurrent optimizing compiles have ended and are
/// disposed (Isolate::ClearCachesForTesting): no compile job in flight holds a
/// function, or its context, through its persistent handles (GitHub #542).
/// A critical memory-pressure notice does the same before it collects
/// (GitHub #546). Never called from product code. On the isolate's thread,
/// entered.
pub extern fn v8_test_Isolate_FinishConcurrentCompiles(isolate: *Isolate) void;

/// tests/v8 only [ruling gcjob1-1]: V8's own synchronization points (15.7
/// src/common/synchronization-point-support.h; v8_wrapper.cpp says how they
/// are reached). Arm `name` - e.g. "TurbofanEarlyGraphTrimming", the start of
/// a TurboFan job's first optimization phase on its worker thread - so a
/// thread that reaches it blocks until it is resumed or `timeout_ms` passes.
/// Never called from product code.
pub extern fn v8_test_CompileSyncPoint_BlockAt(name: [*:0]const u8, timeout_ms: u32) void;
/// tests/v8 only: whether a thread is blocked at the armed point `name`,
/// waiting up to `timeout_ms` for one; the caller's V8 heap is parked while
/// it waits.
pub extern fn v8_test_CompileSyncPoint_WaitUntilBlocked(name: [*:0]const u8, timeout_ms: u32) bool;
/// tests/v8 only: disarm `name` and wake the threads blocked there; false
/// when it was not armed.
pub extern fn v8_test_CompileSyncPoint_Resume(name: [*:0]const u8) bool;

/// Clear weak reference and restore strong reference
///
/// Arguments:
///   handle: The Global handle to make strong again
pub extern fn v8_Global_ClearWeak(handle: *anyopaque) void;

/// Check if a Global handle is weak
///
/// A weak handle allows V8 GC to collect the value when no strong references exist.
/// When collected, the weak callback registered via SetWeak is invoked.
///
/// Arguments:
///   handle: The Global handle to check
///
/// Returns:
///   true if the handle is weak, false if strong or null
pub extern fn v8_Global_IsWeak(handle: ?*anyopaque) bool;

/// Create a weak Global<Value> handle from a Local<Value>
///
/// This creates a Global handle that is immediately weak. When V8 GC collects
/// the value (no more strong references), the callback is invoked with user_data.
/// This is more efficient than calling v8_Value_ToGlobal followed by v8_Global_SetWeak.
///
/// Arguments:
///   isolate: Current V8 isolate
///   local: Local value pointer (from within an active HandleScope)
///   user_data: User data to pass to callback on GC (can be null)
///   callback: Function to call when value is garbage collected (can be null for weak without callback)
///
/// Returns:
///   New weak Global<Value>* or null if local is empty
pub extern fn v8_Value_ToWeakGlobal(
    isolate: *Isolate,
    local: *anyopaque,
    user_data: ?*anyopaque,
    callback: ?WeakCallbackFn,
) ?*Value;

// engine.WeakHold (lane rejprom1, ruling rejprom1-1): a heap cell holding a
// v8::Global made weak with NO callback - a phantom handle V8 resets in the
// collection that finds its value dead - counted on its agent's record. No
// Crane code runs inside the collection; the owner reads the cell when it
// needs it. Every call is on the agent's thread, while the agent lives.

/// A new weak hold of `value`'s value (a Global the caller keeps): the cell,
/// null when `value` is empty.
pub extern fn v8_WeakHold_New(isolate: *Isolate, value: *Value) ?*anyopaque;
/// Whether the collector reset the cell's handle.
pub extern fn v8_WeakHold_IsEmpty(cell: *anyopaque) bool;
/// A new STRONG Global of the cell's value (OWNED, trackHandle'd), or null
/// once the collector reset it.
pub extern fn v8_WeakHold_Get(isolate: *Isolate, cell: *anyopaque) ?*Value;
/// SameValue(the cell's value, `value`'s): false once reset. Makes no strong
/// handle of the cell's value.
pub extern fn v8_WeakHold_Is(isolate: *Isolate, cell: *anyopaque, value: *Value) bool;
/// Reset the cell's handle (nothing for one the collector reset) and free it.
pub extern fn v8_WeakHold_Dispose(cell: *anyopaque) void;
/// The weak holds of `isolate`'s agent not yet disposed (tests).
pub extern fn v8_Debug_LiveWeakHolds(isolate: *Isolate) i64;
/// `value`'s Object::GetIdentityHash into `out`; false for a value that is
/// not an object.
pub extern fn v8_Object_IdentityHash(isolate: *Isolate, value: *Value, out: *u32) bool;

// ============================================================================
// Global Handle Conversion API
// ============================================================================
//
// These functions enable converting Local handles to Global handles for
// cross-scope persistence. This is critical for storing JavaScript callbacks
// (like stream start/write/close callbacks) that need to survive past the
// HandleScope that created them.
//
// V8 Handle Lifecycle:
// - Local<T>: Stack-bound, invalid after HandleScope ends
// - Global<T>: Heap-allocated, persists until explicitly Reset()

/// Convert a Local<Value> to a heap-allocated Global<Value>
///
/// The Local value comes from the current HandleScope. The returned Global
/// pointer persists independently of any HandleScope and must be disposed
/// with v8_Global_Dispose().
///
/// @param isolate - Current V8 isolate
/// @param local - Local value pointer (from callback or conversion)
/// @return New Global<Value>* or null if local is empty
pub extern fn v8_Value_ToGlobal(isolate: *Isolate, local: *anyopaque) ?*Value;

/// Dispose a Global<Value> handle
///
/// Releases the persistent reference, allowing the V8 value to be garbage
/// collected if no other references exist.
///
/// @param global - Global handle to dispose (null-safe)
pub extern fn v8_Global_Dispose(global: ?*Value) void;

/// Check if a Global handle is empty or null
///
/// @param global - Global handle to check
/// @return true if null or empty, false if valid
pub extern fn v8_Global_IsEmpty(global: ?*Value) bool;

/// Get a Local<Value> from a Global<Value>
///
/// Creates a new Local handle in the current HandleScope. The returned
/// Local is valid only within the current HandleScope.
///
/// @param isolate - Current V8 isolate
/// @param global - Global handle to dereference
/// @return Local value pointer or null if global is empty
pub extern fn v8_Global_Get(isolate: *Isolate, global: ?*Value) ?*anyopaque;

/// Convert a Global<Value> to a Global<Function> if it contains a function
///
/// @param global - Global value handle
/// @return The same pointer cast to Global<Function>* if it's a function, null otherwise
pub extern fn v8_Global_ToFunction(global: ?*Value) ?*Function;

// ============================================================================
// V8 Snapshot API - Build-Time Heap Serialization
// ============================================================================
//
// This API enables creating V8 heap snapshots that include pre-registered
// WebIDL interfaces. At runtime, loading a snapshot is ~100-1000x faster
// than re-registering all interfaces via FFI calls.
//
// Usage Pattern:
//   Build Time:
//     1. Create SnapshotCreator with external references
//     2. Get the isolate, register all WebIDL interfaces
//     3. Set default context with registered interfaces
//     4. Create blob - returns snapshot data
//     5. Save blob to file
//
//   Runtime:
//     1. Load blob from file
//     2. Create isolate from snapshot with same external references
//     3. Create context from snapshot - interfaces are already registered!
//
// CRITICAL: External references (C++ callback pointers) MUST be provided in
// the SAME ORDER at snapshot creation time and loading time.

/// V8 SnapshotCreator - Opaque handle for snapshot creation
/// Created by v8_SnapshotCreator_New, disposed by v8_SnapshotCreator_Dispose
pub const SnapshotCreator = opaque {};

/// Create a new SnapshotCreator for heap serialization
///
/// The SnapshotCreator owns an isolate that is set up for serialization.
/// The isolate is automatically entered when created.
///
/// @param external_references - Null-terminated array of the addresses of the callbacks that the
///                              snapshot names, in the same order at creation and loading time
///                              (external_references.zig).
/// @return Opaque pointer to SnapshotCreator (caller owns, must call Dispose)
pub extern fn v8_SnapshotCreator_New(external_references: ?[*]const isize) ?*SnapshotCreator;

/// Get the isolate from a SnapshotCreator
///
/// Use this isolate to set up the global object, register interfaces, etc.
/// The isolate is already entered when returned.
///
/// @param creator - SnapshotCreator handle
/// @return The isolate managed by this SnapshotCreator
pub extern fn v8_SnapshotCreator_GetIsolate(creator: *SnapshotCreator) ?*Isolate;

/// Set the default context for the snapshot
///
/// The snapshot will contain this context's state. When loading the snapshot,
/// contexts created will start with this state.
///
/// IMPORTANT: The context should be fully set up with all interfaces registered.
///
/// @param creator - SnapshotCreator handle
/// @param context - Global handle to the context to snapshot
pub extern fn v8_SnapshotCreator_SetDefaultContext(creator: *SnapshotCreator, context: *Context) void;

/// tests/v8/wrap1_platform_anchor_test.zig: whether the snapshot generator refuses to write an API object whose
/// CppHeap pointer is `cpp_heap_pointer` into a blob (a platform object's anchor cannot be in one).
pub extern fn v8_test_SnapshotRefusesApiWrapper(cpp_heap_pointer: ?*anyopaque) bool;

/// Create a context and set it as default for snapshot
///
/// This function creates a new context using Local handles (not Global) and
/// immediately sets it as the default context for the snapshot. Using Local
/// handles avoids the "global handle not serialized" error during CreateBlob.
///
/// @param creator - SnapshotCreator handle
/// @return true on success, false on failure
pub extern fn v8_SnapshotCreator_CreateAndSetDefaultContext(creator: *SnapshotCreator) bool;

/// Create a context and add it to snapshot at index
///
/// This function creates a new context using Local handles (not Global) and
/// immediately adds it to the snapshot's context array. Using Local handles
/// avoids the "global handle not serialized" error during CreateBlob.
///
/// @param creator - SnapshotCreator handle
/// @return The index at which the context was added, or maxInt on failure
pub extern fn v8_SnapshotCreator_CreateAndAddContext(creator: *SnapshotCreator) usize;

/// Add context to snapshot at specific index
///
/// This adds a context that can be retrieved via Context::FromSnapshot(isolate, index)
/// after deserialization. The first call returns index 0, second returns 1, etc.
///
/// @param creator - SnapshotCreator handle
/// @param context - Global handle to the context to snapshot
/// @return The index at which the context was added (0-based), or maxInt on error
pub extern fn v8_SnapshotCreator_AddContext(creator: *SnapshotCreator, context: *Context) usize;

/// SnapshotCreator::AddData(template): the isolate snapshot keeps
/// `template`, and an isolate restored from the blob takes it back - the same
/// TemplateInfo, which the snapshot's contexts were made from - with
/// `v8_Isolate_TakeFunctionTemplateFromSnapshot(index)` (Blink:
/// V8ContextSnapshotImpl's TakeSnapshotForWorld AddData and
/// InstallInterfaceTemplates GetDataFromSnapshotOnce,
/// bindings/modules/v8/v8_context_snapshot_impl.cc). The index, or maxInt.
pub extern fn v8_SnapshotCreator_AddFunctionTemplate(creator: *SnapshotCreator, template: *FunctionTemplate) usize;

/// FunctionCodeHandling for snapshot creation
pub const FunctionCodeHandling = enum(c_int) {
    /// Clear compiled function code (smaller snapshot, slower first execution)
    Clear = 0,
    /// Keep compiled function code (larger snapshot, faster first execution)
    Keep = 1,
};

/// Create the snapshot blob
///
/// Serializes the V8 heap including the default context.
///
/// @param creator - SnapshotCreator handle
/// @param function_code_handling - 0 = clear function code, 1 = keep function code
/// @param out_data - Output: pointer to snapshot data (caller must free with v8_Snapshot_FreeData)
/// @param out_size - Output: size of snapshot data in bytes
/// @return true on success, false on failure
pub extern fn v8_SnapshotCreator_CreateBlob(
    creator: *SnapshotCreator,
    function_code_handling: c_int,
    out_data: *?[*]const u8,
    out_size: *c_int,
) bool;

/// Dispose a SnapshotCreator
///
/// This also disposes the isolate owned by the SnapshotCreator.
/// Must be called after CreateBlob.
///
/// @param creator - SnapshotCreator handle to dispose
pub extern fn v8_SnapshotCreator_Dispose(creator: *SnapshotCreator) void;

/// Free snapshot data allocated by v8_SnapshotCreator_CreateBlob
///
/// @param data - Pointer returned in out_data from CreateBlob
pub extern fn v8_Snapshot_FreeData(data: ?[*]const u8) void;

/// Enable snapshot mode - track Global handles for later cleanup
///
/// When enabled, all Global handles created by the wrapper will be tracked
/// so they can be disposed before calling SnapshotCreator_CreateBlob.
/// V8 requires that there be no outstanding Global handles when creating a snapshot.
pub extern fn v8_Snapshot_EnableMode() void;

/// Disable snapshot mode
///
/// Clears the tracked handles and disables tracking.
pub extern fn v8_Snapshot_DisableMode() void;

/// Clear all tracked Global handles before CreateBlob
///
/// This disposes all Global handles created since EnableMode was called.
/// MUST be called before v8_SnapshotCreator_CreateBlob to avoid
/// "CheckGlobalAndEternalHandles failed" error.
pub extern fn v8_Snapshot_ClearGlobalHandles() void;

/// Create a new isolate from a snapshot blob
///
/// This is the runtime counterpart to SnapshotCreator. The isolate
/// starts with the heap state from the snapshot, so all interfaces
/// that were registered at snapshot time are already available.
///
/// CRITICAL: external_references MUST be the same array (same order)
/// as was used when creating the snapshot.
///
/// The blob is read in place, never copied: V8 reads it again for every
/// context restored from it, so `snapshot_data` is BORROWED until
/// v8_Isolate_Dispose of the returned isolate returns (v8_wrapper.cpp says
/// why every caller's blob outlives its isolates).
///
/// @param snapshot_data - Snapshot blob data, BORROWED for the isolate's life
/// @param snapshot_size - Size of snapshot blob in bytes
/// @param external_references - Null-terminated array of external references
///                              (must match snapshot creation order exactly)
/// V8 is started first if nothing has started it, as for v8_Isolate_New.
///
/// @return New isolate with snapshot state, or null on failure
pub fn v8_Isolate_NewFromSnapshot(
    snapshot_data: [*]const u8,
    snapshot_size: c_int,
    external_references: ?[*]const isize,
) ?*Isolate {
    if (!startForIsolate()) return null;
    return isolate_entries.v8_Isolate_NewFromSnapshot(snapshot_data, snapshot_size, external_references);
}

/// Create a context from the snapshot's context `index`, one of
/// snapshot_maker.zig's `WindowContext`: with everything that its global had
/// when the snapshot was made. OWNED; null for an isolate without a snapshot.
pub extern fn v8_Context_NewFromSnapshot(isolate: *Isolate, index: usize, microtask_queue: ?*MicrotaskQueue) ?*Context;

/// Create a context from the snapshot's context `index` around an existing,
/// detached global proxy (v8_Context_DetachGlobal), which keeps its identity:
/// a navigable's WindowProxy across the Windows its navigations create
/// (Blink's LocalWindowProxy::CreateContext). The returned context is the
/// caller's; `global_proxy` is not consumed.
pub extern fn v8_Context_NewFromSnapshotWithGlobal(isolate: *Isolate, index: usize, global_proxy: *Object, microtask_queue: ?*MicrotaskQueue) ?*Context;

/// Create a NEW context for an isolate that was created from a snapshot
///
/// Unlike v8_Context_NewFromSnapshot which restores a specific context from the
/// snapshot by index, this creates a completely new context. The new context will
/// have all the V8 builtins from the snapshot's default context as a template.
///
/// @param isolate - Isolate created from v8_Isolate_NewFromSnapshot
/// @return New context (fresh, not from snapshot state)
pub extern fn v8_Context_NewFromSnapshotDefault(isolate: *Isolate) ?*Context;

/// Create a context from a specific indexed context in the snapshot
///
/// During snapshot creation, multiple contexts can be added via AddContext().
/// Each context is assigned an index (0, 1, 2, ...). This function restores
/// the context at the specified index.
///
/// Use this for multi-context snapshots where different scope types
/// (Window, Worker, ServiceWorker, etc.) have different pre-registered interfaces.
///
/// @param isolate - Isolate created from v8_Isolate_NewFromSnapshot
/// @param context_index - Index of the context to restore (0-based)
/// @return Context at that index, or null if index is out of range
pub extern fn v8_Context_NewFromSnapshotAt(isolate: *Isolate, context_index: usize) ?*Context;

/// Get the number of indexed contexts stored in the snapshot
///
/// Returns the count of contexts that were added via AddContext() during
/// snapshot creation. Valid indices are 0 to (count - 1).
///
/// @param snapshot_data - Pointer to snapshot blob data
/// @param snapshot_size - Size of snapshot blob in bytes
/// @return Number of indexed contexts in the snapshot
pub extern fn v8_Snapshot_GetContextCount(
    snapshot_data: [*]const u8,
    snapshot_size: c_int,
) usize;

/// Check if a snapshot blob is valid
///
/// Validates that the snapshot data can be used with the current V8 version.
///
/// @param snapshot_data - Pointer to snapshot blob data
/// @param snapshot_size - Size of snapshot blob in bytes
/// @return true if valid, false if invalid or corrupted
pub extern fn v8_Snapshot_IsValid(
    snapshot_data: [*]const u8,
    snapshot_size: c_int,
) bool;

/// Check if a snapshot blob can be rehashed during deserialization
///
/// If CanBeRehashed() returns false, the snapshot can only be loaded by an
/// isolate with the same hash seed that was used during snapshot creation.
///
/// @param snapshot_data - Pointer to snapshot blob data
/// @param snapshot_size - Size of snapshot blob in bytes
/// @return true if rehashable, false if not
pub extern fn v8_Snapshot_CanBeRehashed(
    snapshot_data: [*]const u8,
    snapshot_size: c_int,
) bool;

// ============================================================================
// V8 Locker/Unlocker API - Thread Safety for Multi-Threaded Access
// ============================================================================
//
// V8 isolates are NOT thread-safe. When multiple threads need to access
// the same isolate, they MUST use v8::Locker to acquire exclusive access.
//
// DESIGN NOTE: Locker and Unlocker are typed opaque types rather than
// *anyopaque to provide compile-time type safety at FFI boundaries.
// This follows the same pattern as other V8 types (Isolate, Context, etc.).

/// V8 Locker - Provides exclusive thread access to an isolate
///
/// When created, the locker acquires exclusive access to the isolate.
/// When disposed, the lock is released allowing other threads to acquire it.
/// V8 Lockers are recursive - the same thread can acquire multiple lockers.
pub const Locker = opaque {};

/// V8 Unlocker - Temporarily releases isolate lock for blocking operations
///
/// Used within a locked section to temporarily release the lock so other
/// threads can access the isolate while the current thread performs I/O
/// or other blocking operations that don't require V8 access.
pub const Unlocker = opaque {};

/// Create a new Locker for exclusive isolate access
///
/// This blocks if another thread holds the lock.
/// Returns a typed Locker pointer that must be passed to v8_Locker_Dispose.
///
/// @param isolate - The isolate to lock
/// @return Locker pointer (caller must dispose), or null on failure
pub extern fn v8_Locker_New(isolate: *Isolate) ?*Locker;

/// Dispose a Locker and release the lock
///
/// After calling this, other threads can acquire the lock.
///
/// @param locker - Locker pointer from v8_Locker_New
pub extern fn v8_Locker_Dispose(locker: ?*Locker) void;

/// Check if the current thread holds a lock on the isolate
///
/// @param isolate - The isolate to check
/// @return true if current thread holds the lock
pub extern fn v8_Locker_IsLocked(isolate: *Isolate) bool;

/// Create a new Unlocker to temporarily release the isolate lock
///
/// Use this when performing blocking operations that don't need V8 access.
/// The lock is automatically reacquired when the Unlocker is disposed.
///
/// IMPORTANT: Only call this when you already hold the lock (via Locker).
///
/// @param isolate - The isolate to temporarily unlock
/// @return Unlocker pointer (caller must dispose), or null on failure
pub extern fn v8_Unlocker_New(isolate: *Isolate) ?*Unlocker;

/// Dispose an Unlocker and reacquire the lock
///
/// This blocks if another thread acquired the lock while unlocked.
///
/// @param unlocker - Unlocker pointer from v8_Unlocker_New
pub extern fn v8_Unlocker_Dispose(unlocker: ?*Unlocker) void;

// ============================================================================
// JSON Serialization for Cross-Isolate Message Passing
// ============================================================================
//
// These functions enable serializing V8 values to JSON strings and back,
// which is useful for passing messages between worker isolates and the main
// thread when full structured clone is not available.

/// Serialize a V8 value to JSON string and copy to buffer
///
/// This function uses V8's JSON.stringify to convert a value to its JSON
/// representation, then copies the UTF-8 string to the provided buffer.
///
/// @param context - Raw V8 Context pointer
/// @param value - Raw V8 Value pointer (from callback)
/// @param buffer - Output buffer for UTF-8 JSON string
/// @param buffer_len - Size of output buffer
/// @return Number of bytes written, or -1 on error, or required size if buffer too small
pub extern fn v8_JSON_Stringify_ToBuffer(
    context: *Context,
    value: *Value,
    buffer: [*]u8,
    buffer_len: c_int,
) c_int;

/// Parse JSON string from buffer and return V8 value
///
/// This function uses V8's JSON.parse to convert a JSON string to a V8 value.
///
/// @param context - Raw V8 Context pointer
/// @param json_str - UTF-8 JSON string
/// @param json_len - Length of JSON string
/// @return New Global<Value>* with parsed value or nullptr on error
pub extern fn v8_JSON_Parse_FromBuffer(
    context: *Context,
    json_str: [*]const u8,
    json_len: c_int,
) ?*Value;

// ============================================================================
// HandleScope API for Zig Timer Callbacks
// ============================================================================
//
// V8 requires a HandleScope to be active when creating Local handles.
// When Zig timer callbacks fire from libuv, there's no active HandleScope.
// These functions allow Zig code to create and dispose HandleScopes.
//
// Usage pattern:
//   const scope = v8_HandleScope_New(isolate);
//   defer v8_HandleScope_Dispose(scope);
//   // ... V8 operations that create Local handles ...

/// Opaque HandleScope wrapper
pub const HandleScope = opaque {};

/// Create a new HandleScope for the given isolate
///
/// This must be called before any V8 operation that creates Local handles
/// when called from a non-V8 context (e.g., libuv timer callbacks).
///
/// @param isolate - The V8 isolate
/// @return Opaque pointer to HandleScope wrapper, or null on failure
pub extern fn v8_HandleScope_New(isolate: *Isolate) ?*HandleScope;

/// Dispose a HandleScope created by v8_HandleScope_New
///
/// This must be called when done with V8 operations to properly clean up.
/// Typically used with defer in Zig.
///
/// @param scope - Pointer from v8_HandleScope_New
pub extern fn v8_HandleScope_Dispose(scope: ?*HandleScope) void;

/// A realm entered: a handle scope with a context entered in it, at one fixed
/// address, the isolate's (js_scope.zig; v8_wrapper.cpp `RealmScope`).
pub const RealmScope = opaque {};

/// Enter `context` - null: the current context - of `isolate`, the CURRENT
/// isolate. Null when there is no context to enter; nothing is entered then.
/// The scope holds the context by a handle of its own: the realm may end, and
/// its Context be disposed, before the leave.
pub extern fn v8_RealmScope_Enter(isolate: *Isolate, context: ?*Context) ?*RealmScope;
/// Exit the scope's context and keep its handle scope open, for the microtask
/// checkpoint of "clean up after running script". At most once.
pub extern fn v8_RealmScope_ExitContext(scope: *RealmScope) void;
/// End the scope: its context exited, if it is not yet, and its handles gone.
/// Scopes end in the reverse of the order they were entered in.
pub extern fn v8_RealmScope_Leave(scope: *RealmScope) void;
/// The realm scopes `isolate` ever made, which is its deepest nesting: tests.
pub extern fn v8_Debug_RealmScopesMade(isolate: *Isolate) u64;
/// How many contexts the isolate's realm scopes entered: an entry into a realm
/// that is the current and the entry one already enters none. The builds that
/// test count them (engine_build_protocol.zig `LinkRequest.for_tests`); 0 in
/// Crane as it ships.
pub extern fn v8_Debug_RealmContextsEntered(isolate: *Isolate) u64;

// ============================================================================
// V8 Proxy API - For ObservableArray Exotic Objects
// ============================================================================
//
// The Proxy API allows creating JavaScript Proxy objects from native code.
// This is required for implementing WebIDL ObservableArray which is specified
// as an exotic object backed by a Proxy.
//
// Spec: https://webidl.spec.whatwg.org/#idl-observable-array
//       https://webidl.spec.whatwg.org/#es-observable-array
//
// Key Requirements:
// - Proxy internals (target, handler) must NOT leak to JavaScript
// - An observable array's eight traps (WebIDL 3.10) are made by
//   v8_ObservableArray_New (lane oarray2, below)

/// Create a new V8 Proxy object
///
/// Creates a JavaScript Proxy with the specified target and handler.
///
/// @param context - The V8 context
/// @param target - The target object the proxy wraps
/// @param handler - The handler object with trap functions
/// @return Global handle to new Proxy object, or null on error
pub extern fn v8_Proxy_New(context: *Context, target: *Object, handler: *Object) ?*Object;

/// Check if a value is a Proxy
///
/// @param value - The value to check
/// @return true if the value is a Proxy, false otherwise
pub extern fn v8_Value_IsProxy(value: *Value) bool;

/// Get the handler of a Proxy
///
/// @param proxy - The Proxy object
/// @return Global handle to the handler, or null if not a Proxy
pub extern fn v8_Proxy_GetHandler(proxy: *Object) ?*Value;

/// Revoke a Proxy (make it unusable)
///
/// After revocation, any operation on the Proxy will throw TypeError.
///
/// @param proxy - The Proxy object to revoke
pub extern fn v8_Proxy_Revoke(proxy: *Object) void;

/// Check if a Proxy has been revoked
///
/// @param proxy - The Proxy object to check
/// @return true if revoked, false otherwise or if not a Proxy
pub extern fn v8_Proxy_IsRevoked(proxy: *Object) bool;

/// The object's kind by its internal slots, numbered as engine.ObjectKind
/// (WebDriver BiDi "serialize as a remote value" step 6's order); 0 for none.
pub extern fn v8_Value_ObjectKind(value: *Value) c_int;

/// `owner`'s internal field `field` - a place its interface's template gives
/// for a traced edge (engine.TracedSlot.field) - holds `child`'s object from
/// here, or nothing (undefined) for null. No context, no allocation, and the
/// wrapper stays the unmodified API object V8 may drop. False, and nothing
/// written, for an object with no such field.
pub extern fn v8_Object_SetTracedField(isolate: *Isolate, owner: *Object, field: c_int, child: ?*Value) bool;
/// What is kept there, a Global the caller owns; null for nothing, or no such
/// field.
pub extern fn v8_Object_TracedField(isolate: *Isolate, owner: *Object, field: c_int) ?*Value;
/// The receiver of the call `info` keeps `object`, the wrapper just made of what one of its [SameObject] attributes is, in its internal field
/// `owner_field`, and `object` the receiver in `object_field`, or with -1 not. Inside a callback; both have the fields.
pub extern fn v8_FunctionCallbackInfo_KeepInFields(info: *const FunctionCallbackInfo, owner_field: c_int, object: *Object, object_field: c_int) void;
/// What the receiver of the call `info` has in its internal field `owner_field` is in the field `object_field` of `object` from here as well: a
/// value that `object`, whose place `owner_field` is to be, takes over. Inside a callback; both have the fields.
pub extern fn v8_FunctionCallbackInfo_PassOn(info: *const FunctionCallbackInfo, owner_field: c_int, object: *Object, object_field: c_int) void;
/// The items of argument `index` of the call `info`, an Array that iterates by default and has `room` of them at most, each a value of its
/// own: tagged addresses, valid until the next thing that can collect. How many, or -1 for any other value. Runs nothing.
pub extern fn v8_FunctionCallbackInfo_ArgumentItems(info: *const FunctionCallbackInfo, index: c_int, items: [*]usize, room: c_int) c_int;
/// The receiver of the call `info` keeps the call's argument `index`, which it has, in its internal field `field`.
pub extern fn v8_FunctionCallbackInfo_KeepArgument(info: *const FunctionCallbackInfo, field: c_int, index: c_int) void;
/// `v8_Object_SetTracedField` both ways between two wrappers, in one call. `same_object_owner`: `a`'s Instance, when `b` is the object of a
/// [SameObject] attribute of its: the pair is noted as tied then, as `v8_Object_LinkSameObject` notes one.
pub extern fn v8_Object_TraceEachOther(isolate: *Isolate, a: *Object, a_field: c_int, b: *Object, b_field: c_int, same_object_owner: ?*const anyopaque) bool;
/// A value of a state (v8_wrapper.cpp ContinuationValue): a handle, or a number that needs none.
pub const ContinuationValue = extern struct {
    handle: ?*Value = null,
    number: f64 = 0,
    kind: Kind = .undefined,

    pub const Kind = enum(u32) { undefined = 0, handle = 1, number = 2 };
};
/// What V8 hands on to the jobs that come of what runs now (v8_wrapper.cpp, "The continuation state"): a new state of `context`'s realm
/// with `values`, `continuation_values_most` of them at most, their handles BORROWED. False, and nothing changed, when V8 could not make
/// it.
pub extern fn v8_Isolate_SetContinuation(isolate: *Isolate, context: *Context, values: [*]const ContinuationValue, count: usize) bool;
pub const continuation_values_most = 2;
/// None. It cannot fail, and runs no script.
pub extern fn v8_Isolate_ClearContinuation(isolate: *Isolate) void;
/// Whether what runs now has a state.
pub extern fn v8_Isolate_HasContinuation(isolate: *Isolate) bool;
/// The value at `place` of the state that what runs now has, into `out`, its handle a Global the caller owns: undefined for none, and for
/// another realm's state.
pub extern fn v8_Isolate_ContinuationValue(isolate: *Isolate, context: *Context, place: usize, out: *ContinuationValue) void;
/// A wrapper kept on the caller's frame while the caller makes another, which
/// may collect it (v8_wrapper.cpp WrapperKeep: a handle scope and its one
/// local). Entered and left like a scope: what is entered inside is left first.
pub const WrapperKeep = struct {
    storage: [48]u8 align(8) = undefined,

    pub fn enter(self: *WrapperKeep, isolate: *Isolate, wrapper: *Object) void {
        v8_WrapperKeep_Enter(isolate, &self.storage, wrapper);
    }

    pub fn leave(self: *WrapperKeep) void {
        v8_WrapperKeep_Leave(&self.storage);
    }

    extern fn v8_WrapperKeep_Enter(isolate: *Isolate, storage: *anyopaque, wrapper: *Object) void;
    extern fn v8_WrapperKeep_Leave(storage: *anyopaque) void;
};
/// A strong edge, invisible to script, from `holder` to `value` (a private
/// property keyed `key`): `value` lives as long as `holder`. Neither handle is
/// taken over.
pub extern fn v8_Object_SetPrivateRef(holder: *Object, key: [*]const u8, key_len: c_int, value: *Value) void;
/// Tie a [SameObject] child to its owner, both ways
/// (binding_plumbing.recordSameObjectEdge): `owner`'s private edge to
/// `child` under the attribute `prop` - one child per realm it is linked in -
/// and the child's edge back to `owner` when it is an object, keyed by
/// privates made once per attribute for the isolate (GitHub #673); then a
/// child with a platform anchor remembers `owner_instance`, the owner's
/// platform object (lane lean1). Neither handle is taken over.
pub extern fn v8_Object_LinkSameObject(isolate: *Isolate, owner: *Object, owner_instance: *const anyopaque, prop: [*]const u8, prop_len: usize, child: *Value) void;
/// Whether `child`'s wrapper - a [SameObject] attribute's value - is tied to
/// `owner_instance` already (v8_Object_LinkSameObject remembered it on the
/// child's platform anchor); false for a node's wrapper, a primitive, or a
/// wrapper linked to another owner last. Inside an API callback only.
pub extern fn v8_Value_SameObjectLinkedTo(isolate: *Isolate, child: *Value, owner_instance: *const anyopaque) bool;
/// `child`'s wrapper is kept by the walk of `owner_instance`'s tree
/// (engine.TracedSlot.by_walk): it is noted as tied to that owner, and no edge
/// is drawn. The handle is not taken over.
pub extern fn v8_Value_NoteSameObjectOwner(isolate: *Isolate, child: *Value, owner_instance: *const anyopaque) void;
/// The [SameObject] edges v8_Object_LinkSameObject has drawn in `isolate`,
/// each direction one. For tests.
pub extern fn v8_Isolate_GetSameObjectEdgeWrites(isolate: *Isolate) u64;
/// How many attributes' [SameObject] keys `isolate` keeps made: one pair
/// each, made at the isolate's first link of the attribute, whatever number
/// of realms link it (GitHub #673). For tests.
pub extern fn v8_Isolate_GetSameObjectKeyCount(isolate: *Isolate) usize;
/// The String arguments `FunctionCallbackInfo.v8_FunctionCallbackInfo_ReadArgument`
/// read by UTF-8 encoding in `isolate`. For tests.
pub extern fn v8_Isolate_GetArgumentUtf8Writes(isolate: *Isolate) u64;

// Lane regions for additive FFI (AGENTS.md "The engine boundary"): each lane adds
// its functions only inside its own region, so parallel lanes never edit the same lines.
// ---- lane: engine-boundary ----
// The steps of WebIDL's record<K, V> conversion (3.2.23) that run script, each
// under a TryCatch: on a throw the thrown value (caught, not pending) with
// `threw.*` true - null only for a terminating isolate. Every non-null result
// is a new Global the caller owns.

/// O.[[OwnPropertyKeys]](): an Array of every own key - Symbols included,
/// integer indices as Strings - in order (a Proxy's ownKeys trap, unfiltered).
pub extern fn v8_Object_OwnPropertyKeysCatching(context: *Context, object: *Value, threw: *bool) ?*Value;

/// What `for (key in object)` visits: an Array of Strings, `object`'s names and its
/// prototypes'. The value that script threw instead, where `threw`.
pub extern fn v8_Object_ForInKeysCatching(context: *Context, object: *Value, threw: *bool) ?*Value;

/// The names that EnumerableOwnProperties(O, key) lists, an Array of Strings in order,
/// for an object whose steps nobody can hear; null for any other, whose steps are the
/// two functions beside this one (GitHub #968).
pub extern fn v8_Object_EnumerableOwnNames(context: *Context, object: *Value) ?*Value;

/// The same names of an object that a page wrote, from what is known of its shape: how many, their texts, all ASCII, one behind
/// the other in `text` and where each ends in `ends`. -1 for any other object, and for more than there is room for.
pub extern fn v8_Object_NamesByMap(context: *Context, object: *Value, text: [*]u8, room: usize, ends: [*]u16, most: usize) c_int;
/// How often it had to ask V8 for the names of a shape (tests).
pub extern fn v8_Debug_NamesLearned(isolate: *Isolate) u64;

/// O.[[GetOwnProperty]](key): `enumerable.*` is whether the property exists
/// and is enumerable. Returns the thrown value when script threw, else null.
pub extern fn v8_Object_IsOwnEnumerableCatching(context: *Context, object: *Value, key: *Value, enumerable: *bool, threw: *bool) ?*Value;

/// Get(O, key) for a String or Symbol `key` (the key itself, not its UTF-8).
pub extern fn v8_Object_GetByKeyCatching(context: *Context, object: *Value, key: *Value, threw: *bool) ?*Value;

/// A String of `length` UTF-16 code units, lone surrogates kept. A new
/// Global the caller owns, as a Value (v8_Global_Dispose); null when V8
/// refuses it (too long).
pub extern fn v8_Value_StringFromTwoByte(isolate: *Isolate, data: [*]const u16, length: c_int) ?*Value;
// ---- end lane: engine-boundary ----
// ---- lane: page-realm ----

/// ECMAScript GetFunctionRealm(value). OWNED: v8_Context_Dispose. Null for a
/// non-object, and with `revoked_proxy` set at a revoked proxy.
pub extern fn v8_Value_GetFunctionRealm(value: *Value, revoked_proxy: *bool) ?*Context;

/// A context from `global_template` around the detached `global_proxy`.
/// OWNED: v8_Context_Dispose.
pub extern fn v8_Context_NewWithGlobalTemplateAndProxy(isolate: *Isolate, global_template: *ObjectTemplate, global_proxy: *Object, microtask_queue: ?*MicrotaskQueue) ?*Context;

/// Whether JavaScript frames are on the isolate's stack.
pub extern fn v8_Isolate_HasJavaScriptOnStack(isolate: *Isolate) bool;

/// Compile an event handler content attribute's value into its function
/// (HTML "getting the current value of the event handler" step 3.9), with
/// the parameter names given. `scopes` are scope objects, OUTERMOST first
/// ([document, form owner, element] for an element's handler; none for a
/// Window's), at most 8; each may be a weak cache handle (read before
/// anything allocates; an empty one fails the compile). The body is compiled
/// in a resource named `resource_name` (the document's URL; len 0: none) at
/// the 0-based `line_offset` / `column_offset`, with `defined` (no referrer).
/// The function is OWNED (a Global<Value>*); on a SyntaxError null, with
/// `out_error` set (v8_FreeErrorInfo).
pub extern fn v8_CompileEventHandlerWithParameters(
    context: *Context,
    name: [*]const u8,
    name_len: c_int,
    body: [*]const u8,
    body_len: c_int,
    parameter_names: [*]const [*:0]const u8,
    parameter_count: c_int,
    scopes: [*]const ?*Object,
    scope_count: c_int,
    resource_name: [*]const u8,
    resource_name_len: c_int,
    line_offset: c_int,
    column_offset: c_int,
    defined: *const ScriptHostDefined,
    out_error: *?*V8ErrorInfo,
) ?*Value;

/// What the host says of a script or a module that is compiled, which V8 copies into the script's host-defined options, and
/// compares before it takes a text's compiled form for another script.
pub const ScriptHostDefined = extern struct {
    /// engine.ScriptHostDefined: what an import() in it names as its referrer. Length 0: nothing.
    referrer: [*]const u8 = "",
    referrer_len: usize = 0,
    /// engine.HostHooks.scriptPartition's answer for its realm: the scripts that it may share a compiled form with. Length 0:
    /// none, not even another of no partition.
    partition: [*]const u8 = "",
    partition_len: usize = 0,
    /// HTML's muted errors. A module's are never.
    muted_errors: bool = false,

    pub fn of(referrer: []const u8, partition: []const u8, muted_errors: bool) ScriptHostDefined {
        return .{ .referrer = referrer.ptr, .referrer_len = referrer.len, .partition = partition.ptr, .partition_len = partition.len, .muted_errors = muted_errors };
    }
};

/// Compile a classic script whose ScriptOrigin names `resource_name` (null:
/// ""), puts it at the 0-based `line_offset` / `column_offset` (an inline
/// script's start in its document; the column only on the first line) and
/// carries what the host defined of it, `defined`. Free the result with
/// v8_FreeScriptCompileResult; its script is OWNED.
pub extern fn v8_Script_CompileWithHostDefined_Safe(context: *Context, source: *String, resource_name: ?*String, line_offset: c_int, column_offset: c_int, defined: *const ScriptHostDefined) *V8ScriptCompileResult;
/// The same of a text that `stream` has parsed to its end
/// (v8_ScriptStream_State 2), once: `source` is that text, a resource of its
/// own.
pub extern fn v8_Script_CompileStreamed_Safe(context: *Context, source: *String, resource_name: ?*String, defined: *const ScriptHostDefined, stream: *ScriptStream) *V8ScriptCompileResult;
/// HostPromiseRejectionTracker step 2: the running script's muted-errors
/// flag, read from its host-defined options. No handles leave this query.
pub extern fn v8_Isolate_CurrentScriptHasMutedErrors(isolate: *Isolate) bool;
/// HTML "run a classic script" with rethrow errors true: compile and run, and
/// on an abrupt completion TryCatch::ReThrow (the original message kept).
/// 0 normal; 1 the exception is pending again; 2 it was muted and cleared;
/// -1 the isolate is terminating.
pub extern fn v8_Script_RunRethrowingErrors(context: *Context, source: *String, resource_name: ?*String, line_offset: c_int, column_offset: c_int, defined: *const ScriptHostDefined) c_int;

/// Whether V8's platform is initialized in this process.
pub extern fn v8_Platform_IsInitialized() bool;

/// The protocol's dispatchers for what V8 says of promises (v8_wrapper.cpp
/// ProtocolPromiseDispatch).
pub const ProtocolPromiseDispatch = extern struct {
    /// HostPromiseRejectionTracker: `event` a PromiseRejectEvent, the promise
    /// and the reason (null when V8 gives none) Globals the dispatcher OWNS.
    rejection: *const fn (isolate: *Isolate, event: c_int, promise: *Value, reason: ?*Value) callconv(.c) void,
    /// An exception a promise job itself ended with
    /// (engine.HostHooks.reportPromiseJobException): the job's realm is
    /// current, and `info` is the dispatcher's to free (v8_FreeErrorInfo).
    job_exception: *const fn (isolate: *Isolate, info: *V8ErrorInfo) callconv(.c) void,
};

/// The process's: once, while the process starts
/// (protocol_agents.initializeEngine), never per agent. `dispatch` outlives
/// the process's agents.
pub extern fn v8_SetProtocolPromiseDispatch(dispatch: *const ProtocolPromiseDispatch) void;

/// Install HostPromiseRejectionTracker on `isolate` alone, dispatched to the
/// process's dispatcher.
pub extern fn v8_Isolate_SetProtocolPromiseRejectCallback(isolate: *Isolate) void;
/// Error.isError for an API wrapper: `predicate` answers whether the platform
/// object behind it (its instance) has [[ErrorData]]; null removes it.
pub extern fn v8_Isolate_SetNativeErrorInstancePredicate(isolate: *Isolate, predicate: ?*const fn (instance: *anyopaque) callconv(.c) bool) void;

/// [system_time_zone] An ICU time zone that a host named to an isolate, which keeps it until it ends.
pub const TimeZone = opaque {};
/// [default_locale] A locale's BCP 47 tag, which a host named to an isolate in the same way.
pub const LocaleTag = opaque {};
/// What a tab, or a worker, has in the place of the machine's; null: the machine's own. v8_wrapper.cpp Region.
pub const Region = extern struct { zone: ?*const TimeZone = null, locale: ?*const LocaleTag = null };
/// The zone that `identifier` names; null when ICU knows none by it. The isolate is entered, here and in all below.
pub extern fn v8_Isolate_TimeZoneNamed(isolate: *Isolate, identifier: [*]const u8, length: usize) ?*const TimeZone;
/// The locale that `name` names, as BCP 47 or as ICU writes it; null for what names none.
pub extern fn v8_Isolate_LocaleNamed(isolate: *Isolate, name: [*]const u8, length: usize) ?*const LocaleTag;
/// `zone` is every realm's of the isolate, `realm` among them; null: the machine's.
pub extern fn v8_Isolate_SetSystemTimeZone(isolate: *Isolate, realm: *Context, zone: ?*const TimeZone) void;
/// `locale` is every realm's of the isolate; null: the machine's.
pub extern fn v8_Isolate_SetDefaultLocale(isolate: *Isolate, locale: ?*const LocaleTag) void;
/// `of_realm` says what the tab of a realm (context_manager.ContextEntry) has, false for one of no tab; null: no tab has
/// anything of its own. Called again whenever a tab's changed.
pub extern fn v8_Isolate_SetRegionOfRealm(isolate: *Isolate, of_realm: ?*const fn (realm_entry: *anyopaque, region: *Region) callconv(.c) bool) void;
/// How often V8 or the adapter asked a realm of the isolate for what its tab has; for tests.
pub extern fn v8_Debug_RegionAsks(isolate: *Isolate) u64;

/// [words_of_languages] An iterator of ICU's over the places where a line may end, which knows the words of Thai, Lao, Khmer and Burmese. No isolate is in it. OWNED: v8_LanguageWords_Close; null without
/// memory, or data.
pub const LanguageWords = opaque {};
pub extern fn v8_LanguageWords_Open() ?*LanguageWords;
pub extern fn v8_LanguageWords_Close(words: *LanguageWords) void;
/// The places in the `length` bytes of UTF-8 at `text`, but its beginning and its end: the count, of which the first `capacity` are written to `out`. -1: ICU has no words of its script, or no memory.
pub extern fn v8_LanguageWords_In(words: *LanguageWords, text: [*]const u8, length: i32, out: [*]u32, capacity: i32) i32;

/// Remove HostPromiseRejectionTracker from `isolate` alone.
pub extern fn v8_Isolate_ClearProtocolPromiseRejectCallback(isolate: *Isolate) void;
/// Hand `isolate`'s promise jobs' own exceptions to the process's dispatcher,
/// until v8_Isolate_RemoveProtocolPromiseJobExceptionListener. `when_due`: V8
/// gets the listener only before the first microtask runs, which an agent may
/// never have, and prints nothing meanwhile; else now.
pub extern fn v8_Isolate_AddProtocolPromiseJobExceptionListener(isolate: *Isolate, when_due: bool) void;
/// Take that listener off: what a promise job ends with from here on is
/// dropped, and V8 prints nothing of it. The isolate is entered.
pub extern fn v8_Isolate_RemoveProtocolPromiseJobExceptionListener(isolate: *Isolate) void;
/// Whether V8 has `isolate`'s message listener now: for tests.
pub extern fn v8_Debug_HasMessageListener(isolate: *Isolate) bool;

/// ECMAScript ParseModule: compile `source` as a module whose ScriptOrigin
/// names `resource_name` (null: ""), puts it at the 0-based `line_offset` /
/// `column_offset`, and carries `defined`, as a script does.
/// Free with v8_FreeModuleCompileResult; its module is OWNED.
pub extern fn v8_Module_CompileWithHostDefined_Safe(context: *Context, source: *String, resource_name: ?*String, line_offset: c_int, column_offset: c_int, defined: *const ScriptHostDefined) *V8ModuleCompileResult;
/// The same of a text that `stream` has parsed to its end as a module's
/// (v8_ScriptStream_State 2), once: `source` is that text, a resource of its
/// own.
pub extern fn v8_Module_CompileStreamed_Safe(context: *Context, source: *String, resource_name: ?*String, defined: *const ScriptHostDefined, stream: *ScriptStream) *V8ModuleCompileResult;

/// The host's answer for one module request during a Link: the resolved
/// module (the host keeps it), or null. `referrer` is BORROWED for the call.
pub const ProtocolResolveModule = *const fn (
    data: ?*anyopaque,
    referrer: *Module,
    specifier: [*]const u8,
    specifier_len: c_int,
    type_attribute: ?[*:0]const u8,
) callconv(.c) ?*Module;

/// ECMAScript Link() with each request resolved by `resolve`. False with
/// `exception` the error (OWNED; null when nothing was thrown).
pub extern fn v8_Module_LinkWithResolver(context: *Context, module: *Module, resolve: ProtocolResolveModule, data: ?*anyopaque, exception: *?*Value) bool;

/// ECMAScript Evaluate(): 0 fulfilled, 1 rejected (`value` the reason), 2
/// pending (`value` the promise), -1 nothing (terminating). `value` OWNED.
pub extern fn v8_Module_EvaluateForProtocol(context: *Context, module: *Module, value: *?*Value) c_int;

/// ContinueDynamicImport for an import() whose module the host loaded.
/// Consumes `context` and `resolver`; `module` stays the caller's.
pub extern fn v8_DynamicImport_ContinueWithModule(context: *anyopaque, resolver: *anyopaque, module: *Module) void;

/// The protocol's import() dispatcher: `context` and `resolver` OWNED by it
/// until the import is finished; `referrer` what the host defined of the
/// script or module the import() is in, null for none; the strings BORROWED
/// for the call.
pub const ProtocolDynamicImportDispatch = *const fn (
    isolate: *Isolate,
    context: *Context,
    referrer: ?[*]const u8,
    referrer_len: usize,
    specifier: [*]const u8,
    specifier_len: c_int,
    type_attribute: ?[*:0]const u8,
    resolver: *anyopaque,
) callconv(.c) void;

/// The protocol's import.meta.url dispatcher: the URL's bytes, BORROWED for
/// the call, or null. `module` is BORROWED.
pub const ProtocolImportMetaUrlDispatch = *const fn (isolate: *Isolate, module: *Module, identity_hash: c_int, len: *usize) callconv(.c) ?[*]const u8;

/// The protocol's import.meta.resolve dispatcher (HostGetImportMetaProperties
/// step 4.2): the serialized URL, or with `refused` set the message of the
/// TypeError (malloc'd, the caller frees it); or null.
pub const ProtocolImportMetaResolveDispatch = *const fn (isolate: *Isolate, context: *Context, base_url: [*]const u8, base_url_len: usize, specifier: [*]const u8, specifier_len: usize, len: *usize, refused: *bool) callconv(.c) ?[*]u8;

/// The process's import() and import.meta dispatchers: once, while the process
/// starts (protocol_agents.initializeEngine), never per agent.
pub extern fn v8_SetProtocolModuleDispatchers(dynamic_import: ?ProtocolDynamicImportDispatch, import_meta_url: ?ProtocolImportMetaUrlDispatch, import_meta_resolve: ?ProtocolImportMetaResolveDispatch) void;

/// Install the protocol's import() and import.meta hooks on `isolate` alone,
/// each only when asked (import.meta.resolve only beside import.meta.url).
pub extern fn v8_Isolate_SetProtocolModuleHooks(isolate: *Isolate, dynamic_import: bool, import_meta_url: bool, import_meta_resolve: bool) void;

// ---- end lane: page-realm ----
// ---- lane: runtime-impls ----
/// Create ReferenceError in a specific context (for cross-realm errors).
pub extern fn v8_Exception_ReferenceErrorInContext(context: *Context, message: *String) ?*Value;
/// WebIDL "write" `length` bytes into an ArrayBufferView, `starting_offset`
/// bytes into the view, an ArrayBuffer or SharedArrayBuffer alike. False when
/// `view` is not an ArrayBufferView, is detached, or the bytes do not fit.
pub extern fn v8_ArrayBufferView_WriteBytes(view: *Value, bytes: [*]const u8, length: usize, starting_offset: usize) bool;
// ---- end lane: runtime-impls ----
// ---- lane: protocol ----
// The engine protocol's additive FFI (engine-protocol-design.md, decision 11).

/// HTML "prepare to run a callback": run `body(data)` with `incumbent` on the
/// backup incumbent settings object stack (v8::Context::BackupIncumbentScope,
/// held on the C++ stack around the body). Null `incumbent`: nothing pushed.
pub extern fn v8_RunWithBackupIncumbent(isolate: *Isolate, incumbent: ?*Context, body: *const fn (?*anyopaque) callconv(.c) void, data: ?*anyopaque) void;

/// Test-only: callback data is borrowed until all hooks are cleared.
pub extern fn v8_test_Isolate_SetPromiseHook(isolate: *Isolate, hook: ?*const fn (kind: c_int, data: ?*anyopaque) callconv(.c) void, data: ?*anyopaque) bool;

/// HTML's incumbent realm here (Isolate::GetIncumbentContext). A new Global
/// the caller disposes with v8_Context_Dispose; null when no context is
/// entered.
pub extern fn v8_Isolate_GetIncumbentContext(isolate: *Isolate) ?*Context;

/// A function of `context` running `callback` with `data` as its [[data]]:
/// Function::New - not cached per context, unlike a FunctionTemplate. Not a
/// constructor. A new Global<Value> the caller owns; null on failure.
pub extern fn v8_Function_NewWithData(context: *Context, callback: FunctionCallback, data: ?*Value, length: c_int) ?*Value;
/// PerformPromiseThen(promise, onFulfilled, onRejected, capability), a null
/// handler being undefined (V8's one-handler Then, or Catch): the derived
/// promise, a new Global<Value> the caller owns; null on failure or when both
/// handlers are null. Unlike v8_Promise_Then, safe with a null handler.
pub extern fn v8_Promise_ThenWithOptionalHandlers(context: *Context, promise: *Value, on_fulfilled: ?*Value, on_rejected: ?*Value) ?*Value;
/// ECMAScript ToObject(value): the object itself, or a primitive's wrapper
/// object of `context`'s realm. Null for undefined and null (ToObject's
/// TypeError, for the caller to throw; nothing is thrown) or on failure. A new
/// Global the caller owns.
pub extern fn v8_Value_ToObject(context: *Context, value: *Value) ?*Value;
/// v8_Function_CallCatching, and on a throw `site.*` is the error information
/// of where it was thrown - the catching TryCatch's message: script, line,
/// column - or null. Free it with v8_FreeErrorInfo; its `exception` is null.
/// HTML "extract error information" for what a callback threw: a thrown
/// value that is not an Error carries no position of its own.
pub extern fn v8_Function_CallCatchingWithSite(context: *Context, function: *Value, recv: ?*Value, argc: c_int, argv: ?[*]const *Value, threw: *bool, site: *?*V8ErrorInfo) ?*Value;

// ---- lane evt657 (GitHub #665, #657): a callback invoked by one call into V8 ----
/// The Crane id of the context `value` (a callback's object) was created in,
/// with no handle made; 0 for an empty handle, no object, or no creation
/// context. `is_function`: whether it is callable. `isolate` must be current.
pub extern fn v8_Callback_RealmId(isolate: *Isolate, value: *Value, is_function: *bool) usize;
/// The Crane id of `value`'s function realm (GetFunctionRealm through bound
/// functions and proxies), with no handle made; 0 for none, `revoked_proxy`
/// for a revoked proxy on the way. `isolate` must be current.
pub extern fn v8_Value_FunctionRealmId(isolate: *Isolate, value: *Value, revoked_proxy: *bool) usize;
pub extern fn v8_Value_IsScriptFunction(isolate: *Isolate, value: *Value) bool;
pub extern fn v8_Value_IsScriptObject(isolate: *Isolate, value: *Value) bool;
/// Whether a value is exactly true, or exactly false.
pub const ExactBoolean = enum(i32) { other = 0, true = 1, false = 2 };
/// v8_wrapper.cpp's CraneCallbackCall: the same fields, in its order.
pub const CallbackCall = extern struct {
    isolate: *Isolate,
    callable: *Value,
    incumbent: ?*Context = null,
    receiver: ?*Value = null,
    argv: [*]const *Value,
    argc: i32 = 0,
    op_len: i32 = 0,
    op: [*]const u8 = "",
    data: ?*anyopaque = null,
    record_function: ?*const fn (?*anyopaque, *Value) callconv(.c) void = null,
    clean_up: ?*const fn (?*anyopaque) callconv(.c) void = null,
    /// 0: a normal return leaves nothing in `value`; 1: its Global; 2: a
    /// promise of the callback's realm, resolved with an object result or
    /// rejected with what was thrown, and null for a result that is no object
    /// (status 0 for each); 3: nothing there, and `returned` says whether it
    /// is exactly true or false.
    want_result: i32 = 0,
    status: i32 = -1,
    value: ?*Value = null,
    site: ?*V8ErrorInfo = null,
    /// The caller's realm hint (lane evt657 round 3): the context the
    /// callback's creation context must be, or status 3 with nothing run;
    /// null for none.
    expected_context: ?*Context = null,
    /// Record a callable callback (`record_function`) just before the call:
    /// a caller with a hint does not know whether it is callable.
    record_callable: i32 = 0,
    /// Out: 1 when the callback's context was already the entered and the
    /// current one, and was not entered again.
    context_was_entered: i32 = 0,
    /// `this` is the callback's context's global - a Window's WindowProxy -
    /// and `receiver` is null (v8_Callback_Call only).
    receiver_is_global: i32 = 0,
    /// The argument that is a sequence of platform objects, or -1: the call
    /// makes its Array, in the callback's realm, of the `sequence_len`
    /// wrappers at `sequence` (`argv` names nothing there). OWNED: disposed as
    /// the Array is made, and `sequence_len` is 0 from then on. Still the
    /// caller's while it is not 0: the call ended before its arguments.
    sequence_at: i32 = -1,
    sequence_len: i32 = 0,
    sequence: ?[*]const *Value = null,
    returned: ExactBoolean = .other,
};
/// WebIDL 3.11 / 3.12 steps 7-12 in one call (v8_wrapper.cpp): the callback's
/// realm entered (unless it is the entered and current one already),
/// `incumbent` the backup incumbent, Get of `op` for an object that is not
/// callable, Call - `clean_up` after the Get and after the call. Status 3:
/// `expected_context` is not the callback's creation context; nothing ran.
pub extern fn v8_Callback_Call(call: *CallbackCall) void;
/// `v8_Callback_Call` for a callback known to be a function whose code is a
/// script's, made in `expected_context`: neither is asked, there is no
/// operation to Get, and Long Animation Frames is the caller's. `clean_up`
/// runs when it is given.
pub extern fn v8_Callback_CallScriptFunction(call: *CallbackCall) void;

/// `v8_Callback_CallKnownFunction`'s call (v8_wrapper.cpp CraneKnownCall):
/// each handle BORROWED, read before anything runs.
pub const KnownCall = extern struct {
    isolate: *Isolate,
    function: *Value,
    context: *Context,
    receiver: *Value,
    /// Null for a call with none.
    argument: ?*Value,
    /// Written for status 1 alone: OWNED, and where it was thrown.
    thrown: ?*Value = null,
    site: ?*V8ErrorInfo = null,
    context_was_entered: i32 = 0,
    /// Written for status 0 by a call that reads what the function returned:
    /// an ExactBoolean (`v8_Callback_CallKnownHandler`), or ToInt32 of it
    /// (`...Filter`).
    returned: i32 = 0,
};
/// `v8_Callback_CallKnownObserver`'s call: a sequence argument before
/// `call`'s. `wrap(data, i)` answers the wrapper of its value at `i`, BORROWED
/// until the next thing that allocates on V8's heap, and null ends the call
/// with -1; then `record(data)` runs, if given. Both with the context entered.
pub const KnownObserverCall = extern struct {
    call: KnownCall,
    sequence_len: i32,
    wrap: *const fn (data: ?*anyopaque, index: i32) callconv(.c) ?*Value,
    record: ?*const fn (data: ?*anyopaque) callconv(.c) void,
    data: ?*anyopaque,
};
/// One argument of `v8_Callback_CallKnownValues`: a value that needs nothing
/// that runs script to be made. For a text its `length` bytes, or the kept
/// String of it (`ResultStrings`) at the index `length`.
pub const KnownValue = extern struct {
    kind: Kind,
    length: u32 = 0,
    of: extern union { bytes: [*]const u8, kept: *ResultStrings, number: f64 } = .{ .number = 0 },

    pub const Kind = enum(i32) { undefined = 0, null = 1, true = 2, false = 3, number = 4, ascii = 5, utf8 = 6, kept = 7 };
};
/// `v8_Callback_CallKnownValues`'s call: `count` values, KnownValuesCall.
/// capacity at the most, in place of `call`'s argument.
pub const KnownValuesCall = extern struct {
    call: KnownCall,
    count: i32,
    values: [*]const KnownValue,

    pub const capacity = 4;
};
/// `v8_Callback_CallKnownObject`'s call: `call.function`, an object of a
/// script's (`v8_Value_IsScriptObject`), is `call.receiver` too, and `op` the
/// operation read of it. `incumbent` is the stored callback context, null for
/// none.
pub const KnownObjectCall = extern struct {
    call: KnownCall,
    op: [*]const u8,
    op_len: i32,
    incumbent: ?*Context,
};
/// `v8_Callback_CallScriptFunction` below other script or in a microtask
/// checkpoint, with these arguments and a callback that returns nothing: 0 a
/// normal return, 1 thrown, 2 ended by the host's abort, -1 nothing ran.
pub extern fn v8_Callback_CallKnownFunction(call: *KnownCall) i32;
/// The same for an event handler: `returned` says what its caller looks at.
pub extern fn v8_Callback_CallKnownHandler(call: *KnownCall) i32;
/// The same for a callback that returns an integer type of 32 bits or fewer,
/// called on undefined (`receiver` is not read): `returned` is the number it
/// converts from, 1 what the conversion threw too.
pub extern fn v8_Callback_CallKnownFilter(call: *KnownCall) i32;
pub extern fn v8_Callback_CallKnownObserver(call: *KnownObserverCall) i32;
pub extern fn v8_Callback_CallKnownValues(call: *KnownValuesCall) i32;
/// The same for an object with an operation, which it reads and calls: 1 too
/// for one that throws as it is read, or is not callable (a TypeError of the
/// realm's, with no site).
pub extern fn v8_Callback_CallKnownObject(call: *KnownObjectCall) i32;
/// The same for one whose operation returns an integer type
/// (`v8_Callback_CallKnownFilter`).
pub extern fn v8_Callback_CallKnownObjectFilter(call: *KnownObjectCall) i32;

/// `v8_Callback_ConstructKnown`'s call (v8_wrapper.cpp CraneKnownConstruct): a class that a script wrote, constructed with no
/// arguments in the realm it is of.
pub const KnownConstruct = extern struct {
    isolate: *Isolate,
    function: *Value,
    context: *Context,
    /// The caller runs in a callback V8 called: a node's wrapper stays a local of its until it returns.
    in_callback: i32,
    context_was_entered: i32 = 0,
    /// Written for status 0: the wrapper slot of the node the result is the wrapper of, null for any other object.
    slot: ?*anyopaque = null,
    /// OWNED: the result, for status 0, unless it stays the callback's; the exception, for status 1.
    value: ?*Value = null,
    site: ?*V8ErrorInfo = null,
};
/// The answer is `v8_Callback_CallKnownFunction`'s.
pub extern fn v8_Callback_ConstructKnown(call: *KnownConstruct) i32;

/// Whether `function`, which a script wrote, has an object for its `prototype` that nothing can replace, as a class has.
pub extern fn v8_Function_HasFixedPrototype(context: *Context, function: *Value) bool;

pub extern fn v8_RunCatchingWithSite(
    isolate: *Isolate,
    context: *Context,
    body: *const fn (?*anyopaque) callconv(.c) void,
    data: ?*anyopaque,
    exception: *?*Value,
    site: *?*V8ErrorInfo,
    terminated: *bool,
) bool;
/// ECMAScript Construct(function, argv) - newTarget the function - under a
/// TryCatch: the result with `threw.*` false, or the thrown value with
/// `threw.*` true and `site.*` where it was thrown. Null (threw true) only
/// for a non-constructor or a terminating isolate. A non-null result is a new
/// Global<Value>* the caller owns.
pub extern fn v8_Function_ConstructCatchingWithSite(context: *Context, function: *Value, argc: c_int, argv: ?[*]const *Value, threw: *bool, site: *?*V8ErrorInfo) ?*Value;
/// v8_Object_GetCatching, and the throw site as v8_Function_CallCatchingWithSite.
pub extern fn v8_Object_GetCatchingWithSite(context: *Context, object: *Value, key: [*]const u8, key_len: c_int, threw: *bool, site: *?*V8ErrorInfo) ?*Value;
// ---- end lane: protocol ----
// ---- lane: networking ----

/// Infra "serialize a JavaScript value to a JSON string", steps 1-2: ?
/// Call(%JSON.stringify%, undefined, « value ») in `context`'s realm, through
/// JSON::Stringify - the intrinsic, whatever script did to the global JSON.
/// A new Global<String> the caller owns. Null with `no_representation.*`
/// true: JSON.stringify returned undefined, and nothing is thrown. Null with
/// it false: what the serializer threw is pending (or the isolate is
/// terminating).
pub extern fn v8_JSON_StringifyValue(context: *Context, value: *Value, no_representation: *bool) ?*Value;
// ---- end lane: networking ----
// ---- lane: realms ----
/// End the edge `v8_Object_SetPrivateRef` drew from `holder` under `key`: the
/// private property is deleted (the engine protocol's forgetTracedChild). A
/// no-op when there is none; needs an entered context.
pub extern fn v8_Object_DeletePrivateRef(holder: *Object, key: [*]const u8, key_len: c_int) void;
/// The value `v8_Object_SetPrivateRef` keeps on `holder` under `key` (an
/// owned Global), or null when there is none (the engine protocol's
/// tracedValue). Needs an entered context.
pub extern fn v8_Object_GetPrivateRef(holder: *Object, key: [*]const u8, key_len: c_int) ?*Value;
/// Lane evt657 (GitHub #657): a private key kept for an agent's life - one per
/// traced slot kind (protocol_tracing.TracedKeys) - a Global<Private> of
/// Private::ForApi(`name`); null when it could not be made. Released by
/// `v8_PrivateKey_Dispose`, on the agent's thread, before its isolate goes.
pub const PrivateKey = opaque {};
pub extern fn v8_PrivateKey_New(isolate: *Isolate, name: [*]const u8, name_len: c_int) ?*PrivateKey;
pub extern fn v8_PrivateKey_Dispose(key: ?*PrivateKey) void;
/// The value `v8_Object_SetPrivateRef` keeps on `holder` under `key` - the
/// owner's wrapper, a Global or the wrapper cache's handle, BORROWED and read
/// first - as an owned Global, read in `holder`'s own realm (its creation
/// context, as tracedValue entered it): `status` 1 with the value, 0 none
/// there (or a holder that is no object), -1 not read (no creation context:
/// the caller reads the old way). `isolate` must be current.
pub extern fn v8_Object_GetPrivateByKey(isolate: *Isolate, holder: *Value, key: *PrivateKey, status: *c_int) ?*Value;
/// Keep `value` alive exactly as long as `holder` (an object - a detached
/// realm's retained store, which its global's GlobalAnchor traces): appended
/// to an array in a private property (`key`) of it - an edge, never a root.
/// Runs in the holder's creation context. A no-op for an empty (collected)
/// holder.
pub extern fn v8_Object_RetainInPrivateArray(holder: *Value, key: [*]const u8, key_len: c_int, value: *Value) void;
/// Set `holder`'s private property `key` to `value`, or delete it when
/// `value` is null: an edge, never a root - a node's wrapper keeping its
/// parent's. Runs in the holder's creation context.
pub extern fn v8_Object_PrivateRefUpdate(holder: *Value, key: [*]const u8, key_len: c_int, value: ?*Value) void;
/// Add `member` to (`add`), or remove it from, the JS Set in `holder`'s
/// private property `key` (made on the first add): an edge, never a root -
/// a parent node's wrapper keeping its children's. Runs in the holder's
/// creation context; a no-op for empty handles.
pub extern fn v8_Object_PrivateSetUpdate(holder: *Value, key: [*]const u8, key_len: c_int, member: *Value, add: bool) void;
/// Make `context`'s handle weak; `callback(user_data, 0)` runs once the
/// collector takes the context (first pass: the handle is reset by then).
/// v8_Context_Dispose ends the arm.
pub extern fn v8_Context_SetWeak(context: *Context, user_data: ?*anyopaque, callback: WeakCallbackFn) void;
/// Tag `global` with the key of the realm whose API stored it (a listener, an
/// event handler); a dispose untags it.
pub extern fn v8_Global_TagRealm(global: *Value, realm_key: usize) void;
/// A detached realm (`realm_key`): every handle tagged with it is kept from
/// `holder`, its retained store (an array in private `key`), and made weak.
/// Returns how many.
pub extern fn v8_Object_WeakenTaggedHandles(holder: *Value, realm_key: usize, key: [*]const u8, key_len: c_int) c_int;
/// The same for `count` handles the caller knows to be the realm's, which carry
/// no tag: each is made weak, its value kept by an edge from `holder`. They stay
/// their owner's to dispose.
pub extern fn v8_Object_KeepWeakly(holder: *Value, handles: [*]const *Value, count: c_int, key: [*]const u8, key_len: c_int) void;
/// Zig's reference to a realm global's GlobalAnchor (v8_wrapper.cpp): a
/// cppgc::WeakPersistent, which cppgc clears in the collection that finds the
/// anchor - and the global object holding it - dead. Disposed at the realm's
/// end, on its agent's thread (v8_GlobalAnchor_Dispose).
pub const GlobalAnchorRef = opaque {};
/// THE attach function for a realm's global (realm_global.attach): `instance`
/// in the global proxy's field 0 and a new GlobalAnchor on the proxy and its
/// hidden global (Object::WrapGlobal). Null when the isolate has no C++ heap.
pub extern fn v8_GlobalAnchor_Attach(context: *Context, instance: ?*anyopaque) ?*GlobalAnchorRef;
/// A navigation hands `context`'s WindowProxy on: clear the PROXY's anchor
/// (Blink ClearNativeInfo), before DetachGlobal.
pub extern fn v8_GlobalAnchor_ClearProxy(context: *Context) void;
/// Wrap `object` (a WindowProperties object) with the realm's anchor.
pub extern fn v8_GlobalAnchor_WrapObject(ref: *GlobalAnchorRef, object: *Object) void;
/// The anchor's instance is about to be freed: every object wrapped with it
/// finds none from now on.
pub extern fn v8_GlobalAnchor_Clear(ref: *GlobalAnchorRef) void;
/// Whether the anchor (so the global object holding it) is alive.
pub extern fn v8_GlobalAnchor_IsAlive(ref: *GlobalAnchorRef) bool;
/// The realm's retained store, an owned Global (v8_Global_Dispose); null once
/// the anchor is gone.
pub extern fn v8_GlobalAnchor_Retained(ref: *GlobalAnchorRef) ?*Value;
/// Zig's reference ends.
pub extern fn v8_GlobalAnchor_Dispose(ref: *GlobalAnchorRef) void;
/// The instance of the anchor an interceptor's holder is wrapped with - only
/// for a holder Crane wrapped (WindowProperties).
pub extern fn v8_PropertyCallbackInfo_HolderGlobalAnchorInstance(info: *const PropertyCallbackInfo) ?*anyopaque;
/// Tests: the instance of the anchor a global proxy or a WindowProperties
/// object (BORROWED) carries; with `check_global` (an ATTACHED proxy only),
/// after V8's CheckGlobalWrappable (proxy and hidden global agree; fatal if
/// not).
pub extern fn v8_Debug_GlobalAnchorInstanceOf(object: *Object, check_global: bool) ?*anyopaque;
/// Tests: whether a global proxy carries any GlobalAnchor.
pub extern fn v8_Debug_HasGlobalAnchor(proxy: *Object) bool;
// ---- end lane: realms ----
// ---- lane: speed ----
/// Isolate::TerminateExecution: any thread, no lock (engine.abortRunningScript).
pub extern fn v8_Isolate_TerminateExecution(isolate: *Isolate) void;
/// Isolate::CancelTerminateExecution, on the isolate's thread (engine.resumeScripts).
pub extern fn v8_Isolate_CancelTerminateExecution(isolate: *Isolate) void;
/// Isolate::IsExecutionTerminating.
pub extern fn v8_Isolate_IsExecutionTerminating(isolate: *Isolate) bool;
/// V8's NearHeapLimitCallback: (data, current_heap_limit, initial_heap_limit)
/// -> the new limit; one above the current is applied and the process is not
/// ended (memory_limit.zig).
pub const NearHeapLimitCallback = *const fn (data: ?*anyopaque, current_heap_limit: usize, initial_heap_limit: usize) callconv(.c) usize;
/// Isolate::AddNearHeapLimitCallback, on the isolate's thread: V8 calls the
/// newest one only (memory_limit.zig; GH #418).
pub extern fn v8_Isolate_AddNearHeapLimitCallback(isolate: *Isolate, callback: NearHeapLimitCallback, data: ?*anyopaque) void;
/// Isolate::RemoveNearHeapLimitCallback; `heap_limit` 0 restores nothing.
pub extern fn v8_Isolate_RemoveNearHeapLimitCallback(isolate: *Isolate, callback: NearHeapLimitCallback, heap_limit: usize) void;
/// [memory_limit] The cage budget's figures of an isolate (cage_budget.zig;
/// GH #422), on its thread: V8's heap_size_limit (Heap::MaxReserved: the
/// young generation's most and the old generation's ceiling) and
/// used_heap_size.
pub extern fn v8_Isolate_HeapSizeLimit(isolate: *Isolate, heap_size_limit: *usize, used: *usize) void;
/// [memory_limit] The new space's capacity: a semispace's allocatable bytes
/// at its current size (HeapSpaceStatistics of "new_space", used plus
/// available). On the isolate's thread.
pub extern fn v8_Isolate_YoungSemispace(isolate: *Isolate) usize;
/// [memory_limit] The bytes of all pages of the isolate's old generation
/// (HeapSpaceStatistics space_size). On the isolate's thread.
pub extern fn v8_Isolate_OldGenerationPages(isolate: *Isolate) usize;
/// [memory_limit] What V8's limit for the isolate's heap has for its young
/// generation, beside the old one's ceiling: the wrapper asks whether the old
/// one is near its own (v8_wrapper.cpp hasRoomForCompiles). On the isolate's
/// thread, once.
pub extern fn v8_Isolate_SetYoungGenerationMost(isolate: *Isolate, bytes: usize) void;
/// V8's GCCallbackWithData: (isolate, GCType, GCCallbackFlags, data).
pub const CollectionEpilogue = *const fn (isolate: *Isolate, gc_type: c_int, flags: c_int, data: ?*anyopaque) callconv(.c) void;
/// GCType kGCTypeMarkSweepCompact (include/v8-callbacks.h).
pub const gc_type_mark_sweep_compact: c_int = 1 << 2;
/// GCCallbackFlags kGCCallbackFlagLastResort: a collection for an allocation that failed after the ones before it.
pub const gc_callback_flag_last_resort: c_int = 1 << 7;
/// [memory_limit] Isolate::AddGCEpilogueCallback for scavenges, minor
/// mark-sweeps and full collections; Remove takes off the one with the same
/// callback and data. On the isolate's thread.
pub extern fn v8_Isolate_AddCollectionEpilogue(isolate: *Isolate, callback: CollectionEpilogue, data: ?*anyopaque) void;
pub extern fn v8_Isolate_RemoveCollectionEpilogue(isolate: *Isolate, callback: CollectionEpilogue, data: ?*anyopaque) void;
/// [memory_limit] The cage budget's nudge: Isolate::MemoryPressureNotification
/// (kModerate) from ANY thread, with no current-thread scope (protocol_agents
/// nudgeAgents; v8_wrapper.cpp says why it may be called so).
pub extern fn v8_Isolate_NudgeMemoryPressure(isolate: *Isolate) void;
/// v8_wrapper.cpp CraneTraceHooks: engine.TraceHooks (agent_trace.zig).
pub const TraceHooks = extern struct {
    context: ?*const anyopaque,
    collection_begins: *const fn (context: ?*const anyopaque) callconv(.c) void,
    collection_over: *const fn (context: ?*const anyopaque, is_young: bool, before: usize, after: usize) callconv(.c) void,
    samples: *const fn (context: ?*const anyopaque, profile: u64, begins: bool, data: [*]const u8, length: usize) callconv(.c) void,
    now: *const fn () callconv(.c) i64,
};
/// engine.startTrace, stopSamples, stopTrace and setIdle, on the isolate's thread. The hooks are copied.
pub extern fn v8_Isolate_StartTrace(isolate: *Isolate, hooks: *const TraceHooks, collections: bool, samples: bool) void;
pub extern fn v8_Isolate_StopSamples(isolate: *Isolate) void;
pub extern fn v8_Isolate_StopTrace(isolate: *Isolate) void;
pub extern fn v8_Isolate_SetIdle(isolate: *Isolate, is_idle: bool) void;
/// Isolate::RequestInterrupt: any thread, no lock (engine.requestInterrupt).
/// `callback` is V8's InterruptCallback: (Isolate*, void* data).
pub extern fn v8_Isolate_RequestInterrupt(isolate: *Isolate, callback: *const fn (isolate: *Isolate, data: ?*anyopaque) callconv(.c) void, data: ?*anyopaque) void;
/// `run(data)`, with the interrupts let through that V8 holds back while its
/// debugger has a script paused (engine.runInPause). On the isolate's thread.
pub extern fn v8_Isolate_RunInPause(isolate: *Isolate, run: *const fn (data: ?*anyopaque) callconv(.c) void, data: ?*anyopaque) void;
/// `call(data)` on a thread of V8's platform, once, `milliseconds` from now
/// (protocol_agents.zig runsAfterItsKill). Any thread.
pub extern fn v8_Platform_CallOnWorkerThread(call: *const fn (data: ?*anyopaque) callconv(.c) void, data: ?*anyopaque, milliseconds: u32) void;
/// Isolate::AddCallCompletedCallback / RemoveCallCompletedCallback: run
/// `callback` each time the outermost API call into script returns
/// (engine.abortInterruptedScript).
pub extern fn v8_Isolate_AddCallCompletedCallback(isolate: *Isolate, callback: *const fn (isolate: *Isolate) callconv(.c) void) void;
pub extern fn v8_Isolate_RemoveCallCompletedCallback(isolate: *Isolate, callback: *const fn (isolate: *Isolate) callconv(.c) void) void;
/// MicrotasksScope::IsRunningMicrotasks: the default queue runs a checkpoint
/// (engine.interruptedInMicrotask).
pub extern fn v8_Isolate_IsRunningMicrotasks(isolate: *Isolate) bool;
// ---- end lane: speed ----
// ---- lane: cspenforce ----
/// The code generation checks' strings dispatcher (v8_wrapper.cpp): 0
/// blocked, 1 allowed as given, 2 allowed with `code.*` (malloc'd, freed by
/// the caller) as the source. `source` is the UTF-8 source when it is a
/// string, else null and `object` the value, borrowed.
pub const ProtocolCodeGenerationDispatch = *const fn (
    isolate: *Isolate,
    context: *Context,
    source: ?[*]const u8,
    source_len: usize,
    object: ?*Value,
    is_code_like: bool,
    code: *?[*]u8,
    code_len: *usize,
) callconv(.c) c_int;
/// The WebAssembly compilation dispatcher: whether `context` may compile.
pub const ProtocolWasmCodeGenerationDispatch = *const fn (isolate: *Isolate, context: *Context) callconv(.c) bool;
/// The process's two code generation dispatchers: once, at process start
/// (initializeEngine).
pub extern fn v8_SetProtocolCodeGenerationDispatchers(strings: ?ProtocolCodeGenerationDispatch, wasm: ?ProtocolWasmCodeGenerationDispatch) void;
/// Isolate::SetModifyCodeGenerationFromStringsCallback and
/// SetAllowWasmCodeGenerationCallback on `isolate`, each only when asked.
pub extern fn v8_Isolate_SetProtocolCodeGenerationHooks(isolate: *Isolate, strings: bool, wasm: bool) void;
/// Context::IsCodeGenerationFromStringsAllowed.
pub extern fn v8_Context_IsCodeGenerationFromStringsAllowed(context: *Context) bool;
// ---- end lane: cspenforce ----
// ---- lane: wasmh ----
/// Adapt `context`'s WebAssembly constructors to WebIDL's NewTarget-realm
/// prototype fallback, preserving the native interface objects' shape.
/// Memory/Table translate `address` to V8 13.1's old `index` spelling;
/// Global.value converts an absent setter argument as undefined; JSPI wraps
/// normal JS import returns with the import realm's intrinsic PromiseResolve.
/// Exception exposes its captured stack through a branded prototype getter.
/// Called once per realm before script to capture pristine helpers and arm
/// lazy data properties on the namespace and cloneable prototype constructors.
/// Adapter construction waits for first use, including
/// indirect use of an untouched realm's intrinsics after namespace deletion.
/// All retained values are GC-traced realm-owned objects; no native owning
/// handles are created. On V8 upgrade,
/// remove address translation at >= 13.3 and separately recheck realm fallback.
pub extern fn v8_WebAssembly_InstallAddressDescriptors(isolate: *Isolate, context: *Context) void;
/// Whether the context's first use of WebAssembly has made its adapters (for tests).
pub extern fn v8_Debug_WebAssemblyAdaptersMade(isolate: *Isolate, context: *Context) bool;
// ---- end lane: wasmh ----
// ---- lane: csp2 ----
/// The top frame of the current stack trace (StackTrace::CurrentStackTrace,
/// one frame): its GetScriptNameOrSourceURL as UTF-8 in `url.*` (malloc'd,
/// freed by the caller; null for none) and its 1-based line and column (0:
/// unknown). False when the stack has no frame. `isolate` must be the
/// current one.
pub extern fn v8_Isolate_RunningScriptLocation(isolate: *Isolate, url: *?[*]u8, url_len: *usize, line: *c_int, column: *c_int) bool;
// ---- end lane: csp2 ----
// ---- lane: loaf1 ----
/// Where function `value` was defined, through bound functions (engine.
/// functionDefinitionLocation): `url.*` and `name.*` malloc'd UTF-8 (freed
/// by the caller; null for none), `muted.*` the script origin's opaque flag
/// and, when not muted, the 0-based start position and 1-based line and
/// column (-1: unknown or muted). False when `value` is not a function or
/// was defined in no script. `isolate` is the current one; `context` is
/// entered for the call.
pub extern fn v8_Function_DefinitionLocation(context: *Context, value: *Value, url: *?[*]u8, url_len: *usize, name: *?[*]u8, name_len: *usize, muted: *bool, char_position: *c_int, line: *c_int, column: *c_int) bool;
// ---- end lane: loaf1 ----
// ---- lane: cxsupport ----
/// The regexp operations' per-agent state (v8_wrapper.cpp):
/// engine.matchesPatternAttribute's, regExpCreateCheck's and
/// regExpBuiltinExecCaptures' one utility context and bounded cache of
/// compiled regexps. Owned by the
/// agent's AgentRecord; deleted at the agent's end, before its isolate is
/// disposed. Used only on the agent's own thread.
pub const PatternMatcher = opaque {};
pub extern fn v8_PatternMatcher_New() *PatternMatcher;
pub extern fn v8_PatternMatcher_Delete(matcher: ?*PatternMatcher) void;
/// How often `matcher`'s cache missed: the regexps it compiled (a pattern
/// attribute's two regexps are one) and the utility contexts it made - what
/// tests/v8 pins "compiled once per agent" with, a count and not a time. 0
/// and 0 for a null matcher.
pub extern fn v8_PatternMatcher_Counts(matcher: ?*const PatternMatcher, compiles: *u64, contexts: *u64) void;
/// HTML 4.10.5.3.6, the pattern attribute (engine.matchesPatternAttribute),
/// matched with the built-in RegExp of `matcher`'s utility context (a new
/// context for the call when `matcher` is null), as v8_wrapper.cpp says why:
/// 1 matches, 0 does not, -1 the pattern is invalid standalone
/// (RegExpCreate(pattern, "v") threw), -2 no context could be made. Both
/// strings are UTF-16 code units, lone surrogates kept. A native step: no
/// kAuto microtask checkpoint.
pub extern fn v8_MatchesPatternAttribute(isolate: *Isolate, matcher: ?*PatternMatcher, pattern: [*]const u16, pattern_len: c_int, value: [*]const u16, value_len: c_int) c_int;
// ---- end lane: cxsupport ----
// ---- lane: xorigin2 (HTML 7.2.1 cross-origin objects) ----
/// One entry of CrossOriginProperties (v8_wrapper.cpp's CrossOriginMember):
/// the member's name and the binding's own steps for it.
pub const CrossOriginMember = extern struct {
    name: [*]const u8,
    name_len: usize,
    method: ?FunctionCallback = null,
    getter: ?FunctionCallback = null,
    setter: ?FunctionCallback = null,
    length: c_int = 0,
};

/// What CrossOriginDispatch.same_origin says of the current realm and an
/// object of another (v8_wrapper.cpp's kCrossOriginAnswer*).
pub const CrossOriginAnswer = enum(i32) { other = 0, same = 1, ended = 2 };

/// The adapter's Zig half of the cross-origin checks (cross_origin.zig), as
/// v8_wrapper.cpp's CrossOriginDispatch declares it.
pub const CrossOriginDispatch = extern struct {
    same_origin: *const fn (isolate: *Isolate, current_realm: ?*anyopaque, object: ?*anyopaque) callconv(.c) CrossOriginAnswer,
    ended_same_origin: *const fn (origin: [*]const u8, origin_len: usize, object: ?*anyopaque) callconv(.c) bool,
    throw_security_error: *const fn (isolate: *Isolate, kind: i32, access: i32, name: [*]const u8, name_len: usize) callconv(.c) void,
    child_at: *const fn (index: u32, info: *const PropertyCallbackInfo) callconv(.c) Intercepted,
    child_count: *const fn (window: ?*anyopaque) callconv(.c) u32,
    child_named: *const fn (isolate: *Isolate, window: ?*anyopaque, name: [*]const u8, name_len: usize) callconv(.c) ?*Value,
    window_members: [*]const CrossOriginMember,
    window_member_count: usize,
    location_members: [*]const CrossOriginMember,
    location_member_count: usize,
};

/// The process's cross-origin dispatch, once, at process start.
pub extern fn v8_SetCrossOriginDispatch(dispatch: *const CrossOriginDispatch) void;
/// The cross-origin access check and interceptors on `tpl` (kind 0: a Window
/// global template, 1: Location's instance template).
pub extern fn v8_ObjectTemplate_SetCrossOriginAccessCheck(tpl: *ObjectTemplate, kind: c_int) void;
/// The current function realm's security check for its unwrapped receiver.
/// Local handles only; call after identifying it as a Window or Location.
pub extern fn v8_FunctionCallbackInfo_ReceiverIsAccessible(info: *const FunctionCallbackInfo) bool;
/// The link of the Location `this` is the proxy of (v8_layout_reads.zig PlatformLink), when its own realm's script asks; else 0.
pub extern fn v8_FunctionCallbackInfo_OwnLocationLink(info: *const FunctionCallbackInfo) usize;
/// The isolate's failed-access-check callback: a SecurityError.
pub extern fn v8_Isolate_SetCrossOriginFailedAccessCheck(isolate: *Isolate) void;
/// FunctionTemplate::SetAcceptAnyReceiver: false runs WebIDL's security check.
pub extern fn v8_FunctionTemplate_SetAcceptAnyReceiver(tpl: *FunctionTemplate, value: bool) void;
/// The attribute `name` on `self`: an accessor property of its getter and its setter, null for an attribute with none.
pub extern fn v8_ObjectTemplate_SetAttribute(isolate: *Isolate, self: *ObjectTemplate, name: [*]const u8, name_length: usize, getter: *const TemplateFunction, setter: ?*const TemplateFunction, attributes: c_int) void;
/// The constant `name` on `self`, or on `object`, as Web IDL 3.7.5 has it: enumerable alone.
pub extern fn v8_ObjectTemplate_SetConstant(isolate: *Isolate, self: *ObjectTemplate, name: [*]const u8, name_length: usize, value: f64) void;
pub extern fn v8_Object_DefineConstant(isolate: *Isolate, context: *Context, object: *Object, name: [*]const u8, name_length: usize, value: f64) void;
/// The operation `name` on `self`: a function of `function`, of length `arity`.
pub extern fn v8_ObjectTemplate_SetOperation(isolate: *Isolate, self: *ObjectTemplate, name: [*]const u8, name_length: usize, function: *const TemplateFunction, arity: c_int, attributes: c_int) void;
/// HTML "Location object setup" steps 3-4: own valueOf (%Object.prototype.valueOf%)
/// and %Symbol.toPrimitive% (undefined), read-only, non-enumerable, non-configurable.
/// Borrow target, return the owned HTML Location exotic object identity.
pub extern fn v8_CreateLocationObject(context: *Context, target: *Object) ?*Object;

pub extern fn v8_ObjectTemplate_SetLocationValueOfAndToPrimitive(tpl: *ObjectTemplate) void;
/// A callback of v8_wrapper.cpp's by its name there (its NamedCallback, field for field).
pub const NamedCallback = extern struct { name: [*:0]const u8, address: usize };
/// The cross-origin template callbacks, for the snapshot's external
/// references: writes up to `capacity`, answers the count.
pub extern fn v8_CrossOrigin_ExternalReferences(out: [*]NamedCallback, capacity: usize) usize;
// ---- end lane: xorigin2 ----

// ---- lane: regexop ----
/// engine.regExpCreateCheck: RegExpCreate(pattern, "v" or "vi") in
/// `matcher`'s utility context (a new context for the call when null), the
/// regexp cached for v8_RegExpBuiltinExecCaptures. 1 compiled, -1 it threw
/// (a SyntaxError), -2 no context or string could be made, -3 terminating.
/// `pattern` is UTF-16 code units, lone surrogates kept. A native step.
pub extern fn v8_RegExpCreateCheck(isolate: *Isolate, matcher: ?*PatternMatcher, pattern: [*]const u16, pattern_len: c_int, ignore_case: bool) c_int;
/// engine.regExpBuiltinExecCaptures: RegExpBuiltinExec on that regexp. 1
/// matched: `out` is a malloc'd buffer of `out_len` bytes (free with
/// std.c.free) holding a u32 element count, then per element an i32 byte
/// length (-1: undefined) and its WTF-8 bytes, unaligned, native byte order.
/// 0 no match (or past the backtrack limit), -1 the pattern is invalid, -2
/// out of memory, -3 terminating. A native step.
pub extern fn v8_RegExpBuiltinExecCaptures(isolate: *Isolate, matcher: ?*PatternMatcher, pattern: [*]const u16, pattern_len: c_int, ignore_case: bool, input: [*]const u16, input_len: c_int, out: *?[*]u8, out_len: *usize) c_int;
// ---- end lane: regexop ----

// ---- lane: orb1 ----
/// engine.parseTextAsScript: ECMAScript ParseText(`source`, Script), the
/// source `source_len` bytes of UTF-8 (WTF-8), in `matcher`'s utility context
/// (a new context for the call when null). 1 a Parse Node; 0 a list of errors
/// (a SyntaxError, discarded); -2 no context or string could be made; -3 the
/// isolate is terminating. A native step.
pub extern fn v8_ParseTextAsScript(isolate: *Isolate, matcher: ?*PatternMatcher, source: [*]const u8, source_len: c_int) c_int;

/// engine.scriptStream*: one streaming parse (v8_wrapper.cpp
/// CraneScriptStream), OWNED: v8_ScriptStream_Delete, once its parse stopped
/// and its thread is joined - or it never ran.
pub const ScriptStream = opaque {};
/// A streaming parse in `isolate` (entered); `bounded`: the copies of its text
/// count under the process's bound, and it is refused what would pass it.
/// `module`: it is parsed as a module's.
/// `status`: 1 made; -1 busy (the process's slots are held: four, or as many as V8 has worker threads for a `bounded` one); -2 out of memory.
pub extern fn v8_ScriptStream_New(isolate: *Isolate, bounded: bool, module: bool, status: *c_int) ?*ScriptStream;
/// The parse, start to stop, on its own thread - never the agent's.
pub extern fn v8_ScriptStream_Run(stream: *ScriptStream) void;
/// More text, copied. 1 queued (or dropped: the input ended, or the parse
/// stopped); -2 out of memory, or a bounded stream's would pass the bound.
pub extern fn v8_ScriptStream_Push(stream: *ScriptStream, data: [*]const u8, len: usize) c_int;
/// The input's end after what was queued; `drop_queued`: at once, the text V8
/// has not taken dropped (a cancel).
pub extern fn v8_ScriptStream_EndInput(stream: *ScriptStream, drop_queued: bool) void;
/// 0 parsing; 1 rejected; 2 ended.
pub extern fn v8_ScriptStream_State(stream: *ScriptStream) c_int;
/// Whether the parse stopped, waiting up to `ms` for it.
pub extern fn v8_ScriptStream_WaitReturned(stream: *ScriptStream, ms: u32) bool;
/// Once ended: 1 a Script; 0 a list of errors; -2 no context or string; -3
/// the isolate is terminating. A native step.
pub extern fn v8_ScriptStream_Finish(isolate: *Isolate, matcher: ?*PatternMatcher, stream: *ScriptStream, source: [*]const u8, source_len: c_int) c_int;
pub extern fn v8_ScriptStream_Delete(stream: *ScriptStream) void;
/// The bytes of text that the process's parses hold copies of (tests).
pub extern fn v8_ScriptStream_BytesHeld() usize;
/// The process's slots held (tests).
pub extern fn v8_ScriptStream_SlotsInUse() c_int;
pub extern fn v8_ScriptStream_SlotsOfWhole() c_int;
// ---- end lane: orb1 ----

// ---- lane: wasmweb1 (WebAssembly Web API 2: compileStreaming, instantiateStreaming) ----

/// One compilation V8 handed the embedder (v8_wrapper.cpp
/// CraneWasmResponseCompilation: the WasmStreaming). Deleted by
/// v8_WasmResponseCompilation_Finish and _Abort, exactly one of which ends it.
pub const WasmResponseCompilation = opaque {};
/// The WebAssembly streaming dispatcher: hand `source` (borrowed for the call)
/// and `compilation` (owned from here) to the host of `isolate`'s agent; false
/// when there is none, and the caller then rejects and deletes it.
pub const ProtocolWasmStreamingDispatch = *const fn (isolate: *Isolate, context: *Context, source: *Value, compilation: *WasmResponseCompilation) callconv(.c) bool;
/// The process's dispatcher: once, at process start (initializeEngine).
pub extern fn v8_SetProtocolWasmStreamingDispatcher(dispatch: ?ProtocolWasmStreamingDispatch) void;
/// Isolate::SetWasmStreamingCallback: every context made in `isolate` from then
/// on has WebAssembly.compileStreaming and instantiateStreaming.
pub extern fn v8_Isolate_SetProtocolWasmStreaming(isolate: *Isolate) void;
/// WasmStreaming::OnBytesReceived; `bytes` copied.
pub extern fn v8_WasmResponseCompilation_Append(compilation: *WasmResponseCompilation, bytes: [*]const u8, length: usize) void;
/// WasmStreaming::SetUrl (a non-empty `url`) and Finish; deletes `compilation`.
pub extern fn v8_WasmResponseCompilation_Finish(compilation: *WasmResponseCompilation, url: [*]const u8, url_length: usize) void;
/// WasmStreaming::Abort with `reason` (borrowed) or none; deletes `compilation`.
pub extern fn v8_WasmResponseCompilation_Abort(compilation: *WasmResponseCompilation, reason: ?*Value) void;
// ---- lane: cdpw (the agent's inspector: engine section 4.2b) ----
/// THE agent's inspector (v8_wrapper.cpp, CraneInspector): its V8Inspector -
/// one per isolate - and the client V8 asks. Owned by
/// protocol_inspector.Inspector, on the agent's record; deleted at the agent's
/// end, after its last microtask checkpoint and before its isolate is
/// disposed. Used only on the agent's own thread, with its isolate entered.
pub const Inspector = opaque {};
/// One host session of the agent's inspector (CraneInspectorSession).
pub const InspectorSession = opaque {};
/// Bytes out of the inspector, BORROWED for the call: a session's message in V8's
/// binary form, or text in UTF-8.
pub const InspectorSend = *const fn (host: ?*anyopaque, bytes: [*]const u8, length: usize) callconv(.c) void;
/// CraneInspectorHooks, field for field.
pub const InspectorHooks = extern struct {
    host: ?*anyopaque,
    run_if_waiting: ?*const fn (host: ?*anyopaque, group: c_int) callconv(.c) void,
    run_message_loop_on_pause: ?*const fn (host: ?*anyopaque, group: c_int) callconv(.c) void,
    quit_message_loop_on_pause: ?*const fn (host: ?*anyopaque) callconv(.c) void,
    /// BORROWED: the realm record's own context handle.
    default_context: ?*const fn (host: ?*anyopaque, group: c_int) callconv(.c) ?*Context,
    /// valueSubtype for a platform object's instance: STATIC NUL-terminated
    /// UTF-8, or null.
    value_subtype: ?*const fn (host: ?*anyopaque, instance: *anyopaque) callconv(.c) ?[*:0]const u8,
    /// The same of `object`, BORROWED, a platform object with no instance
    /// (held_objects.zig).
    held_subtype: ?*const fn (host: ?*anyopaque, object: *Object) callconv(.c) ?[*:0]const u8,
    /// descriptionForValueSubtype: UTF-8 written into `buffer` (at most
    /// `capacity` bytes); its length, 0 for none.
    description: ?*const fn (host: ?*anyopaque, instance: *anyopaque, buffer: [*]u8, capacity: usize) callconv(.c) usize,
    /// Whether `asks`, called with `data` and the BORROWED constructor
    /// template of each interface the inspector's isolate has registered,
    /// said yes to one: the others are not asked.
    any_interface: ?*const fn (host: ?*anyopaque, data: ?*anyopaque, asks: *const fn (data: ?*anyopaque, template: *FunctionTemplate) callconv(.c) bool) callconv(.c) bool,
    /// beginUserGesture, inside the context that the client's script runs in.
    begin_user_gesture: ?*const fn (host: ?*anyopaque) callconv(.c) void,
};
/// `random` fills `bytes` with what no page and no other process can have.
pub extern fn v8_Inspector_New(isolate: *Isolate, random: *const fn (bytes: [*]u8, length: usize) callconv(.c) void) ?*Inspector;
pub extern fn v8_Inspector_Delete(inspector: ?*Inspector) void;
pub extern fn v8_Inspector_SetHooks(inspector: *Inspector, hooks: ?*const InspectorHooks) void;
/// The two halves of a unique id for a context that is to come.
pub extern fn v8_Inspector_DrawUnique(inspector: *Inspector, halves: *[2]i64) void;
/// contextCreated for `context` (BORROWED) in `group`; its execution context
/// id, 0 on failure. `name`, `origin` and `aux` UTF-8, BORROWED. `passed_over`:
/// how many ids are left out before it. `unique`: its unique id's halves
/// (`v8_Inspector_DrawUnique`), BORROWED, or null.
pub extern fn v8_Inspector_ContextCreated(inspector: *Inspector, context: *Context, group: c_int, name: [*]const u8, name_length: usize, origin: [*]const u8, origin_length: usize, aux: [*]const u8, aux_length: usize, passed_over: c_int, unique: ?*const [2]i64) c_int;
pub extern fn v8_Inspector_ContextDestroyed(inspector: *Inspector, context_id: c_int) void;
pub extern fn v8_Inspector_ResetGroup(inspector: *Inspector, group: c_int) void;
pub extern fn v8_Inspector_DetachContexts(inspector: *Inspector) void;
pub extern fn v8_Inspector_GroupOf(inspector: *Inspector, context_id: c_int) c_int;
pub extern fn v8_Inspector_CanDispatch(method: [*]const u8, length: usize) bool;
/// Runtime.exceptionThrown for `exception` (BORROWED; null: undefined) in
/// `context`. Its stack: an object exception's own, else `stack`'s (a copy;
/// BORROWED) - whose top frame then gives the URL, line, column and script
/// when `url` is empty - else the one of the throw (`thrown`, BORROWED: its
/// script too), else the current one. `page_url`: its URL when none of them
/// names a script.
pub extern fn v8_Inspector_ExceptionThrown(inspector: *Inspector, context: *Context, exception: ?*Value, message: [*]const u8, message_length: usize, detailed_message: [*]const u8, detailed_message_length: usize, url: [*]const u8, url_length: usize, page_url: [*]const u8, page_url_length: usize, line: c_uint, column: c_uint, stack: ?*const InspectorStack, thrown: ?*const V8ErrorInfo) c_uint;
/// A captured JavaScript stack (v8_inspector::V8StackTrace).
pub const InspectorStack = opaque {};
/// The current stack as the inspector captures one; OWNED (null outside
/// script or on failure) - free with v8_InspectorStack_Delete.
pub extern fn v8_Inspector_CaptureStack(inspector: *Inspector) ?*InspectorStack;
pub extern fn v8_InspectorStack_Delete(stack: ?*InspectorStack) void;
pub extern fn v8_Inspector_ExceptionRevoked(inspector: *Inspector, context: *Context, exception_id: c_uint, message: [*]const u8, length: usize) void;
/// The current stack as CDP's Runtime.StackTrace JSON, to `sink`; false outside script.
pub extern fn v8_Inspector_StackTrace(inspector: *Inspector, max_frames: c_uint, sink: InspectorSend, sink_host: ?*anyopaque) bool;
/// A breakpoint by URL (v8_inspector::V8URLBreakpoint), its text UTF-8
/// (v8_wrapper.cpp CraneUrlBreakpoint).
pub const InspectorBreakpoint = extern struct {
    id: [*]const u8,
    id_length: usize,
    selector: [*]const u8,
    selector_length: usize,
    condition: [*]const u8,
    condition_length: usize,
    line: c_int,
    /// -1: none was given.
    column: c_int,
    /// V8URLBreakpoint::SelectorType.
    by: c_int,
};
/// A session whose messages go to `send` in V8's binary form (inspector_json).
/// `state` (BORROWED for the call): V8Inspector::connect's savedState,
/// inspector_json.session_state or one of v8_InspectorSession_State; and the
/// breakpoints that the session has from the start, which V8's state does not
/// hold (inspector_breakpoints; BORROWED for the call).
pub extern fn v8_InspectorSession_New(inspector: *Inspector, group: c_int, send: InspectorSend, host: ?*anyopaque, state: [*]const u8, state_length: usize, breakpoints: [*]const InspectorBreakpoint, breakpoint_count: usize) ?*InspectorSession;
/// The host lets go of `session`: nothing more reaches its `host` from here. Callable inside a command of the session's own, in
/// the loop a pause runs; V8's session goes when that command is over.
pub extern fn v8_InspectorSession_Delete(session: ?*InspectorSession) void;
/// The session's state (V8InspectorSession::state()), handed to `sink`
/// (BORROWED for the call).
pub extern fn v8_InspectorSession_State(session: *InspectorSession, sink: *const fn (host: ?*anyopaque, bytes: [*]const u8, length: usize) callconv(.c) void, host: ?*anyopaque) void;
pub extern fn v8_InspectorSession_Dispatch(session: *InspectorSession, json: [*]const u8, length: usize) void;
/// `value` (BORROWED) of the entered context as the session's RemoteObject in
/// `group`, in the protocol's binary form (inspector_json.zig), to `sink`.
pub extern fn v8_InspectorSession_Wrap(session: *InspectorSession, value: *Value, group: [*]const u8, group_length: usize, sink: InspectorSend, sink_host: ?*anyopaque) bool;
/// The value the object id names (a new Global the caller owns), and its
/// context's Crane id in `context_key`; null when it names nothing.
pub extern fn v8_InspectorSession_Unwrap(session: *InspectorSession, object_id: [*]const u8, length: usize, context_key: *?*anyopaque) ?*Value;
/// Like v8_InspectorSession_Unwrap, also sending any non-empty objectGroup to `group_sink`.
pub extern fn v8_InspectorSession_UnwrapWithGroup(session: *InspectorSession, object_id: [*]const u8, length: usize, context_key: *?*anyopaque, group_sink: InspectorSend, group_host: ?*anyopaque) ?*Value;
/// Resolve an event listener callback to its effective callable (unwrapping
/// bound functions and `.handleEvent` on objects) and its script id + 0-based
/// line/column. Returns a new Global<Value> the caller owns, or null.
pub extern fn v8_Function_InspectorLocation(context: *Context, callback: *Value, script_id_out: *i32, line_out: *i32, column_out: *i32) ?*Value;
pub extern fn v8_InspectorSession_ReleaseObjectGroup(session: *InspectorSession, group: [*]const u8, length: usize) void;
/// Keep V8's own console object of `context` (BORROWED) before the Console
/// Standard's namespace replaces it (engine.inspectorConsoleMessage).
pub extern fn v8_Context_KeepEngineConsole(context: *Context) void;
/// V8's own console[method](...args) in `context`; every handle BORROWED.
pub extern fn v8_Context_EngineConsoleCall(context: *Context, method: [*]const u8, method_length: usize, args: [*]const *Value, count: usize) void;
// ---- end lane: cdpw ----
// ---- lane: console1 (engine.evaluateReplScript) ----
/// An agent's console session (v8_wrapper.cpp, CraneReplSession): one session
/// of the agent's inspector per context group it evaluates in, through which
/// console input is evaluated in REPL mode. Owned by the agent's AgentRecord
/// (protocol_repl.Session); deleted at the agent's end, before the agent's
/// inspector. Used only on the agent's own thread, with its isolate entered.
pub const ReplSession = opaque {};
/// What a response of the session came to: `kind` 0 completed (`value` the
/// completion value), 1 threw (`value` the exception; `incomplete` when it is
/// the SyntaxError of input that ended too soon), 2 failed (`value` null).
/// `value` is a new Global the callee owns.
pub const ReplOutcome = *const fn (host: ?*anyopaque, call_id: c_int, kind: c_int, value: ?*Value, incomplete: bool) callconv(.c) void;
pub extern fn v8_ReplSession_New(inspector: *Inspector, outcome: ReplOutcome, host: ?*anyopaque) ?*ReplSession;
pub extern fn v8_ReplSession_Delete(session: ?*ReplSession) void;
/// Dispatch one DevTools protocol message (ASCII JSON) to the session's V8
/// session of `group`.
pub extern fn v8_ReplSession_Dispatch(session: *ReplSession, group: c_int, json: [*]const u8, length: usize) void;
// ---- end lane: console1 ----
// ---- lane: oarray2 (WebIDL 3.10 observable array exotic objects) ----
/// WebIDL "create an observable array exotic object" in `context`'s realm: an
/// Array target, a null-prototype handler with the eight `traps` (in order:
/// defineProperty, deleteProperty, get, getOwnPropertyDescriptor, has,
/// ownKeys, preventExtensions, set) - the isolate's handler template's,
/// shared by its realm's arrays - and with an empty list, `number` and the
/// Proxy in its fields. `made_traps`: this call made the template. The
/// handler, OWNED (a new Global); null on failure.
pub extern fn v8_ObservableArray_New(context: *Context, number: i32, traps: *const [8]FunctionCallback, made_traps: *bool) ?*Object;
/// The Proxy of the array whose handler is `handler`, a handle that is not
/// empty. OWNED (a new Global).
pub extern fn v8_ObservableArray_Value(handler: *Object) *Value;
/// The number that the array `value` was made with; -1 for a value that is no
/// observable array.
pub extern fn v8_ObservableArray_NumberOf(value: *Value) i32;
/// The compressed address of the String "length" that every property of the name
/// has: V8 moves it nowhere, and it is the same for each isolate.
pub extern fn v8_Isolate_LengthKey(isolate: *Isolate) u32;
/// The compressed address of the map that an Array has which the current realm
/// makes of items, while an Array iterates by default; 0 when it does not. Valid
/// until the next thing that can collect (v8_layout.packedItems).
pub extern fn v8_Isolate_PlainArrayMap(isolate: *Isolate) u32;
/// Argument `arg` as a key: 2 "length", 1 an array index (WebIDL 3.9.7; in
/// `index`), 0 anything else. No handle.
pub extern fn v8_ObservableArray_Key(info: *const FunctionCallbackInfo, arg: c_int, index: *u32) c_int;
/// A trap's fall-through to its target's internal method - [[Get]](P,
/// Receiver), [[Set]](P, V, Receiver), [[HasProperty]](P), [[Delete]](P),
/// [[GetOwnProperty]](P) - answered into the return slot (nothing set on a
/// throw). `forward_receiver`: the trap's Receiver, else the target.
pub extern fn v8_ObservableArray_TargetGet(info: *const FunctionCallbackInfo, forward_receiver: bool) void;
pub extern fn v8_ObservableArray_TargetSet(info: *const FunctionCallbackInfo, forward_receiver: bool) void;
pub extern fn v8_ObservableArray_TargetHas(info: *const FunctionCallbackInfo) void;
pub extern fn v8_ObservableArray_TargetDelete(info: *const FunctionCallbackInfo) void;
pub extern fn v8_ObservableArray_TargetGetOwnPropertyDescriptor(info: *const FunctionCallbackInfo) void;
/// The getOwnPropertyDescriptor trap's descriptors for "length" (`length`)
/// and for the value at `index` of the `length` in the handler's list.
pub extern fn v8_ObservableArray_ReturnLengthDescriptor(info: *const FunctionCallbackInfo, length: u32) void;
pub extern fn v8_ObservableArray_ReturnElementDescriptor(info: *const FunctionCallbackInfo, index: u32, length: u32) void;
/// The get trap's answer for the value at `index` of the `length` in the handler's list.
pub extern fn v8_ObservableArray_ReturnItem(info: *const FunctionCallbackInfo, index: u32, length: u32) void;
/// The ownKeys trap's list for a backing list of `length` values.
pub extern fn v8_ObservableArray_ReturnOwnKeys(info: *const FunctionCallbackInfo, length: u32) void;
/// "Set the length" steps 1-3 for `value` (or argument `arg` when `value` is
/// null): the length in `out`; false with an exception pending.
pub extern fn v8_ObservableArray_ToLength(info: *const FunctionCallbackInfo, arg: c_int, value: ?*Value, out: *u32) bool;
// The list of the array whose handler is `handler` (a handle that is not empty: the array is alive), read and changed by the
// host. The values are BORROWED. `had`: how many it has before the change, which says where they are (v8_wrapper.cpp
// ObservableArrayField).
/// Its value at `index` of `length`, OWNED (a new Global); null when the engine could not read it.
pub extern fn v8_ObservableArray_Item(handler: *Object, index: u32, length: u32) ?*Value;
/// It becomes the `count` `values`.
pub extern fn v8_ObservableArray_KeepValues(handler: *Object, had: u32, values: [*]const *Value, count: u32) void;
/// It becomes the first `count` items of `array`, one that v8_layout.packedItems reads.
pub extern fn v8_ObservableArray_KeepItems(handler: *Object, had: u32, array: *Value, count: u32) void;
/// Its value at `index`, or a new last one, is `value`. False when it could not be written.
pub extern fn v8_ObservableArray_KeepItem(handler: *Object, had: u32, index: u32, value: *Value) bool;
/// Its values from `length` on go.
pub extern fn v8_ObservableArray_Shorten(handler: *Object, had: u32, length: u32) void;
/// What the defineProperty trap's step 2 converted, for a "length" or index
/// key. `value` is a new Global the caller owns (null: no [[Value]]). The
/// C++ struct of the same name has this layout (a test pins its size).
pub const ObservableArrayDescriptor = extern struct {
    value: ?*Value = null,
    is_accessor: bool = false,
    has_value: bool = false,
    has_writable: bool = false,
    writable: bool = false,
    has_enumerable: bool = false,
    enumerable: bool = false,
    has_configurable: bool = false,
    configurable: bool = false,
};
pub extern fn v8_ObservableArrayDescriptor_Size() usize;
/// The defineProperty trap's step 2 (ToPropertyDescriptor; `own_fields`
/// reads the descriptor object's own fields), then step 5 for `key_kind` 0.
/// 0: an exception is pending; 1: `out` holds the descriptor; 2: the result
/// is set.
pub extern fn v8_ObservableArray_DefineProperty(info: *const FunctionCallbackInfo, key_kind: c_int, own_fields: bool, out: *ObservableArrayDescriptor) c_int;
// ---- end lane: oarray2 ----

// ---- lane: docfast1 ----
// Cached Window accessors and Document named shadows (GitHub #556, #559;
// v8_wrapper.cpp's lane docfast1 block).

/// Whether `context`'s global proxy is attached to `context`'s own global
/// object: false once a navigation handed it on, or detached it.
pub extern fn v8_Context_GlobalIsAttached(context: *Context) bool;
/// The private `key` of `context`'s global object set to `value` (BORROWED),
/// or to undefined for null: what a cached Window accessor answers. 1 set; 0
/// nothing set, the global proxy not being attached to `context`'s global
/// (v8_Context_GlobalIsAttached); -1 failed.
pub extern fn v8_Context_SetGlobalPrivate(context: *Context, key: [*]const u8, key_len: c_int, value: ?*Value) c_int;
/// `wrapper`'s own named shadow `name` (ASCII) made to agree with `present`:
/// 1 changed, 0 nothing to do, -1 failed.
pub extern fn v8_Object_SyncNamedShadow(wrapper: *Object, name: [*]const u8, name_len: c_int, present: bool, getter: AccessorNameGetterCallback) c_int;
/// A stale named shadow's read: the holder's prototype chain's value of `name`.
pub extern fn v8_PropertyCallbackInfo_ReturnPrototypeChainValue(info: *const PropertyCallbackInfo, name: [*]const u8, name_len: c_int) void;
// ---- end lane: docfast1 ----
