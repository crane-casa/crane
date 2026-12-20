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
//! testing-a-handle-or-heap-count-reads-after-a-collection.md) across 1,000
//! realms made and ended that each read three [SameObject] attributes, and
//! across 1,000 that read none (the control: whatever else a realm's life
//! leaves is in both). What the reads leave over the control, per realm,
//! must be less than one key's worth: a symbol and its name are more than 64
//! bytes, and before the fix six keys a realm left about ten times that.
//!
//! Real V8, a real agent and Window realms of it, as
//! tests/v8/gebn1_same_object_edge_test.zig.

const std = @import("std");
const test_process = @import("test_process.zig");
const testing = std.testing;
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

/// Run `source` in `realm`; it must complete with "ok".
fn expectOk(realm: runtime.Context, source: []const u8) !void {
    var reports: Reports = .{};
    const got = protocol.evaluateClassicScriptToString(realm, .{ .utf8 = source }, "", null, testing.allocator, reports.reporter()) catch |err| {
        std.debug.print("evaluating failed ({s}, {d} reported): {s}\n", .{ @errorName(err), reports.count, source });
        return err;
    };
    defer testing.allocator.free(got);
    try testing.expectEqual(@as(usize, 0), reports.count);
    try testing.expectEqualStrings("ok", got);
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
const prelude = "(() => { const doc = new Document(); const el = doc.createElementNS('http://www.w3.org/1999/xhtml', 'div'); const c = new AbortController(); ";

/// Three [SameObject] attributes: Element.classList,
/// ElementCSSInlineStyle.style and AbortController.signal.
const same_object_reads = prelude ++ "void el.classList; void el.style; void c.signal; return 'ok'; })()";

/// The control: plain attributes of the same objects.
const plain_reads = prelude ++ "void el.id; void el.className; void el.title; return 'ok'; })()";

const realms = 1_000;

/// Less than one key a realm: a private symbol and its internalized name are
/// more than 64 bytes on the heap before the registry's own slot for them.
const bytes_per_realm_bar = 64;

test "1,000 realms that each read three [SameObject] attributes leave V8's heap no larger than 1,000 that read none" {
    const page = try Page.open();
    defer page.close();
    // Whatever the first realms of an agent make once (templates, the keys
    // of the attributes every realm shares) is made before the baseline.
    try page.rounds(20, plain_reads);
    try page.rounds(20, same_object_reads);
    const base = try page.usedAfterCollection();

    try page.rounds(realms, plain_reads);
    const after_plain = try page.usedAfterCollection();

    try page.rounds(realms, same_object_reads);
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
