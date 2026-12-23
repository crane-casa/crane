//! node650 (GitHub #650): a dictionary's member keys are made once per
//! isolate, and a boolean or numeric member is read with no handle.
//!
//! Measured at main 1054354ee (Linux, release crane, two-point instruction
//! counts, branch stacks; wpt-results/lanes/node650/measure/): converting a
//! dictionary cost about 2-3 k instructions PER MEMBER. Each member's key was
//! made from UTF-8 and internalized on every call (v8_String_NewFromUtf8,
//! the string table's lookup, MakeThin), its value came back as a Global, and
//! IsNull / IsUndefined were FFI calls of their own. `new Event('x', {bubbles:
//! true, cancelable: true})` was 8.8 k above `new Event('x')`; observe()'s
//! MutationObserverInit was 17 k of its 24.7 k.
//!
//! Blink makes the keys once per isolate (GetV8OwnMemberNames ->
//! V8PerIsolateData::FindOrCreateEternalNameCache, a vector of
//! v8::Eternal<v8::Name> keyed by the static name array's address) and reads
//! each member into a plain v8::Local; Gecko pins one atom per member per
//! JSContext (the generated <Dict>Atoms, InitIds once). WebKit atomizes the
//! name per call (Identifier::fromString) - still no decode and no handle.
//!
//! What must not change, and is pinned here: WebIDL 3.2.18's order (the
//! inherited dictionary first, then each dictionary's members in
//! lexicographic order), one Get per member, ToBoolean / ToNumber / ToString
//! as the member's type asks, a present null converted by the type unless the
//! member is nullable, the abrupt completion of a Get or a ToNumber ending the
//! conversion, and an undefined or null dictionary read as every member
//! undefined - with no Get, since there is no object.
//!
//! The members are read in one call into the adapter (dictionary_reader.zig,
//! batch 2): a second one only after a member whose conversion can run script
//! or fail. At 86b56a3d9 observe(node, {attributes: true}) spent 6,866 of its
//! 28.7 k instructions there - 848 to 967 a member, of which V8's Get was
//! about 500: each a call, a HandleScope, two Locals from Globals and a hash
//! look-up of the key.

const std = @import("std");
const test_process = @import("test_process.zig");
const testing = std.testing;
const runtime = @import("runtime");
const v8 = @import("v8");
const ffi = v8.ffi;
const interfaces = @import("interfaces");
const conversions = v8.conversions;
const iface = v8.interface_mod;
const webidl_opt = @import("webidl");

/// Generated dictionaries, named through the operations that take them
/// (tests/v8 has no `dictionaries` import of its own).
const dictionaries = struct {
    /// new Event(type, eventInitDict)'s `eventInitDict`.
    const EventInit = @FieldType(@typeInfo(@TypeOf(interfaces.Event.call_constructor)).@"fn".param_types[2].?, "value");
    /// observer.observe(target, options)'s `options`.
    const MutationObserverInit = @FieldType(@typeInfo(@TypeOf(interfaces.MutationObserver.call_observe)).@"fn".param_types[2].?, "value");
    /// new CustomEvent(type, eventInitDict)'s: an `any` member and an
    /// inherited dictionary.
    const CustomEventInit = @FieldType(@typeInfo(@TypeOf(interfaces.CustomEvent.call_constructor)).@"fn".param_types[2].?, "value");
    /// new PromiseRejectionEvent(type, eventInitDict)'s: `required
    /// Promise<any> promise`.
    const PromiseRejectionEventInit = @typeInfo(@TypeOf(interfaces.PromiseRejectionEvent.call_constructor)).@"fn".param_types[2].?;
    /// host.attachShadow(init)'s: `required ShadowRootMode mode`, another
    /// enumeration, booleans and an interface.
    const ShadowRootInit = @typeInfo(@TypeOf(interfaces.Element.call_attachShadow)).@"fn".param_types[1].?;
};

const Env = struct {
    isolate: *ffi.Isolate,
    context: *ffi.Context,
};

var test_env: ?Env = null;

/// The test's own agent, ended with the test (test_process.TestAgent);
/// `reset` clears what the file caches of it.
var test_agent: test_process.TestAgent = .{ .reset = reset };

fn reset() void {
    test_env = null;
}

fn env() !Env {
    const isolate = try test_agent.open(.{});
    if (test_env == null) test_env = .{ .isolate = isolate, .context = test_agent.context.? };
    return test_env.?;
}

/// Script's value of `code`, OWNED.
fn eval(code: []const u8) !*ffi.Value {
    const e = try env();
    const text = ffi.v8_String_NewFromUtf8(e.isolate, code.ptr, @intCast(code.len)) orelse return error.StringFailed;
    defer ffi.v8_String_Dispose(text);
    const script = ffi.v8_Script_Compile(e.context, text) orelse return error.CompileFailed;
    defer ffi.v8_Script_Dispose(script);
    return ffi.v8_Script_Run(e.context, script) orelse error.RunFailed;
}

/// `code`'s value as a string, OWNED by testing.allocator.
fn evalString(code: []const u8) ![]u8 {
    const e = try env();
    const value = try eval(code);
    defer ffi.v8_Value_Dispose(value);
    const str = ffi.v8_Value_ToString(value, e.context) orelse return error.StringFailed;
    defer ffi.v8_String_Dispose(str);
    const len: usize = @intCast(ffi.v8_String_Utf8Length(str));
    const buf = try testing.allocator.alloc(u8, len);
    _ = ffi.v8_String_WriteUtf8(str, buf.ptr, @intCast(len));
    return buf;
}

/// Convert `value` to `T` inside a TryCatch: the result, and what was thrown
/// (OWNED), if anything.
fn convertCatching(comptime T: type, value: *ffi.Value) struct { result: anyerror!T, thrown: ?*ffi.Value } {
    const e = test_env.?;
    const Body = struct {
        isolate: *ffi.Isolate,
        context: *ffi.Context,
        value: *ffi.Value,
        result: anyerror!T = error.NotRun,
        fn call(data: ?*anyopaque) callconv(.c) void {
            const self: *@This() = @ptrCast(@alignCast(data.?));
            self.result = conversions.fromV8Value(T, testing.allocator, self.isolate, self.context, self.value);
        }
    };
    var body = Body{ .isolate = e.isolate, .context = e.context, .value = value };
    var thrown: ?*ffi.Value = null;
    _ = ffi.v8_RunCatching(e.isolate, Body.call, &body, &thrown);
    return .{ .result = body.result, .thrown = thrown };
}

const Kind = enum { a, b };

/// A dictionary as codegen emits one (every optional member `?T = null`),
/// with a member of each kind the fused reads take and one of each they
/// leave to the general conversion. Declared out of order: the reads must
/// still come in lexicographic order.
const Mixed = struct {
    pub const webidl_dictionary = true;
    zeta: ?bool = null,
    alpha: ?bool = null,
    count: ?u32 = null,
    clamped: ?u8 = null,
    enforced: ?i32 = null,
    ratio: ?f64 = null,
    single: ?f32 = null,
    kind: ?Kind = null,
    text: ?runtime.DOMString = null,
    nullable_flag: ?bool = null,
    nullable_count: ?u32 = null,

    pub const nullable_members = .{ "nullable_flag", "nullable_count" };
    pub const clamp_members = .{"clamped"};
    pub const enforce_range_members = .{"enforced"};
    pub const restricted_members = .{"ratio"};
};

/// A dictionary with required members: a string, and a boolean and a
/// number the fused reads take.
const WithRequired = struct {
    pub const webidl_dictionary = true;
    flag: ?bool = null,
    must: bool,
    name: runtime.DOMString,
    total: u32,
};

fn freeMixed(mixed: *Mixed) void {
    if (mixed.text) |*text| text.deinit(testing.allocator);
}

/// A Proxy over `object_source` whose get trap records each key read in
/// `globalThis.reads`, in order.
fn recordingProxy(comptime object_source: []const u8) []const u8 {
    return "globalThis.reads = []; new Proxy(" ++ object_source ++ ", { get(target, key, receiver) { globalThis.reads.push(String(key)); return Reflect.get(target, key, receiver); } })";
}

test "node650: a dictionary reads its members in WebIDL order, one Get each, on every conversion" {
    defer test_agent.close();
    _ = try env();
    const proxy = try eval(recordingProxy("{ alpha: true, count: 3, kind: 'a', text: 'x' }"));
    defer ffi.v8_Value_Dispose(proxy);
    const expected = "alpha,clamped,count,enforced,kind,nullable_count,nullable_flag,ratio,single,text,zeta";
    for (0..3) |_| {
        const reset_log = try eval("globalThis.reads.length = 0");
        ffi.v8_Value_Dispose(reset_log);
        var mixed = try conversions.fromV8Value(Mixed, testing.allocator, test_env.?.isolate, test_env.?.context, proxy);
        defer freeMixed(&mixed);
        const reads = try evalString("globalThis.reads.join()");
        defer testing.allocator.free(reads);
        try testing.expectEqualStrings(expected, reads);
        try testing.expectEqual(true, mixed.alpha.?);
        try testing.expectEqual(@as(u32, 3), mixed.count.?);
        try testing.expectEqual(Kind.a, mixed.kind.?);
        try testing.expectEqualStrings("x", mixed.text.?.asSlice());
    }
}

test "node650: generated dictionaries keep their order: EventInit, MutationObserverInit, CustomEventInit (inherited first)" {
    defer test_agent.close();
    const e = try env();
    {
        const proxy = try eval(recordingProxy("{ bubbles: 1, cancelable: '', composed: {} }"));
        defer ffi.v8_Value_Dispose(proxy);
        const init = try conversions.fromV8Value(dictionaries.EventInit, testing.allocator, e.isolate, e.context, proxy);
        try testing.expectEqual(true, init.bubbles.?);
        try testing.expectEqual(false, init.cancelable.?);
        try testing.expectEqual(true, init.composed.?);
        const reads = try evalString("globalThis.reads.join()");
        defer testing.allocator.free(reads);
        try testing.expectEqualStrings("bubbles,cancelable,composed", reads);
    }
    {
        const proxy = try eval(recordingProxy("{ attributes: true, subtree: 0 }"));
        defer ffi.v8_Value_Dispose(proxy);
        const init = try conversions.fromV8Value(dictionaries.MutationObserverInit, testing.allocator, e.isolate, e.context, proxy);
        defer iface.freeConvertedArg(dictionaries.MutationObserverInit, testing.allocator, init);
        try testing.expectEqual(true, init.attributes.?);
        try testing.expectEqual(false, init.subtree.?);
        try testing.expect(init.childList == null);
        const reads = try evalString("globalThis.reads.join()");
        defer testing.allocator.free(reads);
        try testing.expectEqualStrings("attributeFilter,attributeOldValue,attributes,characterData,characterDataOldValue,childList,subtree", reads);
    }
    {
        const proxy = try eval(recordingProxy("{ bubbles: true, detail: 7 }"));
        defer ffi.v8_Value_Dispose(proxy);
        const init = try conversions.fromV8Value(dictionaries.CustomEventInit, testing.allocator, e.isolate, e.context, proxy);
        defer iface.freeConvertedArg(dictionaries.CustomEventInit, testing.allocator, init);
        try testing.expectEqual(true, init.base.bubbles.?);
        try testing.expect(init.detail != null);
        const reads = try evalString("globalThis.reads.join()");
        defer testing.allocator.free(reads);
        try testing.expectEqualStrings("bubbles,cancelable,composed,detail", reads);
    }
}

test "node650: boolean members are ToBoolean, numeric members ToNumber then the member's ConvertToInt or float rule" {
    defer test_agent.close();
    const e = try env();
    const object = try eval("({ alpha: 0, zeta: 'x', count: 2 ** 32 + 5, clamped: 300, enforced: -5, ratio: 1.5, single: 0.1, kind: 'b', text: 'hi', nullable_flag: false, nullable_count: '12' })");
    defer ffi.v8_Value_Dispose(object);
    var mixed = try conversions.fromV8Value(Mixed, testing.allocator, e.isolate, e.context, object);
    defer freeMixed(&mixed);
    try testing.expectEqual(false, mixed.alpha.?);
    try testing.expectEqual(true, mixed.zeta.?);
    try testing.expectEqual(@as(u32, 5), mixed.count.?);
    try testing.expectEqual(@as(u8, 255), mixed.clamped.?);
    try testing.expectEqual(@as(i32, -5), mixed.enforced.?);
    try testing.expectEqual(@as(f64, 1.5), mixed.ratio.?);
    try testing.expectEqual(@as(f32, 0.1), mixed.single.?);
    try testing.expectEqual(Kind.b, mixed.kind.?);
    try testing.expectEqualStrings("hi", mixed.text.?.asSlice());
    try testing.expectEqual(false, mixed.nullable_flag.?);
    try testing.expectEqual(@as(u32, 12), mixed.nullable_count.?);
}

test "node650: a present null is false or 0 for a non-nullable member, null for a nullable one; undefined is not present" {
    defer test_agent.close();
    const e = try env();
    const object = try eval("({ alpha: null, count: null, clamped: null, enforced: null, ratio: null, single: null, nullable_flag: null, nullable_count: null, zeta: undefined })");
    defer ffi.v8_Value_Dispose(object);
    var mixed = try conversions.fromV8Value(Mixed, testing.allocator, e.isolate, e.context, object);
    defer freeMixed(&mixed);
    try testing.expectEqual(false, mixed.alpha.?);
    try testing.expectEqual(@as(u32, 0), mixed.count.?);
    try testing.expectEqual(@as(u8, 0), mixed.clamped.?);
    try testing.expectEqual(@as(i32, 0), mixed.enforced.?);
    try testing.expectEqual(@as(f64, 0), mixed.ratio.?);
    try testing.expectEqual(@as(f32, 0), mixed.single.?);
    try testing.expect(mixed.nullable_flag == null);
    try testing.expect(mixed.nullable_count == null);
    try testing.expect(mixed.zeta == null);
    try testing.expect(mixed.kind == null);
    try testing.expect(mixed.text == null);
}

test "node650: ToNumber's failures: a Symbol or a BigInt is a TypeError, a throwing valueOf ends the conversion with its exception" {
    defer test_agent.close();
    _ = try env();
    {
        const object = try eval("({ count: Symbol() })");
        defer ffi.v8_Value_Dispose(object);
        const outcome = convertCatching(Mixed, object);
        if (outcome.thrown) |thrown| ffi.v8_Value_Dispose(thrown);
        try testing.expectError(error.TypeError, outcome.result);
    }
    {
        const object = try eval("({ count: 1n })");
        defer ffi.v8_Value_Dispose(object);
        const outcome = convertCatching(Mixed, object);
        if (outcome.thrown) |thrown| ffi.v8_Value_Dispose(thrown);
        try testing.expectError(error.TypeError, outcome.result);
    }
    {
        // The member after `count` (`enforced`) is never read.
        const object = try eval(recordingProxy("{ count: { valueOf() { throw new RangeError('boom'); } }, enforced: 1 }"));
        defer ffi.v8_Value_Dispose(object);
        const outcome = convertCatching(Mixed, object);
        try testing.expectError(error.ExceptionPending, outcome.result);
        const thrown = outcome.thrown orelse return error.ExpectedThrow;
        ffi.v8_Value_Dispose(thrown);
        const reads = try evalString("globalThis.reads.join()");
        defer testing.allocator.free(reads);
        try testing.expectEqualStrings("alpha,clamped,count", reads);
    }
    {
        // A getter that throws ends it at its own member.
        const object = try eval("({ alpha: true, get clamped() { throw new Error('getter'); } })");
        defer ffi.v8_Value_Dispose(object);
        const outcome = convertCatching(Mixed, object);
        try testing.expectError(error.ExceptionPending, outcome.result);
        const thrown = outcome.thrown orelse return error.ExpectedThrow;
        ffi.v8_Value_Dispose(thrown);
    }
    {
        // [EnforceRange]: out of range and NaN are TypeErrors; [restricted]
        // double: NaN is a TypeError.
        const object = try eval("({ enforced: 2 ** 40 })");
        defer ffi.v8_Value_Dispose(object);
        const outcome = convertCatching(Mixed, object);
        if (outcome.thrown) |thrown| ffi.v8_Value_Dispose(thrown);
        try testing.expectError(error.TypeError, outcome.result);
        const nan = try eval("({ ratio: NaN })");
        defer ffi.v8_Value_Dispose(nan);
        const nan_outcome = convertCatching(Mixed, nan);
        if (nan_outcome.thrown) |thrown| ffi.v8_Value_Dispose(thrown);
        try testing.expectError(error.TypeError, nan_outcome.result);
    }
}

test "node650: an undefined or null dictionary is every member's default, and a missing required member is a TypeError" {
    defer test_agent.close();
    const e = try env();
    inline for (.{ "undefined", "null" }) |source| {
        const value = try eval(source);
        defer ffi.v8_Value_Dispose(value);
        var mixed = try conversions.fromV8Value(Mixed, testing.allocator, e.isolate, e.context, value);
        defer freeMixed(&mixed);
        inline for (comptime std.meta.fieldNames(Mixed)) |name| {
            try testing.expect(@field(mixed, name) == null);
        }
        const init = try conversions.fromV8Value(dictionaries.CustomEventInit, testing.allocator, e.isolate, e.context, value);
        defer iface.freeConvertedArg(dictionaries.CustomEventInit, testing.allocator, init);
        try testing.expect(init.base.bubbles == null and init.base.cancelable == null and init.base.composed == null);
        try testing.expect(init.detail == null);
        const outcome = convertCatching(WithRequired, value);
        if (outcome.thrown) |thrown| ffi.v8_Value_Dispose(thrown);
        try testing.expectError(error.TypeError, outcome.result);
    }
}

test "node650: a required member that is missing is a TypeError, whatever its type; present, it converts" {
    defer test_agent.close();
    const e = try env();
    inline for (.{ "({})", "({ name: 'n', total: 3 })", "({ name: 'n', must: true })", "({ must: true, total: 3 })", "({ name: 'n', must: true, total: undefined })" }) |source| {
        const object = try eval(source);
        defer ffi.v8_Value_Dispose(object);
        const outcome = convertCatching(WithRequired, object);
        if (outcome.thrown) |thrown| ffi.v8_Value_Dispose(thrown);
        if (outcome.result) |converted| {
            var value = converted;
            value.name.deinit(testing.allocator);
            std.debug.print("{s} converted, a required member missing\n", .{source});
            return error.TestExpectedError;
        } else |err| try testing.expectEqual(error.TypeError, err);
    }
    {
        const object = try eval("({ name: 'n', must: 0, total: '7', flag: null })");
        defer ffi.v8_Value_Dispose(object);
        var converted = try conversions.fromV8Value(WithRequired, testing.allocator, e.isolate, e.context, object);
        defer converted.name.deinit(testing.allocator);
        try testing.expectEqualStrings("n", converted.name.asSlice());
        try testing.expectEqual(false, converted.must);
        try testing.expectEqual(@as(u32, 7), converted.total);
        try testing.expectEqual(false, converted.flag.?);
    }
    {
        // A generated one: PromiseRejectionEventInit's `required Promise<any> promise`.
        const object = try eval("({ bubbles: true })");
        defer ffi.v8_Value_Dispose(object);
        const outcome = convertCatching(dictionaries.PromiseRejectionEventInit, object);
        if (outcome.thrown) |thrown| ffi.v8_Value_Dispose(thrown);
        try testing.expectError(error.TypeError, outcome.result);
    }
}

test "node650: a dictionary's member keys are made once per isolate" {
    defer test_agent.close();
    const e = try env();
    const object = try eval("({ alpha: true, count: 1, kind: 'a', text: 't' })");
    defer ffi.v8_Value_Dispose(object);
    {
        var first = try conversions.fromV8Value(Mixed, testing.allocator, e.isolate, e.context, object);
        freeMixed(&first);
    }
    const after_first = ffi.v8_Debug_DictionaryKeysMade(e.isolate);
    // Eleven members, so at most eleven keys (fewer when another conversion
    // in this isolate made some of them first).
    try testing.expect(after_first <= 11);
    for (0..4) |_| {
        var again = try conversions.fromV8Value(Mixed, testing.allocator, e.isolate, e.context, object);
        freeMixed(&again);
        const event_init = try conversions.fromV8Value(dictionaries.EventInit, testing.allocator, e.isolate, e.context, object);
        _ = event_init;
    }
    const after_event_init = ffi.v8_Debug_DictionaryKeysMade(e.isolate);
    // EventInit's three keys, once; Mixed's none again.
    try testing.expectEqual(after_first + 3, after_event_init);
    // An undefined dictionary makes none.
    const undefined_value = try eval("undefined");
    defer ffi.v8_Value_Dispose(undefined_value);
    const empty = try conversions.fromV8Value(dictionaries.MutationObserverInit, testing.allocator, e.isolate, e.context, undefined_value);
    defer iface.freeConvertedArg(dictionaries.MutationObserverInit, testing.allocator, empty);
    try testing.expectEqual(after_event_init, ffi.v8_Debug_DictionaryKeysMade(e.isolate));
}

/// The adapter's reads of dictionaries while `value` converts to `T`.
fn readsOf(comptime T: type, value: *ffi.Value) !u64 {
    const e = test_env.?;
    const before = ffi.v8_Debug_DictionaryReads(e.isolate);
    const converted = try conversions.fromV8Value(T, testing.allocator, e.isolate, e.context, value);
    defer iface.freeConvertedArg(T, testing.allocator, converted);
    return ffi.v8_Debug_DictionaryReads(e.isolate) - before;
}

test "node650: a dictionary is read in one call, its inherited members with it, and in one more after a member that converts here" {
    defer test_agent.close();
    _ = try env();
    inline for (.{
        // Seven members, one present; every one a boolean but
        // attributeFilter, which is undefined.
        .{ dictionaries.MutationObserverInit, "({ attributes: true })", 1 },
        .{ dictionaries.MutationObserverInit, "({})", 1 },
        // attributeFilter converts here, and the six after it follow.
        .{ dictionaries.MutationObserverInit, "({ attributeFilter: ['a'], attributes: true })", 2 },
        .{ dictionaries.MutationObserverInit, "undefined", 1 },
        .{ dictionaries.MutationObserverInit, "null", 1 },
        // EventInit's three and CustomEventInit's own, from the one object.
        .{ dictionaries.CustomEventInit, "({ bubbles: true, cancelable: false })", 1 },
        .{ dictionaries.CustomEventInit, "({ detail: 1 })", 1 },
        // Numbers are read on past, and so is one that its [EnforceRange] or a restricted double could refuse and does not.
        .{ Mixed, "({ alpha: 1, clamped: 9, count: 2, single: 1, zeta: 0 })", 1 },
        .{ Mixed, "({ enforced: 1 })", 1 },
        .{ Mixed, "({ enforced: 1, ratio: 0.5 })", 1 },
        .{ Mixed, "({ enforced: null, ratio: undefined })", 1 },
    }) |case| {
        const value = try eval(case[1]);
        defer ffi.v8_Value_Dispose(value);
        const reads = readsOf(case[0], value) catch |err| {
            std.debug.print("{s}: {s}\n", .{ case[1], @errorName(err) });
            return err;
        };
        testing.expectEqual(@as(u64, case[2]), reads) catch |err| {
            std.debug.print("{s} took {d} reads\n", .{ case[1], reads });
            return err;
        };
    }
}

test "node650: a member whose conversion fails ends the reads before the next member's Get" {
    defer test_agent.close();
    _ = try env();
    inline for (.{
        // [EnforceRange], out of range: `kind` is never read.
        .{ "{ enforced: 2 ** 40 }", "alpha,clamped,count,enforced" },
        // A restricted double: `single` is never read.
        .{ "{ ratio: Infinity }", "alpha,clamped,count,enforced,kind,nullable_count,nullable_flag,ratio" },
        // An enumeration's TypeError: `nullable_count` is never read.
        .{ "{ kind: 'neither' }", "alpha,clamped,count,enforced,kind" },
        // ToNumber of a Symbol.
        .{ "{ count: Symbol() }", "alpha,clamped,count" },
    }) |case| {
        const object = try eval(comptime recordingProxy(case[0]));
        defer ffi.v8_Value_Dispose(object);
        const outcome = convertCatching(Mixed, object);
        if (outcome.thrown) |thrown| ffi.v8_Value_Dispose(thrown);
        try testing.expectError(error.TypeError, outcome.result);
        const reads = try evalString("globalThis.reads.join()");
        defer testing.allocator.free(reads);
        try testing.expectEqualStrings(case[1], reads);
    }
    // A required member that is undefined: `name`, after `must`, is not read.
    const object = try eval(comptime recordingProxy("{ flag: true, name: 'n' }"));
    defer ffi.v8_Value_Dispose(object);
    const outcome = convertCatching(WithRequired, object);
    if (outcome.thrown) |thrown| ffi.v8_Value_Dispose(thrown);
    try testing.expectError(error.TypeError, outcome.result);
    const reads = try evalString("globalThis.reads.join()");
    defer testing.allocator.free(reads);
    try testing.expectEqualStrings("flag,must", reads);
}

/// The interfaces whose constructor takes (type, optional eventInitDict):
/// more dictionary types than an isolate's table of keys starts with.
const event_interfaces = .{
    "UIEvent",      "MouseEvent",      "KeyboardEvent", "FocusEvent",          "InputEvent",
    "WheelEvent",   "PointerEvent",    "ErrorEvent",    "ProgressEvent",       "MessageEvent",
    "CloseEvent",   "HashChangeEvent", "PopStateEvent", "CompositionEvent",    "AnimationEvent",
    "StorageEvent", "TransitionEvent", "SubmitEvent",   "PageTransitionEvent",
};

/// A native function converting its argument, an object, to each of
/// `event_interfaces`' dictionaries and to MutationObserverInit.
fn convertOthers(info: *const ffi.FunctionCallbackInfo) callconv(.c) void {
    const e = test_env.?;
    const value = info.get(0);
    defer ffi.v8_Value_Dispose(value);
    others_failed = false;
    inline for (event_interfaces) |name| {
        const Init = @FieldType(@typeInfo(@TypeOf(@field(interfaces, name).call_constructor)).@"fn".param_types[2].?, "value");
        if (conversions.fromV8Value(Init, testing.allocator, e.isolate, e.context, value)) |init| {
            iface.freeConvertedArg(Init, testing.allocator, init);
            iface.releaseAnyArgument(Init, init);
        } else |_| others_failed = true;
    }
}
var others_failed = false;

/// `callback` as the global function `name`.
fn install(name: []const u8, callback: ffi.FunctionCallback) !void {
    const e = try env();
    const template = ffi.v8_FunctionTemplate_New(e.isolate, callback, null) orelse return error.TemplateFailed;
    defer ffi.v8_FunctionTemplate_Dispose(template);
    const function = ffi.v8_FunctionTemplate_GetFunction(template, e.context) orelse return error.FunctionFailed;
    defer ffi.v8_Function_Dispose(function);
    const global = ffi.v8_Context_Global(e.context) orelse return error.NoGlobal;
    defer ffi.v8_Object_Dispose(global);
    const key = ffi.v8_String_NewFromUtf8(e.isolate, name.ptr, @intCast(name.len)) orelse return error.StringFailed;
    defer ffi.v8_String_Dispose(key);
    if (!ffi.v8_Object_Set(global, e.context, @ptrCast(key), @ptrCast(function))) return error.SetFailed;
}

test "node650: a getter that converts other dictionaries leaves the keys of the one being read where they are" {
    defer test_agent.close();
    const e = try env();
    try install("convertOthers", convertOthers);
    // The first conversion of all: `count`'s getter makes the keys of
    // nineteen other dictionaries, whose table grows under the read.
    const object = try eval("({ alpha: true, get count() { convertOthers({ bubbles: true }); return 4; }, single: 2, text: { toString() { convertOthers({}); return 'made'; } }, zeta: true })");
    defer ffi.v8_Value_Dispose(object);
    for (0..2) |_| {
        var mixed = try conversions.fromV8Value(Mixed, testing.allocator, e.isolate, e.context, object);
        defer freeMixed(&mixed);
        try testing.expect(!others_failed);
        try testing.expectEqual(true, mixed.alpha.?);
        try testing.expectEqual(@as(u32, 4), mixed.count.?);
        try testing.expectEqual(@as(f32, 2), mixed.single.?);
        try testing.expectEqualStrings("made", mixed.text.?.asSlice());
        try testing.expectEqual(true, mixed.zeta.?);
    }
}

/// What `takesOptions` converted of its call.
var taken: struct { passed: bool = false, failed: bool = false, attributes: ?bool = null, filters: usize = 0, reads: u64 = 0, contexts: bool = false } = .{};

/// A native function converting argument 0 as a binding does an operation's
/// `optional MutationObserverInit`: from the call, with no handle of it.
fn takesOptions(info: *const ffi.FunctionCallbackInfo) callconv(.c) void {
    const e = test_env.?;
    const Options = webidl_opt.Opt(dictionaries.MutationObserverInit);
    var frame = v8.call_frame.CallFrame.init(info, false);
    defer frame.release();
    const before = ffi.v8_Debug_DictionaryReads(e.isolate);
    const options = conversions.dictionaryArgument(Options, null, testing.allocator, e.isolate, &frame, info, 0) catch {
        taken = .{ .failed = true };
        return;
    };
    defer iface.freeConvertedArg(Options, testing.allocator, options);
    taken = .{
        .passed = options.wasPassed(),
        .attributes = if (options.wasPassed()) options.getValue().attributes else null,
        .filters = if (options.wasPassed()) (if (options.getValue().attributeFilter) |filter| filter.len else 0) else 0,
        .reads = ffi.v8_Debug_DictionaryReads(e.isolate) - before,
        .contexts = frame.current != null,
    };
}

test "node650: a dictionary argument is read from the call: undefined is not passed, null is empty, a primitive a TypeError" {
    defer test_agent.close();
    _ = try env();
    try install("takesOptions", takesOptions);
    const Taken = @TypeOf(taken);
    inline for (.{
        .{ "takesOptions({ attributes: true })", Taken{ .passed = true, .attributes = true, .reads = 1 } },
        // The filter's conversion asks for the context, and the six after it
        // for a second read.
        .{ "takesOptions({ attributes: 0, attributeFilter: ['a', 'b'] })", Taken{ .passed = true, .attributes = false, .filters = 2, .reads = 2, .contexts = true } },
        .{ "takesOptions(undefined)", Taken{ .reads = 1 } },
        .{ "takesOptions()", Taken{ .reads = 1 } },
        .{ "takesOptions(null)", Taken{ .passed = true, .reads = 1 } },
        .{ "takesOptions(3)", Taken{ .failed = true } },
        .{ "takesOptions('options')", Taken{ .failed = true } },
    }) |case| {
        ffi.v8_Value_Dispose(try eval(case[0]));
        testing.expectEqual(case[1], taken) catch |err| {
            std.debug.print("{s}\n", .{case[0]});
            return err;
        };
    }
}

/// What `takesPlain` made of its call: null, or the members of what it was given.
var plain: ?struct { closed: bool, manual: ?bool, focus: ?bool, clonable: ?bool } = null;

/// A native function whose argument 0 is a ShadowRootInit, for a caller that asks another way when it is told nothing.
fn takesPlain(info: *const ffi.FunctionCallbackInfo) callconv(.c) void {
    var reads: conversions.PlainReads(dictionaries.ShadowRootInit) = undefined;
    const init = conversions.plainDictionaryArgument(dictionaries.ShadowRootInit, info, 0, &reads) orelse {
        plain = null;
        return;
    };
    plain = .{
        .closed = init.mode == ._closed_,
        .manual = if (init.slotAssignment) |given| given == ._manual_ else null,
        .focus = init.delegatesFocus,
        .clonable = init.clonable,
    };
}

test "node650: a plain options object is read from the call with its enumerations, and what may be refused is told nothing of" {
    defer test_agent.close();
    _ = try env();
    try install("takesPlain", takesPlain);
    const Plain = std.meta.Child(@TypeOf(plain));
    inline for (.{
        .{ "({ mode: 'open' })", Plain{ .closed = false, .manual = null, .focus = null, .clonable = null } },
        .{ "({ mode: 'closed', delegatesFocus: 1 })", Plain{ .closed = true, .manual = null, .focus = true, .clonable = null } },
        .{ "({ slotAssignment: 'manual', clonable: false, mode: 'open' })", Plain{ .closed = false, .manual = true, .focus = null, .clonable = false } },
        .{ "({ mode: JSON.parse('\"closed\"'), slotAssignment: 'named', serializable: '' })", Plain{ .closed = true, .manual = false, .focus = null, .clonable = null } },
        .{ "({ mode: 'open', slotAssignment: undefined, customElementRegistry: undefined, else: 5 })", Plain{ .closed = false, .manual = null, .focus = null, .clonable = null } },
        // The general conversion's: it throws, or takes an interface.
        .{ "({})", null },
        .{ "({ mode: undefined })", null },
        .{ "({ mode: null })", null },
        .{ "({ mode: 'Open' })", null },
        .{ "({ mode: 'opened' })", null },
        .{ "({ mode: '' })", null },
        .{ "({ mode: 'open\u{2028}' })", null },
        .{ "({ mode: 1 })", null },
        .{ "({ mode: true })", null },
        .{ "({ mode: { toString() { globalThis.ran = true; return 'open'; } } })", null },
        .{ "({ get mode() { globalThis.ran = true; return 'open'; } })", null },
        .{ "({ mode: 'open', slotAssignment: 'none' })", null },
        .{ "({ mode: 'open', slotAssignment: null })", null },
        .{ "({ mode: 'open', customElementRegistry: null })", null },
        .{ "({ mode: 'open', customElementRegistry: {} })", null },
        .{ "undefined", null },
        .{ "null", null },
        .{ "'open'", null },
    }) |case| {
        // A type of so few members learns an object's shape at its second sight.
        ffi.v8_Value_Dispose(try eval("(() => { const make = () => (" ++ case[0] ++ "); for (let i = 0; i < 4; i++) takesPlain(make()); })()"));
        testing.expectEqual(@as(?Plain, case[1]), plain) catch |err| {
            std.debug.print("{s}\n", .{case[0]});
            return err;
        };
    }
    const ran = try evalString("String(globalThis.ran)");
    defer testing.allocator.free(ran);
    try testing.expectEqualStrings("undefined", ran);
}

test "node650: the bridge's dictionary structs are the binding's" {
    var layout: [9]usize = undefined;
    ffi.v8_Dictionary_Layout(&layout);
    try testing.expectEqual([9]usize{
        @sizeOf(ffi.DictionaryMember),
        @offsetOf(ffi.DictionaryMember, "length"),
        @offsetOf(ffi.DictionaryMember, "kind"),
        @offsetOf(ffi.DictionaryMember, "last"),
        @offsetOf(ffi.DictionaryMember, "required"),
        @sizeOf(ffi.Dictionary),
        @sizeOf(ffi.MemberRead),
        @offsetOf(ffi.MemberRead, "state"),
        @offsetOf(ffi.DictionaryMember, "quiet"),
    }, layout);
}
