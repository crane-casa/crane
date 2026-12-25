//! Implementation for DOMException interface
//!
//! WHATWG DOM Standard § 4.3
//! https://webidl.spec.whatwg.org/#idl-DOMException
//!
//! DOMException represents an abnormal event that occurred during a DOM operation.

const std = @import("std");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const typedefs = @import("typedefs");
const enums = @import("enums");
const dictionaries = @import("dictionaries");
const callbacks = @import("callbacks");
const webidl = @import("webidl");
const invariant = @import("invariant");
const dom = @import("dom");
const DOMException = interfaces.DOMException;

pub const State = DOMException.State;

pub const ImplError = error{
    OutOfMemory,
};

/// A DOMException's own state, kept by value in its State (runtime.OwnState):
/// its name, message and legacy code, and where a script made it. What it owns
/// is its Browser's (runtime.allocatorOf) and goes with it (lane leak3).
pub const InternalState = struct {
    pub const embedded_in_state = true;

    /// In `room`, or OWNED (`message_owned`); "" is neither.
    message: []const u8 = "",
    /// One of `names`, by the text there, or OWNED (`name_owned`): a script's.
    name: []const u8 = "Error",
    /// The calls that led to `new DOMException()`, which its `stack` tells of:
    /// COUNTED, as many exceptions have one. Null for an exception that the
    /// browser made, whose `stack` the engine writes, and for one with no calls
    /// to tell of (GitHub #928).
    trace: ?*runtime.ScriptTrace = null,
    code: u16 = 0,
    message_owned: bool = false,
    name_owned: bool = false,
    /// A message of this many bytes or fewer - "The operation was aborted.",
    /// a line of a page's own - has no block beside the exception's. As many
    /// as fill the block the State is in.
    room: [36]u8 = undefined,

    comptime {
        // With the engine's word and `_internal`, two words, a block of 96 bytes.
        std.debug.assert(@sizeOf(InternalState) == 80);
    }

    fn release(self: *InternalState, allocator: std.mem.Allocator) void {
        if (self.message_owned) allocator.free(self.message);
        if (self.name_owned) allocator.free(self.name);
        if (self.trace) |trace| trace.release();
        self.trace = null;
        self.message = "";
        self.message_owned = false;
        self.name = "Error";
        self.name_owned = false;
        self.code = 0;
    }

    /// runtime.VTable.ends_plainly: all it may hold are the two texts, each
    /// in a block that nothing else names, and its count of a trace (`letGo`).
    pub fn endsPlainly(state: anytype) bool {
        comptime {
            runtime.endKnowsFields(@TypeOf(state.own), &.{});
            runtime.endKnowsFields(InternalState, &.{ "message", "name", "trace", "code", "message_owned", "name_owned", "room" });
        }
        return true;
    }

    pub fn letGo(state: anytype, _: ?*runtime.gc.DeferredTeardown, instance: *runtime.Instance) void {
        const self: *InternalState = &state._embedded;
        if (self.message_owned or self.name_owned or self.trace != null) self.release(runtime.allocatorOf(instance));
    }
};

const Own = runtime.OwnState(State, InternalState);

pub fn initOwn(instance: *runtime.Instance, _: std.mem.Allocator, comptime StateType: type, _: anytype) !void {
    Own.createFor(StateType, instance).* = .{};
}

/// A derived exception's destruction comes here too (the generated chain).
pub fn deinitOwn(instance: *runtime.Instance) void {
    const internal = Own.get(instance) orelse return;
    internal.release(runtime.allocatorOf(instance));
    Own.remove(instance);
}

/// Constructor implementation
/// This is called when the interface is constructed from JavaScript
///
/// Per WebIDL spec:
/// - message: Optional message string, defaults to ""
/// - name: Optional name string, defaults to "Error"
pub fn call_constructor(instance: *runtime.Instance, message: webidl.Opt(runtime.DOMString), name: webidl.Opt(runtime.DOMString)) !void {
    // WebIDL §2.8.1 constructor steps 1-2, shared with derived exceptions.
    try initializeException(instance, if (name.was_passed) name.value.asSlice() else "Error", if (message.was_passed) message.value.asSlice() else "");
}

/// `new DOMException(message, name)` of a page's, whose arguments are none or
/// strings: the same object, made of their texts where the binding has them
/// (codegen direct_members.zig `constructors`). The binding gives it its
/// trace (`keepTrace`).
pub fn direct_constructor(realm: runtime.Context, message: ?*const dom.CallText, name: ?*const dom.CallText) error{AskGeneric}!*runtime.Instance {
    const instance = DOMException.init(realm.allocator, realm) catch return error.AskGeneric;
    initializeException(instance, if (name) |given| given.bytes() else "Error", if (message) |given| given.bytes() else "") catch {
        runtime.gc.releaseFailedConstruction(instance);
        return error.AskGeneric;
    };
    return instance;
}

pub fn installHooks() void {
    dom.dom_exceptions.install(.{ .initialize = initializeException, .keepTrace = keepTrace, .textsOf = textsOf });
}

/// `trace`, whose COUNT comes with it, is where a script made `instance`: once,
/// as its constructor returns.
fn keepTrace(instance: *runtime.Instance, trace: *runtime.ScriptTrace) void {
    const internal = Own.get(instance) orelse return trace.release();
    if (internal.trace) |before| before.release();
    internal.trace = trace;
}

/// What the `stack` of `instance` tells of: BORROWED, the exception's own.
fn textsOf(instance: *runtime.Instance) ?dom.dom_exceptions.Texts {
    const internal = Own.get(instance) orelse return null;
    return .{ .name = internal.name, .message = internal.message, .trace = internal.trace };
}

/// Set `instance`'s name and message (and so its legacy code): the
/// constructor's steps 1-2, the deserialization steps' 1-2, and every
/// exception the platform makes (dom.dom_exceptions). BORROWS both texts.
fn initializeException(instance: *runtime.Instance, name: []const u8, message: []const u8) !void {
    const internal = Own.get(instance) orelse return error.InvalidStateError;
    // Set once per exception.
    invariant.assert(internal.message.len == 0 and !internal.name_owned, @src());
    if (message.len <= internal.room.len) {
        @memcpy(internal.room[0..message.len], message);
        internal.message = internal.room[0..message.len];
    } else {
        internal.message = try runtime.allocatorOf(instance).dupe(u8, message);
        internal.message_owned = true;
    }
    // (Out of memory from here, the message goes with the exception.)
    if (names.getIndex(name)) |known| {
        internal.name = names.keys()[known];
        internal.code = names.values()[known];
    } else {
        internal.name = try runtime.allocatorOf(instance).dupe(u8, name);
        internal.name_owned = true;
    }
}

// ============================================================================
// Serializable objects (HTML 2.7.1; WebIDL 4.4: DOMException is [Serializable])
// ============================================================================

/// WebIDL 4.4, DOMException's serialization steps, given `value` and
/// `serialized`:
///
/// 1. Set serialized.[[Name]] to value's name.
/// 2. Set serialized.[[Message]] to value's message.
/// 3. Set serialized.[[Stack]] to an implementation-defined string derived
///    from value.[[Stack]].
/// 4. (Optional accompanying data, such as line and column: none kept.)
///
/// Crane keeps no [[Stack]] on a DOMException yet, so step 3 writes the
/// empty string - Blink writes a null string for the same reason, keeping
/// the slot so the record's layout need not change when one is kept.
pub fn serializationSteps(value: *runtime.Instance, serialized: *runtime.SerializationRecord) !void {
    const internal = Own.get(value) orelse return error.InvalidStateError;
    // Step 1: a DOMException made without its constructor's steps has the
    // default name, as `name` answers it.
    try serialized.writeString(internal.name);
    // Step 2.
    try serialized.writeString(internal.message);
    // Step 3.
    try serialized.writeString("");
}

/// WebIDL 4.4, DOMException's deserialization steps, given `value` and
/// `serialized`:
///
/// 1. Set value's name to serialized.[[Name]].
/// 2. Set value's message to serialized.[[Message]].
/// 3. Set value.[[Stack]] to serialized.[[Stack]] (none kept: see above).
/// 4. (No other data is attached.)
pub fn deserializationSteps(serialized: *runtime.DeserializationRecord, value: *runtime.Instance, target_realm: runtime.Context) !void {
    _ = target_realm;
    const name = try serialized.readString();
    const message = try serialized.readString();
    _ = try serialized.readString();
    // Steps 1-2 (and the legacy code, which name determines).
    try initializeException(value, name, message);
}

// Its attributes are direct members (codegen direct_members.zig), and nothing
// else: what a page reads of every exception that it catches,
// `if (e.name === 'AbortError') return;`. The texts are BORROWED of the
// exception.

/// "Return this's name": "NotSupportedError", "InvalidStateError".
pub fn direct_name(state: *const State) []const u8 {
    return state._embedded.name;
}

/// "Return this's message."
pub fn direct_message(state: *const State) []const u8 {
    return state._embedded.message;
}

/// "Return the legacy code indicated in the DOMException names table for this's
/// name, or 0 if no such entry exists in the table."
pub fn direct_code(state: *const State) u16 {
    return state._embedded.code;
}

/// The names WebIDL gives (2.8.1, the error names table), each with its legacy
/// code, 0 for those that have none: an exception of one of them keeps no copy.
const names = std.StaticStringMap(u16).initComptime(.{
    .{ "IndexSizeError", 1 },
    .{ "HierarchyRequestError", 3 },
    .{ "WrongDocumentError", 4 },
    .{ "InvalidCharacterError", 5 },
    .{ "NoModificationAllowedError", 7 },
    .{ "NotFoundError", 8 },
    .{ "NotSupportedError", 9 },
    .{ "InUseAttributeError", 10 },
    .{ "InvalidStateError", 11 },
    .{ "SyntaxError", 12 },
    .{ "InvalidModificationError", 13 },
    .{ "NamespaceError", 14 },
    .{ "InvalidAccessError", 15 },
    .{ "TypeMismatchError", 17 },
    .{ "SecurityError", 18 },
    .{ "NetworkError", 19 },
    .{ "AbortError", 20 },
    .{ "URLMismatchError", 21 },
    .{ "QuotaExceededError", 22 },
    .{ "TimeoutError", 23 },
    .{ "InvalidNodeTypeError", 24 },
    .{ "DataCloneError", 25 },
    .{ "EncodingError", 0 },
    .{ "NotReadableError", 0 },
    .{ "UnknownError", 0 },
    .{ "ConstraintError", 0 },
    .{ "DataError", 0 },
    .{ "TransactionInactiveError", 0 },
    .{ "ReadOnlyError", 0 },
    .{ "VersionError", 0 },
    .{ "OperationError", 0 },
    .{ "NotAllowedError", 0 },
    .{ "Error", 0 },
});
