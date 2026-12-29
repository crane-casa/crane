//! HTML `document.title`: the title element is found in a tree of any depth and shape, and its text is written (lane
//! ins653). The walk for it called itself for each child: a page whose script makes a deep tree and has no title element
//! ended in a stack overflow at the first read of `document.title`.

const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const dom = @import("dom");
const small_stack = @import("small_stack.zig");

const Node = *runtime.Instance;
const NodeBase = dom.NodeBase;

const html_namespace = "http://www.w3.org/1999/xhtml";
const svg_namespace = "http://www.w3.org/2000/svg";

fn str(text: []const u8) runtime.DOMString {
    return runtime.DOMString.initInterned(text);
}

fn base(node: Node) *NodeBase {
    return dom.instance_bridge.getNodeBase(node).?;
}

const Page = struct {
    scope: runtime.BrowserScope,
    ctx: runtime.ContextData,
    document: Node = undefined,

    fn open(self: *Page, allocator: std.mem.Allocator) !void {
        interfaces.process_hooks.startHooksForTest();
        self.* = .{ .scope = runtime.BrowserScope.init(allocator), .ctx = try runtime.ContextData.init(allocator, .{}) };
        self.ctx.browser_scope = &self.scope;
        self.document = try interfaces.Document.init(allocator, &self.ctx);
        try dom.document_internals.setContentType(self.document, "text/html");
        try dom.document_internals.setDocumentType(self.document, .html);
    }

    fn close(self: *Page) void {
        interfaces.Document.deinit(self.document);
        dom.teardown_sweeps.runAll(&self.scope);
        self.scope.deinit();
        self.ctx.deinit();
    }

    /// A new element, the last child of `parent` (the document for null).
    fn add(self: *Page, parent: ?Node, namespace: []const u8, name: []const u8) !Node {
        const node = try interfaces.Document.call_createElementNS(self.document, str(namespace), str(name), .notPassed());
        _ = try interfaces.Node.call_appendChild(parent orelse self.document, node);
        return node;
    }

    fn expectTitle(self: *Page, wanted: []const u8) !void {
        var title = try interfaces.Document.get_title(self.document);
        defer title.deinit(testing.allocator);
        try testing.expectEqualStrings(wanted, title.asSlice());
    }

    fn set(self: *Page, title: []const u8) !void {
        try interfaces.Document.set_title(self.document, str(title));
    }
};

fn titleOfADeepTree() !void {
    var page: Page = undefined;
    try page.open(testing.allocator);
    defer page.close();
    const html = try page.add(null, html_namespace, "html");
    const head = try page.add(html, html_namespace, "head");
    const body = try page.add(html, html_namespace, "body");
    // A chain, its copy linked under its bottom, and again.
    const top = try page.add(body, html_namespace, "div");
    var bottom = base(top);
    var depth: usize = 1;
    while (depth < small_stack.deep) : (depth *= 2) {
        const copy = try interfaces.Node.call_cloneNode(top, .passed(true));
        _ = try interfaces.Node.call_appendChild(bottom.instance(), copy);
        while (bottom.firstChild()) |child| bottom = child;
    }
    try page.expectTitle("");
    // At the bottom of it, and then in the head, which is before it in tree order.
    const deep = try page.add(bottom.instance(), html_namespace, "title");
    try page.set("deep");
    try testing.expectEqual(@as(?*NodeBase, null), base(head).firstChild());
    try page.expectTitle("deep");
    _ = try page.add(head, html_namespace, "title");
    try page.expectTitle("");
    try page.set("head");
    try page.expectTitle("head");
    try testing.expectEqualStrings("deep", dom.character_data.Data.ofLeaf(base(deep).firstChild().?).getData());
}

test "the title element is looked for in a tree deeper than the stack is long" {
    try small_stack.on(titleOfADeepTree);
}

test "the title element is the first title in tree order that is an HTML one, and the setter makes one in the head" {
    var page: Page = undefined;
    try page.open(testing.allocator);
    defer page.close();
    // No document element: nothing to read or to write.
    try page.expectTitle("");
    try page.set("lost");
    const html = try page.add(null, html_namespace, "html");
    // An html element with no head: "if the title element is null and the head element is null, then return".
    try page.set("lost");
    try testing.expectEqual(@as(?*NodeBase, null), base(html).firstChild());
    const body = try page.add(html, html_namespace, "body");
    const svg = try page.add(body, svg_namespace, "svg");
    _ = try interfaces.Node.set_textContent(try page.add(svg, svg_namespace, "title"), str("an SVG title is none"));
    try page.expectTitle("");
    const head = try page.add(html, html_namespace, "head");
    try page.set(" made   in\tthe head ");
    try testing.expect(base(head).firstChild() != null);
    try page.expectTitle("made in the head");
    // One before it in tree order takes its place.
    const first = try page.add(body, html_namespace, "title");
    try page.set("first");
    try page.expectTitle("first");
    _ = try interfaces.Node.call_removeChild(body, first);
    dom.node_creation.destroyUninserted(first);
    try page.expectTitle("made in the head");
    // Written again and again, into a Text nobody holds.
    for ([_][]const u8{ "a", "bb", "", "ccc" }) |title| {
        try page.set(title);
        try page.expectTitle(title);
    }
}

test "an SVG document's title is its root's first title child, made when there is none" {
    var page: Page = undefined;
    try page.open(testing.allocator);
    defer page.close();
    const svg = try page.add(null, svg_namespace, "svg");
    const group = try page.add(svg, svg_namespace, "g");
    try interfaces.Node.set_textContent(try page.add(group, svg_namespace, "title"), str("the group's"));
    try page.expectTitle("");
    try page.set("the root's");
    try page.expectTitle("the root's");
    // "Insert element as the first child of the document element."
    try testing.expect(base(svg).firstChild().? != base(group));
}
