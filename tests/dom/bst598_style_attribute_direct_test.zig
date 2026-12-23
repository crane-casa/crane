//! Lane bst598 (GitHub #766): setAttribute('style', ...) from script is the direct writer's where nobody is told of it, as a
//! class or a data-* name is (src/webidl/impls/Element.zig `tellsNobody`; lane ins653, GitHub #653): its steps are that the
//! element's declarations are parsed again when they are read, and that a style may have moved. A value that CSSOM left for
//! its first reader is the generic call's, and so is a page's whose policy has a say in style attributes
//! (tests/html/bst598_first_write_test.zig).

const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const dom = @import("dom");

const Node = *runtime.Instance;
const Element = interfaces.Element;

const Page = struct {
    scope: runtime.BrowserScope,
    ctx: runtime.ContextData,
    document: Node = undefined,

    fn open(self: *Page) !void {
        interfaces.process_hooks.startHooksForTest();
        self.* = .{ .scope = runtime.BrowserScope.init(testing.allocator), .ctx = try runtime.ContextData.init(testing.allocator, .{}) };
        self.ctx.browser_scope = &self.scope;
        self.document = try interfaces.Document.init(testing.allocator, &self.ctx);
        try dom.document_internals.setContentType(self.document, "text/html");
        try dom.document_internals.setDocumentType(self.document, .html);
    }

    fn close(self: *Page) void {
        interfaces.Document.deinit(self.document);
        dom.teardown_sweeps.runAll(&self.scope);
        self.scope.deinit();
        self.ctx.deinit();
    }

    fn element(self: *Page, namespace: []const u8, name: []const u8) !Node {
        return interfaces.Document.call_createElementNS(self.document, runtime.DOMString.initInterned(namespace), runtime.DOMString.initInterned(name), .notPassed());
    }
};

const Text = dom.CallText.Kept(64);

fn base(node: Node) *dom.NodeBase {
    return dom.instance_bridge.getNodeBase(node).?;
}

/// `element.setAttribute('style', value)` by the direct writer: whether it wrote.
fn writes(element: Node, value: []const u8) bool {
    var of_name: Text = .of("style");
    var of_value: Text = .of(value);
    Element.direct_setAttribute(base(element), &of_name.text, &of_value.text) catch return false;
    return true;
}

fn expectDeclares(element: Node, name: []const u8, expected: ?[]const u8) !void {
    const value = try dom.style.inline_style.inlineValue(element, name, testing.allocator);
    defer if (value) |v| testing.allocator.free(v);
    if (expected) |text| try testing.expectEqualStrings(text, value orelse return error.NotDeclared) else try testing.expect(value == null);
}

test "bst598 style attribute: script's write of it is a direct one, and its declarations follow" {
    var page: Page = undefined;
    try page.open();
    defer page.close();
    for ([_][2][]const u8{ .{ "http://www.w3.org/1999/xhtml", "div" }, .{ "http://www.w3.org/2000/svg", "g" }, .{ "http://www.w3.org/1998/Math/MathML", "mi" } }) |of| {
        const element = try page.element(of[0], of[1]);
        defer dom.refcount.releaseCreatorReference(base(element));
        errdefer std.debug.print("<{s}>\n", .{of[1]});
        // Appended, with no declarations asked for before; changed, once they were; and to one that is no declaration.
        try testing.expect(writes(element, "color: red; left: 1px"));
        try expectDeclares(element, "color", "red");
        try testing.expect(writes(element, "left: 2px !important"));
        try expectDeclares(element, "color", null);
        try expectDeclares(element, "left", "2px");
        try testing.expect(writes(element, "red"));
        try expectDeclares(element, "left", null);
        try testing.expect(writes(element, "top: 3px"));
        try expectDeclares(element, "top", "3px");
        var name: Text = .of("style");
        try Element.direct_removeAttribute(base(element), &name.text);
        try expectDeclares(element, "top", null);
        try testing.expectEqual(@as(usize, 0), dom.element_attributes.count(element));
        // CSSOM's own write, whose text nobody has read: the steps of the next change are given it, which the generic call has made.
        try dom.style.inline_style.setProperty(element, "color", "blue", "");
        try testing.expect(!writes(element, "left: 4px"));
        try testing.expectError(error.AskGeneric, Element.direct_removeAttribute(base(element), &name.text));
        try expectDeclares(element, "color", "blue");
        try testing.expectEqualStrings("color: blue;", dom.element_attributes.at(element, 0).?.value);
        try testing.expect(writes(element, "left: 4px"));
        try expectDeclares(element, "color", null);
        try expectDeclares(element, "left", "4px");
    }
}

test "bst598 style attribute: an element of no styled namespace has no declarations, and its attribute is the generic call's" {
    var page: Page = undefined;
    try page.open();
    defer page.close();
    const element = try page.element("urn:other", "div");
    defer dom.refcount.releaseCreatorReference(base(element));
    try testing.expect(!writes(element, "color: red"));
    try testing.expectEqual(@as(usize, 0), dom.element_attributes.count(element));
}
