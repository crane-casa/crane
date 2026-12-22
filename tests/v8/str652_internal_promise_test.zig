//! `runtime.InternalPromise`: a promise of a specification's own that script
//! can never reach, and what waits on one (lane str652, GitHub #652, round 3).
//!
//! What script sees of the transform streams that use it - the turns - is
//! str652_transform_turns_test.zig's. Pinned here:
//! - the type: its reactions run in the microtasks after it settles, first in,
//!   first out with script's own; one made late runs a turn later; resolving
//!   one with another takes the turns ECMAScript's thenable job takes;
//! - its ends, each reaction in exactly one: run, or dropped - by its owner's
//!   end, by its realm's end, by the end of the object its steps run on -
//!   with no engine handle left;
//! - what waits holds nothing: a transform stream whose write waits for room
//!   nobody will make, or whose read waits for a chunk nobody will write, is
//!   collected once script drops it. Before, the reaction of such a wait held
//!   its stream until the realm ended.

const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const protocol = @import("engine");
const rounds_lib = @import("handle_rounds.zig");
const collect = @import("collect_now.zig");
const ffi = @import("v8").ffi;
const InternalPromise = runtime.InternalPromise;

/// A reaction whose steps say in script's `log` that they ran, and count.
const Told = struct {
    reaction: InternalPromise.Reaction,
    name: []const u8,
    fulfilled: usize = 0,
    rejected: usize = 0,
    dropped: usize = 0,
    /// Settled with the outcome, when given: this reaction adopts it.
    into: ?*InternalPromise = null,

    const steps: InternalPromise.Reaction.Steps = .{ .fulfilled = onFulfilled, .rejected = onRejected, .dropped = onDropped };

    fn on(realm: runtime.Context, object: *runtime.Instance, name: []const u8) Told {
        return .{ .reaction = .init(realm, object, &steps), .name = name };
    }

    fn of(reaction: *InternalPromise.Reaction) *Told {
        return @fieldParentPtr("reaction", reaction);
    }

    fn say(self: *Told) void {
        var source: [80]u8 = undefined;
        const text = std.fmt.bufPrint(&source, "log.push('{s}'); 'ok'", .{self.name}) catch unreachable;
        rounds_lib.expectEval(self.reaction.realm, text, "ok") catch @panic("the log");
    }

    fn onFulfilled(reaction: *InternalPromise.Reaction) void {
        const self = of(reaction);
        self.fulfilled += 1;
        if (self.into) |promise| return promise.fulfill();
        self.say();
    }

    fn onRejected(reaction: *InternalPromise.Reaction, reason: runtime.JSValue) void {
        const self = of(reaction);
        self.rejected += 1;
        if (self.into) |promise| return promise.reject(reason);
        self.say();
    }

    fn onDropped(reaction: *InternalPromise.Reaction) void {
        of(reaction).dropped += 1;
    }

    fn ends(self: *const Told) [3]usize {
        return .{ self.fulfilled, self.rejected, self.dropped };
    }
};

/// A page, a platform object of it to own promises and to run steps on, and
/// script's log.
const Setup = struct {
    page: rounds_lib.Page = undefined,
    object: *runtime.Instance = undefined,
    wrapper: protocol.Owned = undefined,

    fn start(self: *Setup) !void {
        try self.page.start("https://str652.test");
        errdefer self.page.end();
        self.object = try interfaces.EventTarget.call_constructor(self.page.realm);
        self.wrapper = try protocol.retainValue(self.page.realm, .{ .instance = self.object });
        try rounds_lib.expectEval(self.page.realm, "globalThis.log = []; globalThis.say = (n) => Promise.resolve().then(() => log.push(n)); 'ok'", "ok");
    }

    fn end(self: *Setup) void {
        self.wrapper.release();
        self.page.end();
    }

    fn told(self: *Setup, name: []const u8) Told {
        return .on(self.page.realm, self.object, name);
    }

    fn script(self: *Setup, source: []const u8) !void {
        var text: [200]u8 = undefined;
        try rounds_lib.expectEval(self.page.realm, try std.fmt.bufPrint(&text, "{s}; 'ok'", .{source}), "ok");
    }

    fn turns(self: *Setup) !void {
        try protocol.performMicrotaskCheckpoint(self.page.agent);
    }

    /// `steps` of `case` in one turn of the page's own, then the turns after
    /// it. A script evaluated from outside one ends with a checkpoint, so
    /// nothing the test queues beside it could be put in order with it.
    fn inOneTurn(self: *Setup, case: anytype) !void {
        const Turn = struct {
            case: @TypeOf(case),
            result: anyerror!void = error.NeverRan,

            fn run(data: ?*anyopaque, _: runtime.JSValue) void {
                const turn: *@This() = @ptrCast(@alignCast(data.?));
                turn.result = turn.case.steps();
            }
            fn dropped(_: ?*anyopaque) void {}
        };
        var turn: Turn = .{ .case = case };
        try protocol.queueRealmMicrotask(self.page.realm, &.{ .fulfilled = Turn.run, .dropped = Turn.dropped }, &turn);
        try self.turns();
        try turn.result;
    }

    fn expectLog(self: *Setup, expected: []const u8) !void {
        try rounds_lib.expectEval(self.page.realm, "log.splice(0).join()", expected);
    }

    fn handles(self: *Setup) usize {
        protocol.notifyMemoryPressure(self.page.agent, .critical);
        return ffi.v8_Isolate_GetGlobalHandleBytes(self.page.isolate());
    }
};

test "reactions run after it settles, first in, first out with script's own; a late one a turn later" {
    var s: Setup = .{};
    try s.start();
    defer s.end();
    var promise: InternalPromise = .init(s.object);
    defer promise.deinit();
    var one = s.told("one");
    var two = s.told("two");
    var late = s.told("late");
    try s.script("say('before')");
    promise.react(&one.reaction);
    promise.react(&two.reaction);
    try s.turns();
    try s.expectLog("before");
    const Case = struct {
        s: *Setup,
        promise: *InternalPromise,
        late: *Told,

        fn steps(case: @This()) !void {
            try case.s.script("say('a')");
            case.promise.fulfill();
            try case.s.script("say('b')");
            case.promise.react(&case.late.reaction);
            // Settled for good: a second settling does nothing.
            case.promise.fulfill();
            case.promise.reject(.undefined);
            // None ran yet.
            try case.s.expectLog("");
        }
    };
    try s.inOneTurn(Case{ .s = &s, .promise = &promise, .late = &late });
    try s.expectLog("a,one,two,b,late");
    for ([_]*const Told{ &one, &two, &late }) |t| try testing.expectEqual([3]usize{ 1, 0, 0 }, t.ends());
}

test "a reason goes to who waits, and to who comes later; nothing of it stays held" {
    var s: Setup = .{};
    try s.start();
    defer s.end();
    const Seen = struct {
        reaction: InternalPromise.Reaction,
        same: bool = false,

        const steps: InternalPromise.Reaction.Steps = .{ .fulfilled = no, .rejected = yes, .dropped = no };

        fn no(_: *InternalPromise.Reaction) void {
            unreachable;
        }
        fn yes(reaction: *InternalPromise.Reaction, reason: runtime.JSValue) void {
            const self: *@This() = @fieldParentPtr("reaction", reaction);
            self.same = reason == .number and reason.number == 7;
        }
    };
    const before = s.handles();
    for ([_]bool{ true, false }) |waiting| {
        var promise: InternalPromise = .init(s.object);
        var seen: Seen = .{ .reaction = .init(s.page.realm, s.object, &Seen.steps) };
        if (waiting) promise.react(&seen.reaction);
        promise.reject(.{ .number = 7 });
        if (!waiting) promise.react(&seen.reaction);
        try s.turns();
        try testing.expect(seen.same);
        promise.deinit();
        // An object's reason, a strong handle while someone may still want it.
        const reason = try protocol.createSimpleException(s.page.realm, .TypeError, "x");
        promise = .init(s.object);
        var told = s.told("no");
        if (waiting) promise.react(&told.reaction);
        promise.reject(reason.value);
        reason.release();
        try s.turns();
        try testing.expectEqual(@as(usize, if (waiting) 1 else 0), told.rejected);
        promise.renew();
        try testing.expect(promise.state == .pending);
        promise.deinit();
    }
    try testing.expectEqual(before, s.handles());
}

test "resolving one promise with another, and reacting to that: the turns of ECMAScript's own" {
    var s: Setup = .{};
    try s.start();
    defer s.end();
    // Script's twin: outer = new Promise resolved with inner, told in `log`.
    try s.script("globalThis.turn = (n, k) => k && Promise.resolve().then(() => { log.push(n + k); turn(n, k - 1); })");
    for ([_]bool{ true, false }) |settled_first| {
        var inner: InternalPromise = .init(s.object);
        defer inner.deinit();
        var outer: InternalPromise = .init(s.object);
        defer outer.deinit();
        var adopts = s.told("");
        adopts.into = &outer;
        var told = s.told("native");
        outer.react(&told.reaction);
        try s.script("{ let go; const inner = new Promise((r) => { go = r; }); globalThis.go = go; globalThis.outer = () => new Promise((r) => r(inner)).then(() => log.push('script')); }");
        const Case = struct {
            s: *Setup,
            inner: *InternalPromise,
            adopts: *Told,
            settled_first: bool,

            fn settle(case: @This()) !void {
                case.inner.fulfill();
                try case.s.script("go()");
            }
            fn steps(case: @This()) !void {
                try case.s.script("turn('t', 5)");
                if (case.settled_first) try case.settle();
                try case.inner.reactInJob(&case.adopts.reaction);
                try case.s.script("outer()");
                if (!case.settled_first) try case.settle();
            }
        };
        try s.inOneTurn(Case{ .s = &s, .inner = &inner, .adopts = &adopts, .settled_first = settled_first });
        try s.expectLog("t5,t4,t3,native,script,t2,t1");
        try testing.expectEqual([3]usize{ 1, 0, 0 }, told.ends());
        try testing.expectEqual([3]usize{ 1, 0, 0 }, adopts.ends());
        try testing.expectEqual(@as(u8, 0), inner.jobs);
    }
}

test "resolved with an engine promise, it settles as that one does, in its turns" {
    var s: Setup = .{};
    try s.start();
    defer s.end();
    try s.script("globalThis.turn = (n, k) => k && Promise.resolve().then(() => { log.push(n + k); turn(n, k - 1); })");
    // The first rounds fill the realm's pool of reaction functions, one handle
    // each; from the fourth on the count stands still (24 rounds: 608 bytes).
    var before: usize = 0;
    for (0..12) |round| {
        const fulfils = round % 2 == 0;
        if (round == 4) before = s.handles();
        var promise: InternalPromise = .init(s.object);
        defer promise.deinit();
        var waited = s.told("waited");
        var job = s.told("job");
        promise.react(&waited.reaction);
        try promise.reactInJob(&job.reaction);
        const followed = if (fulfils) try protocol.createResolvedPromise(s.page.realm, .undefined) else try protocol.createRejectedPromise(s.page.realm, .{ .number = 1 });
        promise.follow(followed);
        // Held until the job has reacted to it, and no longer.
        try testing.expect(promise.result != null);
        try s.script("turn('t', 3)");
        try s.turns();
        try testing.expect(promise.result == null);
        try s.expectLog("waited,t3,job,t2,t1");
        const ends: [3]usize = if (fulfils) .{ 1, 0, 0 } else .{ 0, 1, 0 };
        try testing.expectEqual(ends, waited.ends());
        try testing.expectEqual(ends, job.ends());
    }
    try testing.expectEqual(before, s.handles());
}

test "never settled: its owner's end drops what waits, once" {
    var s: Setup = .{};
    try s.start();
    defer s.end();
    var promise: InternalPromise = .init(s.object);
    var one = s.told("one");
    var two = s.told("two");
    promise.react(&one.reaction);
    promise.react(&two.reaction);
    try s.turns();
    try testing.expectEqual([3]usize{ 0, 0, 0 }, one.ends());
    promise.deinit();
    try testing.expectEqual([3]usize{ 0, 0, 1 }, one.ends());
    try testing.expectEqual([3]usize{ 0, 0, 1 }, two.ends());
    try s.turns();
    try s.expectLog("");
}

test "its realm ends with steps queued, a job queued and one waiting: each dropped, once" {
    var s: Setup = .{};
    try s.start();
    defer s.end();
    const realm = try s.page.newRealm("https://str652.test");
    const object = try interfaces.EventTarget.call_constructor(realm);
    const wrapper = try protocol.retainValue(realm, .{ .instance = object });
    var promise: InternalPromise = .init(object);
    var waits: InternalPromise = .init(object);
    var queued: Told = .on(realm, object, "queued");
    var job: Told = .on(realm, object, "job");
    var waiting: Told = .on(realm, object, "waiting");
    promise.react(&queued.reaction);
    promise.fulfill();
    try waits.reactInJob(&job.reaction);
    waits.react(&waiting.reaction);
    wrapper.release();
    protocol.destroyWindowRealm(realm, .global_detached);
    try testing.expectEqual([3]usize{ 0, 0, 1 }, queued.ends());
    try testing.expectEqual([3]usize{ 0, 0, 1 }, job.ends());
    try testing.expectEqual([3]usize{ 0, 0, 0 }, waiting.ends());
    waits.deinit();
    promise.deinit();
    try testing.expectEqual([3]usize{ 0, 0, 1 }, waiting.ends());
    try s.turns();
    try s.expectLog("");
}

test "the object its steps run on is collected while they wait: dropped when it settles, never run" {
    var s: Setup = .{};
    try s.start();
    defer s.end();
    try collect.install(&s.page);
    defer collect.watched = null;
    var promise: InternalPromise = .init(s.object);
    defer promise.deinit();
    const object = try interfaces.EventTarget.call_constructor(s.page.realm);
    const generation = runtime.SlabAllocator.generationOf(object);
    const wrapper = try protocol.retainValue(s.page.realm, .{ .instance = object });
    var gone: Told = .on(s.page.realm, object, "gone");
    var stays = s.told("stays");
    promise.react(&gone.reaction);
    promise.react(&stays.reaction);
    wrapper.release();
    try s.script("collectNow()");
    // Waiting held nothing.
    try testing.expect(runtime.SlabAllocator.generationOf(object) != generation);
    promise.fulfill();
    try testing.expectEqual([3]usize{ 0, 0, 1 }, gone.ends());
    try s.turns();
    try s.expectLog("stays");
}

test "settled, the object is held until the steps have run, and no longer" {
    var s: Setup = .{};
    try s.start();
    defer s.end();
    try collect.install(&s.page);
    defer collect.watched = null;
    var promise: InternalPromise = .init(s.object);
    defer promise.deinit();
    const object = try interfaces.EventTarget.call_constructor(s.page.realm);
    const generation = runtime.SlabAllocator.generationOf(object);
    const wrapper = try protocol.retainValue(s.page.realm, .{ .instance = object });
    var told: Told = .on(s.page.realm, object, "told");
    promise.react(&told.reaction);
    promise.fulfill();
    wrapper.release();
    try s.script("collectNow()");
    try testing.expect(runtime.SlabAllocator.generationOf(object) == generation);
    try s.turns();
    try s.expectLog("told");
    try s.script("collectNow()");
    try testing.expect(runtime.SlabAllocator.generationOf(object) != generation);
}

// ----------------------------------------------------------------------------
// The transform streams that use it
// ----------------------------------------------------------------------------

test "a transform stream waiting for what nobody will do is collected once script drops it" {
    var page: rounds_lib.Page = undefined;
    try page.start("https://str652.test");
    defer page.end();
    try collect.install(&page);
    defer collect.watched = null;
    const Shape = struct { name: []const u8, make: []const u8 };
    const shapes = [_]Shape{
        .{ .name = "nothing waits", .make = "new TransformStream()" },
        .{ .name = "a write waits for room", .make = "new TransformStream().writable.getWriter().write(1)" },
        .{ .name = "two writes and a close wait for room", .make = "{ const w = new TransformStream().writable.getWriter(); w.write(1); w.write(2); w.close(); }" },
        .{ .name = "a read waits for a chunk", .make = "new TransformStream().readable.getReader().read()" },
        .{ .name = "a chunk went through, the next read waits", .make = "{ const t = new TransformStream(); t.writable.getWriter().write(1); const r = t.readable.getReader(); r.read(); r.read(); }" },
        .{ .name = "start() returned a promise nobody settles", .make = "{ const t = new TransformStream({ start: () => new Promise(() => {}) }); t.writable.getWriter().write(1); t.readable.getReader().read(); }" },
        .{ .name = "a native transform's write waits", .make = "new TextEncoderStream().writable.getWriter().write('x')" },
        .{ .name = "closed", .make = "{ const t = new TransformStream(); t.writable.getWriter().close(); t.readable.getReader().read(); }" },
        .{ .name = "errored while a write waits", .make = "{ let k; const t = new TransformStream({ start(c) { k = c; } }); t.writable.getWriter().write(1).catch(() => {}); k.error(1); }" },
    };
    var held = false;
    for (shapes) |shape| {
        var source: [400]u8 = undefined;
        const text = try std.fmt.bufPrint(&source, "for (let i = 0; i < 100; i++) {{ {s}; }} 'ok'", .{shape.make});
        held = !try collect.expectCollectedLater(&page, shape.name, text, 600) or held;
    }
    if (held) return error.StreamsHeld;
}

test "a wait that script can still end is kept, whichever part of the stream script has" {
    var page: rounds_lib.Page = undefined;
    try page.start("https://str652.test");
    defer page.end();
    try collect.install(&page);
    defer collect.watched = null;
    try rounds_lib.expectEval(page.realm,
        \\globalThis.log = [];
        \\const tell = (name, p) => { p.then((v) => log.push(name + ' ' + (v?.value ?? 'done')), (e) => log.push(name + '! ' + e)); };
        \\globalThis.kept = {};
        \\{ const t = new TransformStream(); tell('read', t.readable.getReader().read()); kept.writer = t.writable.getWriter(); }
        \\{ const t = new TransformStream(); tell('write', t.writable.getWriter().write(1)); kept.reader = t.readable.getReader(); }
        \\{ let k; const t = new TransformStream({ start(c) { k = c; } }); tell('stopped', t.writable.getWriter().write(1)); kept.controller = k; }
        \\{ let go; const t = new TransformStream({ start: () => new Promise((r) => { go = r; }) }, undefined, { highWaterMark: 1 }); tell('started', t.writable.getWriter().write(1)); kept.go = go; }
        \\'ok'
    , "ok");
    for (0..4) |_| try protocol.performMicrotaskCheckpoint(page.agent);
    try rounds_lib.expectEval(page.realm, "collectNow(); collectNow(); log.join()", "");
    try rounds_lib.expectEval(page.realm, "kept.writer.write('x'); kept.reader.read(); kept.controller.error('e'); kept.go(); kept = null; collectNow(); 'ok'", "ok");
    for (0..4) |_| try protocol.performMicrotaskCheckpoint(page.agent);
    try rounds_lib.expectEval(page.realm, "log.sort().join()", "read x,started done,stopped! e,write done");
}

test "a realm that ends with transform streams waiting, and with their steps queued, leaves nothing" {
    var page: rounds_lib.Page = undefined;
    try page.start("https://str652.test");
    defer page.end();
    const round = struct {
        fn run(p: *rounds_lib.Page) !usize {
            const realm = try p.newRealm("https://str652.test");
            try rounds_lib.expectEval(realm,
                \\globalThis.kept = [];
                \\for (let i = 0; i < 50; i++) { const t = new TransformStream(); t.writable.getWriter().write(1); kept.push(t); }
                \\for (let i = 0; i < 50; i++) { const t = new TransformStream(); t.readable.getReader().read(); kept.push(t); }
                \\'ok'
            , "ok");
            for (0..4) |_| try protocol.performMicrotaskCheckpoint(p.agent);
            // Each kind of step queued, no checkpoint after it.
            try rounds_lib.expectEval(realm,
                \\for (let i = 0; i < 25; i++) kept[i].readable.getReader().read();
                \\for (let i = 50; i < 75; i++) kept[i].writable.getWriter().write(1);
                \\for (let i = 0; i < 25; i++) { const t = new TransformStream(); t.writable.getWriter().write(1); }
                \\'ok'
            , "ok");
            protocol.destroyWindowRealm(realm, .global_detached);
            protocol.notifyMemoryPressure(p.agent, .critical);
            return p.scope.slab.stats().currently_allocated;
        }
    }.run;
    const first = try round(&page);
    try testing.expectEqual(first, try round(&page));
}
