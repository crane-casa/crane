const std = @import("std");
const testing = std.testing;
const AgentState = @import("html_core").custom_element_agent.AgentState;

const Counts = struct { held: usize = 0, released: usize = 0, dropped: usize = 0 };
const Root = struct {
    counts: *Counts,
    pub fn release(self: Root) void {
        self.counts.released += 1;
    }
};
const Payload = struct {
    value: u32,
    counts: *Counts,
    pub fn deinit(self: *Payload) void {
        self.counts.dropped += 1;
    }
};
fn realmIsLive(realm: u32) bool {
    return realm != 99;
}
const Returns = @import("html_core").custom_element_returns.PendingReturns(u32, Root);
/// What the agent asks to be kept while it has a record: from the first one's element to the last one's end.
const Waiting = struct {
    begun: usize = 0,
    ended: usize = 0,
    first: u32 = 0,

    pub fn begin(self: *Waiting, element: u32) void {
        std.debug.assert(self.begun == self.ended);
        self.begun += 1;
        self.first = element;
    }

    pub fn end(self: *Waiting) void {
        self.ended += 1;
        std.debug.assert(self.begun == self.ended);
    }
};
const State = AgentState(u32, u32, Payload, u32, Root, Waiting, Returns, realmIsLive);
fn acquire(counts: *Counts, _: u32) !Root {
    counts.held += 1;
    return .{ .counts = counts };
}
const Log = struct {
    state: *State,
    counts: *Counts,
    values: [16]u32 = undefined,
    len: usize = 0,
    cancel_on: ?u32 = null,
    fn invoke(self: *Log, _: u32, reaction: *Payload) void {
        self.values[self.len] = reaction.value;
        self.len += 1;
        if (self.cancel_on == reaction.value) {
            self.cancel_on = null;
            self.state.clearRealm(10);
            // A freed instance address may be reused in another realm. Its
            // old element-queue slot must not invoke this new object's work.
            _ = self.state.enqueue(self.counts, 1, 20, .{ .value = 4, .counts = self.counts }, acquire) catch unreachable;
        }
    }
};

test "CE agent: realm cleanup drops only that realm and releases its roots" {
    var state = State.init(testing.allocator);
    defer state.deinit();
    var counts = Counts{};
    var log = Log{ .state = &state, .counts = &counts };
    state.begin();
    _ = try state.enqueue(&counts, 1, 10, .{ .value = 1, .counts = &counts }, acquire);
    _ = try state.enqueue(&counts, 1, 10, .{ .value = 2, .counts = &counts }, acquire);
    _ = try state.enqueue(&counts, 2, 20, .{ .value = 3, .counts = &counts }, acquire);
    try testing.expectEqual(@as(usize, 2), counts.held);
    state.clearRealm(10);
    try testing.expectEqual(@as(usize, 2), counts.dropped);
    try testing.expectEqual(@as(usize, 1), counts.released);
    state.end(&log, Log.invoke);
    try testing.expectEqualSlices(u32, &.{3}, log.values[0..log.len]);
    try testing.expectEqual(counts.held, counts.released);
    try testing.expectEqual(@as(usize, 3), counts.dropped);
}

test "CE agent: realm teardown during invocation leaves no stale element access" {
    var state = State.init(testing.allocator);
    defer state.deinit();
    var counts = Counts{};
    var log = Log{ .state = &state, .counts = &counts, .cancel_on = 1 };
    state.begin();
    _ = try state.enqueue(&counts, 1, 10, .{ .value = 1, .counts = &counts }, acquire);
    _ = try state.enqueue(&counts, 1, 10, .{ .value = 2, .counts = &counts }, acquire);
    _ = try state.enqueue(&counts, 2, 20, .{ .value = 3, .counts = &counts }, acquire);
    state.end(&log, Log.invoke);
    // The new object's reaction joins the queue being invoked (the queue
    // stays current while it runs: Blink, WebKit, Gecko) and runs from its
    // own slot, after element 2's: the old slots at its reused address run
    // nothing - [1, 4, 3] would be the stale access.
    try testing.expectEqualSlices(u32, &.{ 1, 3, 4 }, log.values[0..log.len]);
    try testing.expectEqual(counts.held, counts.released);
    try testing.expectEqual(@as(usize, 4), counts.dropped);
    try testing.expect(!state.queues.processing_backup);
    state.invokeBackup(&log, Log.invoke);
    try testing.expectEqualSlices(u32, &.{ 1, 3, 4 }, log.values[0..log.len]);
}

test "CE agent: an element waits while a reaction is in its own queue, not while one of them runs" {
    var state = State.init(testing.allocator);
    defer state.deinit();
    var counts = Counts{};
    const Asked = struct {
        state: *State,
        answers: [2][2]bool = undefined,
        len: usize = 0,
        fn invoke(self: *@This(), _: u32, _: *Payload) void {
            self.answers[self.len] = .{ self.state.waitsFor(1), self.state.waitsFor(2) };
            self.len += 1;
        }
    };
    var asked: Asked = .{ .state = &state };
    try testing.expect(!state.waitsFor(1));
    state.begin();
    _ = try state.enqueue(&counts, 1, 10, .{ .value = 1, .counts = &counts }, acquire);
    _ = try state.enqueue(&counts, 2, 10, .{ .value = 2, .counts = &counts }, acquire);
    try testing.expect(state.waitsFor(1) and state.waitsFor(2) and !state.waitsFor(3));
    state.end(&asked, Asked.invoke);
    try testing.expectEqualSlices([2]bool, &.{ .{ false, true }, .{ false, false } }, asked.answers[0..asked.len]);
    try testing.expect(!state.waitsFor(1) and !state.waitsFor(2));
}

test "CE agent: a cancelled backup microtask can later run safely" {
    var state = State.init(testing.allocator);
    defer state.deinit();
    var counts = Counts{};
    var log = Log{ .state = &state, .counts = &counts };
    try testing.expect(try state.enqueue(&counts, 1, 10, .{ .value = 1, .counts = &counts }, acquire));
    state.clearRealm(10);
    try testing.expectEqual(@as(usize, 1), counts.dropped);
    try testing.expectEqual(counts.held, counts.released);
    state.invokeBackup(&log, Log.invoke);
    try testing.expectEqual(@as(usize, 0), log.len);
}

test "CE agent: rejected microtask scheduling drops work and permits rescheduling" {
    var state = State.init(testing.allocator);
    defer state.deinit();
    var counts = Counts{};
    var log = Log{ .state = &state, .counts = &counts };
    try testing.expect(try state.enqueue(&counts, 1, 10, .{ .value = 1, .counts = &counts }, acquire));
    state.cancelBackup();
    try testing.expectEqual(@as(usize, 1), counts.dropped);
    try testing.expectEqual(counts.held, counts.released);
    try testing.expect(try state.enqueue(&counts, 1, 10, .{ .value = 2, .counts = &counts }, acquire));
    state.invokeBackup(&log, Log.invoke);
    try testing.expectEqualSlices(u32, &.{2}, log.values[0..log.len]);
    try testing.expectEqual(counts.held, counts.released);
}

test "CE agent: a place in the current element queue is one that a scope around it, one inside it, or the backup queue does not give" {
    var state = State.init(testing.allocator);
    defer state.deinit();
    var counts = Counts{};
    var log = Log{ .state = &state, .counts = &counts };
    try testing.expect(!state.waitsHere(1));
    state.begin();
    _ = try state.enqueue(&counts, 1, 10, .{ .value = 1, .counts = &counts }, acquire);
    try testing.expect(state.waitsHere(1) and !state.waitsHere(2));
    // A scope inside it has a queue of its own, which has the element when it is put there.
    state.begin();
    try testing.expect(state.waitsFor(1) and !state.waitsHere(1));
    _ = try state.enqueue(&counts, 1, 10, .{ .value = 2, .counts = &counts }, acquire);
    try testing.expect(state.waitsHere(1));
    // What waits goes to the backup queue with the scope: no other scope as deep as that one has it.
    try testing.expect(try state.deferCurrent());
    try testing.expect(state.waitsFor(1) and !state.waitsHere(1));
    state.begin();
    try testing.expect(!state.waitsHere(1));
    state.end(&log, Log.invoke);
    state.end(&log, Log.invoke);
    try testing.expectEqualSlices(u32, &.{ 1, 2 }, log.values[0..log.len]);
    try testing.expect(!state.waitsHere(1));
    // With no scope open the current one is the backup queue.
    _ = try state.enqueue(&counts, 1, 10, .{ .value = 3, .counts = &counts }, acquire);
    try testing.expect(state.waitsHere(1));
    state.begin();
    try testing.expect(!state.waitsHere(1));
    state.end(&log, Log.invoke);
    state.invokeBackup(&log, Log.invoke);
    try testing.expectEqualSlices(u32, &.{ 1, 2, 3 }, log.values[0..log.len]);
}

test "CE agent: deferring a scope keeps its roots until the backup invocation" {
    var state = State.init(testing.allocator);
    defer state.deinit();
    var counts = Counts{};
    var log = Log{ .state = &state, .counts = &counts };
    state.begin();
    _ = try state.enqueue(&counts, 1, 10, .{ .value = 1, .counts = &counts }, acquire);
    try testing.expect(try state.deferCurrent());
    try testing.expectEqual(@as(usize, 0), counts.released);
    state.invokeBackup(&log, Log.invoke);
    try testing.expectEqualSlices(u32, &.{1}, log.values[0..log.len]);
    try testing.expectEqual(counts.held, counts.released);
}

test "CE agent: a destroyed element address gets a new identity in the same realm" {
    var state = State.init(testing.allocator);
    defer state.deinit();
    var counts = Counts{};
    var log = Log{ .state = &state, .counts = &counts };
    state.begin();
    _ = try state.enqueue(&counts, 1, 10, .{ .value = 1, .counts = &counts }, acquire);
    _ = try state.enqueue(&counts, 2, 10, .{ .value = 2, .counts = &counts }, acquire);
    state.cancelElement(1);
    state.cancelElement(1);
    try testing.expectEqual(@as(usize, 1), counts.released);
    try testing.expectEqual(@as(usize, 1), counts.dropped);
    _ = try state.enqueue(&counts, 1, 10, .{ .value = 3, .counts = &counts }, acquire);
    state.end(&log, Log.invoke);
    try testing.expectEqualSlices(u32, &.{ 2, 3 }, log.values[0..log.len]);
    try testing.expectEqual(counts.held, counts.released);
    try testing.expectEqual(@as(usize, 3), counts.dropped);
}

test "CE agent: realm cleanup empties constructor entries, which stay until they pop" {
    var state = State.init(testing.allocator);
    defer state.deinit();
    // Each in the frame of its construction.
    var outer: State.ActiveConstructor = .{ .definition = 1, .registry = 100, .realm = 10 };
    var inner: State.ActiveConstructor = .{ .definition = 2, .registry = 200, .realm = 20 };
    state.pushConstructor(&outer);
    state.pushConstructor(&inner);
    try testing.expect(state.active_constructors == &inner and inner.outer == &outer and outer.outer == null);
    try testing.expect(!state.isIdle());
    state.clearRealm(10);
    try testing.expectEqual(@as(?u32, null), outer.definition);
    try testing.expectEqual(@as(?u32, null), outer.registry);
    try testing.expectEqual(@as(?u32, 2), inner.definition);
    try testing.expectEqual(@as(?u32, 200), inner.registry);
    state.popConstructor(&inner);
    state.popConstructor(&outer);
    try testing.expect(state.isIdle());
}

test "CE agent: pending return holds are released when the agent ends before its microtask" {
    var counts = Counts{};
    var state = State.init(testing.allocator);
    _ = try state.returns.append(10, try acquire(&counts, 1));
    state.deinit();
    try testing.expectEqual(counts.held, counts.released);
}

test "CE agent: invocation skips a retired realm even when unloading missed its queue" {
    var counts = Counts{};
    var state = State.init(testing.allocator);
    defer state.deinit();
    var log = Log{ .state = &state, .counts = &counts };
    state.begin();
    _ = try state.enqueue(&counts, 1, 99, .{ .value = 1, .counts = &counts }, acquire);
    state.end(&log, Log.invoke);
    try testing.expectEqual(@as(usize, 0), log.len);
    try testing.expectEqual(@as(usize, 1), counts.dropped);
    try testing.expectEqual(counts.held, counts.released);
}

test "CE agent: pre-agent cleanup drops callbacks, return roots and constructor entries exactly once" {
    var counts = Counts{};
    var state = State.init(testing.allocator);
    _ = try state.enqueue(&counts, 1, 99, .{ .value = 1, .counts = &counts }, acquire);
    _ = try state.returns.append(10, try acquire(&counts, 2));
    var constructing: State.ActiveConstructor = .{ .definition = 3, .registry = 4, .realm = 99 };
    state.pushConstructor(&constructing);
    state.releasePending();
    try testing.expect(constructing.definition == null and constructing.registry == null);
    try testing.expectEqual(@as(usize, 1), counts.dropped);
    try testing.expectEqual(counts.held, counts.released);
    state.releasePending();
    state.popConstructor(&constructing);
    state.deinit();
    try testing.expectEqual(@as(usize, 1), counts.dropped);
    try testing.expectEqual(counts.held, counts.released);
}

fn allocationFailures(allocator: std.mem.Allocator) !void {
    var counts = Counts{};
    var accepted: usize = 0;
    var state = State.init(allocator);
    defer {
        state.deinit();
        std.debug.assert(counts.held == counts.released);
        std.debug.assert(counts.dropped == accepted);
    }
    for (0..24) |i| {
        _ = try state.enqueue(&counts, @intCast(i % 8), @intCast(i % 2), .{ .value = @intCast(i), .counts = &counts }, acquire);
        accepted += 1;
    }
}

test "CE agent: failed enqueue releases acquired roots and leaves payload with caller" {
    try testing.checkAllAllocationFailures(testing.allocator, allocationFailures, .{});
}

test "CE agent: the engine is asked to keep what waits from the first record until none is left, once" {
    var state = State.init(testing.allocator);
    defer state.deinit();
    var counts = Counts{};
    var log = Log{ .state = &state, .counts = &counts };
    try testing.expectEqual(@as(usize, 0), state.waiting.begun);
    state.begin();
    _ = try state.enqueue(&counts, 7, 10, .{ .value = 1, .counts = &counts }, acquire);
    _ = try state.enqueue(&counts, 8, 10, .{ .value = 2, .counts = &counts }, acquire);
    try testing.expectEqual(@as(usize, 1), state.waiting.begun);
    try testing.expectEqual(@as(u32, 7), state.waiting.first);
    try testing.expectEqual(@as(usize, 0), state.waiting.ended);
    state.end(&log, Log.invoke);
    try testing.expectEqual(@as(usize, 1), state.waiting.ended);
    // Nothing waits: an empty scope asks nothing.
    state.begin();
    state.end(&log, Log.invoke);
    try testing.expectEqual(@as(usize, 1), state.waiting.begun);
    // One whose element is cancelled still ends it.
    try testing.expect(try state.enqueue(&counts, 9, 10, .{ .value = 3, .counts = &counts }, acquire));
    state.cancelElement(9);
    state.invokeBackup(&log, Log.invoke);
    try testing.expectEqual(@as(usize, 2), state.waiting.begun);
    try testing.expectEqual(@as(usize, 2), state.waiting.ended);
}

/// Counts what each element was handed, for scopes of more elements than a `Log` has room for.
const Tally = struct {
    of: [200]u32 = @splat(0),

    fn invoke(self: *Tally, element: u32, _: *Payload) void {
        self.of[element] += 1;
    }
};

test "CE agent: each element has one record, whether few wait or many, and an ended one is used again" {
    var state = State.init(testing.allocator);
    defer state.deinit();
    var counts = Counts{};
    for ([_]u32{ 1, 8, 9, 10, 40, 150, 3 }) |n| {
        var tally: Tally = .{};
        const held = counts.held;
        state.begin();
        // Every element twice, the second time once all of them have a record.
        for (0..2) |_| for (0..n) |element| {
            _ = try state.enqueue(&counts, @intCast(element), 10, .{ .value = 0, .counts = &counts }, acquire);
        };
        try testing.expectEqual(n, counts.held - held);
        try testing.expectEqual(@as(usize, n), state.record_count);
        state.end(&tally, Tally.invoke);
        for (tally.of[0..n]) |times| try testing.expectEqual(@as(u32, 2), times);
        try testing.expectEqual(counts.held, counts.released);
        try testing.expectEqual(@as(usize, 0), state.record_count);
        try testing.expect(state.spare_count <= 32);
    }
}

test "CE agent: a cancelled element's address is a new element's among many too" {
    var state = State.init(testing.allocator);
    defer state.deinit();
    var counts = Counts{};
    var tally: Tally = .{};
    state.begin();
    for (0..20) |element| _ = try state.enqueue(&counts, @intCast(element), 10, .{ .value = 0, .counts = &counts }, acquire);
    state.cancelElement(5);
    try testing.expectEqual(@as(usize, 1), counts.released);
    try testing.expectEqual(@as(usize, 1), counts.dropped);
    _ = try state.enqueue(&counts, 5, 10, .{ .value = 0, .counts = &counts }, acquire);
    _ = try state.enqueue(&counts, 5, 10, .{ .value = 0, .counts = &counts }, acquire);
    try testing.expectEqual(@as(usize, 21), counts.held);
    state.end(&tally, Tally.invoke);
    for (tally.of[0..20], 0..) |times, element| try testing.expectEqual(@as(u32, if (element == 5) 2 else 1), times);
    try testing.expectEqual(counts.held, counts.released);
}

test "CE agent: a scope like the last one makes no block" {
    var failing = testing.FailingAllocator.init(testing.allocator, .{});
    var state = State.init(failing.allocator());
    defer state.deinit();
    var counts = Counts{};
    var tally: Tally = .{};
    const Scope = struct {
        fn run(of: *State, roots: *Counts, to: *Tally) !void {
            of.begin();
            for (0..12) |element| {
                _ = try of.enqueue(roots, @intCast(element), 10, .{ .value = 0, .counts = roots }, acquire);
                _ = try of.enqueue(roots, @intCast(element), 10, .{ .value = 0, .counts = roots }, acquire);
            }
            of.end(to, Tally.invoke);
        }
    };
    try Scope.run(&state, &counts, &tally);
    const made = failing.allocations;
    for (0..50) |_| try Scope.run(&state, &counts, &tally);
    try testing.expectEqual(made, failing.allocations);
    try testing.expectEqual(counts.held, counts.released);
}
