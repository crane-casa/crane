//! A selector LIST - `a[href], button:not([disabled]), select, [tabindex]`, what a script asks for what a user can act on - is
//! matched only with the elements its selectors may be: a walk asks each element's name, attributes and class once for the
//! whole list (dom.selector_matching `ListFilter`), and matches() and closest() test a list's simple selectors with no matcher
//! (`DomCall.listIs`; lane sel667, GitHub #667, #664).
//!
//! Every answer is the general matcher's (`querySelectorAllGeneral`), in a page made at random, in quirks mode too.
const std = @import("std");
const dom = @import("dom");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const testing = std.testing;
const sm = dom.selector_matching;

const html_ns = "http://www.w3.org/1999/xhtml";
const svg_ns = "http://www.w3.org/2000/svg";
const counts = @import("builtin").mode == .debug;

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
        const html = try self.make(html_ns, "html", &.{});
        _ = try interfaces.Node.call_appendChild(self.document, html);
        self.body = try self.make(html_ns, "body", &.{});
        _ = try interfaces.Node.call_appendChild(html, self.body);
    }

    fn deinit(self: *Page) void {
        interfaces.Document.deinit(self.document);
        self.ctx.deinit();
        runtime.deinitializeRuntime();
    }

    fn make(self: *Page, ns: ?[]const u8, tag: []const u8, attributes: []const [2][]const u8) !*runtime.Instance {
        const element = try interfaces.Document.call_createElementNS(self.document, if (ns) |uri| str(uri) else null, str(tag), .notPassed());
        for (attributes) |pair| try interfaces.Element.call_setAttributeNS(element, null, str(pair[0]), .{ .domstring = str(pair[1]) });
        return element;
    }

    fn add(self: *Page, parent: *runtime.Instance, ns: ?[]const u8, tag: []const u8, attributes: []const [2][]const u8) !*runtime.Instance {
        const element = try self.make(ns, tag, attributes);
        _ = try interfaces.Node.call_appendChild(parent, element);
        return element;
    }

    /// The queries' counter `name` so far; null where there is no such counter.
    fn counted(self: *Page, comptime name: []const u8) ?usize {
        if (!@hasField(dom.tree_ordered_map.QueryStats, name)) return null;
        return @field(dom.tree_ordered_map.queryStats(self.document), name);
    }

    fn count(self: *Page, selector: []const u8) !u32 {
        const list = try interfaces.Document.call_querySelectorAll(self.document, str(selector));
        defer runtime.gc.onObjectFreed(list);
        return interfaces.NodeList.get_length(list);
    }
};

test "a walk matches a list's selectors with the elements they may be, and no others" {
    var page: Page = undefined;
    try page.init();
    defer page.deinit();
    for (0..200) |i| _ = try page.add(page.body, html_ns, if (i % 2 == 0) "p" else "span", &.{ .{ "class", "text" }, .{ "title", "t" } });
    for (0..15) |i| _ = try page.add(page.body, html_ns, "a", if (i < 10) &.{.{ "href", "#" }} else &.{});
    for (0..3) |i| _ = try page.add(page.body, html_ns, "button", if (i == 0) &.{.{ "disabled", "" }} else &.{});
    for (0..4) |i| _ = try page.add(page.body, html_ns, "div", &.{.{ "role", if (i == 0) "note" else "button" }});
    _ = try page.add(page.body, html_ns, "i", &.{.{ "id", "one" }});
    _ = try page.add(page.body, html_ns, "i", &.{.{ "class", "text act" }});
    const list = "a[href], button:not([disabled]), [role=\"button\"], .act, #one, select";
    const before = page.counted("list_matches");
    try testing.expectEqual(10 + 2 + 3 + 1 + 1, try page.count(list));
    // The buttons alone have more to be asked: one selector each, where 225 elements were asked six.
    if (counts) try testing.expectEqual(3, (page.counted("list_matches") orelse return error.ListsAreNotCounted) - before.?);
    try testing.expect(try interfaces.Document.call_querySelector(page.document, str("select, .act")) != null);
    try testing.expectEqual(null, try interfaces.Document.call_querySelector(page.document, str("select, .actor, [none-such], #none")));
}

test "a walk asks a list's selectors about each of a page's names once, wherever the names' records lie" {
    if (!counts) return error.SkipZigTest;
    var page: Page = undefined;
    try page.init();
    defer page.deinit();
    const names = [_][]const u8{
        "div",  "span", "a",     "p",      "li",     "ul",   "td", "tr", "img",  "button", "input",  "i",       "b",  "em",  "strong",
        "h2",   "h3",   "label", "option", "select", "form", "th", "dt", "code", "source", "header", "section", "ol", "nav", "table",
        "main", "dd",
    };
    for (0..5) |_| for (names) |name| {
        _ = try page.add(page.body, html_ns, name, &.{});
    };
    const asked = page.counted("list_filter_names") orelse return error.NamesAreNotCounted;
    try testing.expectEqual(10, try page.count("li, nav, none-such"));
    // html, body and the page's own.
    try testing.expectEqual(names.len + 2, page.counted("list_filter_names").? - asked);
}

test "a query for one attribute value that its list answers readies nothing for a matcher" {
    var page: Page = undefined;
    try page.init();
    defer page.deinit();
    var buffer: [40]u8 = undefined;
    var cards: [60]*runtime.Instance = undefined;
    for (&cards, 0..) |*card, i| card.* = try page.add(page.body, html_ns, "p", &.{ .{ "data-testid", try std.fmt.bufPrint(&buffer, "card-{d}", .{i}) }, .{ "class", "card" } });
    const first = struct {
        fn of(document: *runtime.Instance, text: []u8, comptime selector: []const u8, i: usize) !?*runtime.Instance {
            return interfaces.Document.call_querySelector(document, str(try std.fmt.bufPrint(text, selector, .{i})));
        }
    }.of;
    // The lists are paid for, and made.
    for (0..3) |_| for (cards, 0..) |card, i| try testing.expectEqual(card, try first(page.document, &buffer, "[data-testid=\"card-{d}\"]", i));
    var made: dom.work_counts.Counts = .{};
    const counting = dom.work_counts.overrideForTest(&made);
    defer counting.restore();
    // The first few cards are found among the page's first eight elements, by a walk that asks for no list and compares each
    // (`QueryPlan.ends_early`): those queries ready the value, and need to.
    for (cards[8..], 8..) |card, i| try testing.expectEqual(card, try first(page.document, &buffer, "[data-testid=\"card-{d}\"]", i));
    try testing.expectEqual(0, made.operands);
    // A second selector is asked of the one element: its own operand is the matcher's.
    try testing.expectEqual(cards[7], try first(page.document, &buffer, "[data-testid=\"card-{d}\"][class$=\"rd\"]", 7));
    try testing.expect(made.operands > 0 and made.operands <= 2);
}

test "matches() and closest() of a list of simple selectors make no matcher" {
    var page: Page = undefined;
    try page.init();
    defer page.deinit();
    const link = try page.add(page.body, html_ns, "a", &.{ .{ "class", "nav item" }, .{ "href", "#" } });
    const inner = try page.add(link, html_ns, "b", &.{.{ "data-k", "v" }});
    const matches = interfaces.Element.call_matches;
    const closest = interfaces.Element.call_closest;
    try testing.expect(try matches(link, str("button, a")));
    try testing.expect(try matches(link, str("[role], .item.nav[href]")));
    try testing.expect(!try matches(inner, str("a, button, .item, #x, [href], a[data-k]")));
    try testing.expect(try matches(inner, str("a, [data-k=\"v\"]")));
    try testing.expectEqual(link, try closest(inner, str("button, a")));
    try testing.expectEqual(inner, try closest(inner, str("a, b")));
    try testing.expectEqual(null, try closest(inner, str("[aria-hidden=\"true\"], [hidden]")));
    if (counts) try testing.expectEqual(@as(?usize, 0), page.counted("matchers"));
    // What is not a type, a class, an ID or an attribute is the matcher's.
    try testing.expect(try matches(inner, str("p, b:only-child")));
    try testing.expectEqual(link, try closest(inner, str("p, body > a")));
    try testing.expectEqual(link, try closest(inner, str("p, :not(b)")));
    if (counts) try testing.expect((page.counted("matchers") orelse 0) >= 3);
}

/// What the lists below are made of: every kind of selector, of names, classes, IDs, attributes and values some elements
/// have and some that none has.
const selectors = [_][]const u8{
    "li",              "LI",                 "a",                    "title",           "ITEM",             "*|a",                     "none-such",
    ".hot",            ".Hot",               ".card.hot",            ".none-such",      "li.hot",           "#x",                      "#X",
    "#none-such",      "b#y",                "[data-id]",            "[DATA-ID]",       "[viewBox]",        "[viewbox]",               "[none-such]",
    "[title=\"\"]",    "[data-id=\"even\"]", "[data-id=\"EVEN\" i]", "[type=\"text\"]", "[role~=\"note\"]", "li[data-id=\"odd\"].hot", "[data-id=\"none-such\"]",
    "li:first-child",  ":not(.hot)",         ":is(li, b).card",      "ul > li",         ".card .hot",       "[data-id] + b",           "*|*[role]",
    "li:not([title])", ":root",              "b.hot[data-id]:empty", ".card[role]",     ".hot#x",
};

const Random = struct {
    page: Page,
    prng: std.Random.DefaultPrng,
    made: [90]*runtime.Instance = undefined,

    fn init(self: *Random, seed: u64) !void {
        self.prng = .init(seed);
        try self.page.init();
        for (&self.made, 0..) |*element, i| element.* = try self.add(if (i == 0) self.page.body else self.pick(*runtime.Instance, self.made[0..i]));
    }

    fn pick(self: *Random, comptime T: type, items: []const T) T {
        return items[self.prng.random().uintLessThan(usize, items.len)];
    }

    fn add(self: *Random, parent: *runtime.Instance) !*runtime.Instance {
        const Name = struct { ?[]const u8, []const u8 };
        const name = self.pick(Name, &.{ .{ html_ns, "li" }, .{ html_ns, "a" }, .{ html_ns, "b" }, .{ html_ns, "ul" }, .{ html_ns, "ITEM" }, .{ svg_ns, "a" }, .{ svg_ns, "title" }, .{ svg_ns, "ITEM" }, .{ null, "li" } });
        const element = try self.page.add(parent, name[0], name[1], &.{});
        const Attribute = struct { []const u8, []const []const u8 };
        for ([_]Attribute{
            .{ "class", &.{ "card", "hot", "card hot", "Hot", "", "other" } },
            .{ "id", &.{ "x", "y", "X" } },
            .{ "data-id", &.{ "even", "odd", "EVEN" } },
            .{ "title", &.{ "", "t" } },
            .{ "role", &.{ "note", "a note", "button" } },
            .{ "type", &.{ "text", "TEXT" } },
            .{ "viewBox", &.{"0 0 1 1"} },
        }) |attribute| {
            if (self.prng.random().uintLessThan(u8, 3) == 0) try interfaces.Element.call_setAttributeNS(element, null, str(attribute[0]), .{ .domstring = str(self.pick([]const u8, attribute[1])) });
        }
        return element;
    }

    /// `selector` asked in every way there is, and each answer what the general matcher's makes it.
    fn check(self: *Random, selector: []const u8) !void {
        errdefer std.debug.print("selector: {s}\n", .{selector});
        const document = self.page.document;
        var bases: std.ArrayList(*dom.NodeBase) = .empty;
        defer bases.deinit(testing.allocator);
        try sm.querySelectorAllGeneral(testing.allocator, document, selector, &bases);
        const list = try interfaces.Document.call_querySelectorAll(document, str(selector));
        defer runtime.gc.onObjectFreed(list);
        try testing.expectEqual(bases.items.len, try interfaces.NodeList.get_length(list));
        for (bases.items, 0..) |base, i| try testing.expectEqual(base.instance(), (try interfaces.NodeList.call_item(list, @intCast(i))).?);
        try testing.expectEqual(if (bases.items.len == 0) null else bases.items[0].instance(), try interfaces.Document.call_querySelector(document, str(selector)));
        for (0..12) |_| {
            const element = self.pick(*runtime.Instance, &self.made);
            var nearest: ?*runtime.Instance = element;
            while (nearest) |at| : (nearest = try interfaces.Node.get_parentElement(at)) {
                if (std.mem.indexOfScalar(*dom.NodeBase, bases.items, dom.instance_bridge.getNodeBase(at).?) != null) break;
            }
            try testing.expectEqual(nearest == element, try interfaces.Element.call_matches(element, str(selector)));
            try testing.expectEqual(nearest, try interfaces.Element.call_closest(element, str(selector)));
        }
    }
};

test "every list answers as the general matcher does" {
    for ([_]u64{ 667, 664, 3 }) |seed| {
        var random: Random = undefined;
        try random.init(seed);
        defer random.page.deinit();
        errdefer std.debug.print("seed {d}\n", .{seed});
        for ([_]bool{ false, true }) |quirks| {
            try dom.document_internals.setMode(random.page.document, if (quirks) .quirks else .no_quirks);
            for (0..250) |_| {
                var buffer: [1200]u8 = undefined;
                var text: std.ArrayList(u8) = .initBuffer(&buffer);
                // One to four most often, and now and then more than a filter's word has bits.
                const random_source = random.prng.random();
                const len = if (random_source.uintLessThan(u8, 12) == 0) 33 else 1 + random_source.uintLessThan(usize, 4);
                for (0..len) |i| {
                    if (i > 0) text.appendSliceAssumeCapacity(", ");
                    text.appendSliceAssumeCapacity(random.pick([]const u8, &selectors));
                }
                try random.check(text.items);
                // A page that changes: an attribute's name or value that nothing had, or that nothing has any more.
                const element = random.pick(*runtime.Instance, &random.made);
                switch (random_source.uintLessThan(u8, 4)) {
                    0 => try interfaces.Element.call_removeAttribute(element, str(random.pick([]const u8, &.{ "class", "id", "data-id", "role", "none-such" }))),
                    1 => try interfaces.Element.call_setAttribute(element, str(random.pick([]const u8, &.{ "class", "id", "data-id" })), .{ .domstring = str(random.pick([]const u8, &.{ "none-such", "hot", "x", "even" })) }),
                    2 => try interfaces.Element.call_setAttribute(element, str("none-such"), .{ .domstring = str("") }),
                    else => {},
                }
            }
        }
    }
}
