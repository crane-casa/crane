//! WebIDL conversions (WebIDL § 3.2) of arguments an impl takes unconverted,
//! as V8 implements them for the Engine table - the shared set every lane's
//! impls lean on (AGENTS.md, "The engine boundary"):
//!
//! - convertToSequenceOfPlatformObjects, convertToSequenceOfObjects and
//!   convertToSequenceOfDOMStrings: "convert an ECMAScript value to
//!   sequence<T>" (3.2.21), through the value's iterator;
//! - convertToDOMString and convertToUSVString (3.2.10, 3.2.12);
//! - convertToRecordOfStrings: "convert to record<K, V>" (3.2.23) for string
//!   K and V;
//! - convertToPlatformObject (an interface type, 3.2.15, without the brand
//!   check);
//! - getCopyOfBufferSourceBytes ("get a copy of the bytes held by the buffer
//!   source", 3.2.26) and createSequenceOfValues (a sequence back to an
//!   Array).
//!
//! Every function enters the realm it is given, so a caller needs no scope.
//! What script throws while converting is left pending (ExceptionPending), so
//! the binding lets it propagate.

const std = @import("std");
const builtin = @import("builtin");
const invariant = @import("invariant");
const protocol_engine = @import("engine");
const runtime = @import("runtime");
const EngineError = runtime.EngineError;

const ffi = @import("ffi.zig");
const layout = @import("v8_layout.zig");
const engine = @import("engine.zig");
const conversions = @import("conversions.zig");
const value_operations = @import("value_operations.zig");
const binding_plumbing = @import("binding_plumbing.zig");
const dom_algorithm = @import("dom_algorithm.zig");

const protocol_conversions = @import("protocol_conversions.zig");
const protocol_support = @import("protocol_support.zig");

const ownHandle = value_operations.ownHandle;

/// Rethrow a value a Catching call caught, so it propagates to the script
/// that called the operation. Takes the handle.
fn rethrow(isolate: *ffi.Isolate, thrown: ?*ffi.Value) EngineError {
    if (thrown) |value| {
        defer ffi.v8_Global_Dispose(value);
        ffi.v8_Isolate_ThrowException(isolate, value);
    }
    return EngineError.ExceptionPending;
}

/// Where the iteration steps run: the realm that the operation entered.
const Site = struct {
    isolate: *ffi.Isolate,
    ctx: *ffi.Context,

    pub fn context(self: Site) *ffi.Context {
        return self.ctx;
    }
};

/// WebIDL 3.2.21 for `value`: `each` is given every item, OWNED, in turn, to convert and collect in `into`
/// (protocol_conversions.createSequence). False, with nothing given, when `value` is an Object whose @@iterator is undefined.
fn iterate(at: Site, value: runtime.JSValue, allocator: std.mem.Allocator, into: anytype, comptime each: fn (@TypeOf(into), *ffi.Value) protocol_engine.Error!void) EngineError!bool {
    // 1. If V is not an Object, throw a TypeError.
    const handle = switch (value) {
        .handle => |h| h,
        else => return EngineError.TypeError,
    };
    // Our own Global for V, whichever kind of handle it arrived as.
    const object = try ownHandle(at.isolate, at.ctx, .{ .handle = handle });
    defer ffi.v8_Global_Dispose(object);
    if (!ffi.v8_Value_IsObject(object)) return EngineError.TypeError;
    // 2-3. The method; none is a TypeError, or, for a union with a sequence member, that member does not apply: the caller's
    // choice.
    const iteration = (protocol_conversions.Iteration.of(at, object) catch |err| return engineError(err)) orelse return false;
    defer iteration.release();
    // 4. Return the result of creating a sequence from V and method.
    protocol_conversions.createSequence(at, object, iteration, allocator, into, each) catch |err| return engineError(err);
    return true;
}

/// What the iteration steps came to, in this table's errors.
fn engineError(err: protocol_engine.Error) EngineError {
    return switch (err) {
        inline error.OutOfMemory, error.TypeError, error.ExceptionPending, error.DataCloneError, error.NotSupported, error.OperationFailed => |known| known,
        error.ExceptionReported, error.MutedScriptError, error.ScriptAborted => EngineError.OperationFailed,
    };
}

/// Engine table `convertToSequenceOfPlatformObjects`: WebIDL 3.2.21 "convert
/// an ECMAScript value to sequence<T>" for an interface type T. OWNED slice.
pub fn convertToSequenceOfPlatformObjects(
    realm: runtime.Context,
    value: runtime.JSValue,
    allocator: std.mem.Allocator,
) EngineError![]*runtime.Instance {
    const entered = try engine.enterRealm(realm);
    defer entered.leaveAgent();
    defer entered.leaveScope();

    var instances: std.ArrayListUnmanaged(*runtime.Instance) = .empty;
    errdefer instances.deinit(allocator);
    const Collect = struct {
        instances: *std.ArrayListUnmanaged(*runtime.Instance),
        isolate: *ffi.Isolate,
        allocator: std.mem.Allocator,

        fn item(self: @This(), next: *ffi.Value) protocol_engine.Error!void {
            // Step 3.3 of "create a sequence": the item converted to T - an interface type: it must be a platform object, or
            // TypeError. WHICH interface it implements the caller checks (`stateAs`), as it names T.
            const instance = conversions.platformObjectOf(next) orelse {
                ffi.v8_Global_Dispose(next);
                return error.TypeError;
            };
            // Each item's wrapper stays alive until the binding call that asked returns (the call's roots): the caller holds
            // only the instances, and any collection before it is done with them - an allocation of its own can start one -
            // must find their wrappers alive. keepForCall takes the handle, kept or not.
            dom_algorithm.keepForCall(self.isolate, next) catch return error.OutOfMemory;
            self.instances.append(self.allocator, instance) catch return error.OutOfMemory;
        }
    };
    const at: Site = .{ .isolate = entered.isolate, .ctx = entered.scope.context };
    if (!try iterate(at, value, allocator, Collect{ .instances = &instances, .isolate = entered.isolate, .allocator = allocator }, Collect.item)) return EngineError.TypeError;
    return instances.toOwnedSlice(allocator) catch EngineError.OutOfMemory;
}

/// Engine table `convertToSequenceOfObjects`: WebIDL 3.2.21 for
/// sequence<object>. OWNED slice of OWNED handles.
pub fn convertToSequenceOfObjects(
    realm: runtime.Context,
    value: runtime.JSValue,
    allocator: std.mem.Allocator,
) EngineError![]runtime.JSValue {
    const entered = try engine.enterRealm(realm);
    defer entered.leaveAgent();
    defer entered.leaveScope();

    var values: std.ArrayListUnmanaged(runtime.JSValue) = .empty;
    errdefer {
        for (values.items) |one| ffi.v8_Global_Dispose(@ptrCast(one.handle.ptr));
        values.deinit(allocator);
    }
    const Collect = struct {
        values: *std.ArrayListUnmanaged(runtime.JSValue),
        allocator: std.mem.Allocator,

        fn item(self: @This(), next: *ffi.Value) protocol_engine.Error!void {
            errdefer ffi.v8_Global_Dispose(next);
            // An item that is not an object is a TypeError (the conversion to `object`).
            if (!ffi.v8_Value_IsObject(next)) return error.TypeError;
            self.values.append(self.allocator, .{ .handle = .{ .ptr = @ptrCast(next) } }) catch return error.OutOfMemory;
        }
    };
    const at: Site = .{ .isolate = entered.isolate, .ctx = entered.scope.context };
    if (!try iterate(at, value, allocator, Collect{ .values = &values, .allocator = allocator }, Collect.item)) return EngineError.TypeError;
    return values.toOwnedSlice(allocator) catch EngineError.OutOfMemory;
}

/// WebIDL "convert to sequence<DOMString>" (Engine table
/// `convertToSequenceOfDOMStrings`). OWNED strings and slice; null when
/// `value` has no @@iterator.
pub fn convertToSequenceOfDOMStrings(
    realm: runtime.Context,
    value: runtime.JSValue,
    allocator: std.mem.Allocator,
) EngineError!?[][]u8 {
    const entered = try engine.enterRealm(realm);
    defer entered.leaveAgent();
    defer entered.leaveScope();

    var strings: std.ArrayListUnmanaged([]u8) = .empty;
    errdefer {
        for (strings.items) |string| allocator.free(string);
        strings.deinit(allocator);
    }
    const Collect = struct {
        strings: *std.ArrayListUnmanaged([]u8),
        at: Site,
        allocator: std.mem.Allocator,

        fn item(self: @This(), next: *ffi.Value) protocol_engine.Error!void {
            defer ffi.v8_Global_Dispose(next);
            // Converted to DOMString, which may run script, before the next item is read.
            const string = toStringOf(self.at.isolate, self.at.ctx, next, self.allocator) catch |err| return protocol_support.protocolError(err);
            self.strings.append(self.allocator, string) catch {
                self.allocator.free(string);
                return error.OutOfMemory;
            };
        }
    };
    const at: Site = .{ .isolate = entered.isolate, .ctx = entered.scope.context };
    if (!try iterate(at, value, allocator, Collect{ .strings = &strings, .at = at, .allocator = allocator }, Collect.item)) return null;
    return strings.toOwnedSlice(allocator) catch EngineError.OutOfMemory;
}

/// ToString(`value`) as UTF-8 (WTF-8 for a lone surrogate): OWNED. A Symbol
/// is a TypeError with nothing thrown; what a toString throws is left
/// pending.
fn toStringOf(isolate: *ffi.Isolate, context: *ffi.Context, value: *ffi.Value, allocator: std.mem.Allocator) EngineError![]u8 {
    // Nearly every one is a String of one byte a character, whose ASCII is its UTF-8.
    if (layout.textOfHandle(value)) |text| if (isAscii(text)) return allocator.dupe(u8, text) catch EngineError.OutOfMemory;
    // The text of a Number asks nobody (ECMA-262 7.1.17: Number::toString).
    if (ffi.v8_Value_IsNumber(value)) {
        var room: [32]u8 = undefined;
        return allocator.dupe(u8, numberText(&room, ffi.v8_Value_NumberValue(value, context))) catch EngineError.OutOfMemory;
    }
    if (ffi.v8_Value_IsSymbol(value)) return EngineError.TypeError;
    const result = ffi.v8_Value_ToString_Safe(value, context);
    defer ffi.v8_FreeToStringResult(result);
    if (result.exception) |exception| {
        ffi.v8_Isolate_ThrowException(isolate, exception);
        return EngineError.ExceptionPending;
    }
    const string = result.value orelse return EngineError.OperationFailed;
    const length = ffi.v8_String_Utf8Length(string);
    if (length <= 0) return allocator.alloc(u8, 0) catch EngineError.OutOfMemory;
    const buffer = allocator.alloc(u8, @intCast(length)) catch return EngineError.OutOfMemory;
    _ = ffi.v8_String_WriteUtf8(string, buffer.ptr, length);
    return buffer;
}

fn numberText(room: *[32]u8, number: f64) []const u8 {
    // Most are small integers.
    if (@abs(number) < 1 << 31 and number == @trunc(number)) return std.fmt.bufPrint(room, "{d}", .{@as(i32, @intFromFloat(number))}) catch |err| invariant.unexpected(err, @src());
    return @import("infra").number.numberToString(room, number);
}

pub fn isAscii(text: []const u8) bool {
    var bits: u8 = 0;
    for (text) |c| bits |= c;
    return bits < 0x80;
}

/// `value` as a DOMString, whatever kind of JSValue it arrived as. OWNED.
fn convertToString(realm: runtime.Context, value: runtime.JSValue, allocator: std.mem.Allocator) EngineError![]u8 {
    // A string the binding already has needs no engine.
    if (value == .string) return allocator.dupe(u8, value.string.data) catch EngineError.OutOfMemory;
    const entered = try engine.enterRealm(realm);
    defer entered.leaveAgent();
    defer entered.leaveScope();
    const handle = try ownHandle(entered.isolate, entered.scope.context, value);
    defer ffi.v8_Global_Dispose(handle);
    return toStringOf(entered.isolate, entered.scope.context, handle, allocator);
}

/// Engine table `convertToDOMString`: WebIDL 3.2.10. OWNED.
pub fn convertToDOMString(realm: runtime.Context, value: runtime.JSValue, allocator: std.mem.Allocator) EngineError![]u8 {
    return convertToString(realm, value, allocator);
}

/// Engine table `convertToUSVString`: WebIDL 3.2.12 - the DOMString, with
/// every lone surrogate replaced by U+FFFD. OWNED.
pub fn convertToUSVString(realm: runtime.Context, value: runtime.JSValue, allocator: std.mem.Allocator) EngineError![]u8 {
    const string = try convertToString(realm, value, allocator);
    conversions.replaceLoneSurrogates(string);
    return string;
}

/// `value` converted to the string type `to`: ToString (a Symbol is a
/// TypeError), and for a USVString its lone surrogates replaced. OWNED.
fn toStringType(isolate: *ffi.Isolate, context: *ffi.Context, value: *ffi.Value, to: runtime.StringConversion, allocator: std.mem.Allocator) EngineError![]u8 {
    const string = try toStringOf(isolate, context, value, allocator);
    if (to == .usv_string) conversions.replaceLoneSurrogates(string);
    return string;
}

/// Engine table `convertToRecordOfStrings`: WebIDL 3.2.23 "convert to
/// record<K, V>" for string K and V. OWNED (`StringRecordEntry.freeAll`).
pub fn convertToRecordOfStrings(
    realm: runtime.Context,
    value: runtime.JSValue,
    keys: runtime.StringConversion,
    values: runtime.StringConversion,
    allocator: std.mem.Allocator,
) EngineError![]runtime.StringRecordEntry {
    // 1. If O is not an Object, throw a TypeError.
    if (value != .handle) return EngineError.TypeError;
    const entered = try engine.enterRealm(realm);
    defer entered.leaveAgent();
    defer entered.leaveScope();
    const isolate = entered.isolate;
    const context = entered.scope.context;
    const object = try ownHandle(isolate, context, value);
    defer ffi.v8_Global_Dispose(object);
    if (!ffi.v8_Value_IsObject(object)) return EngineError.TypeError;

    // 2. Let result be a new empty instance of record<K, V> - an ordered map,
    // indexed by key for "set" (a USVString key can repeat an earlier one).
    var result: std.ArrayListUnmanaged(runtime.StringRecordEntry) = .empty;
    var index: std.StringHashMapUnmanaged(usize) = .empty;
    defer index.deinit(allocator);
    errdefer {
        for (result.items) |entry| {
            allocator.free(entry.key);
            allocator.free(entry.value);
        }
        result.deinit(allocator);
    }

    // 3. Let keys be ? O.[[OwnPropertyKeys]]().
    var threw = false;
    const own_keys = ffi.v8_Object_OwnPropertyKeysCatching(context, object, &threw);
    if (threw) return rethrow(isolate, own_keys);
    const key_array: *ffi.Array = @ptrCast(own_keys orelse return EngineError.OperationFailed);
    defer ffi.v8_Global_Dispose(@ptrCast(key_array));

    // 4. For each key of keys:
    const count = ffi.v8_Array_Length(key_array);
    var i: u32 = 0;
    while (i < count) : (i += 1) {
        const key = ffi.v8_Array_Get(context, key_array, i) orelse return EngineError.OperationFailed;
        defer ffi.v8_Global_Dispose(key);
        // 1. Let desc be ? O.[[GetOwnProperty]](key).
        var enumerable = false;
        const thrown = ffi.v8_Object_IsOwnEnumerableCatching(context, object, key, &enumerable, &threw);
        if (threw) return rethrow(isolate, thrown);
        // 2. If desc is not undefined and desc.[[Enumerable]] is true:
        if (!enumerable) continue;
        // 1. Let typedKey be key converted to an IDL value of type K.
        const typed_key = try toStringType(isolate, context, key, keys, allocator);
        var key_owned = true;
        defer if (key_owned) allocator.free(typed_key);
        // 2. Let value be ? Get(O, key).
        const item = ffi.v8_Object_GetByKeyCatching(context, object, key, &threw);
        if (threw) return rethrow(isolate, item);
        const item_value = item orelse return EngineError.OperationFailed;
        defer ffi.v8_Global_Dispose(item_value);
        // 3. Let typedValue be value converted to an IDL value of type V.
        const typed_value = try toStringType(isolate, context, item_value, values, allocator);
        // 4. Set result[typedKey] to typedValue: in place when typedKey is
        // already there, else appended.
        if (index.get(typed_key)) |at| {
            allocator.free(result.items[at].value);
            result.items[at].value = typed_value;
            continue;
        }
        result.append(allocator, .{ .key = typed_key, .value = typed_value }) catch {
            allocator.free(typed_value);
            return EngineError.OutOfMemory;
        };
        key_owned = false;
        index.put(allocator, typed_key, result.items.len - 1) catch return EngineError.OutOfMemory;
    }
    // 5. Return result.
    return result.toOwnedSlice(allocator) catch EngineError.OutOfMemory;
}

/// Protocol `enumerableOwnPropertyKeys`: ECMAScript EnumerableOwnProperties(O,
/// key) (7.3.24), with the record conversion's catching steps: no property is
/// Got, a Symbol key is never asked [[GetOwnProperty]]. OWNED.
pub fn enumerableOwnPropertyKeys(realm: runtime.Context, value: runtime.JSValue, allocator: std.mem.Allocator) EngineError![][]u8 {
    switch (value) {
        .handle, .instance => {},
        else => return EngineError.TypeError,
    }
    const entered = try engine.enterRealm(realm);
    defer entered.leaveAgent();
    defer entered.leaveScope();
    const isolate = entered.isolate;
    const context = entered.scope.context;
    const object = try ownHandle(isolate, context, value);
    defer ffi.v8_Global_Dispose(object);
    if (!ffi.v8_Value_IsObject(object)) return EngineError.TypeError;
    const listed = (try namesByMap(context, object, allocator)) orelse asked: {
        const names = ffi.v8_Object_EnumerableOwnNames(context, object) orelse return enumerableNames(isolate, context, object, allocator);
        defer ffi.v8_Global_Dispose(names);
        break :asked try namesOf(isolate, context, @ptrCast(names), allocator);
    };
    if (builtin.mode == .debug) try checkNames(isolate, context, object, allocator, listed);
    return listed;
}

/// Protocol `forInPropertyKeys`: ECMAScript EnumerateObjectProperties(O) (14.7.5.9), by V8's own steps for a for-in loop. OWNED.
pub fn forInPropertyKeys(realm: runtime.Context, value: runtime.JSValue, allocator: std.mem.Allocator) EngineError![][]u8 {
    switch (value) {
        .handle, .instance => {},
        else => return EngineError.TypeError,
    }
    const entered = try engine.enterRealm(realm);
    defer entered.leaveAgent();
    defer entered.leaveScope();
    const isolate = entered.isolate;
    const context = entered.scope.context;
    const object = try ownHandle(isolate, context, value);
    defer ffi.v8_Global_Dispose(object);
    if (!ffi.v8_Value_IsObject(object)) return EngineError.TypeError;
    var threw = false;
    const names = ffi.v8_Object_ForInKeysCatching(context, object, &threw);
    if (threw) return rethrow(isolate, names);
    const listed: *ffi.Array = @ptrCast(names orelse return EngineError.OperationFailed);
    defer ffi.v8_Global_Dispose(@ptrCast(listed));
    return namesOf(isolate, context, listed, allocator);
}

/// The names of an object that a page wrote, by its shape. OWNED; null for any other object.
fn namesByMap(context: *ffi.Context, object: *ffi.Value, allocator: std.mem.Allocator) EngineError!?[][]u8 {
    var text: [512]u8 = undefined;
    var ends: [32]u16 = undefined;
    const count = ffi.v8_Object_NamesByMap(context, object, &text, text.len, &ends, ends.len);
    if (count < 0) return null;
    const listed = allocator.alloc([]u8, @intCast(count)) catch return EngineError.OutOfMemory;
    var made: usize = 0;
    errdefer {
        for (listed[0..made]) |name| allocator.free(name);
        allocator.free(listed);
    }
    var start: usize = 0;
    for (listed, ends[0..listed.len]) |*name, end| {
        name.* = allocator.dupe(u8, text[start..end]) catch return EngineError.OutOfMemory;
        made += 1;
        start = end;
    }
    return listed;
}

/// The Strings of `names`, V8's own Array of them. OWNED.
fn namesOf(isolate: *ffi.Isolate, context: *ffi.Context, names: *ffi.Array, allocator: std.mem.Allocator) EngineError![][]u8 {
    const listed = allocator.alloc([]u8, ffi.v8_Array_Length(names)) catch return EngineError.OutOfMemory;
    var count: usize = 0;
    errdefer {
        for (listed[0..count]) |name| allocator.free(name);
        allocator.free(listed);
    }
    while (count < listed.len) : (count += 1) {
        const name = ffi.v8_Array_Get(context, names, @intCast(count)) orelse return EngineError.OperationFailed;
        defer ffi.v8_Global_Dispose(name);
        listed[count] = try toStringOf(isolate, context, name, allocator);
    }
    return listed;
}

/// Debug builds: `listed` is what the steps one by one list, which nobody hears of this object.
fn checkNames(isolate: *ffi.Isolate, context: *ffi.Context, object: *ffi.Value, allocator: std.mem.Allocator, listed: []const []const u8) EngineError!void {
    const walked = enumerableNames(isolate, context, object, allocator) catch |err| switch (err) {
        error.OutOfMemory => return,
        else => return err,
    };
    defer {
        for (walked) |name| allocator.free(name);
        allocator.free(walked);
    }
    if (walked.len != listed.len) invariant.fail(@src(), "an object's own names asked at once are not those of its steps");
    for (walked, listed) |a, b| if (!std.mem.eql(u8, a, b)) invariant.fail(@src(), "an object's own names asked at once are not those of its steps");
}

/// `enumerableOwnPropertyKeys` of `object`, an Object, step by step: a Proxy hears each.
fn enumerableNames(isolate: *ffi.Isolate, context: *ffi.Context, object: *ffi.Value, allocator: std.mem.Allocator) EngineError![][]u8 {
    var results: std.ArrayListUnmanaged([]u8) = .empty;
    errdefer {
        for (results.items) |name| allocator.free(name);
        results.deinit(allocator);
    }
    // 1. Let ownKeys be ? O.[[OwnPropertyKeys]]().
    var threw = false;
    const own_keys = ffi.v8_Object_OwnPropertyKeysCatching(context, object, &threw);
    if (threw) return rethrow(isolate, own_keys);
    const key_array: *ffi.Array = @ptrCast(own_keys orelse return EngineError.OperationFailed);
    defer ffi.v8_Global_Dispose(@ptrCast(key_array));
    // 2-3. For each element key of ownKeys:
    const count = ffi.v8_Array_Length(key_array);
    var i: u32 = 0;
    while (i < count) : (i += 1) {
        const key = ffi.v8_Array_Get(context, key_array, i) orelse return EngineError.OperationFailed;
        defer ffi.v8_Global_Dispose(key);
        // a. If key is a String:
        if (ffi.v8_Value_IsSymbol(key)) continue;
        // i. Let desc be ? O.[[GetOwnProperty]](key).
        var enumerable = false;
        const thrown = ffi.v8_Object_IsOwnEnumerableCatching(context, object, key, &enumerable, &threw);
        if (threw) return rethrow(isolate, thrown);
        // ii. If desc is not undefined and desc.[[Enumerable]] is true: kind
        // is key, so append key.
        if (!enumerable) continue;
        const name = try toStringOf(isolate, context, key, allocator);
        results.append(allocator, name) catch {
            allocator.free(name);
            return EngineError.OutOfMemory;
        };
    }
    // 4. Return results.
    return results.toOwnedSlice(allocator) catch EngineError.OutOfMemory;
}

/// Engine table `convertToPlatformObject`: the platform object `value` is,
/// or null.
pub fn convertToPlatformObject(realm: runtime.Context, value: runtime.JSValue) ?*runtime.Instance {
    switch (value) {
        .instance => |instance| return instance,
        .handle => {},
        else => return null,
    }
    const entered = engine.enterRealm(realm) catch return null;
    defer entered.leaveAgent();
    defer entered.leaveScope();
    const handle = ownHandle(entered.isolate, entered.scope.context, value) catch return null;
    defer ffi.v8_Global_Dispose(handle);
    if (!ffi.v8_Value_IsObject(handle) or ffi.v8_Value_IsFunction(handle)) return null;
    // The binding's own unwrap rule for a platform object; which interface
    // it implements, the caller asks (`stateAs`).
    return conversions.platformObjectOf(handle);
}

/// Engine table `getCopyOfBufferSourceBytes`: WebIDL "get a copy of the
/// bytes held by the buffer source". OWNED; null when not a BufferSource.
pub fn getCopyOfBufferSourceBytes(realm: runtime.Context, value: runtime.JSValue, allocator: std.mem.Allocator) EngineError!?[]u8 {
    if (value != .handle) return null;
    const entered = try engine.enterRealm(realm);
    defer entered.leaveAgent();
    defer entered.leaveScope();
    const handle = try ownHandle(entered.isolate, entered.scope.context, value);
    defer ffi.v8_Global_Dispose(handle);

    if (ffi.v8_Value_IsArrayBuffer(handle)) {
        // 1-2. An ArrayBuffer: its bytes (none when detached).
        const buffer: *ffi.ArrayBuffer = @ptrCast(handle);
        const length = ffi.v8_ArrayBuffer_ByteLength(buffer);
        if (length == 0) return allocator.alloc(u8, 0) catch EngineError.OutOfMemory;
        const data = ffi.v8_ArrayBuffer_Data(buffer) orelse return allocator.alloc(u8, 0) catch EngineError.OutOfMemory;
        const bytes: [*]const u8 = @ptrCast(data);
        return allocator.dupe(u8, bytes[0..length]) catch EngineError.OutOfMemory;
    }
    if (ffi.v8_Value_IsArrayBufferView(handle)) {
        // A view: the bytes it describes of its buffer, not the whole buffer.
        var info: ffi.ViewInfo = undefined;
        if (!ffi.v8_ArrayBufferView_Describe(handle, &info)) return EngineError.TypeError;
        // BufferSource is not [AllowShared].
        if (info.buffer_shared) return EngineError.TypeError;
        if (info.byte_length == 0 or info.buffer_detached) return allocator.alloc(u8, 0) catch EngineError.OutOfMemory;
        const buffer = ffi.v8_ArrayBufferView_Buffer(handle) orelse return EngineError.OperationFailed;
        defer ffi.v8_Global_Dispose(buffer);
        const data = ffi.v8_ArrayBuffer_Data(@ptrCast(buffer)) orelse return allocator.alloc(u8, 0) catch EngineError.OutOfMemory;
        const bytes: [*]const u8 = @ptrCast(data);
        return allocator.dupe(u8, bytes[info.byte_offset..][0..info.byte_length]) catch EngineError.OutOfMemory;
    }
    return null;
}

/// engine.getCopyOfAllowSharedBufferSourceBytes: WebIDL "get a copy of the
/// bytes held by the buffer source" for AllowSharedBufferSource - an
/// ArrayBuffer, a SharedArrayBuffer, or a view over either (its own window).
/// OWNED; null when `value` is none of those.
pub fn getCopyOfAllowSharedBufferSourceBytes(realm: runtime.Context, value: runtime.JSValue, allocator: std.mem.Allocator) EngineError!?[]u8 {
    if (value != .handle) return null;
    const entered = try engine.enterRealm(realm);
    defer entered.leaveAgent();
    defer entered.leaveScope();
    const handle = try ownHandle(entered.isolate, entered.scope.context, value);
    defer ffi.v8_Global_Dispose(handle);
    var data: ?*anyopaque = null;
    var length: usize = 0;
    // The pointer is valid until script next runs or the buffer is detached:
    // copied at once.
    if (!ffi.v8_AllowSharedBufferSource_Bytes(handle, &data, &length)) return null;
    if (length == 0 or data == null) return allocator.alloc(u8, 0) catch EngineError.OutOfMemory;
    const bytes: [*]const u8 = @ptrCast(data.?);
    return allocator.dupe(u8, bytes[0..length]) catch EngineError.OutOfMemory;
}

/// Engine table `createSequenceOfValues`: an Array of `context`'s realm, which is entered, holding `values` (borrowed). OWNED.
/// The texts and the handles go to V8 as they are, in one piece (v8_Array_FromItems); a handle is made of any other value.
pub fn createSequenceOfValues(isolate: *ffi.Isolate, context: *ffi.Context, values: []const runtime.JSValue) EngineError!runtime.JSValue {
    if (values.len <= few_values) return sequenceOfFew(isolate, context, values);
    const allocator = @import("protocol_agents.zig").allocatorOf(isolate);
    const items = allocator.alloc(ffi.ListItem, values.len) catch return EngineError.OutOfMemory;
    defer allocator.free(items);
    return sequenceIn(items, isolate, context, values);
}

/// The longest list whose items are on the stack.
const few_values = 16;

noinline fn sequenceOfFew(isolate: *ffi.Isolate, context: *ffi.Context, values: []const runtime.JSValue) EngineError!runtime.JSValue {
    // The buffer, with ReleaseSafe's 0xAA fill off for its declaration only (interface.zig `keyBufferNote`).
    @setRuntimeSafety(false);
    var items: [few_values]ffi.ListItem = undefined;
    return sequenceIn(items[0..values.len], isolate, context, values);
}

fn sequenceIn(items: []ffi.ListItem, isolate: *ffi.Isolate, context: *ffi.Context, values: []const runtime.JSValue) EngineError!runtime.JSValue {
    var given: usize = 0;
    // A handle of the caller's is borrowed, and one made here is the list's own.
    defer for (items[0..given], values[0..given]) |item, value| {
        if (item.kind == .handle and value != .handle) ffi.v8_Global_Dispose(@ptrCast(@alignCast(@constCast(item.data.?))));
    };
    for (values, items) |value, *item| {
        item.* = switch (value) {
            .string => |text| if (textItem(text.data)) |made| made else .ofHandle(try ownHandle(isolate, context, value)),
            .handle => .ofHandle(value_operations.handleOf(value).?),
            else => .ofHandle(try ownHandle(isolate, context, value)),
        };
        given += 1;
    }
    const array = ffi.v8_Array_FromItems(context, items.ptr, items.len) orelse return EngineError.OperationFailed;
    return .{ .handle = .{ .ptr = @ptrCast(array) } };
}

/// The text `bytes`, WTF-8, as an item of a list; null for one with a lone surrogate, which only its UTF-16 keeps
/// (value_operations.stringFromWtf8).
pub fn textItem(bytes: []const u8) ?ffi.ListItem {
    if (binding_plumbing.allAscii(bytes)) return .ofText(bytes, true);
    return if (value_operations.hasSurrogateCodePoint(bytes)) null else .ofText(bytes, false);
}
