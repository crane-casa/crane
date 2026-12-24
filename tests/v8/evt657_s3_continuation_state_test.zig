//! Lane evt657, scheduler (GitHub #58): engine.setContinuationState, what a task hands on to the jobs that come of it.
//!
//! V8 keeps one value with each promise reaction and each microtask, what was current when it was made, and has it current again while
//! the job runs (v8_wrapper.cpp, "The continuation state"). These hold the contract of the operation, with no scheduler: which jobs have
//! the state, whose it is, how long it lasts, and that nobody but the engine ever has the object that it is kept in.
//! tests/html/evt657_s3_yield_test.zig is about what `scheduler.yield()` makes of it.

const std = @import("std");
const testing = std.testing;
const engine = @import("engine");
const runtime = @import("runtime");
const page_mod = @import("evt657_page.zig");
const Page = page_mod.Page;

/// `state()` in a realm: the number that is the second value of the state of what runs now, as text, with a "+" when the first is a
/// platform object; or "none".
const Asked = struct {
    realm: runtime.Context,
    /// BORROWED by the realm.
    function: runtime.BuiltinFunction = undefined,
    /// What `microtask` found.
    found: ?f64 = null,

    fn define(self: *Asked) !void {
        self.function = .{ .steps = steps, .data = self };
        try engine.defineBuiltinFunction(self.realm, "state", 0, &self.function);
    }

    fn steps(data: ?*anyopaque, _: []const runtime.JSValue) runtime.EngineError!runtime.JSValue {
        const self: *Asked = @ptrCast(@alignCast(data.?));
        const second = engine.continuationStateValue(self.realm, 1) orelse return .fromStringRef("none");
        defer second.release();
        const first = engine.continuationStateValue(self.realm, 0);
        defer if (first) |value| value.release();
        const has_object = if (first) |value| engine.convertToPlatformObject(self.realm, value.borrow()) != null else false;
        return switch (@as(u32, @intFromFloat(second.borrow().asNumber() orelse return .fromStringRef("no number")))) {
            1 => if (has_object) .fromStringRef("1+") else .fromStringRef("1"),
            2 => if (has_object) .fromStringRef("2+") else .fromStringRef("2"),
            else => .fromStringRef("another number"),
        };
    }

    /// The steps of a microtask of the host's own, as a mutation observer's is.
    fn microtask(data: ?*anyopaque) void {
        const self: *Asked = @ptrCast(@alignCast(data.?));
        const second = engine.continuationStateValue(self.realm, 1) orelse return;
        defer second.release();
        self.found = second.borrow().asNumber();
    }
};

test "evt657 s3: every job that comes of a task has its state, as long as it takes to run, and nothing else has it" {
    var page = try Page.make();
    defer page.end();
    var asked: Asked = .{ .realm = page.realm };
    try asked.define();
    try page_mod.ok(page.realm,
        \\globalThis.signal = new AbortController().signal;
        \\globalThis.seen = [];
        \\globalThis.note = (what) => () => { seen.push(what + ' ' + state()); };
        \\globalThis.gate = new Promise((open) => { globalThis.open = open; });
        \\'ok'
    );
    try testing.expect(!engine.hasContinuationState(page.agent));
    const signal = try page_mod.platformObject(page.realm, "signal");
    try engine.setContinuationState(page.realm, &.{ .{ .instance = signal }, .{ .number = 2 } });
    try testing.expect(engine.hasContinuationState(page.agent));
    try engine.queueAgentMicrotask(page.realm, Asked.microtask, &asked);
    try page_mod.ok(page.realm,
        \\note('now')();
        \\Promise.resolve().then(note('then'));
        \\Promise.reject(1).catch(note('catch'));
        \\Promise.resolve().finally(note('finally'));
        \\queueMicrotask(note('a microtask'));
        \\(async () => { await null; note('an await')(); await { then(f) { note('a thenable')(); f(); } }; note('what follows it')(); })();
        \\gate.then(note('much later')).then(note('and what follows'));
        \\'ok'
    );
    // The checkpoint of that script has let every one but the last two run, and what set the state still has it.
    try testing.expectEqual(@as(?f64, 2), asked.found);
    try testing.expect(engine.hasContinuationState(page.agent));
    try engine.setContinuationState(page.realm, &.{});
    try testing.expect(!engine.hasContinuationState(page.agent));
    try page_mod.ok(page.realm, "note('no task')(); Promise.resolve().then(note('nor its jobs')); 'ok'");
    // Another task lets the last two go on. A state of its own is not theirs.
    try engine.setContinuationState(page.realm, &.{ .undefined, .{ .number = 1 } });
    try page_mod.ok(page.realm, "open(); note('another task')(); Promise.resolve().then(note('its jobs')); 'ok'");
    try engine.setContinuationState(page.realm, &.{});
    try page_mod.expect(page.realm, "seen.sort().join(', ')", "a microtask 2+, a thenable 2+, an await 2+, and what follows 2+, " ++
        "another task 1, catch 2+, finally 2+, its jobs 1, much later 2+, no task none, nor its jobs none, now 2+, then 2+, what follows it 2+");
}

test "evt657 s3: a state is its realm's, whichever realm's function has it" {
    var page = try Page.make();
    defer page.end();
    const frame = try page.frameRealm();
    var ours: Asked = .{ .realm = page.realm };
    try ours.define();
    var theirs: Asked = .{ .realm = frame };
    try theirs.define();
    try engine.setContinuationState(page.realm, &.{ .undefined, .{ .number = 1 } });
    // (Both functions ask from the page's own script and from the frame's.)
    try page_mod.expect(page.realm, "state()", "1");
    try page_mod.expect(frame, "state()", "none");
    try testing.expect(engine.hasContinuationState(page.agent));
    // The last one that is set is the one that is current: another realm's takes the place of ours.
    try engine.setContinuationState(frame, &.{ .undefined, .{ .number = 2 } });
    try page_mod.expect(page.realm, "state()", "none");
    try page_mod.expect(frame, "state()", "2");
    try engine.setContinuationState(page.realm, &.{});
    try page_mod.expect(frame, "state()", "none");
}

test "evt657 s3: what a state holds goes with the last job that waits with it" {
    var page = try Page.make();
    defer page.end();
    try page_mod.ok(page.realm, "globalThis.gate = new Promise((open) => { globalThis.open = open; }); globalThis.signal = new AbortController().signal; globalThis.kept = new WeakRef(signal); 'ok'");
    try engine.setContinuationState(page.realm, &.{ .{ .instance = try page_mod.platformObject(page.realm, "signal") }, .undefined });
    try page_mod.ok(page.realm, "gate.then(() => {}); globalThis.signal = undefined; 'ok'");
    try engine.setContinuationState(page.realm, &.{});
    for (0..3) |_| {
        try page_mod.ok(page.realm, "TestUtils.gc(); 'ok'");
        try page_mod.expect(page.realm, "String(kept.deref() instanceof AbortSignal)", "true");
    }
    // The job never comes: the promise that it waits for is gone.
    try page_mod.ok(page.realm, "globalThis.gate = globalThis.open = undefined; 'ok'");
    for (0..3) |_| try page_mod.ok(page.realm, "TestUtils.gc(); 'ok'");
    try page_mod.expect(page.realm, "String(kept.deref())", "undefined");
}

/// `abortAgent()`: the abort that a script deadline and a worker's end ask for.
fn abortSteps(data: ?*anyopaque, _: []const runtime.JSValue) runtime.EngineError!runtime.JSValue {
    engine.abortRunningScript(@ptrCast(@alignCast(data.?)));
    return .undefined;
}

test "evt657 s3: a state is taken back in an agent whose script was ended, and one that a job had is gone with it" {
    var page = try Page.make();
    defer page.end();
    var asked: Asked = .{ .realm = page.realm };
    try asked.define();
    const abort: runtime.BuiltinFunction = .{ .steps = abortSteps, .data = page.agent };
    try engine.defineBuiltinFunction(page.realm, "abortAgent", 0, &abort);
    for ([_][]const u8{ "abortAgent(); for (;;) {}", "(async () => { await null; abortAgent(); for (;;) {} })();" }) |script| {
        try engine.setContinuationState(page.realm, &.{ .undefined, .{ .number = 1 } });
        if (engine.evaluateClassicScriptToString(page.realm, .{ .utf8 = script }, "", null, testing.allocator, .{ .report = ignore, .host = null })) |got| testing.allocator.free(got) else |_| {}
        // The script is ended, and nothing runs yet.
        try engine.setContinuationState(page.realm, &.{});
        try testing.expect(!engine.hasContinuationState(page.agent));
        engine.resumeScripts(page.agent);
        try page_mod.expect(page.realm, "state()", "none");
    }
}

fn ignore(_: ?*anyopaque, _: *const engine.ErrorInfo) void {}

/// What a session's channel received since `forget`.
const Channel = struct {
    received: std.ArrayListUnmanaged(u8) = .empty,

    fn send(host: ?*anyopaque, message: []const u8) void {
        const self: *Channel = @ptrCast(@alignCast(host.?));
        self.received.appendSlice(testing.allocator, message) catch {};
        self.received.append(testing.allocator, '\n') catch {};
    }

    fn has(self: *const Channel, text: []const u8) bool {
        return std.mem.indexOf(u8, self.received.items, text) != null;
    }

    fn expect(self: *const Channel, text: []const u8) !void {
        if (self.has(text)) return;
        std.debug.print("\"{s}\" is not in: {s}\n", .{ text, self.received.items[0..@min(self.received.items.len, 2000)] });
        return error.NotReceived;
    }
};

const Debugged = struct {
    session: *engine.InspectorSession,
    channel: *Channel,

    fn ask(self: Debugged, comptime command: []const u8, args: anytype) !void {
        self.channel.received.clearRetainingCapacity();
        var buffer: [2048]u8 = undefined;
        engine.inspectorDispatch(self.session, try std.fmt.bufPrint(&buffer, "{{\"id\":1," ++ command ++ "}}", args));
    }

    /// The object id of the last answer, in `into`.
    fn objectId(self: Debugged, into: []u8) ![]const u8 {
        const marker = "\"objectId\":\"";
        const start = (std.mem.indexOf(u8, self.channel.received.items, marker) orelse return error.NoObjectId) + marker.len;
        const end = std.mem.indexOfScalarPos(u8, self.channel.received.items, start, '"') orelse return error.NoObjectId;
        return std.fmt.bufPrint(into, "{s}", .{self.channel.received.items[start..end]});
    }
};

/// The heap snapshot in `messages`, whose text is in its chunks, a JSON string each.
fn snapshotText(messages: []const u8) ![]u8 {
    var text: std.ArrayListUnmanaged(u8) = .empty;
    errdefer text.deinit(testing.allocator);
    var lines = std.mem.splitScalar(u8, messages, '\n');
    const marker = "\"chunk\":";
    while (lines.next()) |line| {
        const start = (std.mem.indexOf(u8, line, marker) orelse continue) + marker.len;
        const end = std.mem.lastIndexOfScalar(u8, line, '"') orelse return error.NoChunk;
        const chunk = try std.json.parseFromSlice([]const u8, testing.allocator, line[start .. end + 1], .{});
        defer chunk.deinit();
        try text.appendSlice(testing.allocator, chunk.value);
    }
    return text.toOwnedSlice(testing.allocator);
}

/// The numbers that a heap snapshot gives the objects whose constructor's name is `name`.
fn numbersOf(snapshot: []const u8, name: []const u8) !std.ArrayListUnmanaged(u64) {
    var found: std.ArrayListUnmanaged(u64) = .empty;
    errdefer found.deinit(testing.allocator);
    const Shape = struct { snapshot: struct { meta: struct { node_fields: []const []const u8 } }, nodes: []const u64, strings: []const []const u8 };
    const parsed = try std.json.parseFromSlice(Shape, testing.allocator, snapshot, .{ .ignore_unknown_fields = true });
    defer parsed.deinit();
    const fields = parsed.value.snapshot.meta.node_fields;
    const name_at = for (fields, 0..) |field, i| {
        if (std.mem.eql(u8, field, "name")) break i;
    } else return error.NoNames;
    const id_at = for (fields, 0..) |field, i| {
        if (std.mem.eql(u8, field, "id")) break i;
    } else return error.NoNumbers;
    var at: usize = 0;
    while (at < parsed.value.nodes.len) : (at += fields.len) {
        if (std.mem.eql(u8, parsed.value.strings[parsed.value.nodes[at + name_at]], name)) try found.append(testing.allocator, parsed.value.nodes[at + id_at]);
    }
    return found;
}

fn nobodyHasIt() !void {
    var page = try Page.make();
    defer page.end();
    var channel: Channel = .{};
    defer channel.received.deinit(testing.allocator);
    const session = try engine.inspectorConnect(page.agent, 1, .{ .context = &channel, .send = Channel.send });
    defer engine.inspectorDisconnect(session);
    const debugged: Debugged = .{ .session = session, .channel = &channel };
    const context = try engine.inspectorContextCreated(&.{ .realm = page.realm, .group = 1, .origin = "https://evt657.test", .aux_data = "{\"isDefault\":true}", .is_default = true });

    try page_mod.ok(page.realm, "globalThis.ofThePage = new (class OfThePage {})(); globalThis.controller = new AbortController(); globalThis.gate = new Promise((open) => { globalThis.open = open; }); 'ok'");
    try engine.setContinuationState(page.realm, &.{ .{ .instance = try signalOf(page.realm) }, .{ .number = 2 } });
    try page_mod.ok(page.realm, "globalThis.waits = (async () => { await gate; })(); 'ok'");
    try engine.setContinuationState(page.realm, &.{});

    // What a client is shown of the promise that a job waits for, and of the one that the job settles: what they are, and no more.
    for ([_][]const u8{ "gate", "waits" }) |promise| {
        try debugged.ask("\"method\":\"Runtime.evaluate\",\"params\":{{\"expression\":\"{s}\",\"contextId\":{d},\"generatePreview\":true}}", .{ promise, context });
        try channel.expect("\"value\":\"pending\"");
        var id: [128]u8 = undefined;
        try debugged.ask("\"method\":\"Runtime.getProperties\",\"params\":{{\"objectId\":\"{s}\",\"ownProperties\":true,\"generatePreview\":true}}", .{try debugged.objectId(&id)});
        try channel.expect("[[PromiseState]]");
        try testing.expect(!channel.has("ContinuationState") and !channel.has("AbortSignal"));
    }

    // A snapshot of the heap says that they are there: the state, and the one that the realm copies for each. The engine takes
    // it in a task of its own.
    try debugged.ask("\"method\":\"HeapProfiler.takeHeapSnapshot\",\"params\":{{\"reportProgress\":false}}", .{});
    while (!channel.has("\"id\":1")) if (!engine.runEngineTasks(page.agent)) break;
    try channel.expect("\"id\":1");
    const snapshot = try snapshotText(channel.received.items);
    defer testing.allocator.free(snapshot);
    var states = try numbersOf(snapshot, "ContinuationState");
    defer states.deinit(testing.allocator);
    try testing.expect(states.items.len >= 2);
    // A client that asks for an object by its number there gets none of them, where it gets any object of the page's.
    var asked: usize = 0;
    for (states.items) |number| {
        try debugged.ask("\"method\":\"HeapProfiler.getObjectByHeapObjectId\",\"params\":{{\"objectId\":\"{d}\"}}", .{number});
        if (channel.has("\"objectId\"")) {
            // Its constructor, a function that no script is given either, has the name too.
            try channel.expect("\"type\":\"function\"");
            continue;
        }
        try channel.expect("\"error\"");
        asked += 1;
    }
    try testing.expect(asked >= 2);
    var others = try numbersOf(snapshot, "OfThePage");
    defer others.deinit(testing.allocator);
    const given = for (others.items) |number| {
        try debugged.ask("\"method\":\"HeapProfiler.getObjectByHeapObjectId\",\"params\":{{\"objectId\":\"{d}\"}}", .{number});
        if (channel.has("\"className\":\"OfThePage\"")) break true;
    } else false;
    try testing.expect(given);

    // Nor does a query for all that inherits something.
    try debugged.ask("\"method\":\"Runtime.evaluate\",\"params\":{{\"expression\":\"Object.prototype\",\"contextId\":{d}}}", .{context});
    var id: [128]u8 = undefined;
    try debugged.ask("\"method\":\"Runtime.queryObjects\",\"params\":{{\"prototypeObjectId\":\"{s}\"}}", .{try debugged.objectId(&id)});
    try debugged.ask("\"method\":\"Runtime.callFunctionOn\",\"params\":{{\"objectId\":\"{s}\",\"returnByValue\":true,\"functionDeclaration\":\"function () {{ return 'of null: ' + this.filter((one) => Object.getPrototypeOf(one) === null && Reflect.ownKeys(one).length === 0).length; }}\"}}", .{try debugged.objectId(&id)});
    try channel.expect("\"of null: 0\"");
}

fn signalOf(realm: runtime.Context) !*runtime.Instance {
    try page_mod.ok(realm, "globalThis.signal = controller.signal; 'ok'");
    return page_mod.platformObject(realm, "signal");
}

test "evt657 s3: no script and no DevTools client is ever given what a state is kept in" {
    if (engine.capabilities.inspector_protocol != .unsupported) try nobodyHasIt() else return error.SkipZigTest;
}
