//! Lane sel667 (GitHub #672, [ruling sel667-1] B1a): a tree walk reads an
//! element's data from its NodeBase by the fixed distance its owners
//! install (dom.element_data.ofNode) - no hook call, no slab stamp, no
//! ancestry lookup, no live bit - and every read is the checked hook's
//! (dom.element_data.of): the same ElementData, the same qualified name
//! record, the same Browser scope. On every kind of element: HTML, SVG and
//! MathML, an autonomous custom element, an element in an unknown namespace
//! with an upper-case name, an element in a shadow tree, an element adopted
//! into another document, a template's content, and an element in no tree -
//! before and after its attribute list grows and moves. Debug builds check
//! the same equality inside every ofNode read.
const std = @import("std");
const dom = @import("dom");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const testing = std.testing;

const html_ns = "http://www.w3.org/1999/xhtml";
const svg_ns = "http://www.w3.org/2000/svg";
const mathml_ns = "http://www.w3.org/1998/Math/MathML";

fn str(value: []const u8) runtime.DOMString {
    return runtime.DOMString.initInterned(value);
}

const Fixture = struct {
    ctx: runtime.ContextData,
    document: *runtime.Instance,
    other: *runtime.Instance,
    shadow: *runtime.Instance = undefined,
    loose: *runtime.Instance = undefined,
    elements: std.ArrayList(*runtime.Instance) = .empty,

    fn init(self: *Fixture) !void {
        interfaces.process_hooks.startHooksForTest();
        runtime.initializeRuntime(testing.allocator);
        self.ctx = try runtime.ContextData.init(testing.allocator, .{});
        self.elements = .empty;
        self.document = try interfaces.Document.init(testing.allocator, &self.ctx);
        try dom.document_internals.setContentType(self.document, "text/html");
        try dom.document_internals.setDocumentType(self.document, .html);
        self.other = try interfaces.Document.init(testing.allocator, &self.ctx);
        try dom.document_internals.setContentType(self.other, "text/html");
        try dom.document_internals.setDocumentType(self.other, .html);
        try self.build();
    }

    fn deinit(self: *Fixture) void {
        self.elements.deinit(testing.allocator);
        dom.node_creation.destroyUninserted(self.loose);
        interfaces.ShadowRoot.deinit(self.shadow);
        interfaces.Document.deinit(self.other);
        interfaces.Document.deinit(self.document);
        self.ctx.deinit();
        runtime.deinitializeRuntime();
    }

    fn make(self: *Fixture, ns: []const u8, tag: []const u8, class: ?[]const u8) !*runtime.Instance {
        const element = try interfaces.Document.call_createElementNS(self.document, str(ns), str(tag), .notPassed());
        errdefer dom.node_creation.destroyUninserted(element);
        if (class) |value| try interfaces.Element.call_setAttribute(element, str("class"), .{ .domstring = str(value) });
        try self.elements.append(testing.allocator, element);
        return element;
    }

    fn add(self: *Fixture, parent: *runtime.Instance, ns: []const u8, tag: []const u8, class: ?[]const u8) !*runtime.Instance {
        const element = try self.make(ns, tag, class);
        _ = try interfaces.Node.call_appendChild(parent, element);
        return element;
    }

    fn build(self: *Fixture) !void {
        const root = try self.add(self.document, html_ns, "html", null);
        const body = try self.add(root, html_ns, "body", "page");
        const list = try self.add(body, html_ns, "ul", "items");
        for (0..3) |i| {
            const li = try self.add(list, html_ns, "li", if (i == 1) "item odd" else "item");
            _ = try self.add(li, html_ns, "span", "leaf");
        }
        _ = try self.add(body, html_ns, "input", null);
        _ = try self.add(body, html_ns, "x-widget", "custom");
        _ = try self.add(body, "urn:x-sel667", "Foo", "unknown");
        const svg = try self.add(body, svg_ns, "svg", "pic");
        _ = try self.add(svg, svg_ns, "foreignObject", null);
        _ = try self.add(svg, svg_ns, "circle", "dot");
        const math = try self.add(body, mathml_ns, "math", null);
        _ = try self.add(math, mathml_ns, "mi", null);
        // A template's content: its own inert document.
        const template = try self.add(body, html_ns, "template", null);
        const content = try interfaces.HTMLTemplateElement.get_content(template);
        _ = try self.add(content, html_ns, "p", "inert");
        // A shadow tree.
        const host = try self.add(body, html_ns, "div", "host");
        self.shadow = try interfaces.Element.call_attachShadow(host, .{ .mode = ._open_ });
        try dom.node_document.set(self.shadow, self.document);
        const section = try self.add(self.shadow, html_ns, "section", "inner");
        _ = try self.add(section, html_ns, "span", "leaf");
        // Adopted into another document.
        const moved = try self.add(body, html_ns, "article", "moved");
        _ = try self.add(moved, html_ns, "em", null);
        const other_root = try interfaces.Document.call_createElementNS(self.other, str(html_ns), str("html"), .notPassed());
        _ = try interfaces.Node.call_appendChild(self.other, other_root);
        _ = try interfaces.Node.call_appendChild(other_root, moved);
        // In no tree.
        self.loose = try self.make(html_ns, "div", "loose");
        _ = try self.add(self.loose, html_ns, "span", "leaf");
    }
};

/// `ofNode(node)` is `of(element)`: the same data, name record and scope.
fn expectSameView(element: *runtime.Instance) !void {
    const node = dom.instance_bridge.getNodeBase(element) orelse return error.NoNodeBase;
    const checked = dom.element_data.of(element) orelse return error.NoElementData;
    const direct = dom.element_data.ofNode(node) orelse {
        std.debug.print("ofNode answered null for <{s}>\n", .{checked.localName()});
        return error.NoDirectView;
    };
    testing.expect(direct.data == checked.data) catch |err| {
        std.debug.print("ofNode's data for <{s}> is not the hook's\n", .{checked.localName()});
        return err;
    };
    try testing.expect(direct.name == checked.name);
    try testing.expect(direct.scope == checked.scope);
    try testing.expectEqualStrings(checked.classValue(), direct.classValue());
}

test "ofNode reads every element's data as the checked hook does" {
    var f: Fixture = undefined;
    try f.init();
    defer f.deinit();
    for (f.elements.items) |element| try expectSameView(element);
}

test "ofNode follows an element's attribute list as it grows and moves" {
    var f: Fixture = undefined;
    try f.init();
    defer f.deinit();
    for (f.elements.items, 0..) |element, i| {
        // Enough attributes that the list is reallocated (1 -> 4 -> 8 -> 16).
        for (0..12) |k| {
            var name: [16]u8 = undefined;
            const n = try std.fmt.bufPrint(&name, "data-k{d}", .{k});
            try interfaces.Element.call_setAttribute(element, str(n), .{ .domstring = str("v") });
        }
        try interfaces.Element.call_setAttribute(element, str("class"), .{ .domstring = str(if (i % 2 == 0) "a b" else "c") });
        try expectSameView(element);
        const node = dom.instance_bridge.getNodeBase(element).?;
        try testing.expectEqualStrings(if (i % 2 == 0) "a b" else "c", dom.element_data.ofNode(node).?.classValue());
    }
}

test "ofNode answers null for a node that is no element" {
    var f: Fixture = undefined;
    try f.init();
    defer f.deinit();
    const text = try interfaces.Document.call_createTextNode(f.document, str("t"));
    _ = try interfaces.Node.call_appendChild(f.elements.items[1], text);
    try testing.expect(dom.element_data.ofNode(dom.instance_bridge.getNodeBase(text).?) == null);
    try testing.expect(dom.element_data.ofNode(dom.instance_bridge.getNodeBase(f.document).?) == null);
    try testing.expect(dom.element_data.ofNode(dom.instance_bridge.getNodeBase(f.shadow).?) == null);
}
