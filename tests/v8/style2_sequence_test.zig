//! GitHub #659: what a WebIDL sequence conversion and an ObservableArray cost
//! the V8 adapter.
//!
//! - WebIDL 3.2.21 converts a value to sequence<T> through its iterator
//!   ("create a sequence from an iterable"). For an Array whose iteration is
//!   the default one, reading it by index - its length read again before
//!   each step, one [[Get]] per index - is what that iterator does, so the
//!   adapter reads it so and walks no protocol (Gecko's ForOfIterator::init
//!   takes its array path only for IsArrayWithDefaultIterator; JSC's
//!   forEachInIterable only in IterationMode::FastArray). The pages that
//!   patch the iteration are tests/html/style2_adopted_sheets_test.zig's.
//! - An ObservableArray's handler (WebIDL 3.10) had eight trap functions of
//!   its own, made for every array; one realm's arrays now share them, as
//!   Blink's handler template does (ObservableArrayBase::
//!   GetProxyHandlerObject) and Gecko's C++ proxy handler
//!   (ObservableArrayProxyHandler) and WebKit's JSObservableArray need none.
//!
//! The counts are Debug builds' (protocol_agents.ReadPathCounts).

const std = @import("std");
const builtin = @import("builtin");
const test_process = @import("test_process.zig");
const testing = std.testing;
const runtime = @import("runtime");
const protocol = @import("engine");
const interfaces = @import("interfaces");
const v8 = @import("v8");
const ffi = v8.ffi;

const WindowHost = struct {
    fn createGlobalObject(r: runtime.Context, global_this: runtime.JSValue, host: ?*anyopaque) ?*runtime.Instance {
        _ = global_this;
        _ = host;
        return interfaces.Window.init(std.heap.c_allocator, r) catch null;
    }
};

const Reports = struct {
    count: usize = 0,

    fn report(host: ?*anyopaque, info: *const protocol.ErrorInfo) void {
        const self: *Reports = @ptrCast(@alignCast(host.?));
        self.count += 1;
        std.debug.print("reported: {s}\n", .{info.message});
    }

    fn reporter(self: *Reports) protocol.Reporter {
        return .{ .report = report, .host = self };
    }
};

const no_hooks: protocol.HostHooks = .{};

fn begin() void {
    test_process.start();
    interfaces.process_hooks.startHooksForTest();
}

/// Run `source` in `realm`; it must throw nothing.
fn run(realm: runtime.Context, source: []const u8) !void {
    var reports: Reports = .{};
    const answer = try protocol.evaluateClassicScriptToString(realm, .{ .utf8 = source }, "", null, testing.allocator, reports.reporter());
    testing.allocator.free(answer);
    if (reports.count != 0) return error.ScriptThrew;
}

/// `globalThis[name]`, OWNED.
fn global(realm: runtime.Context, name: []const u8) !*ffi.Value {
    const context = realm.getEngineContextAs(ffi.Context) orelse return error.NoContext;
    const object = ffi.v8_Context_Global(context) orelse return error.NoGlobal;
    defer ffi.v8_Object_Dispose(object);
    var threw = false;
    const value = ffi.v8_Object_GetCatching(context, @ptrCast(object), name.ptr, @intCast(name.len), &threw) orelse return error.NoValue;
    if (threw) {
        ffi.v8_Global_Dispose(value);
        return error.Threw;
    }
    return value;
}

/// An agent of its own (a fresh isolate) with a window realm; `body` runs on
/// the agent's thread with the realm's context entered.
fn withRealm(comptime body: fn (realm: runtime.Context) anyerror!void) !void {
    const Run = struct {
        failure: ?anyerror = null,

        fn thread(self: *@This()) void {
            self.steps() catch |err| {
                self.failure = err;
            };
        }

        fn steps(_: *@This()) !void {
            var scope = runtime.BrowserScope.init(std.heap.c_allocator);
            defer scope.deinit();
            const agent = try protocol.createAgent(.{ .can_block = false, .from_snapshot = false, .hooks = &no_hooks, .host = null, .allocator = std.heap.c_allocator });
            defer protocol.destroyAgent(agent);
            const realm = try protocol.createWindowRealm(&.{
                .agent_cluster_cross_origin_isolated = true,
                .agent = agent,
                .allocator = std.heap.c_allocator,
                .from_snapshot = false,
                .timer = null,
                .origin = "https://style2.test",
                .browser_scope = &scope,
                .create_global_object = WindowHost.createGlobalObject,
            });
            defer protocol.destroyWindowRealm(realm, .global_detached);
            const context = realm.getEngineContextAs(ffi.Context) orelse return error.NoContext;
            ffi.v8_Context_Enter(context);
            defer ffi.v8_Context_Exit(context);
            try body(realm);
        }
    };
    var r: Run = .{};
    const thread = try std.Thread.spawn(.{ .stack_size = 16 * 1024 * 1024 }, Run.thread, .{&r});
    thread.join();
    if (r.failure) |err| return err;
}

/// sequence<object> of `globalThis[name]`: how many items, and the counts it
/// moved.
const Converted = struct { len: usize, fast: u64, walks: u64 };

fn convert(realm: runtime.Context, name: []const u8) !Converted {
    const value = try global(realm, name);
    defer ffi.v8_Global_Dispose(value);
    const before = v8.protocol_agents.readPathCountsOfCurrent();
    const items = try protocol.convertToSequenceOfObjects(realm, .{ .handle = .{ .ptr = @ptrCast(value) } }, testing.allocator);
    defer {
        for (items) |item| item.release();
        testing.allocator.free(items);
    }
    const after = v8.protocol_agents.readPathCountsOfCurrent();
    return .{
        .len = items.len,
        .fast = after.sequence_array_fast_reads - before.sequence_array_fast_reads,
        .walks = after.sequence_protocol_walks - before.sequence_protocol_walks,
    };
}

test "a plain Array converts to a sequence by index, with no walk of the iterator protocol" {
    if (builtin.mode != .debug) return error.SkipZigTest;
    begin();
    try withRealm(struct {
        fn body(realm: runtime.Context) !void {
            try run(realm, "globalThis.plain = [{}, {}, {}]; globalThis.holey = [{}, , {}]; Object.defineProperty(Array.prototype, 1, { get() { return {}; }, configurable: true }); 'ok'");
            const plain = try convert(realm, "plain");
            try testing.expectEqual(@as(usize, 3), plain.len);
            try testing.expectEqual(@as(u64, 1), plain.fast);
            try testing.expectEqual(@as(u64, 0), plain.walks);
            // A hole reads through the prototype chain, as the iterator's
            // [[Get]] does: Array.prototype's accessor answers index 1.
            const holey = try convert(realm, "holey");
            try testing.expectEqual(@as(usize, 3), holey.len);
            try testing.expectEqual(@as(u64, 1), holey.fast);
            try run(realm, "delete Array.prototype[1]; 'ok'");
        }
    }.body);
}

test "an iterable that is no Array, and an Array of another prototype, walk the iterator protocol" {
    if (builtin.mode != .debug) return error.SkipZigTest;
    begin();
    try withRealm(struct {
        fn body(realm: runtime.Context) !void {
            try run(realm, "globalThis.set = new Set([{}, {}]); globalThis.other = Object.setPrototypeOf([{}], { *[Symbol.iterator]() { yield {}; yield {}; } }); 'ok'");
            const set = try convert(realm, "set");
            try testing.expectEqual(@as(usize, 2), set.len);
            try testing.expectEqual(@as(u64, 0), set.fast);
            try testing.expectEqual(@as(u64, 1), set.walks);
            const other = try convert(realm, "other");
            try testing.expectEqual(@as(usize, 2), other.len);
            try testing.expectEqual(@as(u64, 0), other.fast);
            try testing.expectEqual(@as(u64, 1), other.walks);
        }
    }.body);
}

test "two ObservableArrays of one realm share one set of trap functions" {
    if (builtin.mode != .debug) return error.SkipZigTest;
    begin();
    try withRealm(struct {
        fn body(realm: runtime.Context) !void {
            const before = v8.protocol_agents.readPathCountsOfCurrent().observable_array_trap_sets;
            // ENGINE-OWNED: never released here.
            _ = try protocol.createObservableArray(realm, .{});
            _ = try protocol.createObservableArray(realm, .{});
            _ = try protocol.createObservableArray(realm, .{});
            const made = v8.protocol_agents.readPathCountsOfCurrent().observable_array_trap_sets - before;
            try testing.expectEqual(@as(u64, 1), made);
        }
    }.body);
}
