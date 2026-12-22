//! A document's query index follows the changes of its page (dom.query_index; lane sel667 round 6, GitHub #743, #566): a
//! change that is nothing to the index's lists leaves them all, where any change dropped them. So a page that changes between
//! two queries reads its lists again instead of walking.
//!
//! Every answer is the general walk's (`querySelectorAllGeneral`).
const std = @import("std");
const dom = @import("dom");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const testing = std.testing;
const sm = dom.selector_matching;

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
        const html = try self.make("html", "");
        _ = try interfaces.Node.call_appendChild(self.document, html);
        self.body = try self.make("body", "");
        _ = try interfaces.Node.call_appendChild(html, self.body);
    }

    fn deinit(self: *Page) void {
        interfaces.Document.deinit(self.document);
        self.ctx.deinit();
        runtime.deinitializeRuntime();
    }

    fn make(self: *Page, tag: []const u8, class: []const u8) !*runtime.Instance {
        const element = try interfaces.Document.call_createElementNS(self.document, str(html_ns), str(tag), .notPassed());
        if (class.len > 0) try set(element, "class", class);
        return element;
    }

    fn add(self: *Page, parent: *runtime.Instance, tag: []const u8, class: []const u8) !*runtime.Instance {
        const element = try self.make(tag, class);
        _ = try interfaces.Node.call_appendChild(parent, element);
        return element;
    }

    /// Twenty cards with a list of three items each: 100 elements.
    fn cards(self: *Page) ![20]*runtime.Instance {
        var out: [20]*runtime.Instance = undefined;
        for (&out, 0..) |*card, i| {
            card.* = try self.add(self.body, "article", if (i % 4 == 0) "card first" else "card");
            try set(card.*, "data-id", if (i % 2 == 0) "even" else "odd");
            const list = try self.add(card.*, "ul", "items");
            for (0..3) |k| _ = try self.add(list, "li", if (k == 0) "item hot" else "item");
        }
        return out;
    }

    fn lists(self: *Page) usize {
        return dom.tree_ordered_map.queryIndexStats(self.document).lists;
    }

    /// The lists `selectors` ask for are made: the first round walks and pays, the second makes them.
    fn makeLists(self: *Page, selectors: []const []const u8) !usize {
        for (0..3) |_| for (selectors) |selector| try expectAgree(self.document, selector);
        return self.lists();
    }
};

fn set(element: *runtime.Instance, name: []const u8, value: []const u8) !void {
    try interfaces.Element.call_setAttribute(element, str(name), .{ .domstring = str(value) });
}

fn expectAgree(document: *runtime.Instance, selector: []const u8) !void {
    var fast: std.ArrayList(*runtime.Instance) = .empty;
    defer fast.deinit(testing.allocator);
    const list = try interfaces.Document.call_querySelectorAll(document, str(selector));
    {
        defer runtime.gc.onObjectFreed(list);
        for (0..try interfaces.NodeList.get_length(list)) |i| try fast.append(testing.allocator, (try interfaces.NodeList.call_item(list, @intCast(i))).?);
    }
    var bases: std.ArrayList(*dom.NodeBase) = .empty;
    defer bases.deinit(testing.allocator);
    try sm.querySelectorAllGeneral(testing.allocator, document, selector, &bases);
    var general: std.ArrayList(*runtime.Instance) = .empty;
    defer general.deinit(testing.allocator);
    for (bases.items) |base| try general.append(testing.allocator, base.instance());
    testing.expectEqualSlices(*runtime.Instance, general.items, fast.items) catch |err| {
        std.debug.print("querySelectorAll('{s}') differs from the general walk\n", .{selector});
        return err;
    };
    const first = try interfaces.Document.call_querySelector(document, str(selector));
    try testing.expectEqual(if (general.items.len > 0) general.items[0] else null, first);
}

const asked = [_][]const u8{ ".card", ".hot", "[data-id=\"even\"]", "li:not(.none)" };

test "a change that touches no list leaves them all" {
    var page: Page = undefined;
    try page.init();
    defer page.deinit();
    const cards = try page.cards();
    const made = try page.makeLists(&asked);
    try testing.expectEqual(@as(usize, 4), made);

    // An attribute no query asked about, set, changed and removed.
    for ([_][]const u8{ "x", "y" }) |value| {
        try set(page.body, "title", value);
        try testing.expectEqual(made, page.lists());
        for (asked) |selector| try expectAgree(page.document, selector);
        try testing.expectEqual(made, page.lists());
    }
    try interfaces.Element.call_removeAttribute(page.body, str("title"));
    // A class token no query asked about, beside one that one did.
    try set(cards[3], "class", "card selected");
    // A text, and its data.
    const text = try interfaces.Document.call_createTextNode(page.document, str("one"));
    _ = try interfaces.Node.call_appendChild(cards[2], text);
    try interfaces.CharacterData.set_data(text, str("two"));
    // An element of a name and a class no query asked about, in and out again.
    const note = try page.add(cards[1], "p", "note");
    try expectAgree(page.document, ".card");
    try testing.expectEqual(made, page.lists());
    _ = try interfaces.Node.call_removeChild(cards[1], note);
    // Elements that are in no document yet: any number, whatever they are.
    for (0..100) |_| {
        const card = try page.make("li", "card hot");
        try set(card, "data-id", "even");
        dom.node_creation.destroyUninserted(card);
    }
    for (asked) |selector| try expectAgree(page.document, selector);
    try testing.expectEqual(made, page.lists());
    dom.node_creation.destroyUninserted(note);
}
