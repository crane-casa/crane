//! Lane gebn1 (GitHub #595, #551): the wrap of a platform object whose
//! wrapper its realm's cache already keeps reads that cache straight from the
//! object's realm while the realm is in its agent's realm map
//! (template_registry.wrapInstanceAsV8Object, WrapperCache.in_realm_map). It
//! asked the context manager for the realm instead - an Isolate::GetCurrent,
//! the agents' lock and a hash lookup, a HandleScope and V8's checked
//! embedder-data read, and the realm map's lookup - for the realm the object
//! names itself: about 400 of the ~670 instructions of returning the cached
//! NodeList of `document.getElementsByName(name)` on Linux.
//!
//! The path changes nothing a caller sees, so the first test counts that it
//! engaged (docs/lessons/testing-a-fast-reject-that-only-skips-work-needs-a-
//! test-that-it-engaged.md). The second pins the moment the realm is out of
//! the map and its teardown has begun - removeContextByKey takes the entry out
//! before it drains the realm's finalizers and dismantles its wrapper cache -
//! where a wrap answers undefined, as it did when it asked the map.
//!
//! Real V8, a real agent and a Window realm of it, entered, as
//! tests/v8/abort_signal_slot_reuse_test.zig.

const std = @import("std");
const test_process = @import("test_process.zig");
const testing = std.testing;
const runtime = @import("runtime");
const engine = @import("engine");
const interfaces = @import("interfaces");
const v8 = @import("v8");
const ffi = v8.ffi;
const conversions = v8.conversions;

const WindowHost = struct {
    fn createGlobalObject(r: runtime.Context, global_this: runtime.JSValue, host: ?*anyopaque) ?*runtime.Instance {
        _ = global_this;
        _ = host;
        return interfaces.Window.init(r.allocator, r) catch null;
    }
};

const no_hooks: engine.HostHooks = .{};

/// An agent and a Window realm of it, both entered, and the realm's cache.
const Page = struct {
    own: test_process.OwnRuntime,
    agent: *engine.Agent,
    realm: runtime.Context,
    isolate: *ffi.Isolate,
    cache: *v8.WrapperCache,
    entered: bool = true,

    fn open() !Page {
        test_process.start();
        const own = test_process.OwnRuntime.begin(testing.allocator);
        errdefer own.end();
        const agent = try engine.createAgent(.{ .can_block = false, .from_snapshot = false, .hooks = &no_hooks, .host = null, .allocator = std.heap.c_allocator });
        errdefer engine.destroyAgent(agent);
        const realm = try engine.createWindowRealm(&.{
            .agent_cluster_cross_origin_isolated = true,
            .agent = agent,
            .allocator = testing.allocator,
            .from_snapshot = false,
            .timer = null,
            .origin = "https://gebn1.test",
            .create_global_object = WindowHost.createGlobalObject,
        });
        const isolate: *ffi.Isolate = @ptrCast(@alignCast(agent));
        const storage = realm.getV8WrapperCacheStorage() orelse return error.NoWrapperCache;
        ffi.v8_Isolate_Enter(isolate);
        ffi.v8_Context_Enter(@ptrCast(realm.engine_ctx.?));
        return .{ .own = own, .agent = agent, .realm = realm, .isolate = isolate, .cache = @ptrCast(@alignCast(storage)) };
    }

    fn leave(self: *Page) void {
        if (!self.entered) return;
        ffi.v8_Context_Exit(@ptrCast(self.realm.engine_ctx.?));
        ffi.v8_Isolate_Exit(self.isolate);
        self.entered = false;
    }

    fn endRealm(self: *Page) void {
        self.leave();
        engine.destroyWindowRealm(self.realm, .global_detached);
    }

    fn close(self: *Page) void {
        self.leave();
        engine.destroyAgent(self.agent);
        self.own.end();
    }

    /// `instance`'s wrapper, as every binding conversion makes or finds it:
    /// BORROWED from the cache (never released here).
    fn wrapperOf(self: *Page, instance: *runtime.Instance) !*ffi.Value {
        const wrapped = try conversions.instanceToV8Checked(self.isolate, instance);
        if (ffi.v8_Value_IsUndefined(wrapped)) return error.NotWrapped;
        return wrapped;
    }
};

test "a wrap of an object its realm's cache keeps reads that cache straight from the object's realm" {
    var page = try Page.open();
    defer page.close();
    defer page.endRealm();
    // An object of the realm, wrapped once: the miss makes its wrapper and
    // the cache keeps it, as the binding leaves an object script has seen.
    const controller = try interfaces.AbortController.init(testing.allocator, page.realm);
    const first = try page.wrapperOf(controller);
    // A wrapper that is a copy of its realm's prepared object is answered from the object's own record (GitHub #650,
    // plain_object_wrap.zig), and no cache is read. With the realm's table of them closed it is one of the others: a
    // Location's, one of an interface with members of its realm's own.
    page.cache.plain_objects.isolate = null;
    const before = page.cache.direct_reads_for_test;
    // Every later wrap answers that wrapper, from the realm's own cache.
    for (0..100) |_| try testing.expectEqual(first, try page.wrapperOf(controller));
    const direct = page.cache.direct_reads_for_test - before;
    std.debug.print("100 wraps of a kept wrapper: {d} read the realm's cache straight\n", .{direct});
    try testing.expect(direct >= 100);
    // The realm is in its agent's map: the flag the path reads says so.
    try testing.expect(page.cache.in_realm_map);
    page.cache.plain_objects.isolate = page.isolate;
    for (0..100) |_| try testing.expectEqual(first, try page.wrapperOf(controller));
    try testing.expectEqual(before + direct, page.cache.direct_reads_for_test);
}

/// What the realm finalizer saw when the realm's end ran it: the realm out of
/// its agent's map, its teardown begun. tests/v8 runs its tests in turn on the
/// process's main thread.
const DuringRemoval = struct {
    page: ?*Page = null,
    object: ?*runtime.Instance = null,
    ran: bool = false,
    in_map: bool = true,
    answered_undefined: bool = false,
};
var during: DuringRemoval = .{};

fn wrapDuringRemoval(_: *Finalizer) void {
    const page = during.page.?;
    during.ran = true;
    during.in_map = page.cache.in_realm_map;
    const answer = conversions.instanceToV8Checked(page.isolate, during.object.?) catch return;
    // An undefined is the caller's to release; a wrapper is the cache's.
    if (ffi.v8_Value_IsUndefined(answer)) {
        during.answered_undefined = true;
        ffi.v8_Value_Dispose(answer);
    }
}

/// The realm finalizer list's node type (realm_finalizers.Node), named
/// through the cache's field: the module itself is the adapter's.
const Finalizer = @typeInfo(@typeInfo(@FieldType(@FieldType(v8.WrapperCache, "finalizers"), "head")).optional.child).pointer.child;
var finalizer: Finalizer = .{ .drop = &wrapDuringRemoval };

test "a wrap of an object of a realm whose end has begun answers undefined, as the realm map answered" {
    var page = try Page.open();
    defer page.close();
    during = .{ .page = &page };
    const controller = try interfaces.AbortController.init(testing.allocator, page.realm);
    _ = try page.wrapperOf(controller);
    during.object = controller;
    // The realm's end drains its finalizers right after it takes the realm
    // out of the agent's map, while every object of the realm is alive and
    // before its wrapper cache is dismantled (removeContextByKey).
    try page.cache.finalizers.add(&finalizer);
    page.endRealm();
    try testing.expect(during.ran);
    try testing.expect(!during.in_map);
    try testing.expect(during.answered_undefined);
}
