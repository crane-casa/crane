//! Lane evt657 round 10 (GitHub #662, #653): "invoke a callback function"
//! (WebIDL 3.12) for a callback its caller knows - a script function of a
//! realm named by it, called on an object whose wrapper the caller keeps
//! (engine.CallbackFunction.script_function, .this_rooted): a custom element
//! reaction, a mutation observer. It takes the call a listener of a script's
//! own dispatch takes (protocol_callbacks.callKnownFunction).
//!
//! What the caller says is a promise about the function, never a wish about
//! the call: each test here runs once with the promise and once without, and
//! must answer the same - `this`, the exception and its place, the relevant
//! realm, the incumbent, when the microtasks run. Debug builds count which of
//! the two calls was made (ReadPathCounts.callback_known_calls).

const std = @import("std");
const builtin = @import("builtin");
const testing = std.testing;
const runtime = @import("runtime");
const engine = @import("engine");
const v8 = @import("v8");
const ffi = v8.ffi;
const fixture = @import("evt657_page.zig");

/// `invoke(el, f)`, `incumbent()` and `abort()` of the page: a native
/// operation that invokes the callback function `f` with « » and `el` as its
/// this, as "invoke custom element reactions" does.
const Natives = struct {
    page: *fixture.Page,
    /// Whether `invoke` says what it knows of the function.
    known: bool,
    frame: ?runtime.Context = null,
    invoke: runtime.BuiltinFunction = undefined,
    incumbent: runtime.BuiltinFunction = undefined,
    abort: runtime.BuiltinFunction = undefined,
    /// What the calls reported or threw, a line each.
    told: std.ArrayList(u8) = .empty,

    fn define(self: *Natives) !void {
        self.invoke = .{ .steps = invokeSteps, .data = self };
        self.incumbent = .{ .steps = incumbentSteps, .data = self };
        self.abort = .{ .steps = abortSteps, .data = self };
        try engine.defineBuiltinFunction(self.page.realm, "invoke", 2, &self.invoke);
        try engine.defineBuiltinFunction(self.page.realm, "incumbent", 0, &self.incumbent);
        try engine.defineBuiltinFunction(self.page.realm, "abort", 0, &self.abort);
    }

    fn deinit(self: *Natives) void {
        self.told.deinit(testing.allocator);
    }

    fn nameOf(self: *const Natives, realm: ?runtime.Context) []const u8 {
        const r = realm orelse return "none";
        if (r == self.page.realm) return "page";
        return if (self.frame != null and r == self.frame.?) "frame" else "another";
    }

    fn report(host: ?*anyopaque, info: *const engine.ErrorInfo) void {
        const self: *Natives = @ptrCast(@alignCast(host.?));
        self.told.print(testing.allocator, "{s} at {s}:{d}:{d} in {s}\n", .{ info.message, info.filename, info.lineno, info.colno, self.nameOf(info.realm) }) catch {};
    }

    fn call(self: *Natives, this: *runtime.Instance, function: runtime.JSValue) !void {
        const held = try engine.retainValue(self.page.realm, function);
        defer held.release();
        var callback: engine.CallbackFunction = .{ .function = held, .context = engine.incumbentRealm() };
        if (self.known) {
            callback.realm = engine.functionRealm(function);
            callback.script_function = callback.realm != null and engine.isScriptFunction(function);
            // The test's script has it, or passes it.
            callback.this_rooted = true;
        }
        const returned = try engine.invokeCallbackFunctionAs(void, .{ .identifier = "Reaction" }, self.page.realm, &callback, .{ .value = .{ .instance = this } }, .{}, .{ .report = .{ .report = report, .host = self } }, testing.allocator);
        switch (returned) {
            .normal => |answer| answer.release(testing.allocator),
            .throw => |thrown| {
                thrown.release();
                self.told.appendSlice(testing.allocator, "thrown\n") catch {};
            },
        }
    }

    fn invokeSteps(data: ?*anyopaque, args: []const runtime.JSValue) runtime.EngineError!runtime.JSValue {
        const self: *Natives = @ptrCast(@alignCast(data.?));
        const this = engine.convertToPlatformObject(self.page.realm, args[0]) orelse return error.OperationFailed;
        self.call(this, args[1]) catch |err| {
            self.told.print(testing.allocator, "error {t}\n", .{err}) catch {};
        };
        return .undefined;
    }

    fn incumbentSteps(data: ?*anyopaque, _: []const runtime.JSValue) runtime.EngineError!runtime.JSValue {
        const self: *Natives = @ptrCast(@alignCast(data.?));
        self.told.print(testing.allocator, "incumbent {s}\n", .{self.nameOf(engine.incumbentRealm())}) catch {};
        return .undefined;
    }

    fn abortSteps(data: ?*anyopaque, _: []const runtime.JSValue) runtime.EngineError!runtime.JSValue {
        const self: *Natives = @ptrCast(@alignCast(data.?));
        engine.abortRunningScript(self.page.agent);
        return .undefined;
    }

    fn knownCalls(self: *Natives) !u64 {
        if (builtin.mode != .debug) return 0;
        return (try self.page.record()).read_path_counts.callback_known_calls;
    }
};

const Case = struct {
    /// Run in the page's realm; its completion value as a string is `answer`.
    source: []const u8,
    answer: []const u8,
    /// What the calls reported, what `incumbent()` saw.
    told: []const u8 = "",
    /// How many of the calls the short one makes when the caller promises.
    short: u64,
    /// Run in a same-origin frame's realm before it; its `shared` is then the
    /// page's `shared`.
    frame: ?[]const u8 = null,
};

/// `case`, with the promise and without it: the same answer.
fn bothWays(case: Case) !void {
    for ([_]bool{ false, true }) |known| {
        errdefer std.debug.print("with the promise: {}\nscript: {s}\n", .{ known, case.source });
        var page = try fixture.Page.make();
        defer page.end();
        var natives: Natives = .{ .page = &page, .known = known };
        defer natives.deinit();
        try natives.define();
        if (case.frame) |source| {
            natives.frame = try page.frameRealm();
            try fixture.ok(natives.frame.?, source);
            const shared = try fixture.global(natives.frame.?, "shared");
            defer ffi.v8_Global_Dispose(shared);
            try fixture.setGlobal(page.realm, "shared", shared);
        }
        const before = try natives.knownCalls();
        try fixture.expect(page.realm, case.source, case.answer);
        try testing.expectEqualStrings(case.told, natives.told.items);
        if (builtin.mode == .debug) try testing.expectEqual(if (known) case.short else 0, try natives.knownCalls() - before);
    }
}

test "evt657 r10: a known callback has its this, no argument, and its result dropped" {
    try bothWays(.{
        .source =
        \\const el = document.createElement('div'), log = [];
        \\invoke(el, function () { log.push(this === el, arguments.length, new.target === undefined); return { valueOf() { log.push('read'); } }; });
        \\invoke(document.createElement('b'), function () { log.push(this.nodeName); });
        \\const outer = 1;
        \\invoke(el, () => { log.push(outer); });
        \\invoke(el, async function () { log.push(this === el); });
        \\log.join()
        ,
        .answer = "true,0,true,B,1,true",
        .short = 4,
    });
}

test "evt657 r10: a known callback's exception is reported with its place, for its own realm, and the caller goes on" {
    try bothWays(.{
        .source =
        \\const el = document.createElement('div'), log = [];
        \\invoke(el, function () {
        \\  throw new Error('boom');
        \\});
        \\invoke(el, () => { throw 'text'; });
        \\invoke(el, class A {});
        \\log.push('after');
        \\log.join()
        ,
        .answer = "after",
        .told = "Error: boom at :3:3 in page\ntext at :5:20 in page\nTypeError: Class constructor A cannot be invoked without 'new' at :6:1 in page\n",
        .short = 3,
    });
}

test "evt657 r10: a known callback of another realm runs in that realm, and is its own incumbent" {
    try bothWays(.{
        .frame = "globalThis.shared = function () { this.made = []; incumbent(); throw new TypeError('of the frame'); }; 'ok'",
        .source =
        \\const el = document.createElement('div');
        \\Object.getPrototypeOf(shared).constructor('incumbent', 'globalThis.incumbent = incumbent')(incumbent);
        \\invoke(el, shared);
        \\incumbent();
        \\[Object.getPrototypeOf(el.made) === Array.prototype, el.made.length].join()
        ,
        .answer = "false,0",
        .told = "incumbent frame\nTypeError: of the frame at :1:64 in frame\nincumbent page\n",
        .short = 1,
    });
}

test "evt657 r10: what is no script function takes the generic call: a proxy, a bound function, a built-in" {
    try bothWays(.{
        .source =
        \\const el = document.createElement('div'), log = [];
        \\const f = function () { log.push(this === el ? 'el' : this.name); };
        \\invoke(el, new Proxy(f, {}));
        \\invoke(el, new Proxy(f, { apply(target, self, args) { log.push('trap', args.length); } }));
        \\invoke(el, f.bind({ name: 'bound' }));
        \\invoke(el, incumbent);
        \\log.join()
        ,
        .answer = "el,trap,0,bound",
        .told = "incumbent page\n",
        .short = 0,
    });
}

test "evt657 r10: a known callback's microtasks wait for the script that is below it" {
    try bothWays(.{
        .source =
        \\const el = document.createElement('div');
        \\globalThis.log = [];
        \\invoke(el, () => { Promise.resolve().then(() => log.push('micro')); log.push('in'); });
        \\log.push('out');
        \\log.join()
        ,
        .answer = "in,out",
        .short = 1,
    });
}

test "evt657 r10: a collection inside a known callback leaves it, its this and what it closed over" {
    try bothWays(.{
        .source =
        \\const log = [];
        \\invoke(document.createElement('i'), (() => { const kept = { n: 7 }; return function () { this.mark = 1; TestUtils.gc(); log.push(this.nodeName, this.mark, kept.n); }; })());
        \\log.join()
        ,
        .answer = "I,1,7",
        .short = 1,
    });
}

test "evt657 r10: a known callback called with no script below it takes the generic call, whose checkpoint runs its microtasks" {
    for ([_]bool{ false, true }) |known| {
        var page = try fixture.Page.make();
        defer page.end();
        var natives: Natives = .{ .page = &page, .known = known };
        defer natives.deinit();
        try fixture.ok(page.realm,
            \\globalThis.log = [];
            \\globalThis.el = document.createElement('div');
            \\globalThis.f = function () { Promise.resolve().then(() => log.push('micro')); log.push(this === el); };
            \\'ok'
        );
        const function = try fixture.global(page.realm, "f");
        defer ffi.v8_Global_Dispose(function);
        const before = try natives.knownCalls();
        try natives.call(try fixture.platformObject(page.realm, "el"), runtime.JSValue.fromHandle(@ptrCast(function)));
        try testing.expectEqual(before, try natives.knownCalls());
        const log = try fixture.global(page.realm, "log");
        defer ffi.v8_Global_Dispose(log);
        try fixture.expect(page.realm, "log.join()", "true,micro");
        try testing.expectEqualStrings("", natives.told.items);
    }
}

test "evt657 r10: a script aborted inside a known callback ends the callback and the script below it" {
    for ([_]bool{ false, true }) |known| {
        var page = try fixture.Page.make();
        defer page.end();
        var natives: Natives = .{ .page = &page, .known = known };
        defer natives.deinit();
        try natives.define();
        try fixture.ok(page.realm, "globalThis.log = []; globalThis.el = document.createElement('div'); 'ok'");
        var ignored: Natives = .{ .page = &page, .known = known };
        defer ignored.deinit();
        if (engine.evaluateClassicScript(page.realm, .{ .utf8 = "invoke(el, () => { log.push('in'); abort(); for (;;) {} }); log.push('after');" }, "", null, .{ .report = Natives.report, .host = &ignored })) |ran| ran.release() else |_| {}
        engine.resumeScripts(page.agent);
        try fixture.expect(page.realm, "log.join()", "in");
        try testing.expectEqualStrings("error ScriptAborted\n", natives.told.items);
    }
}
