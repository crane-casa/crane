//! Lane match1 (GitHub #649): matches() and closest() answer exactly as a
//! fresh parse matched by the general path does (dom.selector_matching's
//! matchesGeneral and closestGeneral), for every kind of selector, on
//! every element of a tree that has them all: type selectors in an HTML
//! and an XML document and on SVG elements, classes and IDs in no-quirks
//! and quirks mode, attribute selectors with every operator and case flag,
//! namespaces, structural and logical pseudo-classes, :scope, :has(),
//! combinators, a shadow tree, and a disconnected tree - before and after
//! the tree, its classes and its attributes change, so a parse the document
//! keeps never answers for an old tree. An invalid selector throws a
//! SyntaxError every time.
const std = @import("std");
const dom = @import("dom");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const testing = std.testing;
const sm = dom.selector_matching;

const html_ns = "http://www.w3.org/1999/xhtml";
const svg_ns = "http://www.w3.org/2000/svg";

fn str(value: []const u8) runtime.DOMString {
    return runtime.DOMString.initInterned(value);
}

const Fixture = struct {
    ctx: runtime.ContextData,
    document: *runtime.Instance,
    root: *runtime.Instance,
    shadow: *runtime.Instance = undefined,
    loose: *runtime.Instance = undefined,
    /// Every element made, in the order made.
    elements: std.ArrayList(*runtime.Instance) = .empty,

    fn init(self: *Fixture, doc_type: dom.document_internals.DocType) !void {
        interfaces.process_hooks.startHooksForTest();
        runtime.initializeRuntime(testing.allocator);
        self.ctx = try runtime.ContextData.init(testing.allocator, .{});
        self.elements = .empty;
        self.document = try interfaces.Document.init(testing.allocator, &self.ctx);
        try dom.document_internals.setContentType(self.document, if (doc_type == .html) "text/html" else "application/xml");
        try dom.document_internals.setDocumentType(self.document, doc_type);
        self.root = try self.make(html_ns, "html", null, null);
        _ = try interfaces.Node.call_appendChild(self.document, self.root);
        try self.build();
    }

    fn deinit(self: *Fixture) void {
        self.elements.deinit(testing.allocator);
        dom.node_creation.destroyUninserted(self.loose);
        interfaces.ShadowRoot.deinit(self.shadow);
        interfaces.Document.deinit(self.document);
        self.ctx.deinit();
        runtime.deinitializeRuntime();
    }

    fn make(self: *Fixture, ns: []const u8, tag: []const u8, id: ?[]const u8, class: ?[]const u8) !*runtime.Instance {
        const element = try interfaces.Document.call_createElementNS(self.document, str(ns), str(tag), .notPassed());
        errdefer dom.node_creation.destroyUninserted(element);
        if (id) |value| try interfaces.Element.call_setAttribute(element, str("id"), .{ .domstring = str(value) });
        if (class) |value| try interfaces.Element.call_setAttribute(element, str("class"), .{ .domstring = str(value) });
        try self.elements.append(testing.allocator, element);
        return element;
    }

    fn add(self: *Fixture, parent: *runtime.Instance, ns: []const u8, tag: []const u8, id: ?[]const u8, class: ?[]const u8) !*runtime.Instance {
        const element = try self.make(ns, tag, id, class);
        _ = try interfaces.Node.call_appendChild(parent, element);
        return element;
    }

    fn attr(element: *runtime.Instance, name: []const u8, value: []const u8) !void {
        try interfaces.Element.call_setAttribute(element, str(name), .{ .domstring = str(value) });
    }

    /// The tree: an article of cards, each a header, a nested chain of divs
    /// with a list at its bottom, mixed-case names and values, an SVG
    /// subtree, a shadow tree, and a tree in no document.
    fn build(self: *Fixture) !void {
        const body = try self.add(self.root, html_ns, "body", null, null);
        const main = try self.add(body, html_ns, "main", "app", "page Page");
        for (0..3) |i| {
            var id_buf: [8]u8 = undefined;
            const card = try self.add(main, html_ns, "article", try std.fmt.bufPrint(&id_buf, "c{d}", .{i}), if (i == 1) "card featured" else "card");
            try attr(card, "data-rank", if (i == 2) "3" else "1");
            try attr(card, "Data-Mixed", "Yes");
            try attr(card, "lang", if (i == 0) "en-US" else "fr");
            const header = try self.add(card, html_ns, "header", null, "head");
            _ = try self.add(header, html_ns, "h3", null, "title");
            const link = try self.add(header, html_ns, "a", null, "link");
            try attr(link, "href", if (i == 0) "/p/1" else "/q/12");
            try attr(link, "rel", "next prev");
            try attr(link, "hreflang", "en-GB");
            var parent = card;
            for (0..3) |d| {
                var cls_buf: [8]u8 = undefined;
                parent = try self.add(parent, html_ns, "div", null, try std.fmt.bufPrint(&cls_buf, "w w{d}", .{d}));
            }
            const list = try self.add(parent, html_ns, "ul", null, "items");
            for (0..4) |j| {
                const li = try self.add(list, html_ns, "li", null, if (j % 2 == 1) "item odd" else "item");
                if ((i + j) % 3 == 0) try attr(li, "data-x", "Y");
                const leaf = try self.add(li, html_ns, "span", null, "leaf");
                if (j == 2) try attr(leaf, "tabindex", "0");
                if (j == 0) _ = try self.add(leaf, html_ns, "em", null, null);
            }
            _ = try self.add(card, html_ns, "footer", null, "foot");
        }
        // Mixed case in an HTML element's name and in an SVG element's.
        _ = try self.add(main, html_ns, "DiV", null, "Mixed");
        const svg = try self.add(main, svg_ns, "svg", null, "pic");
        const fe = try self.add(svg, svg_ns, "feGaussianBlur", null, "blur");
        try attr(fe, "viewBox", "0 0 1 1");
        _ = try self.add(svg, svg_ns, "circle", null, "dot leaf");
        // A shadow tree: its top-level elements' parent is the featureless host.
        const host = try self.add(main, html_ns, "div", "host", "host");
        self.shadow = try interfaces.Element.call_attachShadow(host, .{ .mode = ._open_ });
        try dom.node_document.set(self.shadow, self.document);
        const inner = try self.add(self.shadow, html_ns, "section", null, "inner card");
        const inner_leaf = try self.add(inner, html_ns, "span", null, "leaf");
        _ = inner_leaf;
        _ = try self.add(self.shadow, html_ns, "p", null, "leaf");
        // A tree in no document's tree.
        self.loose = try self.make(html_ns, "div", "loose", "card");
        const loose_child = try self.add(self.loose, html_ns, "span", null, "leaf");
        try attr(loose_child, "data-x", "y");
    }
};

/// Every selector kind matches() and closest() take.
const selectors = [_][]const u8{
    // Universal and type selectors: case, namespace.
    "*",                                     "div",                       "DIV",                         "DiV",
    "span",                                  "svg",                       "feGaussianBlur",              "fegaussianblur",
    "circle",                                "*|div",                     "|div",                        "*|*",
    "*|circle",                              "x-none",                    "article",                     "html",
    // Classes and IDs, in either mode.
    ".card",                                 ".Card",                     ".featured",                   ".leaf",
    ".nothing-has-this",                     ".page",                     ".Page",                       ".w.w1",
    "#c1",                                   "#C1",                       "#app",                        "#missing",
    "div#host",                              ".card#c2",                  ".Mixed",                      ".mixed",
    // Attribute selectors: every operator, the case flags, namespaces.
    "[data-x]",                              "[data-x=Y]",                "[data-x=y]",                  "[data-x=y i]",
    "[data-x=Y s]",                          "[DATA-X]",                  "[data-mixed]",                "[Data-Mixed=Yes]",
    "[data-mixed=yes]",                      "[href^='/p']",              "[href$='12']",                "[href*='q/1']",
    "[rel~=prev]",                           "[rel~=pre]",                "[hreflang|=en]",              "[hreflang|=EN]",
    "[lang|=en]",                            "[viewBox]",                 "[viewbox]",                   "[*|data-x]",
    "[|data-x]",                             "[id=c1]",                   "[class='card featured']",     "[tabindex='0']",
    "a[href='/p/1'][rel]",                   "[data-rank='3'].card",      "[class~=w2]",                 "[data-x='']",
    // Structural pseudo-classes.
    ":first-child",                          ":last-child",               ":only-child",                 ":empty",
    ":root",                                 "li:nth-child(2n+1)",        "li:nth-child(even of .odd)",  "li:nth-last-child(1)",
    "li:nth-of-type(2)",                     "span:first-of-type",        "em:only-of-type",             "li:nth-child(2n+1 of .nope)",
    // Logical pseudo-classes.
    ":not(.card)",                           ":is(h3, .link)",            ":where(.head) > a",           ":not(.w, .item, [data-x])",
    ":is(.nope, .nada) > li",                "li:not(.odd):not(.item)",   ":is(article, section) .leaf", ":lang(en)",
    // :scope and :has().
    ":scope",                                ":scope > li",               ":scope .leaf",                "article:has(.leaf)",
    "article:has(> header)",                 "li:has(+ li)",              ":has(.nope)",                 "article:has(li.odd > .leaf) .title",
    ".card:has(.featured) li",               "div:has(em) span",          ":host",                       ":host(.host) .leaf",
    ":host:has(.leaf) .leaf",                ":host:has(> p) > section",  ":host:has(.nope) .leaf",      ":host(:has(.leaf)) span",
    // Combinators.
    "article .leaf",                         "article > .leaf",           "ul > li > span",              ".title + .link",
    ".title ~ .link",                        "h3 + h3",                   "main article li .leaf",       "section .leaf",
    "article.card.featured > header .title", ".w0 > .w1 > .w2 > ul",      "main > :nth-child(2) .leaf",
    // Lists.
     ".nope, .leaf",
    "em, h3",                                "x-none, .nothing-has-this", "article .nope, li > span",
};

const invalid = [_][]const u8{ "", "##", "a[", ":nope", "div >", "[data-x=", "div::before span", "a,", "|", ":has()" };

/// Every element and selector: matches() and closest() answer as a fresh
/// parse does; an invalid selector throws on both, every time.
fn expectAgree(f: *Fixture) !void {
    for (f.elements.items) |element| {
        for (selectors) |selector| {
            const general = sm.matchesGeneral(element, selector) catch |err| {
                std.debug.print("matchesGeneral('{s}') failed: {s}\n", .{ selector, @errorName(err) });
                return err;
            };
            testing.expectEqual(general, try interfaces.Element.call_matches(element, str(selector))) catch |err| {
                std.debug.print("matches('{s}') differs from a fresh parse\n", .{selector});
                return err;
            };
            testing.expectEqual(general, try interfaces.Element.call_webkitMatchesSelector(element, str(selector))) catch |err| {
                std.debug.print("webkitMatchesSelector('{s}') differs from a fresh parse\n", .{selector});
                return err;
            };
            testing.expectEqual(try sm.closestGeneral(element, selector), try interfaces.Element.call_closest(element, str(selector))) catch |err| {
                std.debug.print("closest('{s}') differs from a fresh parse\n", .{selector});
                return err;
            };
        }
        for (invalid) |selector| {
            testing.expectError(error.SyntaxError, interfaces.Element.call_matches(element, str(selector))) catch |err| {
                std.debug.print("matches('{s}') did not throw a SyntaxError\n", .{selector});
                return err;
            };
            testing.expectError(error.SyntaxError, interfaces.Element.call_closest(element, str(selector))) catch |err| {
                std.debug.print("closest('{s}') did not throw a SyntaxError\n", .{selector});
                return err;
            };
        }
    }
}

test "matches() and closest() answer as a fresh parse for every selector kind, in an HTML document" {
    var f: Fixture = undefined;
    try f.init(.html);
    defer f.deinit();
    try expectAgree(&f);
    // Again: every selector now comes from the document's cache.
    try expectAgree(&f);
}

test "in quirks mode classes and IDs match ASCII case-insensitively" {
    var f: Fixture = undefined;
    try f.init(.html);
    defer f.deinit();
    try expectAgree(&f);
    try dom.document_internals.setMode(f.document, .quirks);
    try expectAgree(&f);
    // elements.items[2] is <main class="page Page">.
    try testing.expect(try interfaces.Element.call_matches(f.elements.items[2], str(".PAGE")));
    try dom.document_internals.setMode(f.document, .no_quirks);
    try testing.expect(!try interfaces.Element.call_matches(f.elements.items[2], str(".PAGE")));
    try expectAgree(&f);
}

test "in an XML document type selectors and attribute names keep their case" {
    var f: Fixture = undefined;
    try f.init(.xml);
    defer f.deinit();
    try expectAgree(&f);
    try expectAgree(&f);
}

test "the answers follow the tree, its classes and its attributes as they change" {
    var f: Fixture = undefined;
    try f.init(.html);
    defer f.deinit();
    try expectAgree(&f);
    // A class added and removed, an attribute changed, an element moved.
    const main = f.elements.items[2];
    const first_card = f.elements.items[3];
    try Fixture.attr(first_card, "class", "card featured nope");
    try expectAgree(&f);
    try Fixture.attr(first_card, "data-rank", "3");
    try interfaces.Element.call_removeAttribute(first_card, str("Data-Mixed"));
    try expectAgree(&f);
    // The shadow tree's section's span (made fourth from last) moves out to main.
    const shadow_leaf = f.elements.items[f.elements.items.len - 4];
    _ = try interfaces.Node.call_appendChild(main, shadow_leaf);
    try expectAgree(&f);
    _ = try interfaces.Node.call_removeChild(main, first_card);
    try expectAgree(&f);
    _ = try interfaces.Node.call_appendChild(f.loose, first_card);
    try expectAgree(&f);
}
