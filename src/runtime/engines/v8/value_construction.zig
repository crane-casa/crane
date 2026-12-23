//! Values an impl makes for script, and microtasks it queues - the V8 side of
//! these engine protocol operations: createResolvedPromise,
//! createRejectedPromise, createSimpleException, createDictionaryObject and
//! queueMicrotask.
//!
//! Each takes the realm as a runtime.Context and hands back only what its
//! declaration in src/runtime/engine_protocol.zig says: an OWNED persistent
//! handle (`.handle`) the caller releases with releaseValue or returns to the
//! binding. Every V8 handle made along the way is released
//! here - "every `v8_*` return is owned" is this file's rule, not the
//! caller's.

const std = @import("std");
const runtime = @import("runtime");
const engine = @import("engine");
const invariant = @import("invariant");
const EngineError = runtime.EngineError;
const JSValue = runtime.JSValue;

const ffi = @import("ffi.zig");
const realm_entry = @import("realm_entry.zig");
const enter = realm_entry.enter;
const agentOf = realm_entry.agentOf;
const EngineValue = realm_entry.EngineValue;
const owned = realm_entry.owned;

/// A new V8 string of `text`. An empty Zig slice may have no usable `.ptr`,
/// so the empty string is V8's own.
fn newString(isolate: *ffi.Isolate, text: []const u8) EngineError!*ffi.String {
    if (text.len == 0) return ffi.v8_String_Empty(isolate) orelse EngineError.OperationFailed;
    return ffi.v8_String_NewFromUtf8(isolate, text.ptr, @intCast(text.len)) orelse EngineError.OperationFailed;
}

// ============================================================================
// Promises
// ============================================================================

/// A settled promise of `realm`: fulfilled with `value`, or rejected with it.
fn settledPromise(realm: runtime.Context, value: JSValue, fulfilled: bool) EngineError!JSValue {
    const entered = try enter(realm);
    defer entered.leave();
    const context = entered.context();

    // The promise first, then the value. A platform object converts to its
    // wrapper BORROWED from a droppable reference (a node's slot, a wrapper
    // cache record) that may be all that reaches it; made after it, the
    // promise's allocation could start the young-generation collection that
    // reclaims the wrapper and empties that handle before Resolve reads it
    // (lane crashfx1's audit; docs/lessons/architecture-a-borrowed-wrapper-is-
    // droppable-read-it-before-the-next-allocation.md). Nothing between the
    // conversion and Resolve/Reject allocates on the V8 heap.
    const resolver = ffi.v8_PromiseResolver_New(context) orelse return EngineError.PromiseError;
    // Nothing settles the promise again once this call returns.
    defer ffi.v8_PromiseResolver_Dispose(resolver);
    const promise = ffi.v8_PromiseResolver_GetPromise(resolver) orelse return EngineError.PromiseError;
    errdefer ffi.v8_Promise_Dispose(promise);

    const settle_with = try EngineValue.of(entered.isolate, context, value);
    defer settle_with.release();

    const settled = if (fulfilled)
        ffi.v8_PromiseResolver_Resolve(resolver, context, settle_with.ptr)
    else
        ffi.v8_PromiseResolver_Reject(resolver, context, settle_with.ptr);
    if (!settled) return EngineError.PromiseError;
    return owned(@ptrCast(promise));
}

pub fn createResolvedPromise(realm: runtime.Context, value: JSValue) EngineError!JSValue {
    return settledPromise(realm, value, true);
}

pub fn createRejectedPromise(realm: runtime.Context, reason: JSValue) EngineError!JSValue {
    return settledPromise(realm, reason, false);
}

// ============================================================================
// Exceptions
// ============================================================================

/// WebIDL "create a simple exception": Construct(%kind%, « message ») with the
/// realm's intrinsic. V8's embedder API (v8::Exception, created in the realm's
/// context) reaches the intrinsic for TypeError, RangeError and
/// ReferenceError; it has no EvalError or URIError, so those two are
/// NotSupported - Blink's V8ThrowException creates neither either.
pub fn createSimpleException(realm: runtime.Context, kind: runtime.SimpleExceptionKind, message: []const u8) EngineError!JSValue {
    const entered = try enter(realm);
    defer entered.leave();
    const context = entered.context();

    const text = try newString(entered.isolate, message);
    defer ffi.v8_String_Dispose(text);

    const exception = switch (kind) {
        .TypeError => ffi.v8_Exception_TypeErrorInContext(context, text),
        .RangeError => ffi.v8_Exception_RangeErrorInContext(context, text),
        .ReferenceError => ffi.v8_Exception_ReferenceErrorInContext(context, text),
        .EvalError, .URIError => return EngineError.NotSupported,
    } orelse return EngineError.OperationFailed;
    return owned(@ptrCast(exception));
}

// ============================================================================
// Dictionaries
// ============================================================================

/// WebIDL § 3.2.17, an IDL dictionary value to an ECMAScript Object:
/// OrdinaryObjectCreate(%Object.prototype%), then CreateDataPropertyOrThrow for
/// each present member in the order given.
pub fn createDictionaryObject(realm: runtime.Context, members: []const runtime.DictionaryMember) EngineError!JSValue {
    const entered = try enter(realm);
    defer entered.leave();
    const context = entered.context();

    // From the isolate's DictionaryTemplate for these names, in one call
    // (v8_Object_NewDictionary: WebIDL's steps exactly, lane str652, GitHub
    // #652); a list it does not take goes on below.
    if (fromTemplate(context, members)) |object| return owned(@ptrCast(object));

    // Step 1: O = OrdinaryObjectCreate(%Object.prototype%) of this realm.
    const object = ffi.v8_Object_NewInContext(context) orelse return EngineError.ObjectCreationFailed;
    errdefer ffi.v8_Object_Dispose(object);

    // Steps 2-3: each member, CreateDataPropertyOrThrow(O, key, value).
    for (members) |member| {
        const key = try newString(entered.isolate, member.name);
        defer ffi.v8_String_Dispose(key);
        const value = try EngineValue.of(entered.isolate, context, member.value);
        defer value.release();
        // "!": an ordinary extensible object with no such property accepts it.
        if (!ffi.v8_Object_CreateDataProperty(object, context, key, value.ptr)) return EngineError.OperationFailed;
    }

    // Step 4.
    return owned(@ptrCast(object));
}

/// `members`' object from the isolate's cached template for their names, or
/// null when that path does not take them (`TemplateMembers.of`; a name it
/// does not take: v8_Object_NewDictionary).
fn fromTemplate(context: *ffi.Context, members: []const runtime.DictionaryMember) ?*ffi.Value {
    var made: TemplateMembers = undefined;
    if (!made.of(members)) return null;
    return ffi.v8_Object_NewDictionary(context, &made.names, members.len, &made.values);
}

/// `value` as the calls that make a dictionary's object from a template take
/// it, BORROWED; null for one they do not - a string, a platform object -
/// which is a JavaScript value only once a realm has made it one.
fn templateValue(value: JSValue) ?ffi.DictionaryValue {
    return switch (value) {
        .undefined => .{ .kind = 0 },
        .null => .{ .kind = 1 },
        .boolean => |b| .{ .kind = 2, .boolean = @intFromBool(b) },
        .number => |n| .{ .kind = 3, .number = n },
        .handle => |h| .{ .kind = 4, .handle = @ptrCast(@alignCast(h.ptr)) },
        else => null,
    };
}

/// The values of a dictionary's shape, one for each of its members, as those
/// calls take them. BORROWED.
pub const ShapeValues = struct {
    values: [engine.DictionaryShape.max_members]ffi.DictionaryValue,

    /// False when the calls do not take one of `values`.
    pub fn of(self: *ShapeValues, values: []const JSValue) bool {
        for (values, 0..) |value, i| self.values[i] = templateValue(value) orelse return false;
        return true;
    }
};

/// `createDictionaryObject` of a shape's members with `values`.
pub fn createShapedObject(realm: runtime.Context, shape: *const engine.DictionaryShape, values: []const JSValue) EngineError!JSValue {
    invariant.assert(values.len == shape.count, @src());
    var members: [engine.DictionaryShape.max_members]runtime.DictionaryMember = undefined;
    for (values, 0..) |value, i| members[i] = .{ .name = shape.names[i].slice(), .value = value };
    return createDictionaryObject(realm, members[0..values.len]);
}

/// A dictionary's present members as the calls that make its object from the
/// isolate's template take them. BORROWED from the members.
pub const TemplateMembers = struct {
    const max = 8;
    names: [max]ffi.DictionaryName,
    values: [max]ffi.DictionaryValue,

    /// False when those calls do not take `members`: none, or more than eight;
    /// a value that is not undefined, null, a boolean, a number or an engine
    /// handle (a string is converted on the generic path).
    pub fn of(self: *TemplateMembers, members: []const runtime.DictionaryMember) bool {
        if (members.len == 0 or members.len > max) return false;
        for (members, 0..) |member, i| {
            self.names[i] = .{ .ptr = member.name.ptr, .len = member.name.len };
            self.values[i] = templateValue(member.value) orelse return false;
        }
        return true;
    }
};

// ============================================================================
// Microtasks
// ============================================================================

/// HTML "queue a microtask" on `realm`'s agent, tracked on the agent record so
/// a discarded microtask (aborted checkpoint / isolate disposal) is freed at
/// `endAgent` instead of leaking.
pub fn queueMicrotask(realm: runtime.Context, steps: runtime.RealmSteps, data: ?*anyopaque) EngineError!void {
    const isolate = agentOf(realm) orelse return EngineError.OperationFailed;
    // [window_agent_microtask_queues] `realm`'s window agent's queue.
    @import("protocol_agents.zig").enqueueAgentMicrotaskOf(isolate, realm, steps, data) catch return EngineError.OutOfMemory;
}
