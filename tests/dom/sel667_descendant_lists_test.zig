//! getElementsByTagName, getElementsByTagNameNS, getElementsByClassName, getElementsByName and a document's own
//! collections, made again after a change (dom.descendant_elements; lane sel667 round 7, GitHub #595): each element is asked
//! a number or an address, and a name is compared by its bytes once, at the first element that has it.
//!
//! Every list is what the elements' own properties say it is, whatever they are named: with a prefix, in another
//! namespace, in upper case, in a document that is not HTML's.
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
    /// The lists the test asked for: no wrapper owns them here, and the document keeps each for the next call with its
    /// argument, so the page frees each once, as a wrapper's collection would (runtime.gc.onObjectFreed).
    lists: [16]*runtime.Instance = undefined,
    listed: usize = 0,

    fn init(self: *Page, comptime html: bool) !void {
        interfaces.process_hooks.startHooksForTest();
        runtime.initializeRuntime(testing.allocator);
        self.listed = 0;
        self.ctx = try runtime.ContextData.init(testing.allocator, .{});
        self.document = try interfaces.Document.init(testing.allocator, &self.ctx);
        try dom.document_internals.setContentType(self.document, if (html) "text/html" else "application/xml");
        try dom.document_internals.setDocumentType(self.document, if (html) .html else .xml);
        const root = try self.make(html_ns, "html", &.{});
        _ = try interfaces.Node.call_appendChild(self.document, root);
        self.body = try self.make(html_ns, "body", &.{});
        _ = try interfaces.Node.call_appendChild(root, self.body);
    }

    fn deinit(self: *Page) void {
        for (self.lists[0..self.listed]) |list| runtime.gc.onObjectFreed(list);
        interfaces.Document.deinit(self.document);
        self.ctx.deinit();
        runtime.deinitializeRuntime();
    }

    /// `made`, freed with the page.
    fn keep(self: *Page, made: anyerror!*runtime.Instance) !*runtime.Instance {
        const list = try made;
        if (std.mem.indexOfScalar(*runtime.Instance, self.lists[0..self.listed], list) == null) {
            self.lists[self.listed] = list;
            self.listed += 1;
        }
        return list;
    }

    fn make(self: *Page, ns: ?[]const u8, name: []const u8, attributes: []const [2][]const u8) !*runtime.Instance {
        const element = try interfaces.Document.call_createElementNS(self.document, if (ns) |uri| str(uri) else null, str(name), .notPassed());
        for (attributes) |pair| try interfaces.Element.call_setAttribute(element, str(pair[0]), .{ .domstring = str(pair[1]) });
        return element;
    }

    fn add(self: *Page, parent: *runtime.Instance, ns: ?[]const u8, name: []const u8, attributes: []const [2][]const u8) !*runtime.Instance {
        const element = try self.make(ns, name, attributes);
        _ = try interfaces.Node.call_appendChild(parent, element);
        return element;
    }

    /// The names the lists compared by their bytes so far; null where nothing counts them.
    fn compared(self: *Page) ?usize {
        if (!@hasField(dom.tree_ordered_map.QueryStats, "list_names")) return null;
        return @field(dom.tree_ordered_map.queryStats(self.document), "list_names");
    }
};

const Collection = interfaces.HTMLCollection;

fn expectList(list: *runtime.Instance, want: []const *runtime.Instance) !void {
    try testing.expectEqual(want.len, try Collection.get_length(list));
    for (want, 0..) |element, i| try testing.expectEqual(@as(?*runtime.Instance, element), try Collection.call_item(list, @intCast(i)));
}

test "a list made again compares each name with its own once, not once an element" {
    if (@import("builtin").mode != .debug) return error.SkipZigTest;
    var page: Page = undefined;
    try page.init(true);
    defer page.deinit();
    const names = [_][]const u8{ "ul", "li", "span", "x-row" };
    for (0..200) |i| _ = try page.add(page.body, html_ns, names[i % names.len], &.{});
    const list = try page.keep(interfaces.Document.call_getElementsByTagName(page.document, str("li")));
    try testing.expectEqual(50, try Collection.get_length(list));
    const before = page.compared() orelse return error.NamesAreNotCounted;
    _ = try page.add(page.body, html_ns, "li", &.{});
    try testing.expectEqual(51, try Collection.get_length(list));
    // html, body and the four, where 203 elements were 203 comparisons.
    try testing.expectEqual(6, page.compared().? - before);
}

test "a tag name's list is the elements of that qualified name, in an HTML document and in another" {
    inline for (.{ true, false }) |html| {
        var page: Page = undefined;
        try page.init(html);
        defer page.deinit();
        const lower = try page.add(page.body, html_ns, "item", &.{});
        const upper = try page.add(lower, html_ns, "ITEM", &.{});
        const foreign = try page.add(upper, svg_ns, "item", &.{});
        const foreign_upper = try page.add(page.body, svg_ns, "ITEM", &.{});
        const prefixed = try page.add(page.body, svg_ns, "p:item", &.{});
        const none = try page.add(prefixed, null, "item", &.{});
        const Case = struct { []const u8, []const *runtime.Instance, []const *runtime.Instance };
        const cases = [_]Case{
            // The name asked for; the list in an HTML document, where an HTML element's name is compared with it in lower
            // case; the list in another.
            .{ "item", &.{ lower, foreign, none }, &.{ lower, foreign, none } },
            .{ "ITEM", &.{ lower, foreign_upper }, &.{ upper, foreign_upper } },
            .{ "p:item", &.{prefixed}, &.{prefixed} },
            .{ "p", &.{}, &.{} },
            .{ "nothing", &.{}, &.{} },
        };
        for (cases) |case| {
            const list = try page.keep(interfaces.Document.call_getElementsByTagName(page.document, str(case[0])));
            try expectList(list, if (html) case[1] else case[2]);
            // Again, after a change that is nothing to the list.
            try interfaces.Element.call_setAttribute(page.body, str("title"), .{ .domstring = str(case[0]) });
            try expectList(list, if (html) case[1] else case[2]);
        }
        const everything = try page.keep(interfaces.Element.call_getElementsByTagName(page.body, str("*")));
        try expectList(everything, &.{ lower, upper, foreign, foreign_upper, prefixed, none });

        const NsCase = struct { ?[]const u8, []const u8, []const *runtime.Instance };
        for ([_]NsCase{
            .{ svg_ns, "item", &.{ foreign, prefixed } },
            .{ svg_ns, "*", &.{ foreign, foreign_upper, prefixed } },
            .{ "*", "item", &.{ lower, foreign, prefixed, none } },
            .{ null, "item", &.{none} },
            .{ "", "*", &.{none} },
        }) |case| {
            const list = try page.keep(interfaces.Element.call_getElementsByTagNameNS(page.body, if (case[0]) |ns| str(ns) else null, str(case[1])));
            try expectList(list, case[2]);
        }
    }
}

test "a class name's list and a name's follow the attributes, and take the elements that have them" {
    var page: Page = undefined;
    try page.init(true);
    defer page.deinit();
    const a = try page.add(page.body, html_ns, "input", &.{ .{ "class", "one two" }, .{ "name", "n" } });
    const b = try page.add(page.body, html_ns, "p", &.{ .{ "class", "two" }, .{ "name", "n" }, .{ "id", "n" } });
    const c = try page.add(b, svg_ns, "g", &.{ .{ "class", "two  one three" }, .{ "name", "n" } });
    const d = try page.add(page.body, html_ns, "b", &.{ .{ "class", "" }, .{ "name", "" } });
    const e = try page.add(page.body, html_ns, "i", &.{});

    const two = try page.keep(interfaces.Document.call_getElementsByClassName(page.document, str("two")));
    const both = try page.keep(interfaces.Document.call_getElementsByClassName(page.document, str(" one two one")));
    const missing = try page.keep(interfaces.Document.call_getElementsByClassName(page.document, str("One")));
    try expectList(two, &.{ a, b, c });
    try expectList(both, &.{ a, c });
    try expectList(missing, &.{});

    const List = interfaces.NodeList;
    const named = try page.keep(interfaces.Document.call_getElementsByName(page.document, str("n")));
    const empty = try page.keep(interfaces.Document.call_getElementsByName(page.document, str("")));
    const nobody = try page.keep(interfaces.Document.call_getElementsByName(page.document, str("not a value of any attribute")));
    // An HTML element's name alone counts, and an empty one is a name.
    try testing.expectEqual(2, try List.get_length(named));
    try testing.expectEqual(@as(?*runtime.Instance, a), try List.call_item(named, 0));
    try testing.expectEqual(@as(?*runtime.Instance, b), try List.call_item(named, 1));
    try testing.expectEqual(1, try List.get_length(empty));
    try testing.expectEqual(@as(?*runtime.Instance, d), try List.call_item(empty, 0));
    try testing.expectEqual(0, try List.get_length(nobody));

    // The value a list was made for before any element had it.
    try interfaces.Element.call_setAttribute(e, str("name"), .{ .domstring = str("not a value of any attribute") });
    try testing.expectEqual(@as(?*runtime.Instance, e), try List.call_item(nobody, 0));
    try interfaces.Element.call_setAttribute(e, str("class"), .{ .domstring = str("One") });
    try expectList(missing, &.{e});
    try interfaces.Element.call_setAttribute(a, str("name"), .{ .domstring = str("") });
    try interfaces.Element.call_setAttribute(a, str("class"), .{ .domstring = str("one") });
    try testing.expectEqual(@as(?*runtime.Instance, b), try List.call_item(named, 0));
    try testing.expectEqual(1, try List.get_length(named));
    try testing.expectEqual(2, try List.get_length(empty));
    try testing.expectEqual(@as(?*runtime.Instance, a), try List.call_item(empty, 0));
    try expectList(two, &.{ b, c });
    try expectList(both, &.{c});
}

test "a document's own collections are its HTML elements of those names" {
    var page: Page = undefined;
    try page.init(true);
    defer page.deinit();
    const image = try page.add(page.body, html_ns, "img", &.{});
    _ = try page.add(page.body, svg_ns, "img", &.{});
    const link = try page.add(page.body, html_ns, "a", &.{.{ "href", "" }});
    const anchor = try page.add(page.body, html_ns, "a", &.{.{ "name", "" }});
    const area = try page.add(link, html_ns, "area", &.{.{ "href", "x" }});
    _ = try page.add(page.body, html_ns, "area", &.{});
    const form = try page.add(page.body, html_ns, "form", &.{});
    try expectList(try page.keep(interfaces.Document.get_images(page.document)), &.{image});
    try expectList(try page.keep(interfaces.Document.get_links(page.document)), &.{ link, area });
    try expectList(try page.keep(interfaces.Document.get_anchors(page.document)), &.{anchor});
    try expectList(try page.keep(interfaces.Document.get_forms(page.document)), &.{form});
    try interfaces.Element.call_removeAttribute(link, str("href"));
    try expectList(try page.keep(interfaces.Document.get_links(page.document)), &.{area});
}
