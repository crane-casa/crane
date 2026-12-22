//! Lane bind621 (GitHub #621): a context names its realm in a slot of its own (v8_Context_SetRealmEntry), and the realm of
//! the code that runs is read from there (context_manager.currentRealm, `get`) - where each read made a Global of the
//! context, asked its key and looked that up. A context outlives its realm, so the slot outlives it too: these are the
//! times it must answer "no realm", never the one that was there.

const std = @import("std");
const testing = std.testing;
const engine = @import("engine");
const v8 = @import("v8");
const ffi = v8.ffi;
const context_manager = v8.context_manager;
const test_process = @import("test_process.zig");
const fixture = @import("evt657_page.zig");

/// The realm script would run in, in `context`.
fn currentIn(isolate: *ffi.Isolate, context: *ffi.Context) ?engine.Context {
    ffi.v8_Context_Enter(context);
    defer ffi.v8_Context_Exit(context);
    return context_manager.currentRealm(isolate);
}

/// The realm of the script function `source` makes in `context`.
fn functionRealmIn(isolate: *ffi.Isolate, context: *ffi.Context, source: []const u8) !?engine.Context {
    ffi.v8_Context_Enter(context);
    defer ffi.v8_Context_Exit(context);
    const text = ffi.v8_String_NewFromUtf8(isolate, source.ptr, @intCast(source.len)) orelse return error.NoString;
    defer ffi.v8_String_Dispose(text);
    const script = ffi.v8_Script_Compile(context, text) orelse return error.NoScript;
    defer ffi.v8_Script_Dispose(script);
    const value = ffi.v8_Script_Run(context, script) orelse return error.NoValue;
    defer ffi.v8_Global_Dispose(value);
    return context_manager.scriptFunctionRealm(isolate, value);
}

test "bind621: the current realm is the entered context's own - a page's, a frame's, a world's - and none with no context entered" {
    var page = try fixture.Page.make();
    defer page.end();
    const isolate: *ffi.Isolate = @ptrCast(@alignCast(page.agent));
    const frame = try page.frameRealm();
    const world = try page.world(7);
    for ([_]engine.Context{ page.realm, frame, world }) |realm| {
        const context = realm.getEngineContextAs(ffi.Context) orelse return error.NoContext;
        try testing.expectEqual(@as(?engine.Context, realm), currentIn(isolate, context));
        try testing.expectEqual(@as(?engine.Context, realm), context_manager.get(context));
        try testing.expectEqual(@as(?engine.Context, realm), try functionRealmIn(isolate, context, "(function () {})"));
    }
    try testing.expectEqual(@as(?engine.Context, null), context_manager.currentRealm(isolate));
    try testing.expectEqual(@as(?engine.Context, null), engine.currentRealm());
}

test "bind621: a script function's realm is its own, and nothing else's is asked" {
    var page = try fixture.Page.make();
    defer page.end();
    const isolate: *ffi.Isolate = @ptrCast(@alignCast(page.agent));
    const context = page.realm.getEngineContextAs(ffi.Context) orelse return error.NoContext;
    for ([_][]const u8{ "(() => {})", "(async function* () {})", "(class { m() {} }).prototype.m", "(class {})", "new Function('return 1')" }) |source|
        try testing.expectEqual(@as(?engine.Context, page.realm), try functionRealmIn(isolate, context, source));
    for ([_][]const u8{ "Math.max", "(function () {}).bind(null)", "new Proxy(function () {}, {})", "document.createElement", "({ handleEvent() {} })", "1", "'text'", "undefined" }) |source|
        try testing.expectEqual(@as(?engine.Context, null), try functionRealmIn(isolate, context, source));
}

test "bind621: a context whose realm has ended names no realm, one realm later and one registration later" {
    test_process.start();
    const agent = try engine.createAgent(.{ .can_block = false, .from_snapshot = false, .hooks = &test_process.no_hooks, .allocator = testing.allocator });
    defer engine.destroyAgent(agent);
    const isolate: *ffi.Isolate = @ptrCast(@alignCast(agent));
    const scope = ffi.v8_HandleScope_New(isolate);
    defer if (scope) |s| ffi.v8_HandleScope_Dispose(s);
    const context = ffi.v8_Context_New(isolate) orelse return error.ContextCreationFailed;
    defer ffi.v8_Context_Dispose(context);

    // Never registered: none, and a script function made in it has none.
    try testing.expectEqual(@as(?engine.Context, null), currentIn(isolate, context));
    try testing.expectEqual(@as(?engine.Context, null), context_manager.get(context));
    try testing.expectEqual(@as(?engine.Context, null), try functionRealmIn(isolate, context, "(() => {})"));

    const realm = try context_manager.getOrCreate(context, testing.allocator);
    try testing.expectEqual(@as(?engine.Context, realm), currentIn(isolate, context));
    try testing.expectEqual(@as(?engine.Context, realm), try functionRealmIn(isolate, context, "(() => {})"));

    // Ended: the context is still there, and script can still run in it.
    context_manager.removeContext(context);
    try testing.expectEqual(@as(?engine.Context, null), currentIn(isolate, context));
    try testing.expectEqual(@as(?engine.Context, null), context_manager.get(context));
    try testing.expectEqual(@as(?engine.Context, null), try functionRealmIn(isolate, context, "(() => {})"));

    // Another realm of the agent is not taken for it.
    const other = ffi.v8_Context_New(isolate) orelse return error.ContextCreationFailed;
    defer ffi.v8_Context_Dispose(other);
    const other_realm = try context_manager.getOrCreate(other, testing.allocator);
    try testing.expectEqual(@as(?engine.Context, null), currentIn(isolate, context));
    try testing.expectEqual(@as(?engine.Context, other_realm), currentIn(isolate, other));

    // Registered again, it names the new realm.
    const again = try context_manager.getOrCreate(context, testing.allocator);
    try testing.expect(again != realm);
    try testing.expectEqual(@as(?engine.Context, again), currentIn(isolate, context));

    // The agent's realms end with the isolate alive, and their records are freed: neither context names one.
    context_manager.endAgentRealms(isolate);
    try testing.expectEqual(@as(?engine.Context, null), currentIn(isolate, context));
    try testing.expectEqual(@as(?engine.Context, null), currentIn(isolate, other));
    try testing.expectEqual(@as(?engine.Context, null), context_manager.get(context));
    try testing.expectEqual(@as(?engine.Context, null), try functionRealmIn(isolate, other, "(() => {})"));
}
