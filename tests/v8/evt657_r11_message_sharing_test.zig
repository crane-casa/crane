//! A message asks its realm for its agent cluster when a value in it needs one
//! (GitHub #851).
//!
//! A SharedArrayBuffer leaves only a realm that may share its memory, and
//! arrives only in the agent cluster it left (HTML StructuredSerializeInternal
//! and StructuredDeserialize); a WebAssembly.Module arrives only there too
//! (WebAssembly Web API section 3). No other value of a message is bound to a
//! cluster. The host works the answer out from the realm's origin, and was
//! asked for it twice a message, as it was written and as it was read: about
//! 4,000 instructions of the 80,000 of a MessageChannel's round trip.
//!
//! So these count what the host is asked: nothing for a message of anything
//! else, and once on each side for a message with any number of the two. That
//! what they decide stays what it was is tests/v8/bf1_shared_memory_test.zig's
//! and structured_serialization_wasm_test.zig's to say, which this changes in
//! nothing.

const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const engine = @import("engine");
const interfaces = @import("interfaces");
const test_process = @import("test_process.zig");

/// An agent's host, counting what it is asked.
const Host = struct {
    clusters: usize = 0,
    isolations: usize = 0,

    fn of(data: ?*anyopaque) *Host {
        return @ptrCast(@alignCast(data.?));
    }

    fn clusterOf(data: ?*anyopaque, _: runtime.Context) u64 {
        of(data).clusters += 1;
        return 11;
    }

    fn isolated(data: ?*anyopaque, _: runtime.Context) bool {
        of(data).isolations += 1;
        return true;
    }

    /// Asked `times` for each, since the last look.
    fn expectAsked(self: *Host, times: usize) !void {
        try testing.expectEqual([2]usize{ times, times }, [2]usize{ self.clusters, self.isolations });
        self.clusters = 0;
        self.isolations = 0;
    }

    const hooks: engine.HostHooks = .{ .agentClusterOf = clusterOf, .crossOriginIsolatedCapability = isolated };
};

fn createGlobal(realm: runtime.Context, _: runtime.JSValue, _: ?*anyopaque) ?*runtime.Instance {
    return interfaces.Window.init(realm.allocator, realm) catch null;
}

fn report(_: ?*anyopaque, info: *const engine.ErrorInfo) void {
    std.debug.print("evt657 r11: {s}\n", .{info.message});
}
const reporter: engine.Reporter = .{ .report = report, .host = null };

fn notTransferable(_: ?*anyopaque, _: *runtime.Instance) runtime.TransferableState {
    return .not_transferable;
}

/// What a port's post and its delivery do with `source`'s value and `transfer`,
/// a list; `says(copy)` is what the copy is then.
const Message = struct {
    realm: runtime.Context,
    value: runtime.JSValue,
    transfer: []const runtime.JSValue,
    sent: ?engine.SerializedWithTransfer = null,
    received: ?engine.Owned = null,

    fn send(data: ?*anyopaque) engine.Error!void {
        const self: *Message = @ptrCast(@alignCast(data.?));
        self.sent = try engine.structuredSerializeWithTransfer(self.realm, self.value, self.transfer, notTransferable, null, testing.allocator);
    }

    fn receive(data: ?*anyopaque) engine.Error!void {
        const self: *Message = @ptrCast(@alignCast(data.?));
        const sent = &self.sent.?;
        self.received = try engine.structuredDeserializeWithOptions(self.realm, sent.serialized, .{ .array_buffers = sent.array_buffers, .shared_memory = sent.shared_memory });
    }

    fn step(self: *Message, comptime steps: fn (?*anyopaque) engine.Error!void) !void {
        if (try engine.completionOf(self.realm, steps, self)) |thrown| {
            defer thrown.release();
            const text = try engine.convertToDOMString(self.realm, thrown.value, testing.allocator);
            defer testing.allocator.free(text);
            std.debug.print("evt657 r11: {s}\n", .{text});
            return error.Thrown;
        }
    }

    fn end(self: *Message) void {
        if (self.received) |received| received.release();
        if (self.sent) |*sent| sent.deinit(testing.allocator);
    }
};

const Page = struct {
    host: *Host,
    realm: runtime.Context,

    /// Posts what `source` makes, receives it, and compares what `says` makes
    /// of the copy; the host is `asked` that often on each side.
    fn post(self: Page, source: []const u8, comptime says: []const u8, expected: []const u8, asked: usize) !void {
        const value = try engine.evaluateClassicScript(self.realm, .{ .utf8 = source }, "evt657-r11.js", null, reporter);
        defer value.release();
        var transfer: [1]runtime.JSValue = undefined;
        const listed = try engine.evaluateClassicScript(self.realm, .{ .utf8 = "globalThis.listed" }, "evt657-r11.js", null, reporter);
        defer listed.release();
        transfer[0] = listed.value;
        const some = engine.toBoolean(self.realm, listed.value);
        var message: Message = .{ .realm = self.realm, .value = value.value, .transfer = if (some) &transfer else &.{} };
        defer message.end();
        self.host.* = .{};
        try message.step(Message.send);
        try self.host.expectAsked(asked);
        try message.step(Message.receive);
        try self.host.expectAsked(asked);

        const global = try engine.evaluateClassicScript(self.realm, .{ .utf8 = "globalThis" }, "evt657-r11.js", null, reporter);
        defer global.release();
        try engine.setProperty(self.realm, global.value, "copy", message.received.?.value);
        const got = try engine.evaluateClassicScriptToString(self.realm, .{ .utf8 = says }, "evt657-r11.js", null, testing.allocator, reporter);
        defer testing.allocator.free(got);
        try testing.expectEqualStrings(expected, got);
    }
};

/// (module), eight bytes: a module of nothing.
const module = "new WebAssembly.Module(new Uint8Array([0, 97, 115, 109, 1, 0, 0, 0]))";

fn messages() !void {
    test_process.start();
    interfaces.process_hooks.startHooksForTest();
    var scope = runtime.BrowserScope.init(testing.allocator);
    defer scope.deinit();
    var host: Host = .{};
    const agent = try engine.createAgent(.{ .can_block = false, .from_snapshot = false, .hooks = &Host.hooks, .host = &host, .allocator = testing.allocator });
    defer engine.destroyAgent(agent);
    const realm = try engine.createWindowRealm(&.{ .agent_cluster_cross_origin_isolated = true, .agent = agent, .allocator = testing.allocator, .from_snapshot = false, .timer = null, .origin = "https://evt657-r11.test", .create_global_object = createGlobal, .browser_scope = &scope });
    defer engine.destroyWindowRealm(realm, .global_detached);
    const page: Page = .{ .host = &host, .realm = realm };

    // Nothing bound to a cluster: nothing is asked.
    try page.post("7", "copy", "7", 0);
    try page.post("({ list: [1, 'two', new Date(3)], map: new Map([[1, new Uint8Array([4, 5])]]) })", "[copy.list[1], +copy.list[2], copy.map.get(1)[1]].join()", "two,3,5", 0);
    // Nor for a buffer handed over, resizable or not, whose shape travels
    // where a module's bytes do.
    try page.post("globalThis.listed = new ArrayBuffer(8, { maxByteLength: 64 }); new Uint8Array(listed)[0] = 9; listed", "[copy.byteLength, copy.maxByteLength, new Uint8Array(copy)[0], listed.byteLength].join()", "8,64,9,0", 0);
    // Shared memory, in as many places as the message has.
    try page.post("globalThis.listed = undefined; globalThis.shared = new SharedArrayBuffer(8); ({ first: shared, again: shared, second: new SharedArrayBuffer(4) })", "new Uint8Array(shared)[2] = 6; [copy.first === copy.again, new Uint8Array(copy.first)[2], copy.second.byteLength].join()", "true,6,4", 1);
    // Modules.
    try page.post("[" ++ module ++ ", " ++ module ++ "]", "[copy.length, copy[0] instanceof WebAssembly.Module, copy[1] === copy[0]].join()", "2,true,false", 1);
    // Both.
    try page.post("[new SharedArrayBuffer(2), " ++ module ++ "]", "[copy[0].byteLength, copy[1] instanceof WebAssembly.Module].join()", "2,true", 1);
}

test "evt657 r11: only a message with shared memory or a module asks its realm's agent cluster, once on each side" {
    var result: anyerror!void = {};
    const thread = try std.Thread.spawn(.{ .stack_size = 16 * 1024 * 1024 }, struct {
        fn run(out: *anyerror!void) void {
            out.* = messages();
        }
    }.run, .{&result});
    thread.join();
    try result;
}
