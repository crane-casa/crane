//! A document's query index follows the changes of its page (dom.query_index; lane sel667 round 6, GitHub #743, #566,
//! [ruling sel667-49]): what a change brings to a list or takes from it is noted there, and the next query that reads the
//! list puts it in or takes it out, where any change dropped every list. So a page that changes between two queries reads its
//! lists again instead of walking - when the change is of what they are, too.
//!
//! Every answer is the general walk's (`querySelectorAllGeneral`), and every list is a new walk's (`auditQueryIndex`).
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

    fn stats(self: *Page) dom.query_index.Stats {
        return dom.tree_ordered_map.queryIndexStats(self.document);
    }

    fn lists(self: *Page) usize {
        return self.stats().lists;
    }

    /// The elements the queries' walks and the lists' making visited so far (Debug).
    fn walked(self: *Page) usize {
        const stats_now = dom.tree_ordered_map.queryStats(self.document);
        return stats_now.visited + stats_now.listed;
    }

    /// Every list is what a walk finds. How many there are.
    fn audit(self: *Page) !usize {
        const audited = dom.tree_ordered_map.auditQueryIndex(self.document);
        // Four words an element that is in the page now, at most, when a query asks.
        if (audited.held > dom.query_index.Index.most_held * audited.elements) {
            std.debug.print("{d} lists hold {d} words for {d} elements\n", .{ audited.lists, audited.held, audited.elements });
            return error.TooMuchHeld;
        }
        return audited.lists;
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

const counts = @import("builtin").mode == .debug;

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

test "a change is noted on the lists it touches, and no other, and the next query reads them with it" {
    var page: Page = undefined;
    try page.init();
    defer page.deinit();
    const cards = try page.cards();
    const made = try page.makeLists(&asked);
    try testing.expectEqual(@as(usize, 4), made);
    const Step = struct {
        page: *Page,

        /// The lists have `notes` of the change; every one answers with it, and none was made again: the page has 100
        /// elements, and a query that ends at the first it meets visits a few.
        fn check(self: @This(), notes: usize) !void {
            try testing.expectEqual(notes, self.page.stats().notes);
            const walked = self.page.walked();
            for (asked) |selector| try expectAgree(self.page.document, selector);
            if (counts) try testing.expect(self.page.walked() - walked < 60);
            try testing.expectEqual(dom.query_index.Stats{ .lists = 4, .nodes = self.page.stats().nodes, .values = 20, .root_reads = 0, .tag_reads = self.page.stats().tag_reads }, self.page.stats());
            try testing.expectEqual(4, try self.page.audit());
        }
    };
    const step: Step = .{ .page = &page };

    // A class token gained, and lost.
    try set(cards[5], "class", "card hot");
    try step.check(1);
    try set(cards[5], "class", "card");
    try step.check(1);
    // Gained and lost between two queries: noted once on each list, as it is.
    for ([_][]const u8{ "card hot", "card", "hot", "card" }) |class| try set(cards[5], "class", class);
    try step.check(2);
    // The tokens in another order, and one twice.
    try set(cards[0], "class", "first card card");
    try step.check(0);
    // An element with a class and a name that queries asked about, before the first, between two and after the last.
    const item = try page.make("li", "hot");
    for ([_]?*runtime.Instance{ cards[0], cards[9], null }) |before| {
        _ = try interfaces.Node.call_insertBefore(page.body, item, before);
        try step.check(2);
    }
    // A subtree: what is below its top counts too - three items of a list, one of them hot.
    _ = try interfaces.Node.call_removeChild(page.body, item);
    try step.check(2);
    const list = (try interfaces.Element.get_firstElementChild(cards[7])).?;
    _ = try interfaces.Node.call_removeChild(cards[7], list);
    try step.check(4);
    _ = try interfaces.Node.call_appendChild(cards[8], list);
    try step.check(4);
    // Out of one place and into another: three items noted as they go and as they come, and the hot one once.
    _ = try interfaces.Node.call_insertBefore(cards[2], list, try interfaces.Node.get_firstChild(cards[2]));
    try step.check(7);
    dom.node_creation.destroyUninserted(item);
}

test "elements that come together are put in as the tree has them, whatever order they came in" {
    var page: Page = undefined;
    try page.init();
    defer page.deinit();
    const cards = try page.cards();
    const made = try page.makeLists(&asked);
    // Each before the one that came before it; then each inside the one before.
    var first = cards[10];
    for (0..5) |_| {
        const item = try page.make("li", "hot card");
        _ = try interfaces.Node.call_insertBefore(page.body, item, first);
        first = item;
    }
    var inside = first;
    for (0..5) |_| inside = try page.add(inside, "li", "hot card");
    // Out and in again, elsewhere.
    _ = try interfaces.Node.call_appendChild(page.body, first);
    try testing.expect(page.stats().notes > 0);
    for (asked) |selector| try expectAgree(page.document, selector);
    try testing.expectEqual(made, try page.audit());
    // An element that is freed once it is out, and one made after it, perhaps where it was.
    for (0..8) |_| {
        const gone = try page.add(cards[3], "li", "hot");
        _ = try interfaces.Node.call_removeChild(cards[3], gone);
        dom.node_creation.destroyUninserted(gone);
        _ = try page.add(cards[4], "li", "hot");
    }
    for (asked) |selector| try expectAgree(page.document, selector);
    try testing.expectEqual(made, try page.audit());
}

test "more notes than a list is worth let it go, and a query makes it again when it is paid for" {
    var page: Page = undefined;
    try page.init();
    defer page.deinit();
    _ = try page.cards();
    const made = try page.makeLists(&.{ ".hot", ".card" });
    try testing.expectEqual(@as(usize, 2), made);
    // Many together, in one subtree of the page.
    const table = try page.make("div", "");
    for (0..70) |_| _ = try page.add(table, "b", "hot");
    _ = try interfaces.Node.call_appendChild(page.body, table);
    try testing.expect(page.lists() < made);
    for (0..4) |_| for ([_][]const u8{ ".hot", ".card" }) |selector| try expectAgree(page.document, selector);
    try testing.expectEqual(made, try page.audit());
}

test "a change in a shadow tree is nothing to the document's lists" {
    var page: Page = undefined;
    try page.init();
    defer page.deinit();
    const cards = try page.cards();
    const host = try page.add(cards[0], "div", "");
    const shadow = try interfaces.Element.call_attachShadow(host, .{ .mode = ._open_ });
    const made = try page.makeLists(&asked);
    const inner = try page.make("li", "hot card");
    try set(inner, "data-id", "even");
    _ = try interfaces.Node.call_appendChild(shadow, inner);
    try set(inner, "class", "card");
    try set(inner, "class", "hot");
    try testing.expectEqual(0, page.stats().notes);
    // Out of it, and into the document's tree.
    _ = try interfaces.Node.call_appendChild(cards[1], inner);
    try testing.expectEqual(3, page.stats().notes);
    for (asked) |selector| try expectAgree(page.document, selector);
    try testing.expectEqual(made, try page.audit());
}

test "another value of an attribute leaves the elements that have it, and no value's run" {
    var page: Page = undefined;
    try page.init();
    defer page.deinit();
    const cards = try page.cards();
    _ = try page.makeLists(&.{"[data-id=\"even\"]"});
    try testing.expectEqual(dom.query_index.Stats{ .lists = 1, .nodes = 20, .values = 20 }, page.stats());
    try set(cards[3], "data-id", "even");
    try testing.expectEqual(dom.query_index.Stats{ .lists = 1, .nodes = 20 }, page.stats());
    try expectAgree(page.document, "[data-id=\"even\"]");
    try expectAgree(page.document, "[data-id]");
    // Set for the first time, and removed: the list keeps its elements, and has it noted.
    try set(page.body, "data-id", "even");
    try testing.expectEqual(dom.query_index.Stats{ .lists = 1, .nodes = 20, .notes = 1 }, page.stats());
    try expectAgree(page.document, "[data-id=\"even\"]");
    try testing.expectEqual(dom.query_index.Stats{ .lists = 1, .nodes = 21, .values = 21 }, page.stats());
    try interfaces.Element.call_removeAttribute(page.body, str("data-id"));
    try expectAgree(page.document, "[data-id=\"even\"]");
    try testing.expectEqual(dom.query_index.Stats{ .lists = 1, .nodes = 20, .values = 20 }, page.stats());
}

test "the lists hold four words an element at most, and the one read longest ago goes first" {
    var page: Page = undefined;
    try page.init();
    defer page.deinit();
    // 100 elements with ten classes each: each class's list is as long as the page.
    for (0..100) |_| _ = try page.add(page.body, "p", "c0 c1 c2 c3 c4 c5 c6 c7 c8 c9");
    var buffer: [4]u8 = undefined;
    for (0..10) |i| {
        const selector = try std.fmt.bufPrint(&buffer, ".c{d}", .{i});
        for (0..3) |_| try expectAgree(page.document, selector);
        _ = try page.audit();
    }
    // 102 elements are 408 words: four lists of 100, or three beside what one has room for.
    try testing.expectEqual(4, page.lists());
    // The four asked for last are there: no walk to the end of the page, for any of them.
    const walked = page.walked();
    for (6..10) |i| try expectAgree(page.document, try std.fmt.bufPrint(&buffer, ".c{d}", .{i}));
    if (counts) try testing.expect(page.walked() - walked < 60);
    try testing.expectEqual(4, page.lists());
    // A page that loses elements: what is left of it is the bound, though no list grew.
    for (0..4) |_| {
        for (0..20) |_| {
            const gone = (try interfaces.Node.get_lastChild(page.body)).?;
            _ = try interfaces.Node.call_removeChild(page.body, gone);
            dom.node_creation.destroyUninserted(gone);
        }
        for (6..10) |i| try expectAgree(page.document, try std.fmt.bufPrint(&buffer, ".c{d}", .{i}));
        try testing.expect(try page.audit() > 0);
    }
}

test "an idle page's lists are freed, and its queries begin again" {
    var page: Page = undefined;
    try page.init();
    defer page.deinit();
    const cards = try page.cards();
    const made = try page.makeLists(&asked);
    try set(cards[5], "class", "card hot");
    dom.query_index.releaseAll(runtime.BrowserScope.ofInstance(page.document));
    try testing.expectEqual(dom.query_index.Stats{}, page.stats());
    // Changes with no index to report to.
    try set(cards[6], "class", "card hot");
    for (asked) |selector| try expectAgree(page.document, selector);
    try testing.expectEqual(made, try page.makeLists(&asked));
    dom.tree_ordered_map.releaseQueryIndex(page.document);
    dom.tree_ordered_map.releaseQueryIndex(page.document);
    try testing.expectEqual(@as(usize, 0), page.lists());
}

test "an attribute no list is of costs the lists nothing, however often it changes" {
    var page: Page = undefined;
    try page.init();
    defer page.deinit();
    const cards = try page.cards();
    const made = try page.makeLists(&asked);
    try testing.expectEqual(@as(usize, 4), made);
    // Ten times the changes a page may make between two queries and keep its lists (Index.mayLook): these are no list's.
    for (0..4000) |i| try set(cards[i % cards.len], if (i % 3 == 0) "title" else "style", if (i % 2 == 0) "x" else "y");
    try testing.expectEqual(made, page.lists());
    try testing.expectEqual(@as(usize, 0), page.stats().notes);
    for (asked) |selector| try expectAgree(page.document, selector);
    try testing.expectEqual(made, try page.audit());
    // One list more, and its name's changes are heard.
    _ = try page.makeLists(&.{"[title=\"y\"]"});
    try set(cards[2], "title", "z");
    try interfaces.Element.call_removeAttribute(cards[3], str("title"));
    try testing.expectEqual(@as(usize, 1), page.stats().notes);
    try expectAgree(page.document, "[title=\"y\"]");
    try expectAgree(page.document, "[title]");
    try testing.expectEqual(made + 1, try page.audit());
}

test "a page that asks nothing more stops paying for its lists" {
    var page: Page = undefined;
    try page.init();
    defer page.deinit();
    _ = try page.cards();
    const made = try page.makeLists(&asked);
    try testing.expectEqual(@as(usize, 4), made);
    // Many changes of what the lists are of, with no query between them: following them would cost more than making the lists
    // again does. The lists are not read again.
    for (0..600) |i| try set(page.body, "class", if (i % 2 == 0) "x" else "y");
    try testing.expectEqual(@as(usize, 0), try page.audit());
    const late = try page.add(page.body, "li", "card hot");
    try set(late, "data-id", "even");
    for (asked) |selector| try expectAgree(page.document, selector);
}

test "a class token's id given to another token after its last element is gone names no element of the first" {
    var page: Page = undefined;
    try page.init();
    defer page.deinit();
    _ = try page.cards();
    // The only element with the token is in no document: its list is made, and is empty.
    for (0..8) |i| {
        var buffer: [2][16]u8 = undefined;
        const first = try std.fmt.bufPrint(&buffer[0], "one-{d}", .{i});
        const second = try std.fmt.bufPrint(&buffer[1], "two-{d}", .{i});
        var selectors: [2][20]u8 = undefined;
        const first_selector = try std.fmt.bufPrint(&selectors[0], ".{s}", .{first});
        const second_selector = try std.fmt.bufPrint(&selectors[1], ".{s}", .{second});
        const alone = try page.make("b", first);
        for (0..3) |_| try expectAgree(page.document, first_selector);
        dom.node_creation.destroyUninserted(alone);
        const next = try page.add(page.body, "b", second);
        for (0..3) |_| try expectAgree(page.document, second_selector);
        for (0..3) |_| try expectAgree(page.document, first_selector);
        // And in the tree, then out of it.
        try set(next, "class", first);
        for (0..3) |_| try expectAgree(page.document, second_selector);
        for (0..3) |_| try expectAgree(page.document, first_selector);
    }
}

/// A page changed at random, in every way a page is: an element put in, taken out, moved and moved to another document and
/// back, its class and its attributes set and removed, a subtree's contents parsed anew, in the document's tree, in a shadow
/// tree of it and in none.
const Random = struct {
    page: Page,
    other: *runtime.Instance,
    other_body: *runtime.Instance,
    prng: std.Random.DefaultPrng,
    pool: [120]*runtime.Instance = undefined,
    /// Where an element may go: the pool, the body, a shadow root.
    shadow: *runtime.Instance,
    scratch: *runtime.Instance,
    /// Elements in no document's tree.
    park: *runtime.Instance,

    const tags = [_][]const u8{ "li", "b", "article", "p" };
    const classes = [_][]const u8{ "card", "hot", "card hot", "item", "none-such", "", "hot hot", "Card" };
    const names = [_][]const u8{ "data-id", "title", "role" };
    const values = [_][]const u8{ "even", "odd", "" };
    const markup = [_][]const u8{
        "<li class='card hot' data-id=even><b class=item role=odd></b></li><p title></p>",
        "<article><li></li><li class=hot data-id=odd></li></article>",
        "",
    };
    const selectors = asked ++ [_][]const u8{ ".card.hot", "b", "[title]", "[role=\"odd\"]", ".card .hot", "article > li", ".item[data-id]", "p:first-child" };

    fn init(self: *Random, seed: u64) !void {
        self.prng = .init(seed);
        const random = self.prng.random();
        try self.page.init();
        self.other = try interfaces.Document.init(testing.allocator, &self.page.ctx);
        try dom.document_internals.setContentType(self.other, "text/html");
        try dom.document_internals.setDocumentType(self.other, .html);
        self.other_body = try interfaces.Document.call_createElementNS(self.other, str(html_ns), str("body"), .notPassed());
        _ = try interfaces.Node.call_appendChild(self.other, self.other_body);
        const host = try self.page.add(self.page.body, "div", "");
        self.shadow = try interfaces.Element.call_attachShadow(host, .{ .mode = ._open_ });
        self.scratch = try self.page.add(self.page.body, "div", "");
        self.park = try self.page.make("div", "");
        for (&self.pool, 0..) |*element, i| {
            const parent = if (i == 0) self.page.body else self.pool[random.uintLessThan(usize, i)];
            element.* = try self.page.add(parent, tags[random.uintLessThan(usize, tags.len)], classes[random.uintLessThan(usize, classes.len)]);
        }
    }

    fn deinit(self: *Random) void {
        // A shadow root outlives its host, as an object of script's own; here no script has it, and what is in it goes with
        // the park.
        while (interfaces.Node.get_firstChild(self.shadow) catch null) |child| _ = interfaces.Node.call_appendChild(self.park, child) catch break;
        dom.node_creation.destroyUninserted(self.park);
        interfaces.Document.deinit(self.other);
        self.page.deinit();
    }

    fn pick(self: *Random, comptime T: type, items: []const T) T {
        return items[self.prng.random().uintLessThan(usize, items.len)];
    }

    /// A node an element may go under.
    fn target(self: *Random) *runtime.Instance {
        return switch (self.prng.random().uintLessThan(u8, 12)) {
            0 => self.shadow,
            1 => self.park,
            2, 3 => self.page.body,
            else => self.pick(*runtime.Instance, &self.pool),
        };
    }

    fn step(self: *Random) !void {
        const random = self.prng.random();
        const element = self.pick(*runtime.Instance, &self.pool);
        switch (random.uintLessThan(u8, 16)) {
            0, 1, 2 => try set(element, "class", self.pick([]const u8, &classes)),
            3, 4 => try set(element, self.pick([]const u8, &names), self.pick([]const u8, &values)),
            5 => try interfaces.Element.call_removeAttribute(element, str(self.pick([]const u8, &.{ "data-id", "title", "role", "class" }))),
            6, 7 => _ = interfaces.Node.call_appendChild(self.target(), element) catch {},
            8, 9 => {
                const parent = self.target();
                _ = interfaces.Node.call_insertBefore(parent, element, try interfaces.Node.get_firstChild(parent)) catch {};
            },
            10 => _ = try interfaces.Node.call_appendChild(self.park, element),
            11, 12 => interfaces.ParentNode.call_moveBefore(self.pick(*runtime.Instance, &self.pool), element, null) catch {},
            13 => {
                // To another document, and at once or later back.
                _ = try interfaces.Document.call_adoptNode(self.other, element);
                _ = try interfaces.Node.call_appendChild(if (random.boolean()) self.other_body else self.page.body, element);
            },
            14 => {
                // Its contents parsed anew; the old ones are freed.
                var old: std.ArrayList(*runtime.Instance) = .empty;
                defer old.deinit(testing.allocator);
                var child = try interfaces.Node.get_firstChild(self.scratch);
                while (child) |c| : (child = try interfaces.Node.get_nextSibling(c)) try old.append(testing.allocator, c);
                try interfaces.Element.set_innerHTML(self.scratch, .{ .domstring = str(self.pick([]const u8, &markup)) });
                for (old.items) |c| dom.node_creation.destroyUninserted(c);
            },
            else => {
                // The place the parsed elements go, elsewhere in the page.
                _ = interfaces.Node.call_appendChild(self.pick(*runtime.Instance, &.{ self.page.body, self.pool[0], self.pool[60] }), self.scratch) catch {};
            },
        }
        // moveBefore takes an element out before it refuses to put it in: back to the park, whose tree the end frees.
        for ([_]*runtime.Instance{ element, self.scratch }) |moved| {
            if (try interfaces.Node.get_parentNode(moved) == null) _ = try interfaces.Node.call_appendChild(self.park, moved);
        }
    }
};

test "random changes: every query answers as a walk does, and every list is a new walk's" {
    for ([_]u64{ 0x667, 1, 743 }) |seed| {
        var random: Random = undefined;
        try random.init(seed);
        defer random.deinit();
        var kept: usize = 0;
        var most: usize = 0;
        for (0..2000) |i| {
            errdefer std.debug.print("seed {d}, step {d}\n", .{ seed, i });
            // Several changes between two queries, sometimes many.
            for (0..random.prng.random().uintLessThan(usize, if (i % 200 == 0) 120 else 4)) |_| try random.step();
            try expectAgree(random.page.document, random.pick([]const u8, &Random.selectors));
            const lists = try random.page.audit();
            kept += lists;
            most = @max(most, lists);
        }
        // What the page kept through them: without it, this test compares nothing.
        try testing.expect(most >= 6 and kept > 2 * 2000);
    }
}
