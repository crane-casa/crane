//! Dead objects with nothing to end go a run at a time within a callback too, and leave their storage to its next ones (GitHub #973, #650).
//!
//! At depth zero they do (node650_object_end_test.zig). Most of a page's script runs within a callback: a timer's, a listener's, a
//! promise's reaction. There each dead object was taken off its list by itself, asked for its age by a call, ended by itself and given
//! to the heap: 625 of the 3,167 instructions of `new Event('x')`, 340 of a tree walker's 2,937. What may die there is what it was
//! (finalizer_safe_point.zig): an object made since the innermost callback began, or one that a safe point at depth zero has passed
//! since a collection found it. The others wait, and no run goes past one of them.
const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const engine = @import("engine");
const fixture = @import("evt657_page.zig");
const ffi = @import("v8").ffi;

/// What a script asked to have read, one after another (`mark()`).
const Mark = struct { ends: i64, runs: i64, blocks: i64, waiting: i64, resting: usize };

const Test = struct {
    queue: runtime.gc.DeferredTeardown,
    page: fixture.Page,
    scavenge: engine.BuiltinFunction = undefined,
    collect: engine.BuiltinFunction = undefined,
    waiting: engine.BuiltinFunction = undefined,
    mark: engine.BuiltinFunction = undefined,
    marks: [32]Mark = undefined,
    marked: usize = 0,

    fn isolate(self: *Test) *ffi.Isolate {
        return @ptrCast(self.page.agent);
    }

    /// `scavenge()`: a young collection, with nothing of what it found dead run. A builtin, whose return is no binding's.
    fn scavengeSteps(data: ?*anyopaque, _: []const runtime.JSValue) runtime.EngineError!runtime.JSValue {
        const self: *Test = @ptrCast(@alignCast(data.?));
        ffi.v8_test_Isolate_MinorGC(self.isolate(), 1);
        return .undefined;
    }

    /// `collect()`: a full one, the same way.
    fn collectSteps(data: ?*anyopaque, _: []const runtime.JSValue) runtime.EngineError!runtime.JSValue {
        const self: *Test = @ptrCast(@alignCast(data.?));
        ffi.v8_Debug_CollectHoldingFinalizers(self.isolate());
        return .undefined;
    }

    /// `waiting()`: how many dead objects wait for their end.
    fn waitingSteps(data: ?*anyopaque, _: []const runtime.JSValue) runtime.EngineError!runtime.JSValue {
        const self: *Test = @ptrCast(@alignCast(data.?));
        return runtime.JSValue.fromNumber(@floatFromInt(ffi.v8_Debug_QueuedFinalizers(self.isolate())));
    }

    fn markSteps(data: ?*anyopaque, _: []const runtime.JSValue) runtime.EngineError!runtime.JSValue {
        const self: *Test = @ptrCast(@alignCast(data.?));
        self.marks[self.marked] = self.read() catch return error.OutOfMemory;
        self.marked += 1;
        return .undefined;
    }

    fn read(self: *Test) !Mark {
        const counters = try engine.diagnosticCounters(testing.allocator);
        defer testing.allocator.free(counters);
        var mark: Mark = .{ .ends = 0, .runs = 0, .blocks = @intCast(self.page.browser.slab.stats().total_allocated), .waiting = @intCast(ffi.v8_Debug_QueuedFinalizers(self.isolate())), .resting = self.queue.dead_objects.resting() };
        for (counters) |one| {
            if (std.mem.eql(u8, one.name, "plain_object_ends")) mark.ends = one.value;
            if (std.mem.eql(u8, one.name, "plain_object_runs")) mark.runs = one.value;
        }
        return mark;
    }

    /// The page, with `slicing` for every safe point: no test here is about how long one may take.
    fn begin(self: *Test, slicing: ffi.FinalizerSlicing) !void {
        self.* = .{ .queue = .init(testing.allocator), .page = undefined };
        errdefer self.queue.deinit();
        self.page = try fixture.Page.makeWithQueue(.{}, &self.queue);
        errdefer self.page.end();
        self.scavenge = .{ .steps = scavengeSteps, .data = self };
        self.collect = .{ .steps = collectSteps, .data = self };
        self.waiting = .{ .steps = waitingSteps, .data = self };
        self.mark = .{ .steps = markSteps, .data = self };
        try engine.defineBuiltinFunction(self.page.realm, "scavenge", 0, &self.scavenge);
        try engine.defineBuiltinFunction(self.page.realm, "collect", 0, &self.collect);
        try engine.defineBuiltinFunction(self.page.realm, "waiting", 0, &self.waiting);
        try engine.defineBuiltinFunction(self.page.realm, "mark", 0, &self.mark);
        try fixture.ok(self.page.realm, "globalThis.root = document.createElement('div'); root.innerHTML = '<p>one<b>two</b></p><p>three</p>'; globalThis.target = new EventTarget(); globalThis.go = new Event('go');" ++
            // The first of an interface in its realm is made the long way.
            "new Event('x'); new ResizeObserver(() => 0); document.createTreeWalker(root); document.createRange(); root.querySelectorAll('p'); document.createTextNode(''); 'ok'");
        ffi.v8_test_SetFinalizerSlicing(self.isolate(), &slicing);
    }

    fn end(self: *Test) void {
        self.page.end();
        self.queue.deinit();
    }

    /// `listener`, called by an event that native code fires with no script on the stack: it is the outermost callback.
    fn run(self: *Test, listener: []const u8) !void {
        try self.listen(listener);
        try self.fire();
    }

    fn listen(self: *Test, listener: []const u8) !void {
        var source: [2048]u8 = undefined;
        try fixture.ok(self.page.realm, try std.fmt.bufPrint(&source, "target.addEventListener('go', () => {{ {s} }}, {{ once: true }}); 'ok'", .{listener}));
    }

    fn fire(self: *Test) !void {
        _ = try fixture.fireFromNative(self.page.realm, "target", "go");
    }

    /// How many of the page's dead objects are never issued again, being the newest: of the smallest of its interfaces.
    fn neverIssued(self: *Test) i64 {
        var most: usize = 0;
        var at = self.queue.dead_objects.first;
        while (at) |one| : (at = one.next) {
            for (one.kinds) |made| if (made) |kind| {
                most = @max(most, kind.storage.leastAge());
            };
        }
        return @intCast(most);
    }
};

/// Which objects ended at which safe point, in the order they were given to `watch(object, age)`.
const Watch = struct {
    test_of: *Test,
    watched: [96]Watched = undefined,
    count: usize = 0,
    /// The safe point that `note()` is about, from 1 on.
    point: u16 = 0,
    watch_function: engine.BuiltinFunction = undefined,
    note_function: engine.BuiltinFunction = undefined,

    const Age = enum { zero, outer, inner };
    const Watched = struct { instance: *runtime.Instance, generation: u64, age: Age, ended_at: u16 = 0 };

    fn watchSteps(data: ?*anyopaque, arguments: []const runtime.JSValue) runtime.EngineError!runtime.JSValue {
        const self: *Watch = @ptrCast(@alignCast(data.?));
        const instance = engine.convertToPlatformObject(self.test_of.page.realm, arguments[0]) orelse return error.TypeError;
        self.watched[self.count] = .{ .instance = instance, .generation = runtime.SlabAllocator.generationOf(instance), .age = @fromBackingInt(@intCast(@as(u8, @intFromFloat(arguments[1].number)))) };
        self.count += 1;
        return .undefined;
    }

    /// `note()`: a safe point is over. Answers how many ended at it.
    fn noteSteps(data: ?*anyopaque, _: []const runtime.JSValue) runtime.EngineError!runtime.JSValue {
        const self: *Watch = @ptrCast(@alignCast(data.?));
        self.point += 1;
        var ended: u32 = 0;
        for (self.watched[0..self.count]) |*one| {
            if (one.ended_at != 0 or runtime.SlabAllocator.generationOf(one.instance) == one.generation) continue;
            one.ended_at = self.point;
            ended += 1;
        }
        return runtime.JSValue.fromNumber(@floatFromInt(ended));
    }

    fn define(self: *Watch) !void {
        self.watch_function = .{ .steps = watchSteps, .data = self };
        self.note_function = .{ .steps = noteSteps, .data = self };
        try engine.defineBuiltinFunction(self.test_of.page.realm, "watch", 2, &self.watch_function);
        try engine.defineBuiltinFunction(self.test_of.page.realm, "note", 0, &self.note_function);
    }
};

/// The page of the order's test: 32 objects made at depth zero, 32 by a listener and 32 by a listener within that one, of four kinds in
/// turn, one of which has something to end. One full collection finds them all, in the inner listener, where they lie between each
/// other: each was made in the place of one that died before. At most `most` go at a safe point from there (0: whatever may).
fn endsInOrder(most: u32, watch: *Watch) !void {
    var self: Test = undefined;
    try self.begin(unbounded);
    defer self.end();
    watch.* = .{ .test_of = &self };
    try watch.define();
    try fixture.ok(self.page.realm,
        \\globalThis.kinds = [() => new Event('x'), () => document.createRange(), () => { const e = new Event('y'); target.dispatchEvent(e); return e; }, () => document.createTreeWalker(root)];
        \\globalThis.held = [];
        \\// The last ones are made for the machine's stack, where a collection may find one that was just made.
        \\globalThis.others = [];
        \\globalThis.make = (age) => { for (let i = 0; i < 32; i++) { const one = kinds[i % 4](); watch(one, age); held.push(one); } for (const kind of kinds) others.push(kind(), kind()); };
        \\globalThis.steps = () => { for (let i = 0; i < 100; i++) { document.createTextNode(''); note(); } };
        \\(() => {
        \\  let places = [];
        \\  for (let i = 0; i < 96; i++) places.push(new Event('place'));
        \\  places = places.filter((_, i) => i % 3); scavenge(); document.createTextNode(''); make(0);
        \\  places = null; scavenge(); document.createTextNode('');
        \\})();
        \\'ok'
    );
    ffi.v8_test_SetFinalizerSlicing(self.isolate(), &.{ .in_script_ns = hour_ns, .task_ns = hour_ns, .gap_ns = 0, .skip_exits = 0, .max_records = most });
    try self.run(
        \\make(1);
        \\target.addEventListener('inner', () => { make(2); held.length = 0; collect(); steps(); }, { once: true });
        \\// Its return is a safe point of this listener's, the first.
        \\target.dispatchEvent(new Event('inner'));
        \\note();
        \\steps();
    );
    try fixture.ok(self.page.realm, "steps(); 'ok'");
    try testing.expectEqual(@as(usize, 96), watch.count);
    try testing.expectEqual(@as(u16, 301), watch.point);
    for (watch.watched[0..96], 0..) |*one, i| {
        errdefer std.debug.print("{d} at a safe point: object {d}, made in {s}, ended at safe point {d}\n", .{ most, i, @tagName(one.age), one.ended_at });
        // Every one ended, and none before script was back where it was made.
        const first: u16 = switch (one.age) {
            .inner => 0,
            .outer => 100,
            .zero => 201,
        };
        const last: u16 = if (one.age == .inner) 100 else if (one.age == .outer) 201 else 301;
        try testing.expect(one.ended_at > first and one.ended_at <= last);
    }
}

const hour_ns: i64 = 3600 * std.time.ns_per_s;
/// Whatever may go at a safe point goes at the next one.
const unbounded: ffi.FinalizerSlicing = .{ .in_script_ns = hour_ns, .task_ns = hour_ns, .gap_ns = 0, .skip_exits = 0 };

test "what a callback drops goes a run at a time, and its next ones are made in what those leave, or none" {
    inline for ([_]struct { interface: []const u8, make: []const u8, runs_of: i64 = 32 }{
        // By a constructor that script calls: its stamp says when. And by a factory: its generation does.
        .{ .interface = "Event", .make = "new Event('x')" },
        .{ .interface = "ResizeObserver", .make = "new ResizeObserver(() => i)" },
        .{ .interface = "TreeWalker", .make = "document.createTreeWalker(root)" },
        .{ .interface = "Range", .make = "document.createRange()" },
        .{ .interface = "NodeList", .make = "root.querySelectorAll('p')" },
        // One in twenty was dispatched and holds its target: it is ended by itself, and the ones after it go together again.
        .{ .interface = "Event", .make = "{ const e = new Event('x'); if (i % 20 === 0) target.dispatchEvent(e); }", .runs_of = 8 },
    }) |case| {
        const storage_stays = comptime for (runtime.dead_object_interfaces) |name| {
            if (std.mem.eql(u8, name, case.interface)) break true;
        } else false;
        var self: Test = undefined;
        try self.begin(unbounded);
        defer self.end();
        var listener: [1024]u8 = undefined;
        try self.run(try std.fmt.bufPrint(&listener,
            \\mark();
            \\for (let round = 0; round < 6; round++) {{
            \\  for (let i = 0; i < 2500; i++) {s};
            \\  scavenge();
            \\  document.createTextNode('a safe point');
            \\  mark();
            \\}}
            \\// The page goes on with something else.
            \\scavenge();
            \\document.createTextNode('a safe point');
            \\mark();
        , .{case.make}));
        try testing.expectEqual(@as(usize, 8), self.marked);
        const newest = self.neverIssued();
        for (self.marks[1..7], self.marks[0..6], 0..) |now, before, round| {
            errdefer std.debug.print("{s}, round {d}: {d} ended in {d} runs, {d} wait, {d} blocks asked of the heap\n", .{ case.make, round, now.ends - before.ends, now.runs - before.runs, now.waiting, now.blocks - before.blocks });
            // None waits for the callback's end.
            try testing.expect(now.waiting <= 8);
            const ended = now.ends - before.ends;
            try testing.expect(ended >= 2300);
            // In runs of sixty-four at most, and no shorter than what lies between them asks for.
            const runs = now.runs - before.runs;
            try testing.expect(runs * 64 >= ended and runs * case.runs_of <= ended);
            // All but the newest dead of an interface that leaves its storage (runtime.DeadObjects) are written into again.
            if (storage_stays and round >= 2) try testing.expect(newest >= 512 and now.blocks - before.blocks <= newest + 250);
        }
        // What nobody took goes back to the heap within the callback too: at the safe point after the next collection.
        if (storage_stays) try testing.expect(self.marks[6].resting >= 2300);
        try testing.expectEqual(@as(usize, 0), self.marks[7].resting);
    }
}

test "a run stops at an object that was made before the callback began, and that one waits as it did" {
    for ([_]struct { what: []const u8, outer: []const u8, inner: []const u8 }{
        .{ .what = "by constructors", .outer = "new Event('outer')", .inner = "new Event('inner')" },
        .{ .what = "by factories", .outer = "document.createTreeWalker(root)", .inner = "document.createRange()" },
        .{ .what = "by one of each", .outer = "new Event('outer')", .inner = "document.createTreeWalker(root)" },
    }) |case| {
        var self: Test = undefined;
        try self.begin(unbounded);
        defer self.end();
        errdefer std.debug.print("{s}\n", .{case.what});
        var listener: [2048]u8 = undefined;
        try self.run(try std.fmt.bufPrint(&listener,
            \\const kept = [];
            \\for (let i = 0; i < 300; i++) kept.push({s});
            \\target.addEventListener('inner', () => {{
            \\  // Those of the listener outside go one after another between those of this one.
            \\  for (let i = 0; i < 1200; i++) {{ {s}; if (i % 4 === 0) kept.pop(); }}
            \\  scavenge();
            \\  globalThis.found = waiting();
            \\  mark();
            \\  document.createTextNode('a safe point');
            \\  mark();
            \\  globalThis.within = waiting();
            \\  // It asks again of none that waits: they are not of this callback, whatever it does.
            \\  for (let i = 0; i < 50; i++) document.createTextNode('');
            \\  globalThis.still = waiting();
            \\}}, {{ once: true }});
            \\// Its return is one: they are this one's.
            \\target.dispatchEvent(new Event('inner'));
            \\globalThis.back = waiting();
        , .{ case.outer, case.inner }));
        try fixture.expect(self.page.realm, "[found >= 1490, within >= 295 && within <= 310, still === within, back <= 8].join()", "true,true,true,true");
        try testing.expectEqual(@as(usize, 2), self.marked);
        // Those that may go did, and none of the others.
        const ended = self.marks[1].ends - self.marks[0].ends;
        try testing.expect(ended >= 1190 and ended <= 1210);
    }
}

test "what is fresh ends in the order it waits in, and what is not when script is back where it was made, in its order" {
    // One at a safe point: the order itself, of what each of the two listeners made.
    var by_one: Watch = undefined;
    try endsInOrder(1, &by_one);
    var order: [2][32]u8 = @splat(@splat(0xff));
    for (by_one.watched[0..96], 0..) |*one, i| {
        const back: usize = switch (one.age) {
            .inner => 0,
            .outer => 1,
            .zero => continue,
        };
        errdefer std.debug.print("object {d}, made in {s}, ended at safe point {d}\n", .{ i, @tagName(one.age), one.ended_at });
        const nth = one.ended_at - 100 * back - 1;
        try testing.expect(nth < 32);
        try testing.expectEqual(@as(u8, 0xff), order[back][nth]);
        order[back][nth] = @intCast(i);
    }
    // Five at a safe point, and as many as there are: the next ones of that order, and no other.
    for ([_]u32{ 5, 0 }) |most| {
        var together: Watch = undefined;
        try endsInOrder(most, &together);
        for (order, 0..) |of_age, back| for (of_age, 0..) |i, nth| {
            const ended_at = together.watched[i].ended_at;
            errdefer std.debug.print("{d} at a safe point: object {d}, number {d} of its listener's, ended at safe point {d}\n", .{ most, i, nth, ended_at });
            try testing.expectEqual(100 * back + 1 + (if (most == 0) 0 else nth / most), ended_at);
        };
    }
}

test "what a safe point at depth zero has passed goes a run at a time within a later callback, whenever it was made" {
    var self: Test = undefined;
    // At depth zero one goes, and the others have been passed.
    try self.begin(.{ .in_script_ns = hour_ns, .task_ns = hour_ns, .gap_ns = 0, .skip_exits = 0, .max_records = 1 });
    defer self.end();
    try fixture.ok(self.page.realm, "for (let i = 0; i < 2000; i++) new Event('x'); scavenge(); document.createTextNode('a safe point'); globalThis.passed = waiting(); 'ok'");
    try self.listen("globalThis.first = waiting(); mark(); document.createTextNode('a safe point'); mark(); globalThis.left = waiting();");
    ffi.v8_test_SetFinalizerSlicing(self.isolate(), &unbounded);
    try self.fire();
    try fixture.expect(self.page.realm, "[passed >= 1900, first >= 1900, left <= 8].join()", "true,true,true");
    const ended = self.marks[1].ends - self.marks[0].ends;
    const runs = self.marks[1].runs - self.marks[0].runs;
    errdefer std.debug.print("{d} ended in {d} runs\n", .{ ended, runs });
    try testing.expect(ended >= 1900);
    try testing.expect(runs * 64 >= ended and runs * 32 <= ended);
}

test "no run within a callback takes more than its safe point may" {
    var self: Test = undefined;
    try self.begin(.{ .in_script_ns = hour_ns, .task_ns = hour_ns, .gap_ns = 0, .skip_exits = 0, .max_records = 10 });
    defer self.end();
    try self.run(
        \\for (let i = 0; i < 500; i++) new Event('x');
        \\scavenge();
        \\const counts = [waiting()];
        \\for (let i = 0; i < 4; i++) { document.createTextNode(''); counts.push(waiting()); }
        \\globalThis.steps = counts.slice(1).map((count, i) => counts[i] - count).join();
    );
    try fixture.expect(self.page.realm, "steps", "10,10,10,10");
}
