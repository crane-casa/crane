//! What a direct writer of an attribute asks before it writes, and that a no has done nothing (GitHub #653, lane ins653;
//! src/webidl/impls/Element.zig `tellsNobody`, codegen/direct_members.zig). The calls from script, and that the generic
//! callback answers what is left to it, are in tests/html/ins653_direct_writers_test.zig; here every static name meets every
//! kind of element, with no engine.

const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const dom = @import("dom");

const Node = *runtime.Instance;
const NodeBase = dom.NodeBase;
const Element = interfaces.Element;

const html_namespace = "http://www.w3.org/1999/xhtml";
const svg_namespace = "http://www.w3.org/2000/svg";

fn base(node: Node) *NodeBase {
    return dom.instance_bridge.getNodeBase(node).?;
}

const Page = struct {
    scope: runtime.BrowserScope,
    ctx: runtime.ContextData,
    document: Node = undefined,
    html: Node = undefined,

    fn open(self: *Page, allocator: std.mem.Allocator) !void {
        interfaces.process_hooks.startHooksForTest();
        self.* = .{ .scope = runtime.BrowserScope.init(allocator), .ctx = try runtime.ContextData.init(allocator, .{}) };
        self.ctx.browser_scope = &self.scope;
        self.document = try interfaces.Document.init(allocator, &self.ctx);
        try dom.document_internals.setContentType(self.document, "text/html");
        try dom.document_internals.setDocumentType(self.document, .html);
        self.html = try self.add(null, html_namespace, "html");
    }

    fn close(self: *Page) void {
        interfaces.Document.deinit(self.document);
        dom.teardown_sweeps.runAll(&self.scope);
        self.scope.deinit();
        self.ctx.deinit();
    }

    /// A new element, the last child of `parent` (the document for null).
    fn add(self: *Page, parent: ?Node, namespace: []const u8, name: []const u8) !Node {
        const node = try interfaces.Document.call_createElementNS(self.document, runtime.DOMString.initInterned(namespace), runtime.DOMString.initInterned(name), .notPassed());
        _ = try interfaces.Node.call_appendChild(parent orelse self.document, node);
        return node;
    }

    fn version(self: *Page) u64 {
        return dom.refcount.treeVersion(self.document).?;
    }
};

/// A text as the binding passes it.
const Text = dom.CallText.Kept(64);

/// `element.setAttribute(name, value)` by the direct writer: whether it wrote.
fn writes(element: Node, name: []const u8, value: []const u8) bool {
    var of_name: Text = .of(name);
    var of_value: Text = .of(value);
    Element.direct_setAttribute(base(element), &of_name.text, &of_value.text) catch return false;
    return true;
}

/// Each interface an HTML or SVG element's name chooses that has steps of its own, and some that have none.
const html_names = [_][]const u8{
    "a",    "area",     "audio",    "b",      "base",   "body",     "br",       "button", "canvas", "caption",  "col",
    "data", "del",      "details",  "dialog", "div",    "embed",    "fieldset", "form",   "frame",  "frameset", "h1",
    "head", "hr",       "iframe",   "img",    "input",  "label",    "legend",   "li",     "link",   "map",      "marquee",
    "menu", "meta",     "meter",    "object", "ol",     "optgroup", "option",   "output", "p",      "param",    "picture",
    "pre",  "progress", "q",        "script", "select", "slot",     "source",   "span",   "style",  "table",    "tbody",
    "td",   "template", "textarea", "time",   "title",  "tr",       "track",    "ul",     "video",  "x",
};
const svg_names = [_][]const u8{ "a", "circle", "feImage", "g", "image", "script", "set", "style", "svg", "text", "use" };

test "on every element, each attribute is written by the direct writer as the generic call writes it, or left alone" {
    var page: Page = undefined;
    try page.open(testing.allocator);
    defer page.close();
    var trusted: usize = 0;
    var direct: usize = 0;
    // In the document's tree and in none: the steps that an element's type has for an attribute may be there only for one of them.
    for ([_]struct { []const u8, []const []const u8, bool }{ .{ html_namespace, &html_names, true }, .{ svg_namespace, &svg_names, true }, .{ html_namespace, &html_names, false }, .{ svg_namespace, &svg_names, false } }) |of| {
        for (of[1]) |tag| {
            const element = try page.add(page.html, of[0], tag);
            if (!of[2]) _ = try interfaces.Node.call_removeChild(page.html, element);
            for (dom.attribute_names.names) |name| {
                const count = dom.element_attributes.count(element);
                const before = page.version();
                const wrote = writes(element, name, "v");
                // Trusted Types' own list says which names have data: `setAttribute` step 3 asks nothing of any other.
                if (dom.trusted_types.dataForAttribute(of[0], tag, name, null) != null) {
                    trusted += 1;
                    testing.expect(!wrote) catch |err| {
                        std.debug.print("Trusted Types has data for {s} on <{s}>\n", .{ name, tag });
                        return err;
                    };
                }
                if (!wrote) {
                    // Nothing was done.
                    try testing.expectEqual(count, dom.element_attributes.count(element));
                    try testing.expectEqual(before, page.version());
                    continue;
                }
                direct += 1;
                // The list has it last, and the document's version moved once, as for the generic call. (A Debug build
                // has held the steps that were left out to the search by strings: attribute_change_steps.Audit.)
                const last = dom.element_attributes.at(element, count).?;
                try testing.expectEqualStrings(name, last.local_name);
                try testing.expectEqualStrings("v", last.value);
                try testing.expect(last.namespace == null and last.prefix == null);
                try testing.expectEqual(before + 1, page.version());
                // Changed, and removed.
                try testing.expect(writes(element, name, "w"));
                try testing.expectEqualStrings("w", dom.element_attributes.at(element, count).?.value);
                var of_name: Text = .of(name);
                try Element.direct_removeAttribute(base(element), &of_name.text);
                try testing.expectEqual(count, dom.element_attributes.count(element));
                try testing.expectEqual(before + 3, page.version());
            }
            if (of[2]) _ = try interfaces.Node.call_removeChild(page.html, element);
        }
    }
    // Every element has the event handlers', and three have one more: an iframe's srcdoc, a script's src, an SVG script's href.
    try testing.expect(trusted > 2 * (html_names.len + svg_names.len) * 50);
    try testing.expect(direct > 2 * (html_names.len + svg_names.len) * 50);
}

/// Every event handler IDL attribute's name of the interfaces an element can have, as dom.trusted_types collects them for
/// "get Trusted Type data for attribute": the names of the static table are not all of them.
const handler_names = blk: {
    @setEvalBranchQuota(200_000);
    var names: []const []const u8 = &.{};
    for (.{
        interfaces.HTMLElement,
        interfaces.Element,
        interfaces.HTMLBodyElement,
        interfaces.HTMLMediaElement,
        interfaces.SVGAnimationElement,
    }) |Interface| {
        for (Interface.Meta.properties) |property| {
            const name: []const u8 = property[0];
            if (name.len > 2 and std.mem.startsWith(u8, name, "on")) names = names ++ .{name};
        }
    }
    break :blk names;
};

test "every event handler's name is left alone, whichever interface has it: setAttribute asks Trusted Types about each" {
    var page: Page = undefined;
    try page.open(testing.allocator);
    defer page.close();
    const element = try page.add(page.html, html_namespace, "div");
    var written: usize = 0;
    for (handler_names) |name| {
        // The data is any element's: "attribute is the name of an event handler content attribute".
        try testing.expect(dom.trusted_types.dataForAttribute(html_namespace, "div", name, null) != null);
        if (!writes(element, name, "v")) continue;
        std.debug.print("setAttribute(\"{s}\") is written with Trusted Types not asked\n", .{name});
        written += 1;
    }
    try testing.expect(handler_names.len > 100);
    try testing.expectEqual(@as(usize, 0), written);
}

test "a name that is no attribute's, or has a letter to lowercase, is left alone" {
    var page: Page = undefined;
    try page.open(testing.allocator);
    defer page.close();
    const element = try page.add(page.html, html_namespace, "p");
    for ([_][]const u8{ "", " ", "a b", "a=", "=a", "a/", "a>", "a\x00", "ID", "data-X" }) |name| {
        try testing.expect(!writes(element, name, "v"));
    }
    try testing.expectEqual(@as(usize, 0), dom.element_attributes.count(element));
    var upper: Text = .of("ID");
    try testing.expectError(error.AskGeneric, Element.direct_removeAttribute(base(element), &upper.text));
    // No attribute of the name: nothing to remove, and nothing to ask.
    const before = page.version();
    var none: Text = .of("data-none");
    try Element.direct_removeAttribute(base(element), &none.text);
    try testing.expectEqual(before, page.version());
}

test "an ID a direct writer gives is found, and the one it had is not" {
    var page: Page = undefined;
    try page.open(testing.allocator);
    defer page.close();
    const element = try page.add(page.html, html_namespace, "p");
    const other = try page.add(page.html, html_namespace, "p");
    const find = struct {
        fn find(document: Node, id: []const u8) !?Node {
            return interfaces.Document.call_getElementById(document, runtime.DOMString.initInterned(id));
        }
    }.find;
    var one: Text = .of("one");
    var two: Text = .of("two");
    try Element.direct_set_id(base(other), &one.text);
    try testing.expectEqual(@as(?Node, other), try find(page.document, "one"));
    // Two with one ID: the first in tree order.
    try Element.direct_set_id(base(element), &one.text);
    try testing.expectEqual(@as(?Node, element), try find(page.document, "one"));
    try Element.direct_set_id(base(element), &two.text);
    try testing.expectEqual(@as(?Node, other), try find(page.document, "one"));
    try testing.expectEqual(@as(?Node, element), try find(page.document, "two"));
    var name: Text = .of("id");
    try Element.direct_removeAttribute(base(element), &name.text);
    try testing.expectEqual(@as(?Node, null), try find(page.document, "two"));
}

test "a write there is no memory for is left alone, with nothing done, whichever allocation fails" {
    var failing: testing.FailingAllocator = .init(testing.allocator, .{});
    var page: Page = undefined;
    try page.open(failing.allocator());
    defer page.close();
    const source = try page.add(page.html, html_namespace, "p");
    try testing.expect(writes(source, "class", "a"));
    try testing.expect(writes(source, "data-kept", "k"));
    var refused: usize = 0;
    // Of an element with a list of its own that is full, one that shares its list, and one with none.
    for (0..3) |which| {
        var fails: usize = 0;
        while (true) : (fails += 1) {
            const element = switch (which) {
                0 => try page.add(page.html, html_namespace, "p"),
                1 => copy: {
                    const copy = try interfaces.Node.call_cloneNode(source, .notPassed());
                    _ = try interfaces.Node.call_appendChild(page.html, copy);
                    break :copy copy;
                },
                else => try page.add(page.html, html_namespace, "p"),
            };
            if (which == 0) try testing.expect(writes(element, "title", "t"));
            const count = dom.element_attributes.count(element);
            const before = page.version();
            var buffers: [2][24]u8 = undefined;
            // A name and a value no table has yet.
            const name = try std.fmt.bufPrint(&buffers[0], "data-{d}-{d}", .{ which, fails });
            const value = try std.fmt.bufPrint(&buffers[1], "value {d} {d}", .{ which, fails });
            failing.fail_index = failing.alloc_index + fails;
            failing.has_induced_failure = false;
            const wrote = writes(element, name, value);
            const failed = failing.has_induced_failure;
            failing.fail_index = std.math.maxInt(usize);
            if (!wrote) {
                refused += 1;
                try testing.expect(failed);
                try testing.expectEqual(count, dom.element_attributes.count(element));
                try testing.expectEqual(before, page.version());
                // The generic call, with memory again.
                try Element.call_setAttribute(element, runtime.DOMString.initInterned(name), .{ .domstring = runtime.DOMString.initInterned(value) });
            }
            try testing.expectEqualStrings(value, dom.element_attributes.at(element, count).?.value);
            if (which == 1) try testing.expectEqualStrings("k", dom.element_attributes.at(source, 1).?.value);
            if (!failed) break;
        }
    }
    try testing.expect(refused >= 6);
}
