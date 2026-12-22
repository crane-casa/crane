//! Entering a realm (lane str652, GitHub #652): every engine operation Zig
//! starts does it, so it makes nothing - the scope is a record of the
//! isolate's that the next entry uses again - and it holds its context by a
//! handle of its own, so it ends as it began though its realm ended inside it.

const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const engine = @import("engine");
const v8 = @import("v8");
const ffi = v8.ffi;
const Page = @import("evt657_page.zig").Page;

fn isolateOf(page: *Page) *ffi.Isolate {
    return @ptrCast(@alignCast(page.agent));
}

/// Enter the realm `left` times, each inside the last.
const Nested = struct {
    realm: runtime.Context,
    left: usize,
    failed: bool = false,

    fn steps(raw: ?*anyopaque) void {
        const self: *Nested = @ptrCast(@alignCast(raw.?));
        if (self.left == 0) return;
        self.left -= 1;
        engine.runInRealm(self.realm, steps, self) catch {
            self.failed = true;
        };
    }
};

fn enterNested(realm: runtime.Context, depth: usize) !void {
    var nested: Nested = .{ .realm = realm, .left = depth };
    Nested.steps(&nested);
    try testing.expect(!nested.failed and nested.left == 0);
}

// The isolate's end checks the rest in a Debug build: every scope made is in
// its list again, and each was the innermost when it was left.
test "a realm entered again makes no scope: as many exist as entries were ever nested" {
    var page = try Page.make();
    defer page.end();
    const isolate = isolateOf(&page);
    // Making the page entered realms already, some inside others.
    const deepest = ffi.v8_Debug_RealmScopesMade(isolate);
    try testing.expect(deepest > 0);
    for (0..100) |_| try enterNested(page.realm, 1);
    try testing.expectEqual(deepest, ffi.v8_Debug_RealmScopesMade(isolate));
    for (0..3) |_| {
        try enterNested(page.realm, @intCast(deepest + 3));
        try testing.expectEqual(deepest + 3, ffi.v8_Debug_RealmScopesMade(isolate));
    }
}

test "a scope whose realm's handle went inside it leaves the realm it was entered from current" {
    var page = try Page.make();
    defer page.end();
    const isolate = isolateOf(&page);
    const outer = v8.JsScope.initFromV8Context(page.realm.getEngineContextAs(ffi.Context).?) orelse return error.NotEntered;
    defer outer.deinit();
    const before = try currentGlobal(isolate);
    defer ffi.v8_Global_Dispose(before);
    {
        const other = ffi.v8_Context_New(isolate) orelse return error.NoContext;
        const inner = v8.JsScope.initFromV8Context(other) orelse return error.NotEntered;
        defer inner.deinit();
        const inside = try currentGlobal(isolate);
        defer ffi.v8_Global_Dispose(inside);
        try testing.expect(!ffi.v8_Value_StrictEquals(before, inside));
        ffi.v8_Context_Dispose(other);
        ffi.v8_Isolate_RequestGarbageCollection(isolate);
    }
    const after = try currentGlobal(isolate);
    defer ffi.v8_Global_Dispose(after);
    try testing.expect(ffi.v8_Value_StrictEquals(before, after));
}

/// Enter `context` as every operation does, and say whether that entered it.
const Entry = struct {
    scope: v8.JsScope,
    entered: bool,

    fn into(isolate: *ffi.Isolate, context: *ffi.Context) !Entry {
        const before = ffi.v8_Debug_RealmContextsEntered(isolate);
        const scope = v8.JsScope.initFromV8Context(context) orelse return error.NotEntered;
        errdefer scope.deinit();
        // Whether entered or not, both are `context` inside.
        const current = ffi.v8_Isolate_GetCurrentContext(isolate) orelse return error.NoContext;
        defer ffi.v8_Context_Dispose(current);
        const entry = ffi.v8_Isolate_GetEnteredOrMicrotaskContext(isolate) orelse return error.NoContext;
        defer ffi.v8_Context_Dispose(entry);
        for ([_]*ffi.Context{ current, entry }) |c| {
            try testing.expectEqual(ffi.v8_Context_GetRawAddress(context), ffi.v8_Context_GetRawAddress(c));
        }
        return .{ .scope = scope, .entered = ffi.v8_Debug_RealmContextsEntered(isolate) != before };
    }
};

test "a realm that is the current one and the entry one already is not entered again" {
    if (@import("builtin").mode != .debug) return error.SkipZigTest; // the counter is Debug's
    var page = try Page.make();
    defer page.end();
    const isolate = isolateOf(&page);
    const mine = page.realm.getEngineContextAs(ffi.Context).?;
    const other = ffi.v8_Context_New(isolate) orelse return error.NoContext;
    defer ffi.v8_Context_Dispose(other);
    const first = try Entry.into(isolate, mine);
    defer first.scope.deinit();
    {
        const again = try Entry.into(isolate, mine);
        defer again.scope.deinit();
        try testing.expect(!again.entered);
    }
    {
        // Another realm inside, and the first inside that.
        const inner = try Entry.into(isolate, other);
        defer inner.scope.deinit();
        const back = try Entry.into(isolate, mine);
        defer back.scope.deinit();
        try testing.expect(inner.entered and back.entered);
    }
    // The scopes that entered nothing took nothing off either.
    const last = try Entry.into(isolate, mine);
    defer last.scope.deinit();
    try testing.expect(!last.entered);
    // "Clean up after running script" exits a context it may not have entered.
    const script = try Entry.into(isolate, mine);
    script.scope.exitContext();
    script.scope.deinit();
    const current = try currentGlobal(isolate);
    defer ffi.v8_Global_Dispose(current);
}

/// What a promise job's steps see: script "running", as HTML
/// HostEnqueuePromiseJob prepares it, and no new handle of a context.
const Job = struct {
    agent: *engine.Agent,
    contexts: ?i64 = null,
    running: bool = false,

    fn run(raw: ?*anyopaque, _: runtime.JSValue) void {
        const self: *Job = @ptrCast(@alignCast(raw.?));
        self.contexts = ffi.v8_Debug_LiveContextGlobals();
        self.running = engine.hasRunningScript(self.agent);
    }

    const steps: engine.PromiseReactionSteps = .{ .fulfilled = run };
};

test "a promise job's scope is script running, and makes no handle of its context" {
    var page = try Page.make();
    defer page.end();
    const promise = try engine.createResolvedPromise(page.realm, .undefined);
    defer promise.release();
    var job: Job = .{ .agent = page.agent };
    try engine.reactToPromise(page.realm, promise.value, &Job.steps, &job);
    const live = ffi.v8_Debug_LiveContextGlobals();
    try engine.performMicrotaskCheckpoint(page.agent);
    try testing.expectEqual(live, job.contexts orelse return error.NeverRun);
    try testing.expect(job.running and !engine.hasRunningScript(page.agent));
    try testing.expectEqual(live, ffi.v8_Debug_LiveContextGlobals());
}

/// The current context's global object, as a Global the caller disposes.
fn currentGlobal(isolate: *ffi.Isolate) !*ffi.Value {
    const context = ffi.v8_Isolate_GetCurrentContext(isolate) orelse return error.NoContext;
    defer ffi.v8_Context_Dispose(context);
    return @ptrCast(ffi.v8_Context_Global(context) orelse return error.NoGlobal);
}
