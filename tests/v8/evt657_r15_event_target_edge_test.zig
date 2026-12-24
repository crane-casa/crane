//! Lane evt657 round 15 (GitHub #873): what keeps the target of an event that
//! a page has sent, when that target is no node.
//!
//! An event that script holds keeps its target for script (`event.target`
//! after the dispatch). A node is kept by the event's counted hold. An
//! EventTarget of the page's own, a signal, a port is kept by an edge from the
//! event's wrapper, and that edge was a private property: its key found by
//! name and the wrapper moved off its template's map, 3,400 of the 8,650
//! instructions of `target.dispatchEvent(new Event('x'))` at an EventTarget
//! that nobody listens at. It is a field of every event's wrapper now, as a
//! stream's edges are (str652_edge_fields_test.zig). The global of the event's
//! own realm needs none: the event's wrapper is of that realm.

const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const engine = @import("engine");
const v8 = @import("v8");
const ffi = v8.ffi;
const fixture = @import("evt657_page.zig");

const WrapperCache = v8.wrapper_cache_mod.WrapperCache;

const page_start =
    \\globalThis.Store = class extends EventTarget {};
    \\globalThis.targets = { plain: new EventTarget(), store: new Store(), signal: new AbortController().signal, port: new MessageChannel().port1, window, element: document.createElement('p') };
    \\globalThis.events = { event: new Event('x'), custom: new CustomEvent('x', { detail: 1 }), mouse: new MouseEvent('x', { bubbles: true }), message: new MessageEvent('x', { data: 1 }) };
    \\'ok'
;

/// The wrapper of the object `globalThis[...]` names, BORROWED: the cache's.
fn wrapperOf(realm: runtime.Context, comptime path: []const u8) !*ffi.Object {
    try fixture.ok(realm, "globalThis.named = " ++ path ++ "; 'ok'");
    const value = try fixture.global(realm, "named");
    defer ffi.v8_Global_Dispose(value);
    const instance = engine.convertToPlatformObject(realm, .{ .handle = .{ .ptr = @ptrCast(value) } }) orelse return error.NotAPlatformObject;
    const cache: *WrapperCache = @ptrCast(@alignCast(realm.getV8WrapperCacheStorage() orelse return error.NoCache));
    return cache.get(instance) orelse error.NoWrapper;
}

/// Whether the target's field of `event`'s wrapper holds the wrapper of
/// `target` - nothing, for null.
fn expectEdge(realm: runtime.Context, comptime event: []const u8, comptime target: ?[]const u8) !void {
    const isolate = ffi.v8_Isolate_GetCurrent().?;
    const wrapper = try wrapperOf(realm, "events." ++ event);
    // (And behind it the one for its record's name: engines/v8/young_objects.zig.)
    try testing.expectEqual(@as(c_int, 1 + @as(c_int, @intFromBool(@import("v8").young_objects.enabled))), ffi.v8_Object_InternalFieldCount(wrapper));
    const held = ffi.v8_test_Object_GetTracedField(isolate, wrapper, 0);
    defer if (held) |h| ffi.v8_Global_Dispose(h);
    const wanted = target orelse return testing.expect(held == null);
    try testing.expect(held != null);
    try testing.expect(ffi.v8_Value_StrictEquals(held.?, @ptrCast(try wrapperOf(realm, "targets." ++ wanted))));
}

test "evt657 r15: an event's edge to a target that is no node is a field of its wrapper" {
    var page = try fixture.Page.make();
    defer page.end();
    try fixture.ok(page.realm, page_start);
    inline for (.{ "event", "custom", "mouse", "message" }) |event| {
        errdefer std.debug.print("event: {s}\n", .{event});
        // One target after the other: a node and the page's own window need
        // none, and whatever there was goes.
        inline for (.{ .{ "plain", true }, .{ "store", true }, .{ "element", false }, .{ "signal", true }, .{ "window", false }, .{ "port", true } }) |target| {
            errdefer std.debug.print("target: {s}\n", .{target[0]});
            try fixture.ok(page.realm, "events." ++ event ++ ".target; targets." ++ target[0] ++ ".dispatchEvent(events." ++ event ++ ") && events." ++ event ++ ".target === targets." ++ target[0] ++ " ? 'ok' : 'another target'");
            try expectEdge(page.realm, event, if (target[1]) target[0] else null);
        }
    }
}

test "evt657 r15: an event keeps a target that nothing else names, through collections" {
    var page = try fixture.Page.make();
    defer page.end();
    try fixture.ok(page.realm, page_start);
    try fixture.ok(page.realm,
        \\(() => {
        \\  const heard = new Store(); heard.mine = 'heard'; heard.addEventListener('x', () => {}); heard.dispatchEvent(events.custom);
        \\  const quiet = new Store(); quiet.mine = 'quiet'; quiet.dispatchEvent(events.event);
        \\  const first = new Store(); first.dispatchEvent(events.message); globalThis.gone = new WeakRef(first); targets.window.dispatchEvent(events.message);
        \\  const element = document.createElement('p'); element.mine = 'element'; element.dispatchEvent(events.mouse);
        \\})(); 'ok'
    );
    for (0..3) |_| engine.requestGarbageCollection(page.agent);
    try engine.performMicrotaskCheckpoint(page.agent);
    for (0..3) |_| engine.requestGarbageCollection(page.agent);
    try fixture.expect(page.realm, "[events.custom.target.mine, events.event.target.mine, events.event.target instanceof Store, events.mouse.target.mine, events.message.target === window, gone.deref() === undefined].join()", "heard,quiet,true,element,true,true");
}
