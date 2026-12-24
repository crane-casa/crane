//! ins653 round 2, D8 (GitHub #653): insert steps 7.7.1-7.7.2 and remove steps 12 and 14.1 ask an
//! element's own flags (NodeBase.ElementBits) before any custom element lookup.
//!
//! - An "uncustomized" element - no valid custom element name and no is value - has no definition
//!   in any registry, so a connected insertion looks up none for it: no registry, no element data.
//! - An element a definition can name ("undefined") is still tried for an upgrade, once.
//! - A scoped registry still remembers the document of every element that names it, uncustomized or
//!   not (step 7.7.1's scoped document set).
//! - A custom element, and no other, gets its connectedCallback and disconnectedCallback.
//! - "Clone a single node" asks the same flags: the copy of an uncustomized element reads no is
//!   value, and an element that names its document's registry takes the copy's document's once.

const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const webidl = @import("webidl");
const dom = @import("dom");

const Node = *runtime.Instance;
const custom_elements = dom.custom_elements;

fn str(text: []const u8) runtime.DOMString {
    return runtime.DOMString.initInterned(text);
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
        self.html = try self.element("html");
        _ = try interfaces.Node.call_appendChild(self.document, self.html);
    }

    fn close(self: *Page) void {
        interfaces.Document.deinit(self.document);
        dom.teardown_sweeps.runAll(&self.scope);
        self.scope.deinit();
        self.ctx.deinit();
    }

    fn element(self: *Page, name: []const u8) !Node {
        return interfaces.Document.call_createElement(self.document, str(name), .notPassed());
    }

    /// `outer` holding `inner` holding a Text, detached.
    fn nested(self: *Page, outer: []const u8, inner: []const u8) !Node {
        const root = try self.element(outer);
        const child = try self.element(inner);
        _ = try interfaces.Node.call_appendChild(child, try interfaces.Document.call_createTextNode(self.document, str("x")));
        _ = try interfaces.Node.call_appendChild(root, child);
        return root;
    }
};

/// The installed steps with a count on each one the tree algorithms can call.
const Count = struct {
    var element_data: usize = 0;
    var associated: usize = 0;
    var tried: usize = 0;
    var callbacks: [8]custom_elements.CallbackType = undefined;
    var callbacks_len: usize = 0;
    var under: @TypeOf(custom_elements.installedForTest()) = .{};

    fn reset() void {
        element_data = 0;
        associated = 0;
        tried = 0;
        callbacks_len = 0;
    }

    fn get(element: Node) ?custom_elements.ElementData {
        element_data += 1;
        return under.element.?.get(element);
    }
    fn associate(registry: Node, document: Node) anyerror!void {
        associated += 1;
        return under.owner.?.associate_document(registry, document);
    }
    fn tryUpgrade(_: Node) void {
        tried += 1;
    }
    fn enqueue(_: Node, kind: custom_elements.CallbackType, _: custom_elements.CallbackArgs) void {
        if (callbacks_len < callbacks.len) callbacks[callbacks_len] = kind;
        callbacks_len += 1;
    }

    fn install() @TypeOf(custom_elements.overrideForTest(.{})) {
        under = custom_elements.installedForTest();
        var counted = under;
        counted.element.?.get = &get;
        counted.owner.?.associate_document = &associate;
        counted.owner.?.try_upgrade = &tryUpgrade;
        counted.owner.?.enqueue_callback = &enqueue;
        reset();
        return custom_elements.overrideForTest(counted);
    }
};

test "a connected insertion and a removal of elements no definition can name look up nothing for custom elements" {
    var page: Page = undefined;
    try page.open(testing.allocator);
    defer page.close();
    const root = try page.nested("div", "p");
    const counting = Count.install();
    defer counting.restore();

    _ = try interfaces.Node.call_appendChild(page.html, root);
    try testing.expectEqual(@as(usize, 0), Count.element_data);
    try testing.expectEqual(@as(usize, 0), Count.tried);
    _ = try interfaces.Node.call_removeChild(page.html, root);
    try testing.expectEqual(@as(usize, 0), Count.element_data);
    try testing.expectEqual(@as(usize, 0), Count.callbacks_len);
    dom.node_creation.destroyUninserted(root);
}

test "an element a definition can name is tried for an upgrade once per connected insertion, a detached one never" {
    var page: Page = undefined;
    try page.open(testing.allocator);
    defer page.close();
    const registry = try interfaces.CustomElementRegistry.call_constructor(&page.ctx);
    defer runtime.Instance.deinit(registry);
    try interfaces.CustomElementRegistry.call_initialize(registry, page.document);
    const counting = Count.install();
    defer counting.restore();

    const holder = try page.element("div");
    const named = try page.nested("x-outer", "x-inner");
    try custom_elements.setElementRegistry(named, registry);
    try custom_elements.setElementRegistry((try interfaces.Node.get_firstChild(named)).?, registry);
    Count.reset();
    _ = try interfaces.Node.call_appendChild(holder, named);
    try testing.expectEqual(@as(usize, 0), Count.tried);
    _ = try interfaces.Node.call_appendChild(page.html, holder);
    // x-outer and x-inner; never the div.
    try testing.expectEqual(@as(usize, 2), Count.tried);
}

test "a scoped registry remembers the document of an inserted element no definition can name" {
    var page: Page = undefined;
    try page.open(testing.allocator);
    defer page.close();
    const registry = try interfaces.CustomElementRegistry.call_constructor(&page.ctx);
    defer runtime.Instance.deinit(registry);
    const div = try page.element("div");
    try custom_elements.setElementRegistry(div, registry);
    const counting = Count.install();
    defer counting.restore();

    _ = try interfaces.Node.call_appendChild(page.html, div);
    try testing.expectEqual(@as(usize, 1), Count.associated);
    // Remembered, and not tried: no definition can name a div.
    try testing.expectEqual(@as(usize, 0), Count.tried);
}

test "a custom element, and no other, gets connected and disconnected reactions" {
    var page: Page = undefined;
    try page.open(testing.allocator);
    defer page.close();
    const root = try page.nested("div", "x-a");
    const custom = (try interfaces.Node.get_firstChild(root)).?;
    custom_elements.setState(custom, .custom);
    const counting = Count.install();
    defer counting.restore();

    _ = try interfaces.Node.call_appendChild(page.html, root);
    _ = try interfaces.Node.call_removeChild(page.html, root);
    try testing.expectEqualSlices(custom_elements.CallbackType, &.{ .connected, .disconnected }, Count.callbacks[0..Count.callbacks_len]);
    dom.node_creation.destroyUninserted(root);
}

test "a clone of elements no definition can name reads no custom element data, and keeps a scoped registry" {
    var page: Page = undefined;
    try page.open(testing.allocator);
    defer page.close();
    const registry = try interfaces.CustomElementRegistry.call_constructor(&page.ctx);
    defer runtime.Instance.deinit(registry);
    const root = try page.nested("div", "p");
    const scoped = try page.element("span");
    try custom_elements.setElementRegistry(scoped, registry);
    _ = try interfaces.Node.call_appendChild(root, scoped);
    const named = try page.element("x-a");
    _ = try interfaces.Node.call_appendChild(root, named);
    _ = try interfaces.Node.call_appendChild(root, try page.element("x-nobodys"));
    try dom.element_name.noteDefined(runtime.BrowserScope.ofInstance(root), "x-a");
    const counting = Count.install();
    defer counting.restore();

    const copy = try interfaces.Node.call_cloneNode(root, webidl.Opt(bool){ .was_passed = true, .value = true });
    // x-a's alone: its is value (none here) is copied.
    try testing.expectEqual(@as(usize, 1), Count.element_data);
    const p_copy = (try interfaces.Node.get_firstChild(copy)).?;
    const scoped_copy = (try interfaces.Node.get_nextSibling(p_copy)).?;
    try testing.expectEqual(@as(?Node, null), try interfaces.Element.get_customElementRegistry(p_copy));
    try testing.expectEqual(@as(?Node, registry), try interfaces.Element.get_customElementRegistry(scoped_copy));
    dom.node_creation.destroyUninserted(copy);
    dom.node_creation.destroyUninserted(root);
}
