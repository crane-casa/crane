//! Lane sop673 (GitHub #673): the keys of a [SameObject] attribute's edges
//! (binding_plumbing.recordSameObjectEdge, v8_Object_LinkSameObject) must not
//! outlive the realms whose reads made them.
//!
//! The edges are private properties: the owner's wrapper holds its child's,
//! and the child's holds its owner's. Until this lane their keys were named
//! per attribute AND per realm (`crane:SameObject:<attribute>@<realm id>` and
//! `crane:SameObjectOwner:...`) and made with v8::Private::ForApi, which
//! registers each name in the isolate's API private-symbol table for the
//! isolate's life. Crane's own cache of the keys let them go at the realm's
//! end; V8's table never did. So every realm that read such an attribute left
//! two table entries per attribute - a symbol, its internalized name and the
//! table's slot - and a tab that navigates N times kept about 2 x attributes
//! x N of them.
//!
//! The test counts V8's used heap after full collections (docs/lessons/
//! testing-a-handle-or-heap-count-reads-after-a-collection.md) across 200
//! realms made and ended that each read three [SameObject] attributes, and
//! across 200 that read none (the control: whatever else a realm's life
//! leaves is in both). What the reads leave over the control, per realm,
//! must be less than one key's worth: a symbol and its name are more than 64
//! bytes, and before the fix six keys a realm left about ten times that.
//!
//! Real V8, a real agent and Window realms of it, as
//! tests/v8/gebn1_same_object_edge_test.zig.

const std = @import("std");
const test_process = @import("test_process.zig");
const testing = std.testing;
const ffi = @import("v8").ffi;
const runtime = @import("runtime");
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

const HeapStatistics = @typeInfo(@TypeOf(protocol.heapStatistics)).@"fn".return_type.?;

fn windowRealm(agent: *protocol.Agent) !runtime.Context {
    return protocol.createWindowRealm(&.{
        .agent_cluster_cross_origin_isolated = true,
        .agent = agent,
        .allocator = std.heap.c_allocator,
        .from_snapshot = false,
        .timer = null,
        .origin = "https://sop673.test",
        .create_global_object = WindowHost.createGlobalObject,
    });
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

fn expectOk(realm: runtime.Context, source: []const u8) !void {
    try expectIn(realm, source, "ok");
}

/// Give `to`'s global a property `name` whose value is `source` evaluated in
/// `from` (as tests/v8/cross_realm_wrapper_test.zig does).
fn share(from: runtime.Context, source: []const u8, to: runtime.Context, name: []const u8) !void {
    var reports: Reports = .{};
    const value = try protocol.evaluateClassicScript(from, .{ .utf8 = source }, "", null, reports.reporter());
    defer value.release();
    const global = try protocol.evaluateClassicScript(to, .{ .utf8 = "globalThis" }, "", null, reports.reporter());
    defer global.release();
    try testing.expectEqual(@as(usize, 0), reports.count);
    try protocol.defineOwnProperty(to, global.value, name, value.value, .{ .writable = true, .enumerable = false, .configurable = true });
}

/// An agent and one realm of it that lives for the test: the realm the
/// collections run in, while the realms under test come and go.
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

    /// `count` realms made, each running `source` once and ended.
    fn rounds(self: Page, count: usize, source: []const u8) !void {
        for (0..count) |_| {
            const realm = try windowRealm(self.agent);
            defer protocol.destroyWindowRealm(realm, .global_detached);
            try expectOk(realm, source);
        }
    }

    /// V8's used heap after full collections: a microtask checkpoint, then
    /// three collections, so what the ended realms left - their contexts,
    /// the wrappers their finalizers free - is gone, and what is left is
    /// what something still holds.
    fn usedAfterCollection(self: Page) !HeapStatistics {
        const Collect = struct {
            fn steps(data: ?*anyopaque) void {
                protocol.requestGarbageCollection(@ptrCast(@alignCast(data.?)));
            }
        };
        for (0..3) |_| {
            try protocol.performMicrotaskCheckpoint(self.agent);
            try protocol.runInRealm(self.realm, Collect.steps, self.agent);
        }
        return protocol.heapStatistics(self.agent);
    }
};

/// Each round's document and objects; the reads below are what differs.
const prelude = "(() => { const doc = new Document(); const el = doc.createElementNS('http://www.w3.org/1999/xhtml', 'div'); ";

/// Three [SameObject] attributes whose child V8 ties to its owner by the two
/// keys: Document.implementation, DocumentOrShadowRoot.styleSheets and
/// ElementCSSInlineStyle.attributeStyleMap. (Element.classList, its style and
/// AbortController.signal, which this read at first, have had no keys since
/// native code holds such a child; the test counts the edges for that.)
const same_object_reads = prelude ++ "void doc.implementation; void doc.styleSheets; void el.attributeStyleMap; return 'ok'; })()";

/// The control: plain attributes of the same objects.
const plain_reads = prelude ++ "void el.id; void el.className; void el.title; return 'ok'; })()";

const realms = 200;

/// The edges by those keys that V8 has been given for the page's agent.
fn edgesWritten(page: Page) u64 {
    return ffi.v8_Isolate_GetSameObjectEdgeWrites(@ptrCast(@alignCast(page.agent)));
}

/// Less than one key a realm: a private symbol and its internalized name are
/// more than 64 bytes on the heap before the registry's own slot for them.
const bytes_per_realm_bar = 64;

test "200 realms that each read three [SameObject] attributes leave V8's heap no larger than 200 that read none" {
    const page = try Page.open();
    defer page.close();
    // Whatever the first realms of an agent make once (templates, the keys
    // of the attributes every realm shares) is made before the baseline.
    try page.rounds(20, plain_reads);
    try page.rounds(20, same_object_reads);
    const base = try page.usedAfterCollection();

    try page.rounds(realms, plain_reads);
    const after_plain = try page.usedAfterCollection();

    const edges = edgesWritten(page);
    try page.rounds(realms, same_object_reads);
    // Two for each attribute.
    try testing.expectEqual(realms * 3 * 2, edgesWritten(page) - edges);
    const after_reads = try page.usedAfterCollection();

    const plain_growth = @as(i64, @intCast(after_plain.used)) - @as(i64, @intCast(base.used));
    const reads_growth = @as(i64, @intCast(after_reads.used)) - @as(i64, @intCast(after_plain.used));
    const per_realm = @divTrunc(reads_growth - plain_growth, realms);
    std.debug.print("used heap {d} at the baseline; +{d} after {d} realms with plain reads, +{d} after {d} with [SameObject] reads\n", .{ base.used, plain_growth, realms, reads_growth, realms });
    std.debug.print("{d} bytes a realm over the control (bar {d})\n", .{ per_realm, bytes_per_realm_bar });
    std.debug.print("realms {d}, {d}, {d}; detached {d}, {d}, {d}\n", .{ base.realm_count, after_plain.realm_count, after_reads.realm_count, base.detached_realm_count, after_plain.detached_realm_count, after_reads.detached_realm_count });
    // Every ended realm is gone: the comparison is of what they left, not of
    // realms the collections had yet to take.
    try testing.expectEqual(base.realm_count, after_plain.realm_count);
    try testing.expectEqual(base.realm_count, after_reads.realm_count);
    try testing.expect(per_realm < bytes_per_realm_bar);
}

/// A realm's own getter, called on `el` (shared into it from another realm),
/// and the expando key the tests mark each child with.
const read_class_list = "Object.getOwnPropertyDescriptor(Element.prototype, 'classList').get.call(el)";
const read_signal = "Object.getOwnPropertyDescriptor(AbortController.prototype, 'signal').get.call(c)";
const mark = "Symbol.for('sop673')";

test "a [SameObject] child read through another live realm's getter is the one wrapper its owner's realm made, across a collection" {
    // The premise of one key per attribute: a platform object has one
    // wrapper, made in its relevant realm, whatever realm's getter reads it
    // (conversions.instanceToV8InWorld), so an owner's wrapper is linked to
    // the same child's wrapper from every realm.
    const page = try Page.open();
    defer page.close();
    const other = try windowRealm(page.agent);
    defer protocol.destroyWindowRealm(other, .global_detached);
    try expectOk(page.realm, "globalThis.el = new Document().createElementNS('http://www.w3.org/1999/xhtml', 'div'); globalThis.c = new AbortController(); el.classList[" ++ mark ++ "] = 1; c.signal[" ++ mark ++ "] = 2; 'ok'");
    try share(page.realm, "el", other, "el");
    try share(page.realm, "c", other, "c");
    const check = "[" ++ read_class_list ++ "[" ++ mark ++ "], " ++ read_signal ++ "[" ++ mark ++ "], " ++
        read_class_list ++ " === el.classList, " ++ read_signal ++ " === c.signal].join()";
    try expectIn(other, check, "1,2,true,true");
    _ = try page.usedAfterCollection();
    try expectIn(other, check, "1,2,true,true");
    try expectIn(page.realm, "[el.classList[" ++ mark ++ "], c.signal[" ++ mark ++ "]].join()", "1,2");
}

test "a dead realm's element has one child for every live realm that reads it, the same at every read, across a collection and past the end of the realm it was wrapped in" {
    // A child whose relevant realm has ended is wrapped in the realm that
    // reads it first (conversions.instanceToV8InWorld's fallback), and that
    // wrapper is the child's own from then on, whichever realm reads: a
    // platform object is one object of script (Web IDL 3.2.8), as a node of a
    // dead realm is. Until lane bind621 (GitHub #663) each realm kept its own
    // record of the child, and so an object of its own.
    const page = try Page.open();
    defer page.close();
    const dead = try windowRealm(page.agent);
    var dead_ended = false;
    defer if (!dead_ended) protocol.destroyWindowRealm(dead, .global_detached);
    const first = try windowRealm(page.agent);
    var first_ended = false;
    defer if (!first_ended) protocol.destroyWindowRealm(first, .global_detached);
    const second = try windowRealm(page.agent);
    defer protocol.destroyWindowRealm(second, .global_detached);

    try expectOk(dead, "globalThis.el = new Document().createElementNS('http://www.w3.org/1999/xhtml', 'div'); 'ok'");
    try share(dead, "el", first, "el");
    try share(dead, "el", second, "el");
    protocol.destroyWindowRealm(dead, .global_detached);
    dead_ended = true;

    // The first realm's read makes a DOMTokenList of its own realm, marked and then dropped.
    try expectIn(first, "(() => { const list = " ++ read_class_list ++ "; list[" ++ mark ++ "] = 'first'; " ++
        "return [list instanceof DOMTokenList, list === " ++ read_class_list ++ "].join(); })()", "true,true");
    const same = "[" ++ read_class_list ++ "[" ++ mark ++ "], " ++ read_class_list ++ " === " ++ read_class_list ++ "].join()";
    try expectIn(second, same, "first,true");

    // Nothing in script holds the child now: only the element's edge does.
    _ = try page.usedAfterCollection();
    try expectIn(first, same, "first,true");
    try expectIn(second, same, "first,true");
    // And it still reads and writes through the element.
    try expectIn(first, read_class_list ++ ".add('x'); el.className", "x");
    try expectIn(second, read_class_list ++ ".contains('x') + ',' + " ++ read_class_list ++ ".length", "true,1");

    // The realm it was wrapped in ends; the other one's reads go on.
    protocol.destroyWindowRealm(first, .global_detached);
    first_ended = true;
    const goes_on = "(() => { const list = " ++ read_class_list ++ "; list.add('y'); return [list === " ++ read_class_list ++ ", list.length, el.className].join(); })()";
    try expectIn(second, goes_on, "true,2,x y");
    _ = try page.usedAfterCollection();
    try expectIn(second, goes_on, "true,2,x y");
}
