//! A [SameObject] attribute whose value is a node its object holds answers the
//! node and keeps nothing more for it (GitHub #785): MutationRecord.target,
//! TreeWalker.root and NodeIterator.root, the three in the IDL.
//!
//! The object counts the node and names it to the collector, and a node has
//! one wrapper, so the answer is one object with no cache of it. The generated
//! getter cached the node all the same, and the binding tied the two wrappers
//! to each other by a private property each way. Reading `record.target`, which
//! a page does once for every record, wrote both; and the property on the
//! node's wrapper kept the last record read, with every node that one had
//! removed, for as long as the page kept the element they were removed from.

const std = @import("std");
const builtin = @import("builtin");
const testing = std.testing;
const engine = @import("engine");
const runtime = @import("runtime");
const fixture = @import("evt657_page.zig");
const ffi = @import("v8").ffi;

/// As evt657_r7_held_nodes_test.zig's.
fn collect(page: *fixture.Page) void {
    const isolate: *ffi.Isolate = @ptrCast(@alignCast(page.agent));
    ffi.v8_test_Isolate_MinorGC(isolate, 4);
    ffi.v8_Isolate_RequestGarbageCollection(isolate);
    ffi.v8_Isolate_RequestGarbageCollection(isolate);
}

/// How often the binding has drawn or checked a [SameObject] child's tie to its
/// owner so far (a Debug count).
fn ties(page: *fixture.Page) !u64 {
    if (comptime builtin.mode != .debug) return 0;
    return (try page.record()).read_path_counts.same_object_links;
}

const setup =
    \\globalThis.weak = {};
    \\// An element with a property of the page's own, in a tree nothing else holds.
    \\globalThis.made = (name) => {
    \\  const root = document.createElement('section');
    \\  root.innerHTML = '<i></i><button><b></b></button>';
    \\  root.lastChild.page = name;
    \\  weak.node = new WeakRef(root.lastChild);
    \\  return root.lastChild;
    \\};
    \\// A record of a change of `node`: its child is gone.
    \\globalThis.recordOf = (node) => {
    \\  const observer = new MutationObserver(() => {});
    \\  observer.observe(node, { childList: true });
    \\  weak.removed = new WeakRef(node.firstChild);
    \\  node.firstChild.remove();
    \\  const [record] = observer.takeRecords();
    \\  observer.disconnect();
    \\  return record;
    \\};
    \\'ok'
;

const Case = struct { make: []const u8, attribute: []const u8 };
const cases = [_]Case{
    .{ .make = "recordOf(NODE)", .attribute = "target" },
    .{ .make = "document.createTreeWalker(NODE)", .attribute = "root" },
    .{ .make = "document.createNodeIterator(NODE)", .attribute = "root" },
};

/// `case`'s object, made of the node the script `node` answers. Called at
/// comptime.
fn make(comptime case: Case, comptime node: []const u8) []const u8 {
    const at = comptime std.mem.indexOf(u8, case.make, "NODE").?;
    return case.make[0..at] ++ node ++ case.make[at + "NODE".len ..];
}

test "evt657 r7: the node a record, a walker and an iterator were made for comes back from them, kept by the hold alone" {
    var page = try fixture.Page.make();
    defer page.end();
    try fixture.ok(page.realm, setup);
    inline for (cases) |case| {
        errdefer std.debug.print("of {s}\n", .{case.make});
        const read = "holder." ++ case.attribute;
        const holder = comptime make(case, "made('" ++ case.attribute ++ "')");
        try fixture.ok(page.realm, "globalThis.holder = " ++ holder ++ "; 'ok'");
        const before = try ties(&page);
        try fixture.expect(page.realm, "[" ++ read ++ ".page, " ++ read ++ " === " ++ read ++ "].join(' ')", case.attribute ++ " true");
        try testing.expectEqual(before, try ties(&page));
        if (engine.tracedValue(try fixture.platformObject(page.realm, "holder"), .{ .name = "SameObject:" ++ case.attribute })) |edge| {
            edge.release();
            std.debug.print("{s} is kept by a private property\n", .{read});
            return error.EdgeDrawn;
        }
        collect(&page);
        try fixture.expect(page.realm, "[" ++ read ++ ".page, " ++ read ++ " === weak.node.deref(), " ++ read ++ ".parentNode.localName].join(' ')", case.attribute ++ " true section");
        try fixture.ok(page.realm, "globalThis.holder = null; 'ok'");
        collect(&page);
        try fixture.expect(page.realm, "String(weak.node.deref())", "undefined");
    }
}

test "evt657 r7: a node does not keep the record, the walker or the iterator it was read from" {
    var page = try fixture.Page.make();
    defer page.end();
    try fixture.ok(page.realm, setup);
    inline for (cases) |case| {
        errdefer std.debug.print("of {s}\n", .{case.make});
        try fixture.ok(page.realm, "globalThis.node = made('kept'); 'ok'");
        const holder = comptime make(case, "node");
        try fixture.ok(page.realm, "{ const holder = " ++ holder ++ "; weak.holder = new WeakRef(holder); weak.same = holder." ++ case.attribute ++ " === node; } 'ok'");
        collect(&page);
        try fixture.expect(page.realm, "[weak.same, node.page, String(weak.holder.deref())].join(' ')", "true kept undefined");
    }
    // What a record removed goes with it, while the page keeps the element.
    try fixture.ok(page.realm, "globalThis.node = made('kept'); recordOf(node).target; 'ok'");
    collect(&page);
    try fixture.expect(page.realm, "[node.page, String(weak.removed.deref())].join(' ')", "kept undefined");
}
