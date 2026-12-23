//! The lists that a document remembers by their argument, and its named collections, come and go for as long as the page is open
//! (GitHub #953). A call for one that is not there looks along its table until a free place, so the places of the ones that went
//! have to be free again: with none left, every call walks the whole table.
//!
//! Engine-free: a list a getter returns is the test's to free, as its wrapper's collection does (`runtime.gc.onObjectFreed`).
const std = @import("std");
const dom = @import("dom");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const testing = std.testing;
const map = dom.tree_ordered_map;

const html_ns = "http://www.w3.org/1999/xhtml";

fn str(value: []const u8) runtime.DOMString {
    return runtime.DOMString.initInterned(value);
}

const Page = struct {
    ctx: runtime.ContextData,
    document: *runtime.Instance,
    body: *runtime.Instance,

    fn init(self: *Page) !void {
        interfaces.process_hooks.startHooksForTest();
        runtime.initializeRuntime(testing.allocator);
        self.ctx = try runtime.ContextData.init(testing.allocator, .{});
        self.document = try interfaces.Document.init(testing.allocator, &self.ctx);
        try dom.document_internals.setContentType(self.document, "text/html");
        try dom.document_internals.setDocumentType(self.document, .html);
        self.body = try self.add(try self.add(self.document, "html"), "body");
    }

    fn deinit(self: *Page) void {
        interfaces.Document.deinit(self.document);
        self.ctx.deinit();
        runtime.deinitializeRuntime();
    }

    fn add(self: *Page, parent: *runtime.Instance, tag: []const u8) !*runtime.Instance {
        const element = try interfaces.Document.call_createElementNS(self.document, str(html_ns), str(tag), .notPassed());
        errdefer dom.node_creation.destroyUninserted(element);
        _ = try interfaces.Node.call_appendChild(parent, element);
        return element;
    }
};

/// At every new list at least half of the places with no list are free ones.
fn expectFreePlaces(places: @TypeOf(map.listPlaces(undefined))) !void {
    if (places.halfOfUnusedFree()) return;
    std.debug.print("of {d} places {d} have a list and {d} are free\n", .{ places.capacity, places.live, places.free });
    return error.TestExpectedFreePlaces;
}

test "the places of the lists by argument that went are free again, however many went" {
    var page: Page = undefined;
    try page.init();
    defer page.deinit();
    var lists: [600]*runtime.Instance = undefined;
    var name: [24]u8 = undefined;
    for (0..12) |round| {
        // A collection's worth of lists, alive together, each asked for by a name nobody asked for before.
        for (&lists, 0..) |*list, i| {
            const asked = str(try std.fmt.bufPrint(&name, "n{d}-{d}", .{ round, i }));
            list.* = switch (i % 3) {
                0 => try interfaces.Element.call_getElementsByClassName(page.body, asked),
                1 => try interfaces.Element.call_getElementsByTagName(page.body, asked),
                else => try interfaces.Element.call_getElementsByTagNameNS(page.body, str("urn:x"), asked),
            };
            try expectFreePlaces(map.listPlaces(page.document));
        }
        for (lists) |list| runtime.gc.onObjectFreed(list);
    }
}

test "the places of the named collections that went are free again, however many went" {
    var page: Page = undefined;
    try page.init();
    defer page.deinit();
    var images: [2][120]*runtime.Instance = undefined;
    for (&images) |*half| for (half) |*image| {
        image.* = try page.add(page.body, "img");
    };
    var collections: [120]*runtime.Instance = undefined;
    var buffer: [24]u8 = undefined;
    for (0..12) |round| {
        for (&collections, 0..) |*collection, i| {
            // Two images of one name: `document[name]` is a collection of both (HTML 3.1.7).
            const name = str(try std.fmt.bufPrint(&buffer, "n{d}-{d}", .{ round, i }));
            for (images) |half| try interfaces.Element.call_setAttribute(half[i], str("name"), .{ .domstring = name });
            collection.* = (try interfaces.Document.call_getter(page.document, name)).instance;
            try testing.expect(collection.*.stateAs(interfaces.HTMLCollection.State) != null);
            try expectFreePlaces(map.collectionPlaces(page.document));
        }
        for (collections) |collection| runtime.gc.onObjectFreed(collection);
    }
}
