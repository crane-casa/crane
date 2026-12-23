//! Lane gebn1 (GitHub #620): a [SameObject] attribute's edges - the owner's
//! wrapper to its child's and the child's back to the owner's, private
//! properties keyed per attribute and realm (binding_plumbing.
//! recordSameObjectEdge, v8_Object_LinkSameObject) - are drawn once per
//! wrapper pair, not on every read. Every read formatted both keys, made
//! their strings, looked their privates up in the isolate's registry and set
//! both properties again: about 5,000 instructions of a ~5,600-instruction
//! `controller.signal` read on Linux, and as much of every `el.classList`,
//! `el.dataset` (#563) and `el.style` read. (Those three, `el.attributes`,
//! `el.part` and `a.relList` have no edge of this kind since GitHub #764 and
//! #945: their objects have no instance, and the element holds each by a cell of
//! the agent's: tests/v8/bst598_kept_objects_test.zig,
//! node650_kept_children_test.zig.)
//!
//! The edges change nothing a caller sees, so the first test counts what is
//! drawn (docs/lessons/testing-a-fast-reject-that-only-skips-work-needs-a-
//! test-that-it-engaged.md); the next two pin what the edges are for, after
//! 100 reads: each child keeps its identity across a collection (its owner
//! keeps it), and a child script keeps alone keeps its owner. The next pins
//! the keys the isolate keeps made: one pair per attribute, whatever realms
//! read it (GitHub #673).
//!
//! Real V8, a real agent and Window realms of it, as
//! tests/v8/bind1_imagedata_get_data_leak_test.zig.

const std = @import("std");
const test_process = @import("test_process.zig");
const testing = std.testing;
const runtime = @import("runtime");
const v8 = @import("v8");
const ffi = v8.ffi;
const protocol = @import("engine");
const interfaces = @import("interfaces");

const WindowHost = struct {
    fn createGlobalObject(r: runtime.Context, global_this: runtime.JSValue, host: ?*anyopaque) ?*runtime.Instance {
        _ = global_this;
        _ = host;
        return interfaces.Window.init(std.heap.c_allocator, r) catch null;
    }
};

const Reports = struct {
    count: usize = 0,

    fn report(host: ?*anyopaque, info: *const protocol.ErrorInfo) void {
        const self: *Reports = @ptrCast(@alignCast(host.?));
        self.count += 1;
        std.debug.print("reported: {s}\n", .{info.message});
    }

    fn reporter(self: *Reports) protocol.Reporter {
        return .{ .report = report, .host = self };
    }
};

const no_hooks: protocol.HostHooks = .{};

fn windowRealm(agent: *protocol.Agent) !runtime.Context {
    return protocol.createWindowRealm(&.{
        .agent_cluster_cross_origin_isolated = true,
        .agent = agent,
        .allocator = std.heap.c_allocator,
        .from_snapshot = false,
        .timer = null,
        .origin = "https://gebn1.test",
        .create_global_object = WindowHost.createGlobalObject,
    });
}

const Page = struct {
    agent: *protocol.Agent,
    realm: runtime.Context,

    fn open() !Page {
        test_process.start();
        const agent = try protocol.createAgent(.{ .can_block = false, .from_snapshot = false, .hooks = &no_hooks, .host = null, .allocator = std.heap.c_allocator });
        errdefer protocol.destroyAgent(agent);
        return .{ .agent = agent, .realm = try windowRealm(agent) };
    }

    fn close(self: Page) void {
        protocol.destroyWindowRealm(self.realm, .global_detached);
        protocol.destroyAgent(self.agent);
    }

    fn isolate(self: Page) *ffi.Isolate {
        return @ptrCast(@alignCast(self.agent));
    }

    fn edgeWrites(self: Page) u64 {
        return ffi.v8_Isolate_GetSameObjectEdgeWrites(self.isolate());
    }

    fn keyCount(self: Page) usize {
        return ffi.v8_Isolate_GetSameObjectKeyCount(self.isolate());
    }

    /// Run `source` in `realm`; it must complete with `expected`.
    fn expectIn(realm: runtime.Context, source: []const u8, expected: []const u8) !void {
        var reports: Reports = .{};
        const got = protocol.evaluateClassicScriptToString(realm, .{ .utf8 = source }, "", null, testing.allocator, reports.reporter()) catch |err| {
            std.debug.print("evaluating failed ({s}, {d} reported): {s}\n", .{ @errorName(err), reports.count, source });
            return err;
        };
        defer testing.allocator.free(got);
        try testing.expectEqual(@as(usize, 0), reports.count);
        try testing.expectEqualStrings(expected, got);
    }

    fn expect(self: Page, source: []const u8, expected: []const u8) !void {
        try expectIn(self.realm, source, expected);
    }

    /// A full collection, twice, after a microtask checkpoint (which ends
    /// the job's WeakRef keeps): every wrapper nothing reaches is finalized.
    fn collect(self: Page) !void {
        try protocol.performMicrotaskCheckpoint(self.agent);
        const Collect = struct {
            fn steps(data: ?*anyopaque) void {
                protocol.requestGarbageCollection(@ptrCast(@alignCast(data.?)));
            }
        };
        try protocol.runInRealm(self.realm, Collect.steps, self.agent);
        try protocol.runInRealm(self.realm, Collect.steps, self.agent);
    }
};

/// A fresh owner (an expression over `doc`) and its [SameObject] attribute.
const Member = struct {
    owner: []const u8,
    attribute: []const u8,
    /// The edges between the two wrappers: none where the walk of the owner's tree keeps the child
    /// (engine.TracedSlot.by_walk; dom.wrapper_tracing's kept objects), nor where the owner's wrapper keeps it in a place of its own
    /// (GitHub #927).
    edges: u64 = 2,
};

const members = [_]Member{
    .{ .owner = "new AbortController()", .attribute = "signal", .edges = 0 },
    .{ .owner = "doc.createElement('output')", .attribute = "htmlFor" },
    .{ .owner = "doc.createElement('a')", .attribute = "relList", .edges = 0 },
    .{ .owner = "doc.createElement('div')", .attribute = "attributeStyleMap" },
    .{ .owner = "doc.createElement('div')", .attribute = "classList", .edges = 0 },
    .{ .owner = "doc.createElement('div')", .attribute = "dataset", .edges = 0 },
    .{ .owner = "doc.createElement('div')", .attribute = "attributes", .edges = 0 },
    .{ .owner = "doc.createElement('div')", .attribute = "children", .edges = 0 },
    .{ .owner = "doc.createElement('div')", .attribute = "childNodes", .edges = 0 },
    .{ .owner = "doc.createElement('div')", .attribute = "part", .edges = 0 },
};

const make_doc = "globalThis.doc = new Document().implementation.createHTMLDocument(''); 'ok'";

test "a [SameObject] attribute read 100 times draws its owner's edge and its child's once" {
    const page = try Page.open();
    defer page.close();
    try page.expect(make_doc, "ok");
    inline for (members) |member| {
        const before = page.edgeWrites();
        try page.expect("(() => { const owner = " ++ member.owner ++ "; const first = owner." ++ member.attribute ++
            "; for (let k = 1; k < 100; k++) if (owner." ++ member.attribute ++ " !== first) return 'a new child'; return 'ok'; })()", "ok");
        const writes = page.edgeWrites() - before;
        std.debug.print("100 reads of {s}: {d} edge writes\n", .{ member.attribute, writes });
        // The pair's edges, each written once.
        try testing.expectEqual(member.edges, writes);
    }
}

test "after 100 reads each [SameObject] child is the same object across a collection" {
    const page = try Page.open();
    defer page.close();
    try page.expect(make_doc, "ok");
    try page.expect(
        \\globalThis.t = Symbol.for('gebn1');
        \\globalThis.c = new AbortController();
        \\globalThis.el = doc.createElement('div');
        \\for (let k = 0; k < 100; k++) { void c.signal; void el.classList; void el.dataset; void el.style; void el.attributes; }
        \\c.signal[t] = 1; el.classList[t] = 2; el.dataset[t] = 3; el.style[t] = 4; el.attributes[t] = 5;
        \\'ok'
    , "ok");
    try page.collect();
    // An expando on a child is on its wrapper: a child whose wrapper had died
    // would come back as a new one without it.
    try page.expect(
        \\[c.signal[t], el.classList[t], el.dataset[t], el.style[t], el.attributes[t],
        \\ c.signal === c.signal && el.classList === el.classList && el.dataset === el.dataset].join()
    , "1,2,3,4,5,true");
}

test "after 100 reads a [SameObject] child script keeps alone keeps its owner" {
    const page = try Page.open();
    defer page.close();
    try page.expect(make_doc, "ok");
    try page.expect(
        \\globalThis.t = Symbol.for('gebn1');
        \\globalThis.kept = (() => {
        \\  const c = new AbortController(); c[t] = 6;
        \\  const el = doc.createElement('div'); el[t] = 7;
        \\  let signal, list;
        \\  for (let k = 0; k < 100; k++) { signal = c.signal; list = el.classList; }
        \\  return { signal, list, owners: [new WeakRef(c), new WeakRef(el)] };
        \\})();
        \\'ok'
    , "ok");
    try page.collect();
    // What a list does it does to its element. No member of a signal leads to its controller, so it keeps none (GitHub #927;
    // tests/v8/node650_controller_signal_test.zig).
    try page.expect(
        \\[kept.owners[0].deref()?.[t], kept.owners[1].deref()?.[t], kept.signal.aborted, kept.list.length].join()
    , ",7,false,0");
    try page.expect("kept.list.add('x'); kept.owners[1].deref().className", "x");
}

test "the [SameObject] keys are made once per attribute for the isolate: another realm's reads and a realm's end change none" {
    const page = try Page.open();
    defer page.close();
    const before = page.keyCount();
    const second = try windowRealm(page.agent);
    var second_ended = false;
    defer if (!second_ended) protocol.destroyWindowRealm(second, .global_detached);
    const reads =
        \\(() => { const doc = new Document().implementation.createHTMLDocument('');
        \\  const el = doc.createElement('div'); void el.attributeStyleMap; void el.style; void new AbortController().signal; return 'ok'; })()
    ;
    try Page.expectIn(second, reads, "ok");
    const made = page.keyCount();
    std.debug.print("keys made for the attributes the second realm read: {d}\n", .{made - before});
    try testing.expect(made > before);
    // The same attributes read again, in that realm or in another, make no
    // key: the keys are the attribute's, not the realm's (GitHub #673; V8's
    // registry keeps every ForApi private for the isolate's life).
    try Page.expectIn(second, reads, "ok");
    try testing.expectEqual(made, page.keyCount());
    try page.expect(reads, "ok");
    try testing.expectEqual(made, page.keyCount());
    // And a realm's end takes none: nothing of a realm is in them.
    protocol.destroyWindowRealm(second, .global_detached);
    second_ended = true;
    try testing.expectEqual(made, page.keyCount());
}

/// The Crane id of `realm`'s context (v8_Context_GetRawAddress: what the
/// realm map is keyed by).
fn realmId(realm: runtime.Context, agent: *protocol.Agent) !usize {
    const Read = struct {
        isolate: *ffi.Isolate,
        id: usize = 0,

        fn steps(data: ?*anyopaque) void {
            const self: *@This() = @ptrCast(@alignCast(data.?));
            const context = ffi.v8_Isolate_GetCurrentContext(self.isolate) orelse return;
            defer ffi.v8_Context_Dispose(context);
            self.id = @intFromPtr(ffi.v8_Context_GetRawAddress(context));
        }
    };
    var read: Read = .{ .isolate = @ptrCast(@alignCast(agent)) };
    try protocol.runInRealm(realm, Read.steps, &read);
    if (read.id == 0) return error.NoRealmId;
    return read.id;
}

test "a realm made after another ended has a new, larger id: nothing kept under one realm's id is ever another's" {
    const page = try Page.open();
    defer page.close();
    const page_id = try realmId(page.realm, page.agent);
    const first = try windowRealm(page.agent);
    const first_id = try realmId(first, page.agent);
    try Page.expectIn(first, "void new AbortController().signal; 'ok'", "ok");
    protocol.destroyWindowRealm(first, .global_detached);
    const second = try windowRealm(page.agent);
    defer protocol.destroyWindowRealm(second, .global_detached);
    const second_id = try realmId(second, page.agent);
    // Ids are drawn from one counter for the whole process, in order, and
    // never given back (CraneContextIdOf): what is kept under a realm's id -
    // the realm map's entry, a cross-origin function's name in the realm's
    // cache - can match no realm made after it. (The [SameObject] keys were
    // per realm id until GitHub #673; they are per attribute now.)
    try testing.expect(first_id > page_id);
    try testing.expect(second_id > first_id);
}
