//! Lane match1 (GitHub #649, [rulings match1-8, match1-10]): what lane
//! gebn1's move of a Document's state into its own State block (main
//! 832d09eab; tests/html/gebn1_document_state_test.zig) leaves to pin. The
//! block holds the state in one exact allocation class; a Document no
//! teardown reached is swept at its Browser's end with nothing leaked; and
//! the realm-end walk over the Documents that have a module loader
//! (document_state.ModuleLoaderDocuments) visits each Document of the realm
//! and none of another.
const std = @import("std");
const testing = std.testing;
const dom = @import("dom");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const real_nodes = @import("real_nodes.zig");

const InternalState = dom.document_state.InternalState;

test "Document's State block holds its state in one exact class" {
    // The state (tests/dom/nav2b7_document_state_size_test.zig pins its
    // size) is part of Document's State, and of the State that nests it
    // (XMLDocument's): one block, in the exact classes (16 bytes apart up to
    // 4 KiB), where the State and the state were two blocks (272 and 1,616
    // bytes held, Debug on Linux).
    inline for (.{ interfaces.Document.State, interfaces.XMLDocument.State }) |S| {
        try testing.expect(@sizeOf(S) >= @sizeOf(InternalState));
        try testing.expect(@sizeOf(S) <= 4096);
        try testing.expect(runtime.ArenaAllocator.heldBytes(@sizeOf(S), @alignOf(S)) - @sizeOf(S) < 16);
    }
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

test "the realm-end walk visits every Document of the realm that has a module loader, and none of another" {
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
