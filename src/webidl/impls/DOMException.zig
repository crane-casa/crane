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
const DOMException = interfaces.DOMException;

pub const State = DOMException.State;

pub const ImplError = error{
    OutOfMemory,
};

/// A DOMException's own state, kept by value in its State (runtime.OwnState):
/// its name, message and legacy code. What it owns is its Browser's
/// (runtime.allocatorOf) and goes with it (lane leak3).
pub const InternalState = struct {
    pub const embedded_in_state = true;

    /// OWNED; "" is not allocated.
    message: []const u8 = "",
    /// One of `names`, by the text there, or OWNED.
    name: []const u8 = "Error",
    code: u16 = 0,

    /// Whether `name` is of the exception's own: a script's.
    name_owned: bool = false,

    fn release(self: *const InternalState, allocator: std.mem.Allocator) void {
        if (self.message.len > 0) allocator.free(self.message);
        if (self.name_owned) allocator.free(self.name);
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

pub fn installHooks() void {
    @import("dom").dom_exceptions.install(.{ .initialize = initializeException });
}

/// Set `instance`'s name and message (and so its legacy code): the
/// constructor's steps 1-2, the deserialization steps' 1-2, and every
/// exception the platform makes (dom.dom_exceptions).
fn initializeException(instance: *runtime.Instance, name: []const u8, message: []const u8) !void {
    const internal = Own.get(instance) orelse return error.InvalidStateError;
    const allocator = runtime.allocatorOf(instance);
    var made: InternalState = .{};
    if (message.len > 0) made.message = try allocator.dupe(u8, message);
    errdefer made.release(allocator);
    if (names.getIndex(name)) |known| {
        made.name = names.keys()[known];
        made.code = names.values()[known];
    } else {
        made.name = try allocator.dupe(u8, name);
        made.name_owned = true;
    }
    // Set once per exception; a second setting replaces the first, freed.
    internal.release(allocator);
    internal.* = made;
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

/// Getter for name
/// Returns the error name (e.g., "NotSupportedError", "InvalidStateError")
/// Note: Returns owned DOMString - interface layer will free after V8 conversion.
pub fn get_name(instance: *runtime.Instance) anyerror!runtime.DOMString {
    const internal = Own.get(instance) orelse return error.InvalidStateError;
    if (!internal.name_owned) return runtime.DOMString.initInterned(internal.name);
    return try runtime.DOMString.initDupe(instance.ctx.allocator, internal.name);
}

/// Getter for message
/// Returns the error message
/// Note: Returns owned DOMString - interface layer will free after V8 conversion.
pub fn get_message(instance: *runtime.Instance) anyerror!runtime.DOMString {
    const internal = Own.get(instance) orelse return error.InvalidStateError;
    return try runtime.DOMString.initDupe(instance.ctx.allocator, internal.message);
}

/// Getter for code
/// Returns the legacy error code (0 for newer error names)
pub fn get_code(instance: *runtime.Instance) anyerror!u16 {
    const internal = Own.get(instance) orelse return error.InvalidStateError;
    return internal.code;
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
