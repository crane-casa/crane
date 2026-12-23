//! `collectNow()`, called by a test's script: a full collection and its
//! finalizers inside the calling task - no microtask ran since it began - and
//! the platform objects alive before and after it (runtime.BrowserScope.slab),
//! for the tests that pin what a stream's waiting steps keep
//! (str652_start_reaction_test.zig, str652_internal_promise_test.zig).

const std = @import("std");
const testing = std.testing;
const rounds_lib = @import("handle_rounds.zig");
const protocol = @import("engine");
const ffi = @import("v8").ffi;

pub var live_before: usize = 0;
pub var live_after: usize = 0;
pub var watched: ?*rounds_lib.Page = null;

fn collectNow(info: *const ffi.FunctionCallbackInfo) callconv(.c) void {
    const isolate = info.getIsolate();
    const page = watched orelse return;
    live_before = page.scope.slab.stats().currently_allocated;
    for (0..2) |_| {
        ffi.v8_Isolate_RequestGarbageCollection(isolate);
        _ = ffi.v8_Isolate_RunQueuedFinalizers(isolate);
    }
    live_after = page.scope.slab.stats().currently_allocated;
}

/// `page`'s script has collectNow(). The caller ends it: `watched = null`.
pub fn install(page: *rounds_lib.Page) !void {
    try installFunction(page, "collectNow", collectNow);
    watched = page;
}

/// `page`'s script has the native `callback` as `name`().
pub fn installFunction(page: *rounds_lib.Page, name: []const u8, callback: *const fn (*const ffi.FunctionCallbackInfo) callconv(.c) void) !void {
    const isolate = page.isolate();
    const context: *ffi.Context = @ptrCast(@alignCast(page.realm.engine_ctx orelse return error.NoContext));
    ffi.v8_Isolate_Enter(isolate);
    defer ffi.v8_Isolate_Exit(isolate);
    const scope = ffi.v8_HandleScope_New(isolate) orelse return error.NoScope;
    defer ffi.v8_HandleScope_Dispose(scope);
    const function = ffi.v8_Function_NewWithData(context, callback, null, 0) orelse return error.NoFunction;
    defer ffi.v8_Value_Dispose(function);
    const global = ffi.v8_Context_Global(context) orelse return error.NoGlobal;
    defer ffi.v8_Object_Dispose(global);
    const key = ffi.v8_String_NewFromUtf8(isolate, name.ptr, @intCast(name.len)) orelse return error.NoString;
    defer ffi.v8_String_Dispose(key);
    try testing.expect(ffi.v8_Object_Set(global, context, @ptrCast(key), function));
}

/// Runs `source`, which makes at least `made` instances, ends its streams and
/// calls collectNow(): all but a few of them went in that collection, or in
/// one V8 made of its own accord in the same task. What earlier tasks left
/// goes first.
pub fn expectCollected(page: *rounds_lib.Page, name: []const u8, source: []const u8, made: usize) !bool {
    for (0..4) |_| try protocol.performMicrotaskCheckpoint(page.agent);
    try rounds_lib.expectEval(page.realm, "collectNow(); 'ok'", "ok");
    const start = live_after;
    try rounds_lib.expectEval(page.realm, source, "ok");
    if (live_after <= start + made / 10) return true;
    std.debug.print("{s}: {d} instances, {d} with {d} made, {d} after a collection: the streams are held\n", .{ name, start, live_before, made, live_after });
    return false;
}

/// `expectCollected` of streams that script makes in one task and drops, once
/// their microtasks have run.
pub fn expectCollectedLater(page: *rounds_lib.Page, name: []const u8, source: []const u8, made: usize) !bool {
    for (0..4) |_| try protocol.performMicrotaskCheckpoint(page.agent);
    try rounds_lib.expectEval(page.realm, "collectNow(); 'ok'", "ok");
    const start = live_after;
    try rounds_lib.expectEval(page.realm, source, "ok");
    for (0..4) |_| try protocol.performMicrotaskCheckpoint(page.agent);
    try rounds_lib.expectEval(page.realm, "collectNow(); 'ok'", "ok");
    if (live_after <= start + made / 10) return true;
    std.debug.print("{s}: {d} instances, {d} with {d} made, {d} after a collection: the streams are held\n", .{ name, start, live_before, made, live_after });
    return false;
}
