//! Lane lean1 (GitHub #621, Refs #620): a [SameObject] attribute's read
//! links the child's wrapper to its owner's (binding_plumbing.
//! recordSameObjectEdge, v8_Object_LinkSameObject: an edge each way) only
//! when the child's wrapper is not linked to that owner already. The memo is
//! the last owner linked, kept on the child wrapper's PlatformAnchor: it
//! lives and dies with that wrapper, and the child's back edge keeps the
//! linked owner's wrapper alive as long as it ([ruling lean1-10], [ruling
//! lean1-11]).
//!
//! The Debug read-path counter `same_object_links` counts the links the
//! binding ran - each one gebn1's full check, drawing what is missing. Every
//! test also pins, in every build, what the edges are for: the same child on
//! every read, and the child's expando surviving a collection.
//!
//! tests/html is one executable: the engine may already be started.
const std = @import("std");
const builtin = @import("builtin");
const testing = std.testing;
const give_up = @import("give_up");
const runtime = @import("runtime");
const engine = @import("engine");
const browser_mod = @import("browser");

const Browser = browser_mod.Browser;
const isolated_worlds = browser_mod.isolated_worlds;

const page_url = "http://lean1.test/memo.html";
const page = "<!doctype html><title>memo</title><body><div id=a><p>x</p></div>";

const counts = builtin.mode == .debug;

const Fixture = struct {
    browser: *Browser,
    page: u64,

    fn start() !Fixture {
        const browser = try Browser.init(testing.allocator, .{ .snapshot_path = "" });
        errdefer browser.deinit();
        try browser.navigateWithOptions(page_url, .window, .{ .skip_load = true });
        const context = browser.current_context orelse return error.NoPage;
        try context.loadHTML(page, .{ .base_url = page_url });
        return .{ .browser = browser, .page = browser.hostTraversableId() orelse return error.NoPage };
    }

    fn stop(self: *Fixture) void {
        self.browser.deinit();
    }

    fn realm(self: *Fixture) !runtime.Context {
        return self.browser.traversableRealm(self.page) orelse error.NoRealm;
    }

    fn expectOkIn(target: runtime.Context, source: []const u8) !void {
        const answer = try engine.evaluateClassicScriptToString(target, .{ .utf8 = source }, "", null, testing.allocator, .{ .report = ignoreReport });
        defer testing.allocator.free(answer);
        testing.expectEqualStrings("ok", answer) catch |err| {
            std.debug.print("script: {s}\n", .{source});
            return err;
        };
    }

    fn expectOk(self: *Fixture, source: []const u8) !void {
        return expectOkIn(try self.realm(), source);
    }

    /// The links the binding ran so far (the Debug read-path counter).
    fn links(self: *Fixture) !i64 {
        const Read = struct {
            value: i64 = -1,
            fn steps(data: ?*anyopaque) void {
                const read: *@This() = @ptrCast(@alignCast(data.?));
                const counters = engine.diagnosticCounters(testing.allocator) catch return;
                defer testing.allocator.free(counters);
                for (counters) |c| if (std.mem.eql(u8, c.name, "same_object_links")) {
                    read.value = c.value;
                };
            }
        };
        var read: Read = .{};
        try engine.runInRealm(try self.realm(), Read.steps, &read);
        if (read.value < 0) return error.NoSuchCounter;
        return read.value;
    }

    /// Full collections after a microtask checkpoint (which ends the job's
    /// WeakRef keeps): every wrapper nothing reaches is finalized.
    fn collect(self: *Fixture) !void {
        const agent = self.browser.getAgent() orelse return error.NoAgent;
        try engine.performMicrotaskCheckpoint(agent);
        const Collect = struct {
            fn steps(data: ?*anyopaque) void {
                engine.requestGarbageCollection(@ptrCast(@alignCast(data.?)));
            }
        };
        for (0..3) |_| try engine.runInRealm(try self.realm(), Collect.steps, agent);
    }

    /// Run the event loop until `condition` (a script) is true.
    fn waitFor(self: *Fixture, comptime condition: []const u8) !void {
        const waiting: give_up.Deadline = .default();
        while (waiting.on(condition)) {
            const answer = try engine.evaluateClassicScriptToString(try self.realm(), .{ .utf8 = "(" ++ condition ++ ") ? 'yes' : 'no'" }, "", null, testing.allocator, .{ .report = ignoreReport });
            defer testing.allocator.free(answer);
            if (std.mem.eql(u8, answer, "yes")) return;
            _ = try self.browser.runEventLoopBlocking(20);
        }
        return error.Timeout;
    }
};

fn ignoreReport(_: ?*anyopaque, _: *const engine.ErrorInfo) void {}

test "two owners alternating on one child each run the full check; a repeat by the same owner links once" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    // IDBIndex.objectStore: every index of a store answers that store, the
    // multi-owner case gebn1's lesson names
    // (performance-predict-a-binding-fast-paths-saving-from-the-v8-calls-it-
    // still-makes.md). The reads run in the upgrade's handler, where the
    // transaction is active; nothing else in it reads a [SameObject]
    // attribute.
    // `indexedDB` is a [SameObject] attribute of the global as well: read
    // before the count.
    try fixture.expectOk("globalThis.factory = indexedDB; 'ok'");
    const before = if (counts) try fixture.links() else 0;
    try fixture.expectOk(
        \\globalThis.memo = null;
        \\{
        \\const request = factory.open('lean1-memo');
        \\request.onupgradeneeded = () => {
        \\  const store = request.result.createObjectStore('s');
        \\  const a = store.createIndex('ia', 'x');
        \\  const b = store.createIndex('ib', 'y');
        \\  let same = true;
        \\  for (let i = 0; i < 100; i++) if ((i & 1 ? b : a).objectStore !== store) same = false;
        \\  for (let i = 0; i < 100; i++) if (a.objectStore !== store) same = false;
        \\  store.mark = 9;
        \\  globalThis.kept = b;
        \\  memo = same ? 'same' : 'different';
        \\};
        \\request.onerror = () => memo = 'error: ' + request.error;
        \\}
        \\'ok'
    );
    try fixture.waitFor("memo !== null");
    try fixture.expectOk("memo === 'same' ? 'ok' : memo");
    if (counts) {
        // Alternating: each read's owner is not the last one linked, so each
        // of the 100 runs the full check. Then the first read by `a` again
        // (the last linked was `b`), and none of its 99 repeats.
        try testing.expectEqual(@as(i64, 101), try fixture.links() - before);
    }
    // The store is kept by the index script still holds, with its expando.
    try fixture.collect();
    try fixture.expectOk("kept.objectStore.mark === 9 && kept.objectStore === kept.objectStore ? 'ok' : 'lost'");
}

test "a new owner, likely at a freed owner's address, links its child: the memo never matches an owner that is not the linked one" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    // Owner A, linked, then dropped with its child's wrapper and collected.
    try fixture.expectOk(
        \\(() => { const a = document.createElement('div'); for (let i = 0; i < 100; i++) void a.attributeStyleMap; })();
        \\'ok'
    );
    try fixture.collect();
    // New owners, made after A's slot was freed: each reads its own new child
    // wrapper, which no owner has linked.
    const before = if (counts) try fixture.links() else 0;
    try fixture.expectOk(
        \\globalThis.owners = [];
        \\let same = true;
        \\for (let n = 0; n < 50; n++) {
        \\  const b = document.createElement('div');
        \\  const first = b.attributeStyleMap;
        \\  for (let i = 0; i < 100; i++) if (b.attributeStyleMap !== first) same = false;
        \\  first.mark = n;
        \\  owners.push(b);
        \\}
        \\same ? 'ok' : 'a different child'
    );
    if (counts) try testing.expectEqual(@as(i64, 50), try fixture.links() - before);
    try fixture.collect();
    try fixture.expectOk("owners.every((b, n) => b.attributeStyleMap.mark === n) ? 'ok' : 'an edge was not drawn'");
}

test "an owner kept in the tree whose wrappers were collected links its child's new wrapper again" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(
        \\globalThis.watch = (() => { const a = document.getElementById('a'); let list; for (let i = 0; i < 100; i++) list = a.attributeStyleMap; return new WeakRef(list); })();
        \\'ok'
    );
    try fixture.collect();
    // Only once the child's wrapper is gone is a new one made, and linked.
    const before = if (counts) try fixture.links() else 0;
    try fixture.expectOk(
        \\globalThis.collected = watch.deref() === undefined;
        \\(() => { const a = document.getElementById('a'); const first = a.attributeStyleMap; for (let i = 0; i < 100; i++) if (a.attributeStyleMap !== first) throw new Error('different'); first.mark = 3; globalThis.owner = a; })();
        \\'ok'
    );
    if (counts) {
        const made = try fixture.links() - before;
        // A new child wrapper links once; one that survived (a conservative
        // scan can keep it) was linked already.
        const collected = blk: {
            const answer = try engine.evaluateClassicScriptToString(try fixture.realm(), .{ .utf8 = "String(collected)" }, "", null, testing.allocator, .{ .report = ignoreReport });
            defer testing.allocator.free(answer);
            break :blk std.mem.eql(u8, answer, "true");
        };
        try testing.expectEqual(@as(i64, if (collected) 1 else 0), made);
    }
    try fixture.collect();
    // Script holds the owner now: its edge keeps the child's wrapper.
    try fixture.expectOk("owner.attributeStyleMap.mark === 3 ? 'ok' : 'lost'");
}

test "one first read of an attribute whose child its owner keeps links the pair once" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    // GitHub #767: the owner keeps the child it just made before the read
    // hands it out (dom.same_object_cache.made), and the read linked the pair
    // again. The mark is under a symbol: a DOMStringMap keeps a name as its
    // element's attribute.
    // A node's two lists of its children draw no link: the collector's walk of the tree finds them from the node, and the
    // node from them (engine TracedSlot.by_walk; GitHub #653).
    // Nor does an object with no native half: the element holds it, and it holds the element (GitHub #945).
    try fixture.expectOk("globalThis.mark = Symbol('mark'); 'ok'");
    inline for (.{ .{ "attributeStyleMap", 1 }, .{ "children", 0 }, .{ "childNodes", 0 }, .{ "classList", 0 }, .{ "dataset", 0 }, .{ "attributes", 0 }, .{ "part", 0 } }) |case| {
        const attribute = case[0];
        try fixture.expectOk("globalThis.el = document.createElement('div'); 'ok'");
        const before = if (counts) try fixture.links() else 0;
        try fixture.expectOk("globalThis.first = el." ++ attribute ++ "; 'ok'");
        if (counts) testing.expectEqual(@as(i64, case[1]), try fixture.links() - before) catch |err| {
            std.debug.print("one read of {s}: {d} links\n", .{ attribute, try fixture.links() - before });
            return err;
        };
        try fixture.expectOk("first[mark] = 5; first = null; 'ok'");
        try fixture.collect();
        // The one link holds both ways, and so does the walk: the owner's
        // child is the one it was, and a child script keeps alone keeps its owner.
        try fixture.expectOk("el." ++ attribute ++ "[mark] === 5 ? 'ok' : 'the owner lost its child'");
        try fixture.expectOk("el.mark = 6; globalThis.child = el." ++ attribute ++ "; globalThis.owner = new WeakRef(el); el = null; 'ok'");
        try fixture.collect();
        try fixture.expectOk("owner.deref()?.mark === 6 ? 'ok' : 'the child lost its owner'");
    }
}

test "a second world's wrapper of the same child links on its own" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    const world = try isolated_worlds.createIsolatedWorld(try fixture.realm(), fixture.page, "__lean1_memo_world__", false);
    // Each world holds its own wrapper of the owner, so neither pair can be
    // collected between the reads.
    const hold = "globalThis.held = document.getElementById('a'); 'ok'";
    try fixture.expectOk(hold);
    try Fixture.expectOkIn(world, hold);
    const reads = "(() => { const first = held.attributeStyleMap; for (let i = 0; i < 100; i++) if (held.attributeStyleMap !== first) return 'different'; first.mark = 'w'; return 'ok'; })()";
    const before = if (counts) try fixture.links() else 0;
    try fixture.expectOk(reads);
    try Fixture.expectOkIn(world, reads);
    // Once in each world's wrapper pair; the main world's reads again link
    // nothing.
    try fixture.expectOk(reads);
    if (counts) try testing.expectEqual(@as(i64, 2), try fixture.links() - before);
    try fixture.collect();
    try Fixture.expectOkIn(world, "held.attributeStyleMap.mark === 'w' ? 'ok' : 'lost'");
    try fixture.expectOk("held.attributeStyleMap.mark === 'w' ? 'ok' : 'lost'");
}
