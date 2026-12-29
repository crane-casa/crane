//! An isolated world (Page.createIsolatedWorld) and the elements of a frame that has gone (GitHub #2215).
//!
//! A page makes an element with a frame's document, puts it into its own and removes the frame. Scripts do that to get at functions that
//! nobody has changed. The element is an ordinary one from then on, but a client that reads the page from a world of its own got undefined
//! for it: an object has its wrapper of a world in that world's realm of the page that made it, and that realm had ended with the frame.
//! Now it lives as the frame's own does: for as long as something of script reaches an object of it, and it is made when it is needed.
//!
//! What must hold here, whatever has been collected:
//! - the world finds the element, the same object at each read, with what the world has put on it;
//! - also when nothing kept the frame's realm, and the collector has taken it: the element's realm is then its document's;
//! - a world's realm of such a frame ends when nothing reaches it, and leaves no record of a wrapper behind; nobody is told of one that is
//!   made after the frame went;
//! - nothing that the world's script in the frame listens to is called any more.
//!
//! (tests/devtools/cmds1_late_elements_test.zig has the same through a client's commands, with frames of a document.)

const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const engine = @import("engine");
const v8 = @import("v8");
const ffi = v8.ffi;
const fixture = @import("evt657_page.zig");

const DeferredTeardown = runtime.gc.DeferredTeardown;
const expect = fixture.expect;
const ok = fixture.ok;

/// What the world finds of the element: the object, and whether it is one at each read.
const found = "{ const e = document.getElementById('late'); [String(e), e === document.body.lastChild, e === document.querySelector('#late')].join(' '); }";
const the_element = "[object HTMLElement] true true";

/// A page, an isolated world of it, and a frame with a document of its own.
const Stage = struct {
    page: fixture.Page,
    world: runtime.Context,
    frame: runtime.Context,
    queue: *DeferredTeardown,

    fn open(queue: *DeferredTeardown) !Stage {
        var stage: Stage = .{ .page = try fixture.Page.makeWithQueue(.{}, queue), .world = undefined, .frame = undefined, .queue = queue };
        errdefer stage.page.end();
        stage.world = try stage.page.world(1);
        // The world's own code has run, and the contexts that there are from now on are told apart from the frame's.
        try ok(stage.world, "document.body; 'ok'");
        stage.frame = try stage.page.childRealm();
        _ = try fixture.Page.giveDocument(stage.frame);
        return stage;
    }

    fn close(self: *Stage) void {
        self.page.end();
    }

    fn isolate(self: *const Stage) *ffi.Isolate {
        return @ptrCast(@alignCast(self.page.agent));
    }

    /// `globalThis[name]` of the frame is the page's too, and the frame's no more.
    fn handOver(self: *const Stage, name: []const u8) !void {
        const value = try fixture.global(self.frame, name);
        defer ffi.v8_Global_Dispose(value);
        try fixture.setGlobal(self.page.realm, name, value);
        try fixture.dropGlobal(self.frame, name);
    }

    fn removeFrame(self: *const Stage) void {
        engine.destroyWindowRealm(self.frame, .navigable_destroyed);
    }

    const Order = enum { made_before_the_frame_went, made_after_it_went };

    /// The page has an element of the frame's in its document, `#late`, and nothing else of the frame, which has gone.
    fn makeLate(self: *const Stage, order: Order) !void {
        try ok(self.frame, "globalThis.maker = document; 'ok'");
        try self.handOver("maker");
        if (order == .made_after_it_went) self.removeFrame();
        try ok(self.page.realm, "{ const e = maker.createElement('i'); e.id = 'late'; document.body.append(e); } delete globalThis.maker; 'ok'");
        if (order == .made_before_the_frame_went) self.removeFrame();
        self.settle();
    }

    fn fullGC(self: *const Stage) void {
        ffi.v8_test_Isolate_FinishConcurrentCompiles(self.isolate());
        for (0..2) |_| ffi.v8_Isolate_RequestGarbageCollection(self.isolate());
        self.settle();
    }

    fn minorGC(self: *const Stage) void {
        ffi.v8_test_Isolate_FinishConcurrentCompiles(self.isolate());
        ffi.v8_test_Isolate_MinorGC(self.isolate(), 4);
        self.settle();
    }

    /// The end of a task: what is owed behind it, V8's own tasks and the trees that nothing holds.
    fn settle(self: *const Stage) void {
        while (ffi.v8_Platform_PumpMessageLoop(self.isolate())) {}
        engine.performMicrotaskCheckpoint(self.page.agent);
        self.queue.drainAll();
    }

    /// The world's realms of the frame that have not ended.
    fn worldsOfFrame(self: *const Stage) usize {
        var out: [4]runtime.Context = undefined;
        return engine.worldRealmsOf(self.frame, &out);
    }

    fn contexts(self: *const Stage) usize {
        var count: usize = 0;
        ffi.v8_Isolate_GetContextCounts(self.isolate(), &count, null);
        return count;
    }
};

test "cmds1: a client's world finds an element that a frame's document has made, after the frame has gone" {
    for (std.enums.values(Stage.Order)) |order| {
        errdefer std.debug.print("{t}\n", .{order});
        var queue = DeferredTeardown.init(testing.allocator);
        defer queue.deinit();
        var stage = try Stage.open(&queue);
        defer stage.close();
        try stage.makeLate(order);
        try expect(stage.page.realm, found, the_element);
        try expect(stage.world, found, the_element);
        // What the world puts on it is the world's own, and stays there.
        try expect(stage.world, "document.getElementById('late').mark = 7; String(document.getElementById('late').mark)", "7");
        for (0..2) |_| {
            stage.minorGC();
            stage.fullGC();
            try expect(stage.world, "String(document.getElementById('late').mark)", "7");
            try expect(stage.page.realm, "String(document.getElementById('late').mark)", "undefined");
        }
        try expect(stage.world, found, the_element);
    }
}

test "cmds1: what a client's world has of a frame's element is the same object after the frame has gone, and works" {
    var queue = DeferredTeardown.init(testing.allocator);
    defer queue.deinit();
    var stage = try Stage.open(&queue);
    defer stage.close();
    try ok(stage.frame, "globalThis.maker = document; 'ok'");
    try stage.handOver("maker");
    try ok(stage.page.realm, "{ const e = maker.createElement('i'); e.id = 'late'; e.className = 'a b'; document.body.append(e); } delete globalThis.maker; 'ok'");
    try ok(stage.world, "globalThis.held = document.getElementById('late'); held.mark = 5; globalThis.classes = held.classList; 'ok'");
    stage.removeFrame();
    const both = "[held === document.getElementById('late'), held.mark, held.localName, classes === held.classList, classes.contains('b')].join(' ')";
    try expect(stage.world, both, "true 5 i true true");
    for (0..2) |_| {
        stage.minorGC();
        stage.fullGC();
        try expect(stage.world, both, "true 5 i true true");
    }
    // Nobody holds it now but the document that it is in.
    try ok(stage.world, "delete globalThis.held; delete globalThis.classes; 'ok'");
    stage.minorGC();
    stage.fullGC();
    try expect(stage.world, "String(document.getElementById('late').mark)", "5");
}

test "cmds1: a client's world finds an element of a frame whose realm the collector has taken" {
    // Whether the realm's end, which the collector asks for, has been when the world asks.
    for ([_]bool{ false, true }) |ended| {
        errdefer std.debug.print("the realm's end {s}\n", .{if (ended) "was before" else "comes after"});
        var queue = DeferredTeardown.init(testing.allocator);
        defer queue.deinit();
        var stage = try Stage.open(&queue);
        defer stage.close();
        try ok(stage.frame, "{ const d = document.createElement('div'); d.innerHTML = 'x<b id=inner><u></u></b>'; globalThis.made = d; } 'ok'");
        try stage.handOver("made");
        try ok(stage.page.realm, "document.body.append(made); delete globalThis.made; 'ok'");
        stage.removeFrame();
        for (0..6) |_| if (!stage.frame.engineGone()) {
            stage.minorGC();
            stage.fullGC();
        };
        // Nothing has asked for one of its objects since.
        try testing.expect(stage.frame.engineGone());
        if (ended) engine.destroyWindowRealm(stage.frame, .global_detached);
        try expect(stage.world, "{ const e = document.getElementById('inner'); [String(e), e === document.querySelector('#inner'), e.firstChild.localName, e.parentNode.localName].join(' '); }", "[object HTMLElement] true u div");
        try expect(stage.world, "document.getElementById('inner').mark = 7; String(document.getElementById('inner').mark)", "7");
        for (0..2) |_| {
            stage.minorGC();
            stage.fullGC();
            try expect(stage.world, "String(document.getElementById('inner').mark)", "7");
        }
        // Its realm is its document's: the page's own object of it has the page's prototype.
        try expect(stage.page.realm, "{ const e = document.getElementById('inner'); [String(e), e instanceof HTMLElement, String(e.mark)].join(' '); }", "[object HTMLElement] true undefined");
        try expect(stage.world, "String(document.getElementById('inner') instanceof HTMLElement)", "true");
    }
}

test "cmds1: a client's world's realm of a frame that has gone ends with the last object of it, and leaves no record" {
    for (std.enums.values(Stage.Order)) |order| {
        errdefer std.debug.print("{t}\n", .{order});
        var queue = DeferredTeardown.init(testing.allocator);
        defer queue.deinit();
        var stage = try Stage.open(&queue);
        defer stage.close();
        const with_frame = stage.contexts();
        try stage.makeLate(order);
        try ok(stage.world, "document.getElementById('late').mark = 7; 'ok'");
        stage.fullGC();
        try testing.expectEqual(@as(usize, 1), stage.worldsOfFrame());
        const realm = engine.worldRealmFor(stage.frame, 1) orelse return error.NoRealm;
        const cache: *v8.WrapperCache = @ptrCast(@alignCast(realm.getV8WrapperCacheStorage() orelse return error.NoCache));
        // The element's: the only one that the world has read.
        try testing.expectEqual(@as(usize, 1), cache.size());
        try ok(stage.page.realm, "document.getElementById('late').remove(); 'ok'");
        for (0..3) |_| {
            stage.minorGC();
            stage.fullGC();
        }
        try testing.expectEqual(@as(usize, 0), stage.worldsOfFrame());
        try testing.expect(stage.frame.engineGone());
        try testing.expectEqual(with_frame - 1, stage.contexts());
        // The world is there still, for the page.
        try expect(stage.world, "String(document.body)", "[object HTMLBodyElement]");
    }
}

test "cmds1: a page that keeps something of a frame that has gone keeps no realm that a client's world had of it" {
    var queue = DeferredTeardown.init(testing.allocator);
    defer queue.deinit();
    var stage = try Stage.open(&queue);
    defer stage.close();
    try ok(stage.frame, "globalThis.clean = Array.prototype.map; 'ok'");
    try stage.handOver("clean");
    const with_frame = stage.contexts();
    try stage.makeLate(.made_before_the_frame_went);
    try ok(stage.world, "document.getElementById('late').mark = 7; 'ok'");
    try testing.expectEqual(with_frame + 1, stage.contexts());
    try ok(stage.page.realm, "document.getElementById('late').remove(); 'ok'");
    for (0..3) |_| {
        stage.minorGC();
        stage.fullGC();
    }
    try testing.expectEqual(with_frame, stage.contexts());
    try testing.expectEqual(@as(usize, 0), stage.worldsOfFrame());
    try expect(stage.page.realm, "String(clean.call([1, 2], (it) => it + 1))", "2,3");
}

test "cmds1: nobody is told of a world's realm that is made for a frame that has gone, and of one that was there once" {
    const Told = struct {
        created: usize = 0,
        destroyed: usize = 0,

        fn onCreated(host: ?*anyopaque, _: runtime.Context) void {
            const self: *@This() = @ptrCast(@alignCast(host.?));
            self.created += 1;
        }
        fn onDestroyed(host: ?*anyopaque, _: runtime.Context) void {
            const self: *@This() = @ptrCast(@alignCast(host.?));
            self.destroyed += 1;
        }
        const observer: engine.WorldObserver = .{ .created = onCreated, .destroyed = onDestroyed };
    };
    for ([_]bool{ false, true }) |was_there| {
        errdefer std.debug.print("the world had {s} realm of the frame\n", .{if (was_there) "a" else "no"});
        var queue = DeferredTeardown.init(testing.allocator);
        defer queue.deinit();
        var stage = try Stage.open(&queue);
        defer stage.close();
        var told: Told = .{};
        engine.installWorldObserver(stage.page.agent, &Told.observer, &told);
        defer engine.installWorldObserver(stage.page.agent, null, null);
        const times: usize = @intFromBool(was_there);
        if (was_there) _ = try engine.createWorldRealm(stage.frame, &.{ .world = 1, .name = "__evt657_world__" });
        try testing.expectEqual(times, told.created);
        try stage.makeLate(.made_before_the_frame_went);
        try testing.expectEqual(times, told.destroyed);
        try expect(stage.world, found, the_element);
        stage.settle();
        try ok(stage.page.realm, "document.getElementById('late').remove(); 'ok'");
        for (0..3) |_| {
            stage.minorGC();
            stage.fullGC();
        }
        try testing.expectEqual(@as(usize, 0), stage.worldsOfFrame());
        try testing.expectEqual(times, told.created);
        try testing.expectEqual(times, told.destroyed);
    }
}

test "cmds1: what a client's script in a frame listens to is not called any more when the frame has gone, and what its script in the page does is" {
    var queue = DeferredTeardown.init(testing.allocator);
    defer queue.deinit();
    var stage = try Stage.open(&queue);
    defer stage.close();
    const in_frame = try engine.createWorldRealm(stage.frame, &.{ .world = 1, .name = "__evt657_world__" });
    try ok(stage.frame, "{ const e = document.createElement('i'); e.id = 'late'; document.append(e); globalThis.made = e; } 'ok'");
    try ok(in_frame, "globalThis.heard = 0; document.getElementById('late').addEventListener('it', () => heard++); 'ok'");
    try stage.handOver("made");
    try ok(stage.page.realm, "document.body.append(made); delete globalThis.made; 'ok'");
    try ok(stage.world, "globalThis.heard = 0; document.getElementById('late').addEventListener('it', () => heard++); 'ok'");
    const say = "document.getElementById('late').dispatchEvent(new Event('it')); 'ok'";
    try ok(stage.page.realm, say);
    try expect(in_frame, "String(heard)", "1");
    try expect(stage.world, "String(heard)", "1");
    stage.removeFrame();
    try ok(stage.page.realm, say);
    try expect(stage.world, "String(heard)", "2");
    // The realm is there still, for the world holds the element: its script has not run.
    try testing.expect(in_frame.hasEngine());
    try expect(in_frame, "String(heard)", "1");
}
