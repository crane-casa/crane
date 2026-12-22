//! matches() and closest() test a selector's type, ID, classes and attributes against an element with no matcher made, and an
//! attribute's name as the id it was read as (dom.selector_matching `DomCall.compoundIs`, `attributeIs`; lane sel667 round 6,
//! GitHub #689). A matcher's twenty stores were a fifth of `el.closest('article.card')`.
//!
//! In a build with Debug modules each answer is compared with the general matcher's, and an attribute's with its bytes'.
const std = @import("std");
const dom = @import("dom");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const testing = std.testing;

const html_ns = "http://www.w3.org/1999/xhtml";
const svg_ns = "http://www.w3.org/2000/svg";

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

    fn make(self: *Page, ns: []const u8, tag: []const u8, attributes: []const [2][]const u8) !*runtime.Instance {
        const element = try interfaces.Document.call_createElementNS(self.document, str(ns), str(tag), .notPassed());
        for (attributes) |pair| try interfaces.Element.call_setAttributeNS(element, null, str(pair[0]), .{ .domstring = str(pair[1]) });
        return element;
    }

    fn add(self: *Page, parent: *runtime.Instance, ns: []const u8, tag: []const u8, attributes: []const [2][]const u8) !*runtime.Instance {
        const element = try self.make(ns, tag, attributes);
        _ = try interfaces.Node.call_appendChild(parent, element);
        return element;
    }

    /// The queries' counter `name` so far; null where there is no such counter.
    fn counted(self: *Page, comptime name: []const u8) ?usize {
        if (!@hasField(dom.tree_ordered_map.QueryStats, name)) return null;
        return @field(dom.tree_ordered_map.queryStats(self.document), name);
    }
};

const counts = @import("builtin").mode == .debug;

fn matches(element: *runtime.Instance, selector: []const u8) !bool {
    return interfaces.Element.call_matches(element, str(selector));
}

fn closest(element: *runtime.Instance, selector: []const u8) !?*runtime.Instance {
    return interfaces.Element.call_closest(element, str(selector));
}

test "a compound of a type, an ID, classes and attributes is tested with no matcher" {
    var page: Page = undefined;
    try page.init();
    defer page.deinit();
    const outer = try page.add(page.body, html_ns, "article", &.{ .{ "class", "card featured k3" }, .{ "data-rank", "3" }, .{ "role", "article" } });
    const inner = try page.add(outer, html_ns, "article", &.{ .{ "class", "card" }, .{ "data-rank", "4" }, .{ "id", "in" } });
    const leaf = try page.add(inner, html_ns, "b", &.{.{ "class", "leaf" }});
    try testing.expect(try matches(outer, "article.card.featured.k3[data-rank=\"3\"][role=\"article\"]"));
    try testing.expect(!try matches(inner, "article.card.featured.k3[data-rank=\"3\"][role=\"article\"]"));
    try testing.expect(!try matches(outer, "article.card.featured[data-rank=\"4\"]"));
    try testing.expect(!try matches(outer, "article.card.featured[role=\"none\"][data-rank=\"3\"]"));
    try testing.expect(try matches(inner, "#in.card[data-rank]"));
    try testing.expect(try matches(inner, "[data-rank=\"4\"]"));
    try testing.expect(!try matches(leaf, "[data-rank]"));
    try testing.expectEqual(inner, try closest(leaf, "article.card"));
    // The nearest of the name passes the filter and not the rest: the next one.
    try testing.expectEqual(outer, try closest(leaf, "article.card.featured"));
    try testing.expectEqual(outer, try closest(leaf, "article[data-rank=\"3\"]"));
    try testing.expectEqual(null, try closest(leaf, "article.card.none"));
    if (counts) try testing.expectEqual(@as(?usize, 0), page.counted("matchers"));
    // The rest is the matcher's.
    try testing.expect(try matches(outer, "article.card:not(.pinned)"));
    try testing.expectEqual(outer, try closest(leaf, "body > article.card"));
    try testing.expectEqual(outer, try closest(leaf, "article.card:not(#in)"));
    if (counts) try testing.expect((page.counted("matchers") orelse 0) >= 3);
}

test "an attribute's name is read as an id once, and again when a name's record was made or freed" {
    var page: Page = undefined;
    try page.init();
    defer page.deinit();
    const element = try page.add(page.body, html_ns, "p", &.{ .{ "data-x", "y" }, .{ "title", "t" } });
    const other = try page.add(page.body, html_ns, "p", &.{.{ "title", "t" }});
    for (0..10) |_| {
        try testing.expect(try matches(element, "[data-x=\"y\"]"));
        try testing.expect(!try matches(other, "[data-x=\"y\"]"));
        try testing.expect(!try matches(element, "[data-none]"));
    }
    if (counts) try testing.expectEqual(@as(?usize, 2), page.counted("name_reads"));
    // The name nothing had: its record made, and freed again, its id another name's then.
    for (0..4) |i| {
        try interfaces.Element.call_setAttribute(other, str("data-none"), .{ .domstring = str("1") });
        try testing.expect(try matches(other, "[data-none]"));
        try testing.expect(!try matches(element, "[data-none]"));
        try interfaces.Element.call_removeAttribute(other, str("data-none"));
        try testing.expect(!try matches(other, "[data-none]"));
        try interfaces.Element.call_setAttribute(other, str(if (i % 2 == 0) "data-even" else "data-odd"), .{ .domstring = str("1") });
        try testing.expect(!try matches(other, "[data-none]"));
        try testing.expect(try matches(other, if (i % 2 == 0) "[data-even]" else "[data-odd]"));
        try interfaces.Element.call_removeAttribute(other, str(if (i % 2 == 0) "data-even" else "data-odd"));
        try testing.expect(!try matches(other, if (i % 2 == 0) "[data-even]" else "[data-odd]"));
        try testing.expect(try matches(element, "[data-x=\"y\"]"));
    }
}

test "an attribute's name and value are compared in the case the element's kind asks for" {
    var page: Page = undefined;
    try page.init();
    defer page.deinit();
    const html = try page.add(page.body, html_ns, "input", &.{ .{ "type", "TEXT" }, .{ "data-camel", "v" } });
    const svg = try page.add(page.body, svg_ns, "svg", &.{ .{ "viewBox", "0 0 1 1" }, .{ "type", "TEXT" } });
    // HTML 4.16.2: the name in lowercase for an HTML element of an HTML document, as written for any other.
    try testing.expect(try matches(html, "[DATA-camel]"));
    try testing.expect(try matches(svg, "[viewBox]"));
    try testing.expect(!try matches(svg, "[viewbox]"));
    try testing.expect(!try matches(svg, "[VIEWBOX]"));
    // `type` is on HTML's list of attributes whose values compare case-insensitively.
    try testing.expect(try matches(html, "[type=\"text\"]"));
    try testing.expect(!try matches(svg, "[type=\"text\"]"));
    try testing.expect(try matches(svg, "[type=\"text\" i]"));
    try testing.expect(!try matches(html, "[type=\"text\" s]"));
    try testing.expect(try matches(html, "input[type^=\"te\"][data-camel]"));
    // A namespace the selector does not name.
    try testing.expect(try matches(svg, "[|viewBox]"));
    try testing.expect(try matches(svg, "svg[*|viewBox]"));
}

test "a class as closest() asks it: no table, no such token, several tokens, quirks" {
    var page: Page = undefined;
    try page.init();
    defer page.deinit();
    // No element of the Browser had a class yet.
    try testing.expectEqual(null, try closest(page.body, ".card"));
    const card = try page.add(page.body, html_ns, "div", &.{.{ "class", "a b card c" }});
    const inner = try page.add(card, html_ns, "div", &.{.{ "class", "a b" }});
    const leaf = try page.add(inner, html_ns, "i", &.{});
    try testing.expectEqual(card, try closest(leaf, ".card"));
    try testing.expectEqual(null, try closest(leaf, ".Card"));
    try testing.expectEqual(inner, try closest(leaf, ".b"));
    try testing.expectEqual(null, try closest(leaf, ".none"));
    // A class name longer than a record is kept for, compared as bytes.
    const long: [700]u8 = @splat('x');
    try interfaces.Element.set_className(inner, str(&long));
    try testing.expectEqual(inner, try closest(leaf, "." ++ long));
    try testing.expectEqual(null, try closest(leaf, "." ++ long ++ "y"));
    try dom.document_internals.setMode(page.document, .quirks);
    try testing.expectEqual(card, try closest(leaf, ".CARD"));
    try testing.expectEqual(card, try closest(leaf, "div.CARD.B"));
}
