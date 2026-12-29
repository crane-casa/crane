//! engine.runInPause and engine.requestInterruptLater [script_interrupt] (GitHub #1891, #1863).
//!
//! V8 holds interrupts back for as long as its debugger has a script paused, and so neither an interrupt nor an abort came to a script that a
//! client ran there. runInPause lets both through, by a scope of V8's own that its public API has not (v8_wrapper.cpp LetsInterruptsThrough):
//! this test is for each change of V8. An abort in it ends with the message, and the script that stands at the breakpoint goes on.

const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const engine = @import("engine");
const Page = @import("evt657_page.zig").Page;
const ok = @import("evt657_page.zig").ok;
const expect = @import("evt657_page.zig").expect;
const Begun = @import("begun.zig").Begun;

const does_none = engine.capabilities.inspector_protocol == .unsupported or engine.capabilities.script_interrupt == .unsupported;

/// What an interrupt found, and does.
const Interrupt = struct {
    aborts: bool,
    calls: std.atomic.Value(u32) = .init(0),
    in_microtask: std.atomic.Value(bool) = .init(false),

    fn callback(agent: *engine.Agent, data: ?*anyopaque) callconv(.c) void {
        const self: *Interrupt = @ptrCast(@alignCast(data.?));
        self.in_microtask.store(engine.interruptedInMicrotask(agent), .release);
        if (self.aborts) engine.abortInterruptedScript(agent);
        _ = self.calls.fetchAdd(1, .release);
    }

    fn requestWhenBegun(agent: *engine.Agent, begun: *Begun, self: *Interrupt) void {
        begun.wait();
        engine.requestInterrupt(agent, callback, self);
    }

    fn wasThere(data: ?*anyopaque, _: []const runtime.JSValue) runtime.EngineError!runtime.JSValue {
        const self: *Interrupt = @ptrCast(@alignCast(data.?));
        return .fromBoolean(self.calls.load(.acquire) != 0);
    }
};

/// A client whose page's script stands at a breakpoint once, and what it sends then.
const Client = struct {
    agent: *engine.Agent,
    session: *engine.InspectorSession = undefined,
    begun: Begun = .{},
    interrupt: Interrupt = .{ .aborts = true },
    heard: std.ArrayListUnmanaged(u8) = .empty,
    message: []const u8 = "",
    pauses: u32 = 0,
    failed: ?anyerror = null,

    fn hear(host: ?*anyopaque, message: []const u8) void {
        const self: *Client = @ptrCast(@alignCast(host.?));
        self.heard.appendSlice(testing.allocator, message) catch {};
    }

    fn dispatch(data: ?*anyopaque) callconv(.c) void {
        const self: *Client = @ptrCast(@alignCast(data.?));
        engine.inspectorDispatch(self.session, self.message);
    }

    /// `message`, in the pause; its answer has `words`.
    fn says(self: *Client, message: []const u8, words: []const u8) !void {
        self.heard.clearRetainingCapacity();
        self.message = message;
        engine.runInPause(self.agent, dispatch, self);
        errdefer std.debug.print("{s}: {s}\n", .{ message, self.heard.items });
        try testing.expect(std.mem.indexOf(u8, self.heard.items, words) != null);
    }

    fn atBreakpoint(host: ?*anyopaque, _: engine.InspectorGroup) void {
        const self: *Client = @ptrCast(@alignCast(host.?));
        self.pauses += 1;
        self.stands() catch |err| {
            self.failed = err;
        };
    }

    fn stands(self: *Client) !void {
        for (0..2) |_| {
            const requester = try std.Thread.spawn(.{}, Interrupt.requestWhenBegun, .{ self.agent, &self.begun, &self.interrupt });
            try self.says("{\"id\":1,\"method\":\"Runtime.evaluate\",\"params\":{\"expression\":\"begun(); for (;;);\"}}", "Execution was terminated");
            requester.join();
            try testing.expect(!self.interrupt.in_microtask.load(.acquire));
            // The next is not ended with it.
            try self.says("{\"id\":2,\"method\":\"Runtime.evaluate\",\"params\":{\"expression\":\"String(40 + 2)\"}}", "\"value\":\"42\"");
        }
        try testing.expectEqual(2, self.interrupt.calls.load(.acquire));
    }
};

test "a script that a client runs at a breakpoint is interrupted and aborted, and the one that stands there goes on" {
    if (does_none) return error.SkipZigTest;
    var page = try Page.make();
    defer page.end();
    var client: Client = .{ .agent = page.agent };
    defer client.heard.deinit(testing.allocator);
    try client.begun.define(page.realm);
    const steps: engine.InspectorClient = .{ .host = &client, .runMessageLoopOnPause = Client.atBreakpoint };
    engine.installInspectorClient(page.agent, &steps);
    defer engine.installInspectorClient(page.agent, null);
    client.session = try engine.inspectorConnect(page.agent, 1, .{ .context = &client, .send = Client.hear });
    defer engine.inspectorDisconnect(client.session);
    _ = try engine.inspectorContextCreated(&.{ .realm = page.realm, .group = 1, .origin = "https://cmds1.test", .aux_data = "{\"isDefault\":true}", .is_default = true });
    engine.inspectorDispatch(client.session, "{\"id\":1,\"method\":\"Debugger.enable\"}");
    // In a script, and in a microtask, whose checkpoint is under way.
    try ok(page.realm, "globalThis.after = ''; debugger; after += 'a script'; 'ok'");
    if (client.failed) |err| return err;
    client.interrupt = .{ .aborts = true };
    try ok(page.realm, "Promise.resolve().then(() => { debugger; after += ', a job'; }); Promise.resolve().then(() => { after += ', the next'; }); 'ok'");
    if (client.failed) |err| return err;
    try testing.expectEqual(2, client.pauses);
    try expect(page.realm, "after", "a script, a job, the next");
}

test "an interrupt that is asked for later comes to the script that runs then, once, and to none of an agent that has ended" {
    if (does_none) return error.SkipZigTest;
    var interrupt: Interrupt = .{ .aborts = false };
    {
        var page = try Page.make();
        defer page.end();
        var was_there: engine.BuiltinFunction = .{ .steps = Interrupt.wasThere, .data = &interrupt };
        try engine.defineBuiltinFunction(page.realm, "interrupted", 0, &was_there);
        // The second takes the first one's place.
        engine.requestInterruptLater(page.agent, Interrupt.callback, &interrupt, 1);
        engine.requestInterruptLater(page.agent, Interrupt.callback, &interrupt, 1);
        try ok(page.realm, "while (!interrupted()); 'ok'");
        try testing.expectEqual(1, interrupt.calls.load(.acquire));
        engine.requestInterruptLater(page.agent, Interrupt.callback, &interrupt, 1);
    }
    try testing.expect(interrupt.calls.load(.acquire) <= 2);
}
