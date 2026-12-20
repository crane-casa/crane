//! Lane match1 (GitHub #649, [rulings match1-7, match1-8]): a Document's
//! state is kept by value in the Document's own State (runtime.OwnState,
//! as Node's and Element's are) and read by a field access - no side table.
//! It was its Browser's side table (runtime.InstanceRegistry(.document)),
//! whose lookup - the scope from the address, the table, an address hash
//! and a probe - cost 74-94 instructions of every matches(), closest() and
//! querySelector call, and of every document_internals read. Blink, WebKit
//! and Gecko keep the same as fields of their Document.
//!
//! The first three tests pin the change (red at the side table); the last
//! two pin what must not change with it: a Document's teardown leaves no
//! reader a state, a Document no teardown reached is swept at its Browser's
//! end with nothing leaked, and the realm-end walk over the realm's
//! Documents still visits each one.
const std = @import("std");
const testing = std.testing;
const dom = @import("dom");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const real_nodes = @import("real_nodes.zig");

const InternalState = dom.document_state.InternalState;

test "Document's state is kept in its own State (embedded_in_state)" {
    // tests/AGENTS.md "Comptime predicates": the marker runtime.OwnState and
    // runtime.FlattenedState key on.
    try testing.expect(@hasDecl(InternalState, "embedded_in_state") and InternalState.embedded_in_state);
    try testing.expect(@FieldType(interfaces.Document.State, "_embedded") == InternalState);
}

test "a Document's state lives inside its State block: its reader is a field access" {
    var nodes: real_nodes.Nodes = undefined;
    try nodes.open(testing.allocator);
    defer nodes.close();
    const doc = try nodes.document();
    const internal = dom.document_internals.getInternal(doc) orelse return error.NoDocumentState;
    const Embedded = @FieldType(interfaces.Document.State, "_embedded");
    try testing.expect(Embedded == InternalState);
    if (Embedded == InternalState) {
        const state = doc.stateAs(interfaces.Document.State) orelse return error.NoDocumentState;
        try testing.expectEqual(@intFromPtr(&state._embedded), @intFromPtr(internal));
    }
}

test "Document's State block holds its state: the size and its class, pinned" {
    // The state is 2,168 bytes (tests/dom/nav2b7_document_state_size_test.zig
    // pins it); kept by value, it is part of Document's State, and of the
    // State that nests it (XMLDocument's).
    try testing.expect(@sizeOf(interfaces.Document.State) >= @sizeOf(InternalState));
    try testing.expect(@sizeOf(interfaces.XMLDocument.State) >= @sizeOf(InternalState));
    // One block, in the exact classes (16 bytes apart up to 4 KiB): where the
    // State (272 bytes, Debug on Linux) and the state (1,616) were two blocks
    // of 1,888 bytes held, the one block holds 1,888.
    inline for (.{ interfaces.Document.State, interfaces.XMLDocument.State }) |S| {
        try testing.expect(@sizeOf(S) <= 4096);
        try testing.expect(runtime.ArenaAllocator.heldBytes(@sizeOf(S), @alignOf(S)) - @sizeOf(S) < 16);
    }
}

test "after a Document's teardown, no document_internals reader answers with its state" {
    var nodes: real_nodes.Nodes = undefined;
    try nodes.open(testing.allocator);
    defer nodes.close();
    // Made outside `nodes`'s list, so this test ends it.
    const doc = try interfaces.Document.init(testing.allocator, &nodes.ctx);
    try dom.document_internals.setDocumentType(doc, .html);
    try dom.document_internals.setMode(doc, .quirks);
    try testing.expect(dom.document_internals.getInternal(doc) != null);
    try testing.expectEqual(@as(?dom.document_internals.Mode, .quirks), dom.document_internals.getMode(doc));
    try testing.expect(dom.tree_ordered_map.queryContext(doc) != null);
    interfaces.Document.deinit(doc);
    try testing.expect(dom.document_internals.getInternal(doc) == null);
    try testing.expectEqual(@as(?dom.document_internals.Mode, null), dom.document_internals.getMode(doc));
    try testing.expectEqual(@as(?dom.document_internals.DocType, null), dom.document_internals.getDocumentType(doc));
    try testing.expect(dom.tree_ordered_map.queryContext(doc) == null);
}

test "a Document no teardown reached is swept at its Browser's end, leaving nothing" {
    // The testing allocator's leak check and the scope's end hold the rest:
    // what the state owns - its maps, its policy pair, its caches - goes
    // with the sweep (dom.teardown_sweeps `.documents`).
    var nodes: real_nodes.Nodes = undefined;
    try nodes.open(testing.allocator);
    defer nodes.close();
    const orphan = try nodes.bareInstance(.document);
    try dom.document_internals.setDocumentType(orphan, .html);
    const element = try nodes.element(orphan, "div");
    try nodes.setAttribute(element, "class", "a b");
    // The query caches made, and a selector kept.
    try testing.expect(try interfaces.Element.call_matches(element, real_nodes.str(".a")));
    try testing.expectEqual(@as(usize, 1), dom.tree_ordered_map.cachedSelectors(orphan));
}

test "the realm-end walk visits every Document of the realm, and none of another" {
    var nodes: real_nodes.Nodes = undefined;
    try nodes.open(testing.allocator);
    defer nodes.close();
    const Loader = struct {
        visited: usize = 0,
        disposed: usize = 0,
        fn visit(loader: *anyopaque, data: ?*anyopaque) void {
            const self: *@This() = @ptrCast(@alignCast(data.?));
            std.debug.assert(loader == @as(*anyopaque, @ptrCast(self)));
            self.visited += 1;
        }
        fn dispose(loader: *anyopaque) void {
            const self: *@This() = @ptrCast(@alignCast(loader));
            self.disposed += 1;
        }
    };
    var loaders: Loader = .{};
    const a = try nodes.document();
    const b = try nodes.document();
    _ = try nodes.document(); // no loader
    try dom.document_modules.setLoader(a, @ptrCast(&loaders), Loader.dispose);
    try dom.document_modules.setLoader(b, @ptrCast(&loaders), Loader.dispose);
    // Another realm of the same Browser, with a Document and a loader.
    var other = try runtime.ContextData.init(testing.allocator, .{});
    defer other.deinit();
    other.browser_scope = &nodes.scope;
    var others: Loader = .{};
    const c = try interfaces.Document.init(testing.allocator, &other);
    defer interfaces.Document.deinit(c);
    try dom.document_modules.setLoader(c, @ptrCast(&others), Loader.dispose);
    dom.document_modules.visitRealmLoaders(&nodes.ctx, Loader.visit, @ptrCast(&loaders));
    try testing.expectEqual(@as(usize, 2), loaders.visited);
    try testing.expectEqual(@as(usize, 0), others.visited);
}
