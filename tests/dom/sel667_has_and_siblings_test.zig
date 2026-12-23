//! What a query asks of an element's neighbours (lane sel667 round 7, GitHub #689):
//! - a :has() asks each element of its walk the first simple selector of its argument, and the whole argument only of the
//!   elements that pass it (dom.selector_matching `Matcher.anyBelowMatches`). `article:has(input[disabled]) .title` matched
//!   every element of every article with the general matcher;
//! - a selector of one sibling combinator asks each sibling once (`QueryChain.holdsBeside`). Each item of a list asked all the
//!   items before it for `.nope ~ li`.
//!
//! In a build with Debug modules each answer is compared with the general matcher's.
const std = @import("std");
const dom = @import("dom");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const testing = std.testing;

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
        const html = try self.make("html", &.{});
        _ = try interfaces.Node.call_appendChild(self.document, html);
        self.body = try self.make("body", &.{});
        _ = try interfaces.Node.call_appendChild(html, self.body);
    }

    fn deinit(self: *Page) void {
        interfaces.Document.deinit(self.document);
        self.ctx.deinit();
        runtime.deinitializeRuntime();
    }

    fn make(self: *Page, tag: []const u8, attributes: []const [2][]const u8) !*runtime.Instance {
        const element = try interfaces.Document.call_createElementNS(self.document, str(html_ns), str(tag), .notPassed());
        for (attributes) |pair| try interfaces.Element.call_setAttributeNS(element, null, str(pair[0]), .{ .domstring = str(pair[1]) });
        return element;
    }

    fn add(self: *Page, parent: *runtime.Instance, tag: []const u8, attributes: []const [2][]const u8) !*runtime.Instance {
        const element = try self.make(tag, attributes);
        _ = try interfaces.Node.call_appendChild(parent, element);
        return element;
    }

    /// How many elements the document's `selector` finds.
    fn found(self: *Page, selector: []const u8) !u32 {
        const list = try interfaces.Document.call_querySelectorAll(self.document, str(selector));
        defer runtime.gc.onObjectFreed(list);
        return interfaces.NodeList.get_length(list);
    }

    /// The queries' counter `name` so far; null where there is no such counter.
    fn counted(self: *Page, comptime name: []const u8) ?usize {
        if (!@hasField(dom.tree_ordered_map.QueryStats, name)) return null;
        return @field(dom.tree_ordered_map.queryStats(self.document), name);
    }
};

const counts = @import("builtin").mode == .debug;
const cards = 12;
const plain = 20;

/// `cards` articles: a title, `plain` elements of no interest, and an input, disabled in every third card.
fn fill(page: *Page) !void {
    for (0..cards) |card| {
        const article = try page.add(page.body, "article", &.{.{ "class", "card" }});
        _ = try page.add(article, "h2", &.{.{ "class", "title" }});
        const box = try page.add(article, "div", &.{.{ "class", "box" }});
        for (0..plain) |i| _ = try page.add(box, if (i % 2 == 0) "b" else "span", &.{.{ "class", "x y" }});
        const input = try page.add(box, "input", if (card % 3 == 0) &.{.{ "disabled", "" }} else &.{.{ "id", "free" }});
        _ = input;
        _ = try page.add(article, "p", &.{.{ "class", if (card % 2 == 0) "even note" else "note" }});
    }
}

test "a :has() walk matches only the elements its argument's first simple selector takes" {
    var page: Page = undefined;
    try page.init();
    defer page.deinit();
    try fill(&page);
    const before = page.counted("has_matches");
    try testing.expectEqual(@as(u32, cards / 3), try page.found("article:has(input[disabled]) .title"));
    // One input a card, of 25 elements.
    if (counts) try testing.expectEqual(@as(?usize, cards), if (page.counted("has_matches")) |now| now - before.? else null);
}

test "a :has() walk finds what it found, whatever its argument begins with" {
    var page: Page = undefined;
    try page.init();
    defer page.deinit();
    try fill(&page);
    const all = [_]struct { []const u8, u32 }{
        .{ "article:has(input) .title", cards },
        .{ "article:has(INPUT[disabled]) .title", cards / 3 },
        .{ "article:has(.even) .title", cards / 2 },
        .{ "article:has(.note.even) .title", cards / 2 },
        .{ "article:has(.absent) .title", 0 },
        .{ "article:has(#free) .title", cards - cards / 3 },
        .{ "article:has(#absent) .title", 0 },
        .{ "article:has(*) .title", cards },
        .{ "article:has([disabled]) .title", cards / 3 },
        .{ "article:has(:disabled) .title", cards / 3 },
        // Past the first simple selector there are combinators, which end at the anchor or above it.
        .{ "article:has(.box input[disabled]) .title", cards / 3 },
        .{ "article:has(.box > input[disabled]) .title", cards / 3 },
        .{ "article:has(> input) .title", 0 },
        .{ "article:has(> .box input) .title", cards },
        .{ "article:has(article input) .title", 0 },
        .{ "body:has(article input) .title", cards },
        // A sibling's subtree: the box is the title's next sibling, and holds the input.
        .{ ".title:has(+ .box input[disabled]) ~ p", cards / 3 },
        .{ ".title:has(~ .box input[disabled]) ~ p", cards / 3 },
        .{ ".title:has(~ .box .absent) ~ p", 0 },
        .{ ".title:has(input) ~ p", 0 },
        // One of several.
        .{ "article:has(.absent, input[disabled]) .title", cards / 3 },
        .{ "article:not(:has(input[disabled])) .title", cards - cards / 3 },
    };
    for (all) |case| testing.expectEqual(case[1], try page.found(case[0])) catch |err| {
        std.debug.print("{s}\n", .{case[0]});
        return err;
    };
}

test "a sibling combinator asks each sibling once" {
    var page: Page = undefined;
    try page.init();
    defer page.deinit();
    const items = 200;
    const list = try page.add(page.body, "ul", &.{});
    for (0..items) |i| {
        _ = try page.add(list, "li", if (i == items / 2) &.{.{ "class", "half" }} else &.{});
        const text = try interfaces.Document.call_createTextNode(page.document, str(" "));
        _ = try interfaces.Node.call_appendChild(list, text);
    }
    for ([_]struct { []const u8, u32 }{ .{ ".nope ~ li", 0 }, .{ ".half ~ li", items / 2 - 1 }, .{ ".half + li", 1 }, .{ "li + li", items - 1 } }) |case| {
        const before = page.counted("siblings");
        try testing.expectEqual(case[1], try page.found(case[0]));
        if (!counts) continue;
        const asked = if (page.counted("siblings")) |now| now - before.? else return error.TestSiblingsNotCounted;
        // One a candidate, and those before the first that was asked so.
        try testing.expect(asked > items / 2 and asked < items + 10);
    }
}

test "a sibling combinator finds what it found, among children and texts of every kind" {
    var page: Page = undefined;
    try page.init();
    defer page.deinit();
    // Three rows of children: an `a` is followed by its `b`s, a text or a comment between any two, and a `b` may hold a row.
    for (0..3) |row| {
        const line = try page.add(page.body, "div", &.{.{ "class", "row" }});
        for (0..30) |i| {
            const first = (i + row) % 7 == 0;
            const child = try page.add(line, if (first) "a" else "b", if (first) &.{.{ "class", "t u" }} else if (i % 5 == 0) &.{.{ "class", "v" }} else &.{});
            if (i % 2 == 0) _ = try interfaces.Node.call_appendChild(line, try interfaces.Document.call_createTextNode(page.document, str("x")));
            if (i % 3 == 0) _ = try interfaces.Node.call_appendChild(line, try interfaces.Document.call_createComment(page.document, str("y")));
            if (i % 11 == 0) {
                _ = try page.add(child, "b", &.{.{ "class", "v" }});
                _ = try page.add(child, "a", &.{.{ "class", "t" }});
                _ = try page.add(child, "b", &.{});
            }
        }
    }
    const selectors = [_][]const u8{
        ".t ~ b",      ".t + b",      "a ~ b",     "a + b",     ".t.u ~ .v",     ".t.u + .v",  "a.t ~ b.v",
        ".absent ~ b", ".absent + b", "* ~ b",     "* + b",     "b ~ a",         "b + a",      ".v ~ .t.u",
        ".row ~ .row", ".row + .row", "#none ~ b", "A.t ~ B.v", ".row > .t ~ b", ".t ~ b ~ a", ".row .t + b",
    };
    for (selectors) |selector| {
        const list = try interfaces.Document.call_querySelectorAll(page.document, str(selector));
        defer runtime.gc.onObjectFreed(list);
        var general: std.ArrayList(*dom.NodeBase) = .empty;
        defer general.deinit(testing.allocator);
        try dom.selector_matching.querySelectorAllGeneral(testing.allocator, page.document, selector, &general);
        errdefer std.debug.print("{s}\n", .{selector});
        try testing.expectEqual(general.items.len, try interfaces.NodeList.get_length(list));
        for (general.items, 0..) |node, i| try testing.expectEqual(node.instance(), (try interfaces.NodeList.call_item(list, @intCast(i))).?);
    }
}
