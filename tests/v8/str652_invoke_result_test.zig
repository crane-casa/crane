//! engine.invokeCallbackFunctionToResult (lane str652, GitHub #652): a
//! callback whose return type is a promise, for a caller that only waits for
//! that promise. Null is a promise resolved with a value that is no object,
//! never made; anything else is the promise of the callback's own realm
//! (WebIDL 3.2.24), and the callback runs once whatever becomes of its result.
//!
//! Every case runs twice: by the one call into V8, and - an isolated world
//! turns that off - as invokeCallbackFunctionToPromise is run.

const std = @import("std");
const builtin = @import("builtin");
const testing = std.testing;
const runtime = @import("runtime");
const engine = @import("engine");
const v8 = @import("v8");
const ffi = v8.ffi;
const fixture = @import("evt657_page.zig");

/// A page, its agent's abort at hand for script (`abortAgent()`).
const Page = struct {
    page: fixture.Page,
    abort: runtime.BuiltinFunction,

    const Path = enum { one_call, generic };

    fn open(self: *Page, path: Path) !void {
        self.page = try fixture.Page.make();
        errdefer self.page.end();
        self.abort = .{ .steps = abortSteps, .data = self.page.agent };
        try engine.defineBuiltinFunction(self.page.realm, "abortAgent", 0, &self.abort);
        if (path == .generic) _ = try self.page.world(1);
    }

    fn abortSteps(data: ?*anyopaque, _: []const runtime.JSValue) runtime.EngineError!runtime.JSValue {
        engine.abortRunningScript(@ptrCast(@alignCast(data.?)));
        return .undefined;
    }

    fn oneCalls(self: *Page) !u64 {
        return (try self.page.record()).read_path_counts.callback_one_call_invokes;
    }

    /// `globalThis[name]` of `realm` invoked with `this_arg` and `args`, where
    /// the caller is in the page's realm.
    fn invoke(self: *Page, realm: runtime.Context, name: []const u8, this_arg: engine.CallbackThis, args: anytype) !?engine.Owned {
        const function = try fixture.global(realm, name);
        defer ffi.v8_Global_Dispose(function);
        const callback: engine.CallbackFunction = .{ .function = owned(function), .context = self.page.realm };
        return engine.invokeCallbackFunctionToResult("Str652", self.page.realm, &callback, this_arg, args);
    }
};

fn owned(value: *ffi.Value) engine.Owned {
    return .{ .value = runtime.JSValue.fromHandle(@ptrCast(value)) };
}

/// V8's PromiseState of `promise`.
const State = enum(c_int) { pending = 0, fulfilled = 1, rejected = 2 };

fn stateOf(promise: engine.Owned) State {
    return @fromBackingInt(@intCast(ffi.v8_Promise_State(@ptrCast(@alignCast(promise.value.handle.ptr)))));
}

/// Script every case starts with: how often `f` ran and `then` was read.
const counted = "globalThis.runs = 0; globalThis.gets = 0; globalThis.f = function () { runs++; ";

test "null for a result that is no object, a promise for an object or a throw, and one run for each" {
    const Kind = struct { returns: []const u8, state: ?State, gets: u8 = 0 };
    const kinds = [_]Kind{
        .{ .returns = "", .state = null },
        .{ .returns = "return null", .state = null },
        .{ .returns = "return 1", .state = null },
        .{ .returns = "return 'x'", .state = null },
        .{ .returns = "return true", .state = null },
        .{ .returns = "return Symbol()", .state = null },
        .{ .returns = "return 10n", .state = null },
        .{ .returns = "return {}", .state = .fulfilled },
        .{ .returns = "return () => {}", .state = .fulfilled },
        // Adopted: its own turns come first.
        .{ .returns = "return Promise.resolve(1)", .state = .pending },
        .{ .returns = "return { get then() { gets++; } }", .state = .fulfilled, .gets = 1 },
        .{ .returns = "return { get then() { gets++; throw 'x'; } }", .state = .rejected, .gets = 1 },
        .{ .returns = "return { get then() { gets++; return () => {}; } }", .state = .pending, .gets = 1 },
        .{ .returns = "throw 'x'", .state = .rejected },
        .{ .returns = "throw undefined", .state = .rejected },
    };
    for ([_]Page.Path{ .one_call, .generic }) |path| {
        var p: Page = undefined;
        try p.open(path);
        defer p.page.end();
        const before = try p.oneCalls();
        for (kinds) |kind| {
            errdefer std.debug.print("{s}: {s}\n", .{ @tagName(path), kind.returns });
            var source: [300]u8 = undefined;
            try fixture.ok(p.page.realm, try std.fmt.bufPrint(&source, "{s}{s} }}; 'ok'", .{ counted, kind.returns }));
            const made = try p.invoke(p.page.realm, "f", .undefined, .{});
            defer if (made) |promise| promise.release();
            try testing.expectEqual(kind.state, if (made) |promise| stateOf(promise) else null);
            try fixture.expect(p.page.realm, "`${runs} ${gets}`", if (kind.gets == 1) "1 1" else "1 0");
        }
        if (comptime builtin.mode == .debug) try testing.expectEqual(@as(u64, if (path == .one_call) kinds.len else 0), try p.oneCalls() - before);
        // Not callable: "a promise resolved with undefined" (3.12 step 4).
        try fixture.ok(p.page.realm, "globalThis.f = {}; 'ok'");
        try testing.expectEqual(null, try p.invoke(p.page.realm, "f", .undefined, .{}));
    }
}

test "the promise is the callback's realm's, settled with what it returned or threw" {
    for ([_]Page.Path{ .one_call, .generic }) |path| {
        var p: Page = undefined;
        try p.open(path);
        defer p.page.end();
        const frame = try p.page.frameRealm();
        try fixture.ok(frame,
            \\globalThis.value = {};
            \\globalThis.returns = () => value;
            \\globalThis.throws = () => { throw value; };
            \\globalThis.log = [];
            \\'ok'
        );
        for ([_][]const u8{ "returns", "throws" }) |name| {
            const promise = try p.invoke(frame, name, .undefined, .{}) orelse return error.NoPromise;
            defer promise.release();
            try fixture.setGlobal(frame, "made", @ptrCast(@alignCast(promise.value.handle.ptr)));
            try fixture.expect(frame,
                \\made.then((v) => log.push('returned ' + (v === value)), (e) => log.push('threw ' + (e === value)));
                \\String(Object.getPrototypeOf(made) === Promise.prototype)
            , "true");
        }
        try engine.performMicrotaskCheckpoint(p.page.agent);
        try fixture.expect(frame, "log.join()", "returned true,threw true");
    }
}

test "this and the arguments are the caller's own: an object by its handle, a primitive, a platform object, and nothing for one not passed" {
    for ([_]Page.Path{ .one_call, .generic }) |path| {
        var p: Page = undefined;
        try p.open(path);
        defer p.page.end();
        const realm = p.page.realm;
        try fixture.ok(realm,
            \\'use strict';
            \\globalThis.source = {}; globalThis.chunk = {}; globalThis.log = [];
            \\globalThis.f = function () { 'use strict'; return function (...args) {
            \\  log.push([this === source ? 'source' : String(this), ...args.map((a) => a === chunk ? 'chunk' : a === document ? 'document' : typeof a + ' ' + a)].join(' '));
            \\}; }();
            \\'ok'
        );
        const source = try fixture.global(realm, "source");
        defer ffi.v8_Global_Dispose(source);
        const chunk = try fixture.global(realm, "chunk");
        defer ffi.v8_Global_Dispose(chunk);
        const document = try fixture.platformObject(realm, "document");
        const this_arg: engine.CallbackThis = .{ .value = owned(source).value };
        // The shape of a stream's controller argument (typedefs.ReadableStreamController, no module of this test's).
        const Controller = union(enum) { readable_stream_default_controller: *runtime.Instance, readable_byte_stream_controller: *runtime.Instance };
        const controller: Controller = .{ .readable_stream_default_controller = document };
        const Any = @import("webidl").Opt(runtime.JSValue);
        const before = try p.oneCalls();
        try testing.expectEqual(null, try p.invoke(realm, "f", this_arg, .{ owned(chunk).value, document }));
        try testing.expectEqual(null, try p.invoke(realm, "f", this_arg, .{controller}));
        try testing.expectEqual(null, try p.invoke(realm, "f", .undefined, .{ runtime.JSValue{ .number = 7 }, controller }));
        try testing.expectEqual(null, try p.invoke(realm, "f", .undefined, .{runtime.JSValue.fromStringRef("text")}));
        try testing.expectEqual(null, try p.invoke(realm, "f", .undefined, .{Any.passed(.undefined)}));
        try testing.expectEqual(null, try p.invoke(realm, "f", .undefined, .{Any.notPassed()}));
        if (comptime builtin.mode == .debug) try testing.expectEqual(@as(u64, if (path == .one_call) 6 else 0), try p.oneCalls() - before);
        // The caller's handles are still its own.
        try testing.expect(!ffi.v8_Global_IsEmpty(source) and !ffi.v8_Global_IsEmpty(chunk));
        try fixture.expect(realm, "log.join('; ')", "source chunk document; source document; undefined number 7 document; undefined string text; undefined undefined undefined; undefined");
    }
}

/// The holder of a stream's algorithms: the function, its `this` and the
/// chunk, each by a handle that the call must not need once script runs.
const Holder = struct {
    agent: *engine.Agent,
    held: [3]?*ffi.Value = @splat(null),

    fn end(self: *Holder) void {
        for (&self.held) |*value| if (value.*) |v| {
            ffi.v8_Global_Dispose(v);
            value.* = null;
        };
    }

    fn steps(data: ?*anyopaque, _: []const runtime.JSValue) runtime.EngineError!runtime.JSValue {
        const self: *Holder = @ptrCast(@alignCast(data.?));
        self.end();
        ffi.v8_Isolate_RequestGarbageCollection(@ptrCast(@alignCast(self.agent)));
        return .undefined;
    }
};

test "a function whose call ends the holder of its own algorithms goes on, and its result still counts" {
    for ([_]Page.Path{ .one_call, .generic }) |path| {
        var p: Page = undefined;
        try p.open(path);
        defer p.page.end();
        const realm = p.page.realm;
        var holder: Holder = .{ .agent = p.page.agent };
        defer holder.end();
        const end_holder: runtime.BuiltinFunction = .{ .steps = Holder.steps, .data = &holder };
        try engine.defineBuiltinFunction(realm, "endHolder", 0, &end_holder);
        try fixture.ok(realm,
            \\globalThis.log = [];
            \\globalThis.f = function (chunk) { delete globalThis.f; endHolder(); log.push(this.name, chunk.name); return { name: 'result' }; };
            \\globalThis.source = { name: 'source' }; globalThis.chunk = { name: 'chunk' };
            \\'ok'
        );
        for ([_][]const u8{ "f", "source", "chunk" }, &holder.held) |name, *value| value.* = try fixture.global(realm, name);
        try fixture.ok(realm, "delete globalThis.source; delete globalThis.chunk; 'ok'");
        const callback: engine.CallbackFunction = .{ .function = owned(holder.held[0].?), .context = realm };
        const promise = try engine.invokeCallbackFunctionToResult("Str652", realm, &callback, .{ .value = owned(holder.held[1].?).value }, .{owned(holder.held[2].?).value}) orelse return error.NoPromise;
        defer promise.release();
        try testing.expectEqual(State.fulfilled, stateOf(promise));
        try fixture.setGlobal(realm, "made", @ptrCast(@alignCast(promise.value.handle.ptr)));
        try fixture.ok(realm, "made.then((v) => log.push(v.name)); 'ok'");
        try engine.performMicrotaskCheckpoint(p.page.agent);
        try fixture.expect(realm, "log.join()", "source,chunk,result");
    }
}

test "a function whose result cannot be used has run once, and is not run again" {
    for ([_]Page.Path{ .one_call, .generic }) |path| {
        var p: Page = undefined;
        try p.open(path);
        defer p.page.end();
        const realm = p.page.realm;
        // The host aborts the script that resolving the promise runs, and the
        // function itself.
        for ([_][]const u8{ "return { get then() { abortAgent(); for (;;) {} } }", "abortAgent(); for (;;) {}" }) |body| {
            errdefer std.debug.print("{s}: {s}\n", .{ @tagName(path), body });
            var source: [300]u8 = undefined;
            try fixture.ok(realm, try std.fmt.bufPrint(&source, "{s}{s} }}; 'ok'", .{ counted, body }));
            try testing.expectError(error.ScriptAborted, p.invoke(realm, "f", .undefined, .{}));
            engine.resumeScripts(p.page.agent);
            try fixture.expect(realm, "String(runs)", "1");
        }
    }
}
