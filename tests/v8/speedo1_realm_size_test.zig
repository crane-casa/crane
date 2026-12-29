//! What a Window realm that is restored from the snapshot holds of V8's heap,
//! before any script of its page has run: every page has one, every frame, and
//! every isolated world of a client. V8 reads each object of it out of the
//! snapshot, so its size is also the greater part of what making a realm costs.
//!
//! V8 makes a context's global from a template by way of two objects that
//! nobody sees: one that stands as the prototype of the global proxy's function
//! (api.cc NewContext gives the proxy's template the global's as its prototype
//! template), and one that its properties are taken from (bootstrapper.cc
//! Genesis::ConfigureApiObject). It keeps both in the context for as long as
//! the context lives (api-natives.cc, the cache of what was made of a
//! template), and the snapshot has them. What stands on the template is
//! there three times. So the names of Window's some 720 interface objects do not stand
//! on it: they are put on the global itself (GitHub #2163).

const std = @import("std");
const test_process = @import("test_process.zig");
const engine = @import("engine");
const interfaces = @import("interfaces");
const runtime = @import("runtime");
const ffi = @import("v8").ffi;

/// The snapshot this build generated (build.zig passes its path).
const snapshot_path = @import("test_snapshot").path;

const hooks: engine.HostHooks = .{};

fn createGlobal(realm: runtime.Context, _: runtime.JSValue, _: ?*anyopaque) ?*runtime.Instance {
    return interfaces.Window.init(std.heap.c_allocator, realm) catch null;
}

fn windowRealm(agent: *engine.Agent, secure: bool) !runtime.Context {
    return engine.createWindowRealm(&.{ .agent_cluster_cross_origin_isolated = true, .agent = agent, .allocator = std.heap.c_allocator, .from_snapshot = true, .timer = null, .origin = "https://realm-size.test", .secure_context = secure, .create_global_object = createGlobal });
}

/// The heap's bytes after a collection.
fn held(isolate: *ffi.Isolate) usize {
    ffi.v8_Isolate_RequestGarbageCollection(isolate);
    var used: usize = 0;
    ffi.v8_Isolate_GetHeapUsage(isolate, &used, null, null);
    return used;
}

test "a Window realm restored from the snapshot holds its window's interface objects once" {
    if (ffi.v8_Platform_IsInitialized()) return error.SkipZigTest; // a snapshot is given to the engine before anything starts V8: a process of its own has it
    const io = std.testing.io;
    const file = try std.Io.Dir.cwd().openFile(io, snapshot_path, .{});
    defer file.close(io);
    const bytes = try std.heap.c_allocator.alloc(u8, (try file.stat(io)).size);
    defer std.heap.c_allocator.free(bytes);
    try std.testing.expectEqual(bytes.len, try file.readPositionalAll(io, bytes, 0));

    try test_process.startSnapshot(bytes);
    defer test_process.endSnapshot();
    const agent = try engine.createAgent(.{ .can_block = false, .from_snapshot = true, .hooks = &hooks, .host = null, .allocator = std.heap.c_allocator });
    defer engine.destroyAgent(agent);
    try std.testing.expect(engine.agentRestoredFromSnapshot(agent));
    const isolate: *ffi.Isolate = @ptrCast(@alignCast(agent));

    for ([_]bool{ false, true }) |secure| {
        // The first makes what the isolate has once: templates, names.
        const first = try windowRealm(agent, secure);
        defer engine.destroyWindowRealm(first, .global_detached);
        const before = held(isolate);
        var realms: [8]runtime.Context = undefined;
        var made: usize = 0;
        defer for (realms[0..made]) |realm| engine.destroyWindowRealm(realm, .global_detached);
        for (&realms) |*realm| {
            realm.* = try windowRealm(agent, secure);
            made += 1;
        }
        const each = (held(isolate) - before) / realms.len;
        // 162 KB when the interface objects' names stood on the template, 130 now, of which 82 are V8's own.
        if (each > 145 * 1024) {
            std.debug.print("{d} KB for each {s}secure Window realm\n", .{ each / 1024, if (secure) "" else "in" });
            return error.TheRealmHoldsThemMoreThanOnce;
        }
    }
}
