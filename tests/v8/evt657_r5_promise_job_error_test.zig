//! `HostHooks.reportPromiseJobException` (GitHub #753): the engine hands the
//! host the exception a promise job itself ended with - HTML
//! HostEnqueuePromiseJob step 2.4 - and nothing else.
//!
//! V8 has one place for "an exception nobody caught": its message listeners.
//! They hear a promise job's (Runtime_ReportMessageFromMicrotask), and also
//! every exception that leaves an API call the embedder made with no
//! TryCatch around it, at the bottom of the stack (Isolate::
//! ReportPendingMessages) - an exception the caller sees and handles, which
//! no page may hear of. These tests are the adapter's telling them apart.
//! What a page sees is tests/html/evt657_r5_promise_job_error_test.zig's.

const std = @import("std");
const test_process = @import("test_process.zig");
const runtime = @import("runtime");
const engine = @import("engine");
const interfaces = @import("interfaces");
const v8 = @import("v8");
const ffi = v8.ffi;

/// What the hook was handed, in order.
const Heard = struct {
    count: usize = 0,
    message: [64]u8 = undefined,
    message_len: usize = 0,
    realm: ?runtime.Context = null,
    lineno: u32 = 0,
    /// Abort the agent's script from inside the hook, and run some.
    abort: bool = false,

    fn report(host: ?*anyopaque, realm: runtime.Context, info: *const engine.ErrorInfo) void {
        const self: *Heard = @ptrCast(@alignCast(host.?));
        self.count += 1;
        self.message_len = @min(info.message.len, self.message.len);
        @memcpy(self.message[0..self.message_len], info.message[0..self.message_len]);
        self.realm = realm;
        self.lineno = info.lineno;
        if (self.abort) {
            engine.abortRunningScript(realm.agent.?);
            const ran = evaluate(realm, "for (;;) {}") catch return;
            ran.release();
        }
    }

    fn text(self: *const Heard) []const u8 {
        return self.message[0..self.message_len];
    }
};

fn createGlobal(realm: runtime.Context, _: runtime.JSValue, _: ?*anyopaque) ?*runtime.Instance {
    return interfaces.Window.init(realm.allocator, realm) catch null;
}

fn ignore(_: ?*anyopaque, _: *const engine.ErrorInfo) void {}

fn evaluate(realm: runtime.Context, source: []const u8) !engine.Owned {
    return engine.evaluateClassicScript(realm, .{ .utf8 = source }, "evt657-r5.js", null, .{ .report = ignore });
}

fn number(realm: runtime.Context, source: []const u8) !f64 {
    const held = try evaluate(realm, source);
    defer held.release();
    return engine.convertToUnrestrictedDouble(realm, held.value);
}

/// `body` in an agent with the hook, on a thread of its own.
fn inRealm(comptime body: fn (*Heard, runtime.Context) anyerror!void) !void {
    const Run = struct {
        fn thread(result: *anyerror!void) void {
            result.* = check();
        }

        fn check() !void {
            test_process.start();
            const own_runtime = test_process.OwnRuntime.begin(std.testing.allocator);
            defer own_runtime.end();
            interfaces.process_hooks.startHooksForTest();
            const hooks: engine.HostHooks = .{ .reportPromiseJobException = Heard.report };
            var heard: Heard = .{};
            const agent = try engine.createAgent(.{ .can_block = false, .from_snapshot = false, .hooks = &hooks, .host = &heard, .allocator = std.testing.allocator });
            defer engine.destroyAgent(agent);
            const realm = try engine.createWindowRealm(&.{ .agent_cluster_cross_origin_isolated = true, .agent = agent, .allocator = std.testing.allocator, .from_snapshot = false, .timer = null, .origin = "https://evt657-r5.test", .create_global_object = createGlobal });
            defer engine.destroyWindowRealm(realm, .global_detached);
            try body(&heard, realm);
        }
    };
    var result: anyerror!void = {};
    const thread = try std.Thread.spawn(.{}, Run.thread, .{&result});
    thread.join();
    try result;
}

/// A job whose capability's reject function throws `what`, an expression.
fn throwingJob(comptime what: []const u8) []const u8 {
    return "{ const p = Promise.resolve(1);\n" ++
        "p.constructor = { [Symbol.species]: class { constructor(x) { x(() => {}, () => { throw " ++ what ++ "; }); } } };\n" ++
        "p.then(() => { throw 'the handler'; }); }\n";
}

/// An engine call that runs script with no TryCatch around it: a Get whose
/// getter throws, as an adapter that reads the empty result makes one.
const UncaughtGet = struct {
    realm: runtime.Context,
    threw: usize = 0,

    fn get(self: *UncaughtGet) void {
        const holder = evaluate(self.realm, "({ get key() { throw new Error('the getter'); } })") catch return;
        defer holder.release();
        const key = evaluate(self.realm, "'key'") catch return;
        defer key.release();
        const context: *ffi.Context = @ptrCast(@alignCast(self.realm.engine_ctx.?));
        const got = ffi.v8_Object_Get(@ptrCast(holder.value.handle.ptr), context, @ptrCast(key.value.handle.ptr));
        if (got) |value| ffi.v8_Global_Dispose(value) else self.threw += 1;
    }

    fn microtask(data: ?*anyopaque) void {
        const self: *UncaughtGet = @ptrCast(@alignCast(data.?));
        self.get();
    }

    fn builtin(data: ?*anyopaque, _: []const runtime.JSValue) runtime.EngineError!runtime.JSValue {
        const self: *UncaughtGet = @ptrCast(@alignCast(data.?));
        self.get();
        return .undefined;
    }
};

test "a promise job that ends with an exception is handed to the host once, with its realm and place" {
    try inRealm(struct {
        fn body(heard: *Heard, realm: runtime.Context) !void {
            const ran = try evaluate(realm, "globalThis.after = 0;\n" ++ comptime throwingJob("new Error('reject threw')") ++ "Promise.resolve().then(() => { after++; });");
            ran.release();
            try std.testing.expectEqual(@as(usize, 1), heard.count);
            try std.testing.expectEqualStrings("Error: reject threw", heard.text());
            try std.testing.expectEqual(realm, heard.realm.?);
            try std.testing.expectEqual(@as(u32, 3), heard.lineno);
            // The checkpoint went on.
            try std.testing.expectEqual(@as(f64, 1), try number(realm, "after"));
        }
    }.body);
}

test "a thrown value that is no Error is handed over with no place" {
    try inRealm(struct {
        fn body(heard: *Heard, realm: runtime.Context) !void {
            const ran = try evaluate(realm, comptime throwingJob("42"));
            ran.release();
            try std.testing.expectEqual(@as(usize, 1), heard.count);
            try std.testing.expectEqualStrings("42", heard.text());
            try std.testing.expectEqual(@as(u32, 0), heard.lineno);
        }
    }.body);
}

test "an exception that leaves an engine call with no TryCatch around it is not a promise job's" {
    try inRealm(struct {
        fn body(heard: *Heard, realm: runtime.Context) !void {
            var uncaught: UncaughtGet = .{ .realm = realm };
            // From the host, at the bottom of the stack: where V8 tells its
            // message listeners.
            uncaught.get();
            try std.testing.expectEqual(@as(usize, 1), uncaught.threw);
            try std.testing.expectEqual(@as(usize, 0), heard.count);

            // From a native microtask, inside a checkpoint - and a job of the
            // same checkpoint that throws is still handed over.
            try engine.queueMicrotask(realm.agent.?, UncaughtGet.microtask, &uncaught);
            try engine.performMicrotaskCheckpoint(realm.agent.?);
            try std.testing.expectEqual(@as(usize, 2), uncaught.threw);
            try std.testing.expectEqual(@as(usize, 0), heard.count);
            try engine.queueMicrotask(realm.agent.?, UncaughtGet.microtask, &uncaught);
            const ran = try evaluate(realm, comptime throwingJob("new Error('reject threw')"));
            ran.release();
            try std.testing.expectEqual(@as(usize, 3), uncaught.threw);
            try std.testing.expectEqual(@as(usize, 1), heard.count);

            // And from a function a job's handler calls.
            var function: runtime.BuiltinFunction = .{ .steps = UncaughtGet.builtin, .data = &uncaught };
            try engine.defineBuiltinFunction(realm, "uncaughtGet", 0, &function);
            const called = try evaluate(realm, "Promise.resolve().then(() => uncaughtGet()).catch(() => {});");
            called.release();
            try std.testing.expectEqual(@as(usize, 4), uncaught.threw);
            try std.testing.expectEqual(@as(usize, 1), heard.count);
        }
    }.body);
}

test "a host that aborts the agent's script while it reports ends the checkpoint" {
    try inRealm(struct {
        fn body(heard: *Heard, realm: runtime.Context) !void {
            heard.abort = true;
            if (evaluate(realm, "globalThis.after = 0;\n" ++ comptime throwingJob("new Error('reject threw')") ++ "Promise.resolve().then(() => { after++; for (let i = 0; i < 1e6; i++) {} after++; });")) |ran| ran.release() else |_| {}
            engine.resumeScripts(realm.agent.?);
            try std.testing.expectEqual(@as(usize, 1), heard.count);
            try std.testing.expectEqual(@as(f64, 0), try number(realm, "after"));
        }
    }.body);
}

test "an agent made on a thread that runs another's hears its own promise jobs, and the other its own" {
    try inRealm(struct {
        fn body(first: *Heard, first_realm: runtime.Context) !void {
            // The first agent's isolate is the thread's current one, as a
            // Browser's is while a second Browser starts beside it.
            const isolate: *ffi.Isolate = @ptrCast(@alignCast(first_realm.agent.?));
            ffi.v8_Isolate_Enter(isolate);
            defer ffi.v8_Isolate_Exit(isolate);
            const hooks: engine.HostHooks = .{ .reportPromiseJobException = Heard.report };
            var second: Heard = .{};
            const agent = try engine.createAgent(.{ .can_block = false, .from_snapshot = false, .hooks = &hooks, .host = &second, .allocator = std.testing.allocator });
            defer engine.destroyAgent(agent);
            const realm = try engine.createWindowRealm(&.{ .agent_cluster_cross_origin_isolated = true, .agent = agent, .allocator = std.testing.allocator, .from_snapshot = false, .timer = null, .origin = "https://evt657-r5.test", .create_global_object = createGlobal });
            defer engine.destroyWindowRealm(realm, .global_detached);
            (try evaluate(realm, comptime throwingJob("new Error('the second')"))).release();
            try std.testing.expectEqualStrings("Error: the second", second.text());
            try std.testing.expectEqual(@as(usize, 0), first.count);
            (try evaluate(first_realm, comptime throwingJob("new Error('the first')"))).release();
            try std.testing.expectEqualStrings("Error: the first", first.text());
            try std.testing.expectEqual(@as(usize, 1), second.count);
        }
    }.body);
}
