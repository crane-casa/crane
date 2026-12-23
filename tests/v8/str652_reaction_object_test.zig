//! engine.reactToPromiseFor: a reaction whose steps run on a platform object keeps it by a link of the promise's own, and roots nothing
//! (GitHub #652). And engine.createPromiseOfUndefined, the promise a reaction with one step that returns undefined gives.
//!
//! Pinned here: the object lives while the promise can still settle and until the step is over, however little else reaches it; the steps run
//! once, in the realm that reacted, in the promise's order with script's own reactions; a promise nobody can settle is collected with the
//! object, and the reaction ends in `dropped`; so it does when the object's own realm has ended first. What the streams make of it is
//! str652_pending_promise_test.zig's.

const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const protocol = @import("engine");
const interfaces = @import("interfaces");
const rounds_lib = @import("handle_rounds.zig");
const collect_now = @import("collect_now.zig");

const Object = struct {
    instance: *runtime.Instance,
    generation: u64,

    /// A platform object of `realm` that nothing has yet.
    fn make(page: *rounds_lib.Page, realm: runtime.Context) !Object {
        const instance = try interfaces.EventTarget.init(page.allocator, realm);
        return .{ .instance = instance, .generation = runtime.SlabAllocator.generationOf(instance) };
    }

    fn alive(self: Object) bool {
        return runtime.SlabAllocator.generationOf(self.instance) == self.generation;
    }
};

const Seen = struct {
    fulfilled: usize = 0,
    rejected: usize = 0,
    dropped: usize = 0,
    object: Object,
    /// As the step ran: the current realm, whether the object was there, and how much script had logged.
    realm: ?runtime.Context = null,
    object_alive: bool = false,

    fn step(self: *Seen) void {
        self.realm = protocol.currentRealm();
        self.object_alive = self.object.alive();
    }

    fn onFulfilled(data: ?*anyopaque, _: runtime.JSValue) void {
        const self: *Seen = @ptrCast(@alignCast(data.?));
        self.fulfilled += 1;
        self.step();
    }

    fn onRejected(data: ?*anyopaque, _: runtime.JSValue) void {
        const self: *Seen = @ptrCast(@alignCast(data.?));
        self.rejected += 1;
        self.step();
    }

    fn onDropped(data: ?*anyopaque) void {
        const self: *Seen = @ptrCast(@alignCast(data.?));
        self.dropped += 1;
    }

    const steps: protocol.PromiseReactionSteps = .{ .fulfilled = onFulfilled, .rejected = onRejected, .dropped = onDropped };

    fn expectRan(self: *const Seen, fulfilled: usize, rejected: usize, dropped: usize) !void {
        try testing.expectEqual(fulfilled, self.fulfilled);
        try testing.expectEqual(rejected, self.rejected);
        try testing.expectEqual(dropped, self.dropped);
    }
};

const Ignored = struct {
    fn report(_: ?*anyopaque, _: *const protocol.ErrorInfo) void {}
    const reporter: protocol.Reporter = .{ .report = report, .host = null };
};

/// The value of `source` in the page's realm. OWNED.
fn value(page: *rounds_lib.Page, source: []const u8) !protocol.Owned {
    return protocol.evaluateClassicScript(page.realm, .{ .utf8 = source }, "", null, Ignored.reporter);
}

fn react(page: *rounds_lib.Page, realm: runtime.Context, promise: []const u8, seen: *Seen) !void {
    const p = try value(page, promise);
    defer p.release();
    try protocol.reactToPromiseFor(realm, p.borrow(), &Seen.steps, seen, seen.object.instance);
}

fn turns(page: *rounds_lib.Page) !void {
    for (0..4) |_| try protocol.performMicrotaskCheckpoint(page.agent);
}

fn collect(page: *rounds_lib.Page) !void {
    try rounds_lib.expectEval(page.realm, "collectNow(); 'ok'", "ok");
}

test "the object lives while the promise can settle, and the step runs once, in the realm that reacted" {
    var page: rounds_lib.Page = undefined;
    try page.start("https://str652-reaction-object.test");
    defer page.end();
    const other = try page.newRealm("https://str652-reaction-object.test");
    defer protocol.destroyWindowRealm(other, .global_detached);
    try collect_now.install(&page);
    defer collect_now.watched = null;

    // Script keeps what settles each promise, and nothing keeps the objects.
    try rounds_lib.expectEval(page.realm, "globalThis.log = []; globalThis.first = Promise.withResolvers(); globalThis.second = Promise.withResolvers(); first.promise.then(() => log.push('before')); 'ok'", "ok");
    var one: Seen = .{ .object = try .make(&page, other) };
    var two: Seen = .{ .object = try .make(&page, page.realm) };
    try react(&page, other, "first.promise", &one);
    try react(&page, page.realm, "second.promise", &two);
    try rounds_lib.expectEval(page.realm, "first.promise.then(() => log.push('after')); first = first.resolve; second = second.reject; 'ok'", "ok");
    for (0..2) |_| {
        try collect(&page);
        try turns(&page);
    }
    try testing.expect(one.object.alive() and two.object.alive());
    try one.expectRan(0, 0, 0);
    try two.expectRan(0, 0, 0);

    // Settled, and collected once more before the job runs.
    try rounds_lib.expectEval(page.realm, "first(1); second('no'); collectNow(); 'ok'", "ok");
    try turns(&page);
    try rounds_lib.expectEval(page.realm, "log.join()", "before,after");
    try one.expectRan(1, 0, 0);
    try two.expectRan(0, 1, 0);
    try testing.expect(one.object_alive and two.object_alive);
    try testing.expect(one.realm.?.engine_ctx == other.engine_ctx and two.realm.?.engine_ctx == page.realm.engine_ctx);

    // The step over, nothing keeps them any more: not the promise, not the pooled function.
    try collect(&page);
    try testing.expect(!one.object.alive() and !two.object.alive());
}

test "a promise nobody can settle goes with the object, and the reaction ends dropped" {
    var page: rounds_lib.Page = undefined;
    try page.start("https://str652-reaction-dropped.test");
    defer page.end();
    try collect_now.install(&page);
    defer collect_now.watched = null;
    var seen: Seen = .{ .object = try .make(&page, page.realm) };
    try react(&page, page.realm, "new Promise(() => {})", &seen);
    // The object itself leads to the promise too: a ring with nothing outside it.
    {
        const object = try protocol.retainValue(page.realm, .{ .instance = seen.object.instance });
        defer object.release();
        const p = try value(&page, "new Promise(() => {})");
        defer p.release();
        try protocol.setProperty(page.realm, object.borrow(), "waitsFor", p.borrow());
        try protocol.reactToPromiseFor(page.realm, p.borrow(), &Seen.steps, &seen, seen.object.instance);
    }
    try turns(&page);
    try testing.expect(seen.object.alive());
    try collect(&page);
    try testing.expect(!seen.object.alive());
    try seen.expectRan(0, 0, 2);
}

test "an object whose own realm has ended gets no step" {
    var page: rounds_lib.Page = undefined;
    try page.start("https://str652-reaction-ended.test");
    defer page.end();
    const other = try page.newRealm("https://str652-reaction-ended.test");
    var seen: Seen = .{ .object = try .make(&page, other) };
    try rounds_lib.expectEval(page.realm, "globalThis.settle = null; globalThis.p = new Promise((resolve) => { settle = resolve; }); 'ok'", "ok");
    try react(&page, page.realm, "p", &seen);
    protocol.destroyWindowRealm(other, .global_detached);
    try rounds_lib.expectEval(page.realm, "settle(1); 'ok'", "ok");
    try turns(&page);
    try seen.expectRan(0, 0, 1);
}

test "createPromiseOfUndefined: fulfilled with undefined, rejected with the reason, a turn after the promise" {
    var page: rounds_lib.Page = undefined;
    try page.start("https://str652-promise-undefined.test");
    defer page.end();
    try rounds_lib.expectEval(page.realm, "globalThis.log = []; globalThis.given = [Promise.resolve(5), Promise.reject('no'), new Promise((r) => { globalThis.settle = r; })]; 'ok'", "ok");
    for ([_][]const u8{ "given[0]", "given[1]", "given[2]" }) |source| {
        const p = try value(&page, source);
        defer p.release();
        const derived = try protocol.createPromiseOfUndefined(page.realm, p.borrow());
        defer derived.release();
        const global = try value(&page, "globalThis");
        defer global.release();
        try protocol.setProperty(page.realm, global.borrow(), "derived", derived.borrow());
        try rounds_lib.expectEval(page.realm, "{ const at = log.length; derived.then((v) => log.push('gave ' + v), (e) => log.push('refused ' + e)); } 'ok'", "ok");
    }
    // The promise's own reactions come first, and the derived one's a turn later.
    try rounds_lib.expectEval(page.realm, "settle(7); given[2].then((v) => log.push('settled ' + v)).then(() => log.push('a turn later')); 'ok'", "ok");
    try turns(&page);
    try rounds_lib.expectEval(page.realm, "log.join()", "gave undefined,refused no,settled 7,gave undefined,a turn later");
}
