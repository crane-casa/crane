//! A dictionary with a callback function member and an `any` member between
//! two others is read in one call into the adapter (lane str652, GitHub #652
//! and #777, on lane node650's reader).
//!
//! WebIDL 3.2.18 step 4 reads the next member once this one has converted. A
//! callback function's conversion asks only whether the value is callable
//! (3.2.19 step 1), and an `any`'s asks nothing (3.2.1), so neither runs
//! script and the read goes on past both - but a value that is no function
//! ends it there, before the next member's getter. Streams' three objects are
//! almost all functions: read one call a member, a `new ReadableStream({
//! start, pull, cancel })` took six.
//!
//! The dictionary here is the test's own, no stream's.

const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const engine = @import("engine");
const v8 = @import("v8");
const ffi = v8.ffi;
const conversions = v8.conversions;
const iface = v8.interface_mod;
const rounds_lib = @import("handle_rounds.zig");

/// As codegen writes a dictionary: read `alpha, callback, detail, limit,
/// text, zeta`.
const Between = struct {
    pub const webidl_dictionary = true;
    zeta: ?bool = null,
    text: ?runtime.DOMString = null,
    detail: ?runtime.JSValue = null,
    limit: ?u32 = null,
    callback: ?runtime.BorrowedCallbackFunction = null,
    alpha: ?bool = null,

    pub const any_members = .{"detail"};
    pub const enforce_range_members = .{"limit"};
};

const helpers =
    \\globalThis.Throw = class { constructor(error) { this.error = error; } };
    \\globalThis.reads = [];
    \\globalThis.recorded = (members) => new Proxy(members, { get(target, key) {
    \\  reads.push(String(key));
    \\  const value = target[key];
    \\  if (value instanceof Throw) throw value.error;
    \\  return value;
    \\} });
    \\'ok'
;

const Reports = struct {
    fn report(_: ?*anyopaque, info: *const engine.ErrorInfo) void {
        std.debug.print("reported: {s}\n", .{info.message});
    }
};

const Env = struct {
    page: rounds_lib.Page,

    fn start(self: *Env) !void {
        try self.page.start("https://str652.test");
        errdefer self.page.end();
        try rounds_lib.expectEval(self.page.realm, helpers, "ok");
    }

    fn end(self: *Env) void {
        self.page.end();
    }

    /// `source`'s value, OWNED.
    fn eval(self: *Env, source: []const u8) !engine.Owned {
        return engine.evaluateClassicScript(self.page.realm, .{ .utf8 = source }, "", null, .{ .report = Reports.report });
    }

    fn expectReads(self: *Env, expected: []const u8) !void {
        const got = try rounds_lib.evalOwned(self.page.realm, "String(reads.splice(0))");
        defer testing.allocator.free(got);
        try testing.expectEqualStrings(expected, got);
    }
};

/// What a conversion of `value` to Between gave: the dictionary (OWNED:
/// `free`), or the error, with what was thrown when it is pending.
const Outcome = struct {
    result: anyerror!Between = error.NotRun,
    thrown: ?*ffi.Value = null,
    /// The adapter's reads it took.
    calls: u64 = 0,

    fn free(self: *Outcome) void {
        if (self.thrown) |thrown| ffi.v8_Value_Dispose(thrown);
        if (self.result) |dictionary| iface.freeConvertedArg(Between, testing.allocator, dictionary) else |_| {}
    }
};

fn convert(env: *Env, value: runtime.JSValue) Outcome {
    const Body = struct {
        env: *Env,
        value: runtime.JSValue,
        outcome: Outcome = .{},

        fn run(data: ?*anyopaque) callconv(.c) void {
            const self: *@This() = @ptrCast(@alignCast(data.?));
            const realm = self.env.page.realm;
            self.outcome.result = conversions.fromV8Value(
                Between,
                testing.allocator,
                self.env.page.isolate(),
                realm.getEngineContextAs(ffi.Context).?,
                @ptrCast(@alignCast(self.value.handle.ptr)),
            );
        }
    };
    const isolate = env.page.isolate();
    const before = ffi.v8_Debug_DictionaryReads(isolate);
    var body: Body = .{ .env = env, .value = value };
    var thrown: ?*ffi.Value = null;
    _ = ffi.v8_RunCatching(isolate, Body.run, &body, &thrown);
    body.outcome.thrown = thrown;
    body.outcome.calls = ffi.v8_Debug_DictionaryReads(isolate) - before;
    return body.outcome;
}

test "a callback function and an any member are read on past, in one call" {
    var env: Env = undefined;
    try env.start();
    defer env.end();
    inline for (.{
        .{ "recorded({ alpha: 1, callback() {}, detail: {}, zeta: 0 })", 1 },
        .{ "recorded({ callback: class {}, detail: null })", 1 },
        .{ "recorded({ callback: new Proxy(function () {}, {}), detail: 'text', zeta: 1 })", 1 },
        // A string is converted here, and `zeta` read after it.
        .{ "recorded({ alpha: 1, callback() {}, detail: 7, text: 'x', zeta: 1 })", 2 },
        // As [EnforceRange]'s number, which can still be refused.
        .{ "recorded({ callback() {}, detail: 7, limit: 3 })", 2 },
    }) |case| {
        const object = try env.eval(case[0]);
        defer object.release();
        var outcome = convert(&env, object.borrow());
        defer outcome.free();
        const dictionary = try outcome.result;
        try testing.expect(dictionary.callback != null);
        try testing.expect(dictionary.detail != null);
        try env.expectReads("alpha,callback,detail,limit,text,zeta");
        testing.expectEqual(@as(u64, case[1]), outcome.calls) catch |err| {
            std.debug.print("{s} took {d} reads\n", .{ case[0], outcome.calls });
            return err;
        };
    }
}

test "the members around them keep their values, and the callback is the object's own function" {
    var env: Env = undefined;
    try env.start();
    defer env.end();
    const object = try env.eval("globalThis.given = { alpha: 1, callback() {}, detail: { a: 1 }, limit: '4', text: 9, zeta: '' }; recorded(given)");
    defer object.release();
    var outcome = convert(&env, object.borrow());
    defer outcome.free();
    const dictionary = try outcome.result;
    try testing.expectEqual(true, dictionary.alpha.?);
    try testing.expectEqual(@as(u32, 4), dictionary.limit.?);
    try testing.expectEqualStrings("9", dictionary.text.?.asSlice());
    try testing.expectEqual(false, dictionary.zeta.?);
    const callback = try env.eval("given.callback");
    defer callback.release();
    const detail = try env.eval("given.detail");
    defer detail.release();
    try testing.expect(engine.sameValue(env.page.realm, callback.borrow(), dictionary.callback.?.function));
    try testing.expect(engine.sameValue(env.page.realm, detail.borrow(), dictionary.detail.?));
}

test "a member that fails is the last one read, and what was read before it is let go" {
    var env: Env = undefined;
    try env.start();
    defer env.end();
    const Case = struct { source: []const u8, reads: []const u8, err: anyerror };
    const cases = [_]Case{
        // No function: null too, for a callback type that is not nullable.
        .{ .source = "recorded({ callback: {}, detail: 1 })", .reads = "alpha,callback", .err = error.TypeError },
        .{ .source = "recorded({ callback: null, detail: 1 })", .reads = "alpha,callback", .err = error.TypeError },
        .{ .source = "recorded({ callback: 'x', detail: new Throw(new URIError()) })", .reads = "alpha,callback", .err = error.TypeError },
        .{ .source = "recorded({ callback: new Throw(new URIError()), detail: 1 })", .reads = "alpha,callback", .err = error.ExceptionPending },
        .{ .source = "recorded({ callback() {}, detail: new Throw(new URIError()), zeta: 1 })", .reads = "alpha,callback,detail", .err = error.ExceptionPending },
        .{ .source = "recorded({ callback() {}, detail: {}, limit: -1, zeta: 1 })", .reads = "alpha,callback,detail,limit", .err = error.TypeError },
        .{ .source = "recorded({ callback() {}, detail: 'owned text', text: { toString() { throw new URIError(); } } })", .reads = "alpha,callback,detail,limit,text", .err = error.ExceptionPending },
        .{ .source = "recorded({ callback() {}, detail: 'owned text', text: 'x', zeta: new Throw(new URIError()) })", .reads = "alpha,callback,detail,limit,text,zeta", .err = error.ExceptionPending },
    };
    for (cases) |case| {
        const object = try env.eval(case.source);
        defer object.release();
        for (0..2) |_| {
            var outcome = convert(&env, object.borrow());
            defer outcome.free();
            testing.expectError(case.err, outcome.result) catch |err| {
                std.debug.print("{s}\n", .{case.source});
                return err;
            };
            try testing.expectEqual(case.err == error.ExceptionPending, outcome.thrown != null);
            try env.expectReads(case.reads);
        }
        // The handles it made are gone with it: 32 conversions that each kept
        // one would keep 32 more of them. V8 makes a handle of its own now and
        // then - the page's getter ran often enough to be compiled.
        const isolate = env.page.isolate();
        const before = ffi.v8_Isolate_GetGlobalHandleBytes(isolate);
        for (0..32) |_| {
            var outcome = convert(&env, object.borrow());
            outcome.free();
        }
        const after = ffi.v8_Isolate_GetGlobalHandleBytes(isolate);
        if (after >= before + 32 * @sizeOf(usize)) {
            std.debug.print("{s}: {d} bytes of handles, {d} after 32 conversions\n", .{ case.source, before, after });
            return error.HandlesKept;
        }
        try rounds_lib.expectEval(env.page.realm, "reads.length = 0; 'ok'", "ok");
    }
}

/// engine.convertFromJS inside a completion: how `value` converts to Between
/// for an algorithm that converts it in its prose.
const Prose = struct {
    realm: runtime.Context,
    value: runtime.JSValue,
    converted: ?engine.Converted(Between) = null,

    fn run(data: ?*anyopaque) engine.Error!void {
        const self: *Prose = @ptrCast(@alignCast(data.?));
        self.converted = try engine.convertFromJS(Between, self.realm, self.value, testing.allocator);
    }
};

test "engine.convertFromJS: a dictionary for an algorithm's prose, and its TypeError pending" {
    var env: Env = undefined;
    try env.start();
    defer env.end();
    const realm = env.page.realm;
    // Undefined and null are a dictionary with no member.
    for ([_]runtime.JSValue{ .jsUndefined, .jsNull }) |value| {
        const converted = try engine.convertFromJS(Between, realm, value, testing.allocator);
        defer converted.release(testing.allocator);
        inline for (comptime std.meta.fieldNames(Between)) |name| try testing.expect(@field(converted.value, name) == null);
    }
    // A primitive is no dictionary, and neither is a member that is no function.
    const is_type_error = try env.eval("(e) => e instanceof TypeError && e.constructor === TypeError");
    defer is_type_error.release();
    for ([_][]const u8{ "5", "'text'", "Symbol()", "({ callback: 1 })" }) |source| {
        const value = try env.eval(source);
        defer value.release();
        var prose: Prose = .{ .realm = realm, .value = value.borrow() };
        const thrown = (try engine.completionOf(realm, Prose.run, &prose)) orelse {
            prose.converted.?.release(testing.allocator);
            return error.ExpectedThrow;
        };
        defer thrown.release();
        const answer = try engine.invokeCallbackFunction(realm, "", &.{ .function = is_type_error, .context = null }, .undefined, &.{thrown.borrow()}, .rethrow);
        switch (answer) {
            .normal => |said| {
                defer said.release();
                try testing.expect(engine.toBoolean(realm, said.borrow()));
            },
            .throw => |t| {
                t.release();
                return error.UnexpectedThrow;
            },
        }
    }
}

test "engine.convertFromJS: a member taken out of the dictionary outlives it" {
    var env: Env = undefined;
    try env.start();
    defer env.end();
    const realm = env.page.realm;
    const isolate = env.page.isolate();
    const object = try env.eval("({ callback() {}, detail: {}, text: 'x' })");
    defer object.release();
    const before = ffi.v8_Isolate_GetGlobalHandleBytes(isolate);
    for (0..8) |_| {
        var converted = try engine.convertFromJS(Between, realm, object.borrow(), testing.allocator);
        const taken: engine.Owned = .{ .value = converted.value.callback.?.function };
        converted.value.callback = null;
        converted.release(testing.allocator);
        defer taken.release();
        try testing.expect(engine.isCallable(realm, taken.borrow()));
    }
    try testing.expectEqual(before, ffi.v8_Isolate_GetGlobalHandleBytes(isolate));
}
