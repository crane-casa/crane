//! An agent that waits for its isolate (engine.AgentOptions.waits; GitHub #1981), asked of the adapter itself: what is written down while it waits is what
//! the isolate has, through collections.
//!
//! - Guarded: a keep of a node that was taken before the isolate holds the wrapper that comes after it, as often as it was taken.
//! - Guarded: the host's microtasks run in the order they were queued, across the isolate's coming in the middle of a checkpoint, and none runs inside another.
//! - Guarded: a native frame that began before the isolate keeps what it is handed until it is left.
//! - Guarded: interrupts asked before the isolate come once each, in their order, and an agent that ends without one runs none.
//! - Guarded: an agent that ends without an isolate runs the microtasks it was left with, and frees everything.

const std = @import("std");
const testing = std.testing;
const test_process = @import("test_process.zig");
const runtime = @import("runtime");
const engine = @import("engine");
const interfaces = @import("interfaces");
const dom = @import("dom");
const expect = @import("evt657_page.zig").expect;

const no_hooks: engine.HostHooks = .{};

const Page = struct {
    own_runtime: test_process.OwnRuntime,
    agent: *engine.Agent,
    realm: runtime.Context,

    fn open() !Page {
        const own_runtime = test_process.OwnRuntime.begin(testing.allocator);
        errdefer own_runtime.end();
        const agent = try engine.createAgent(.{ .can_block = false, .from_snapshot = false, .hooks = &no_hooks, .allocator = testing.allocator, .waits = true });
        errdefer engine.destroyAgent(agent);
        const Host = struct {
            fn create(realm: runtime.Context, _: runtime.JSValue, _: ?*anyopaque) ?*runtime.Instance {
                return interfaces.Window.init(testing.allocator, realm) catch null;
            }
        };
        const realm = try engine.createWindowRealm(&.{
            .agent_cluster_cross_origin_isolated = true,
            .agent = agent,
            .allocator = testing.allocator,
            .from_snapshot = false,
            .timer = null,
            .origin = "https://waiting.test",
            .create_global_object = Host.create,
            .waits = true,
        });
        return .{ .own_runtime = own_runtime, .agent = agent, .realm = realm };
    }

    fn close(self: Page) void {
        engine.destroyWindowRealm(self.realm, .global_detached);
        engine.destroyAgent(self.agent);
        self.own_runtime.end();
    }

    fn collect(self: Page) void {
        for (0..2) |_| engine.requestGarbageCollection(self.agent);
    }
};

/// The isolates that the process has made.
fn isolates() !i64 {
    const counters = try engine.diagnosticCounters(testing.allocator);
    defer testing.allocator.free(counters);
    for (counters) |c| if (std.mem.eql(u8, c.name, "engine_agents_made")) return c.value;
    return error.CounterMissing;
}

test "a keep of a node from before the isolate holds the wrapper that comes after it" {
    const page: Page = try .open();
    defer page.close();
    const before = try isolates();
    const document = try interfaces.Document.init(testing.allocator, page.realm);
    defer dom.node_creation.destroyUninserted(document);
    try dom.document_internals.setDocumentType(document, .html);
    try dom.document_internals.setContentType(document, "text/html");
    const element = try interfaces.Document.call_createElement(document, runtime.DOMString.initInterned("p"), .notPassed());
    const generation = runtime.SlabAllocator.generationOf(element);
    // Three on their way, one of which is over before anybody asks.
    for (0..3) |_| try engine.keepPlatformObjectAliveChecked(element);
    engine.releasePlatformObject(element);
    page.collect();
    try testing.expectEqual(before, try isolates());

    try expect(page.realm, "String(1)", "1");
    try testing.expectEqual(before + 1, try isolates());
    (try engine.retainValue(page.realm, .{ .instance = element })).release();
    for (0..2) |_| {
        page.collect();
        try testing.expect(engine.hasWrapper(element));
        // The first of the two: the other holds it still. Behind the second nothing does.
        engine.releasePlatformObject(element);
    }
    // And its wrapper was the last that held the element.
    page.collect();
    try testing.expect(runtime.SlabAllocator.generationOf(element) != generation);
}

/// What has run, a letter each.
const Order = struct {
    page: *const Page,
    text: [16]u8 = undefined,
    len: usize = 0,

    fn say(self: *Order, letter: u8) void {
        self.text[self.len] = letter;
        self.len += 1;
    }

    fn said(self: *const Order) []const u8 {
        return self.text[0..self.len];
    }

    fn Step(comptime letter: u8) type {
        return struct {
            fn run(data: ?*anyopaque) void {
                const self: *Order = @ptrCast(@alignCast(data.?));
                self.say(letter);
            }
        };
    }

    /// The first script of the agent runs in it, whose end is no checkpoint, for this is one.
    fn script(data: ?*anyopaque) void {
        const self: *Order = @ptrCast(@alignCast(data.?));
        self.say('(');
        expect(self.page.realm, "String([1, 2].length)", "2") catch self.say('!');
        engine.queueMicrotask(self.page.agent, Step('d').run, self) catch self.say('!');
        self.say(')');
    }
};

test "the host's microtasks run in their order, and the isolate comes in the middle of them" {
    const page: Page = try .open();
    defer page.close();
    const before = try isolates();
    var order: Order = .{ .page = &page };
    try engine.queueMicrotask(page.agent, Order.Step('a').run, &order);
    try engine.performMicrotaskCheckpoint(page.agent);
    try testing.expectEqualStrings("a", order.said());
    try testing.expectEqual(before, try isolates());

    try engine.queueMicrotask(page.agent, Order.Step('b').run, &order);
    try engine.queueMicrotask(page.agent, Order.script, &order);
    try engine.queueAgentMicrotask(page.realm, Order.Step('c').run, &order);
    page.collect();
    try testing.expect(!engine.performingMicrotaskCheckpoint(page.agent));
    try engine.performMicrotaskCheckpoint(page.agent);
    try testing.expectEqualStrings("ab()cd", order.said());
    try testing.expectEqual(before + 1, try isolates());
    page.collect();
    try engine.performMicrotaskCheckpoint(page.agent);
    try testing.expectEqualStrings("ab()cd", order.said());
}

test "a native frame from before the isolate keeps what it is handed, until it is left" {
    const page: Page = try .open();
    defer page.close();
    const outer = engine.enterNativeFrame(page.agent);
    const inner = engine.enterNativeFrame(page.agent);
    try expect(page.realm, "String(1)", "1");
    const made = try interfaces.Headers.init(testing.allocator, page.realm);
    const generation = runtime.SlabAllocator.generationOf(made);
    try testing.expect(engine.keepInNativeFrame(made));
    page.collect();
    try testing.expectEqual(generation, runtime.SlabAllocator.generationOf(made));
    try testing.expect(engine.hasWrapper(made));
    inner.leave();
    page.collect();
    try testing.expect(runtime.SlabAllocator.generationOf(made) != generation);
    // The outer one stands, and keeps as any.
    const other = try interfaces.Headers.init(testing.allocator, page.realm);
    const others = runtime.SlabAllocator.generationOf(other);
    try testing.expect(engine.keepInNativeFrame(other));
    page.collect();
    try testing.expectEqual(others, runtime.SlabAllocator.generationOf(other));
    outer.leave();
    page.collect();
    try testing.expect(runtime.SlabAllocator.generationOf(other) != others);
}

/// An interrupt that says its letter.
const Interrupt = struct {
    order: *Order,
    agent: *engine.Agent,
    letter: u8,

    fn run(agent: *engine.Agent, data: ?*anyopaque) callconv(.c) void {
        const self: *Interrupt = @ptrCast(@alignCast(data.?));
        // By the name that its host has for it.
        self.order.say(if (agent == self.agent) self.letter else '!');
    }
};

test "interrupts from before the isolate come once each, in their order" {
    const page: Page = try .open();
    defer page.close();
    var order: Order = .{ .page = &page };
    var asked: [3]Interrupt = undefined;
    for (&asked, "abc") |*one, letter| {
        one.* = .{ .order = &order, .agent = page.agent, .letter = letter };
        engine.requestInterrupt(page.agent, Interrupt.run, one);
    }
    page.collect();
    try testing.expectEqualStrings("", order.said());
    for (0..2) |_| {
        try expect(page.realm, "(() => { let n = 0; for (let i = 0; i < 100; i++) n += i; return String(n) })()", "4950");
        try testing.expectEqualStrings("abc", order.said());
    }
    // And one more now that there is one.
    engine.requestInterrupt(page.agent, Interrupt.run, &asked[0]);
    try expect(page.realm, "(() => { let n = 0; for (let i = 0; i < 100; i++) n += i; return String(n) })()", "4950");
    try testing.expectEqualStrings("abca", order.said());
}

test "an agent that ends without an isolate runs what it was left with, and no interrupt" {
    var order: Order = undefined;
    const before = try isolates();
    {
        const page: Page = try .open();
        defer page.close();
        order = .{ .page = &page };
        var asked: Interrupt = .{ .order = &order, .agent = page.agent, .letter = '!' };
        engine.requestInterrupt(page.agent, Interrupt.run, &asked);
        try engine.queueMicrotask(page.agent, Order.Step('a').run, &order);
        try engine.queueAgentMicrotask(page.realm, Order.Step('b').run, &order);
        const frame = engine.enterNativeFrame(page.agent);
        frame.leave();
    }
    try testing.expectEqualStrings("ab", order.said());
    try testing.expectEqual(before, try isolates());
}
