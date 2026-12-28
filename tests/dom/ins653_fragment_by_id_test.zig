//! DOM 4.2.4 `getElementById` of a DocumentFragment. A plain fragment keeps no map of its IDs (dom.tree_ordered_map: a
//! document and a shadow root do), so the answer is a walk of its descendants in tree order, however deep a page's script
//! made it. The walk called itself for each child, and ended the process in a stack overflow (GitHub #795).

const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const dom = @import("dom");
const small_stack = @import("small_stack.zig");

const Node = *runtime.Instance;
const NodeBase = dom.NodeBase;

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
    /// The fragment asked, whose nodes go with it.
    fragment: Node = undefined,

    fn open(self: *Page, allocator: std.mem.Allocator) !void {
        interfaces.process_hooks.startHooksForTest();
        self.* = .{ .scope = runtime.BrowserScope.init(allocator), .ctx = try runtime.ContextData.init(allocator, .{}) };
        self.ctx.browser_scope = &self.scope;
        self.document = try interfaces.Document.init(allocator, &self.ctx);
        self.fragment = try interfaces.Document.call_createDocumentFragment(self.document);
    }

    fn close(self: *Page) void {
        dom.node_creation.destroyUninserted(self.fragment);
        interfaces.Document.deinit(self.document);
        dom.teardown_sweeps.runAll(&self.scope);
        self.scope.deinit();
        self.ctx.deinit();
    }

    /// A new element with the ID `id`, or none for "", the last child of `parent`.
    fn add(self: *Page, parent: Node, id: []const u8) !Node {
        const node = try interfaces.Document.call_createElement(self.document, str("div"), .notPassed());
        if (id.len != 0) try interfaces.Element.set_id(node, str(id));
        _ = try interfaces.Node.call_appendChild(parent, node);
        return node;
    }

    fn expectFound(self: *Page, id: []const u8, wanted: ?Node) !void {
        try testing.expectEqual(wanted, try interfaces.DocumentFragment.call_getElementById(self.fragment, str(id)));
    }
};

fn foundInADeepFragment() !void {
    var page: Page = undefined;
    try page.open(testing.allocator);
    defer page.close();
    // A chain, its copy linked under its bottom, and again.
    const top = try page.add(page.fragment, "");
    var bottom = base(top);
    var depth: usize = 1;
    while (depth < small_stack.deep) : (depth *= 2) {
        const copy = try interfaces.Node.call_cloneNode(top, .passed(true));
        _ = try interfaces.Node.call_appendChild(bottom.instance(), copy);
        while (bottom.firstChild()) |child| bottom = child;
    }
    try page.expectFound("deep", null);
    const deep = try page.add(bottom.instance(), "deep");
    try page.expectFound("deep", deep);
    try page.expectFound("none", null);
}

test "an element is found, and one that is not there is not, in a fragment deeper than the stack is long" {
    try small_stack.on(foundInADeepFragment);
}

test "the first in tree order is found, among nodes of every kind and only under the fragment" {
    var page: Page = undefined;
    try page.open(testing.allocator);
    defer page.close();
    try page.expectFound("a", null);
    _ = try interfaces.Node.call_appendChild(page.fragment, try interfaces.Document.call_createTextNode(page.document, str("a")));
    _ = try interfaces.Node.call_appendChild(page.fragment, try interfaces.Document.call_createComment(page.document, str("a")));
    try page.expectFound("a", null);
    const section = try page.add(page.fragment, "section");
    const inner = try page.add(section, "a");
    const last = try page.add(page.fragment, "a");
    try page.expectFound("a", inner);
    try page.expectFound("section", section);
    try page.expectFound("A", null);
    try page.expectFound("", null);
    try interfaces.Element.set_id(inner, str("b"));
    try page.expectFound("a", last);
    try page.expectFound("b", inner);
    // One that left the fragment is not found in it.
    _ = try interfaces.Node.call_removeChild(page.fragment, last);
    defer dom.node_creation.destroyUninserted(last);
    try page.expectFound("a", null);
}
