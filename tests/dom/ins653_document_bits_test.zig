//! ins653 D6 (GitHub #653, [rulings ins653-8, -9]): a document's three sticky bits - a mutation
//! observer was registered on one of its nodes, a live range or a NodeIterator was registered with
//! it - which the tree mutation algorithms read through a node's own document word before any
//! walk of observers, ranges or iterators.
//!
//! - The designations bit ([ruling ins653-16]) is set when a pointer state or the focused area
//!   first names an element (dom.pointer_states.set, dom.focused_area.set); the pointer-state and
//!   focus removing steps ask it, and a focused or hovered element removed still has its steps run.
//! - The top-layer bit ([ruling ins653-10]) is set when the document's top-layer state is first made,
//!   what an element entering its top layer makes first, and the fullscreen removing steps ask it.
//! - Each bit is set by the first registration, through the one place every registration passes
//!   (NodeBase.appendRegisteredObserver, document_internals.registerRange/registerNodeIterator),
//!   a transient registration included, and is never cleared.
//! - Adoption carries the old document's bits to the new one.
//! - With the bit clear no observer is asked for; set, the observers are found as before.

const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const dom = @import("dom");

const Node = *runtime.Instance;
const NodeBase = dom.NodeBase;
const RegisteredObserver = dom.node_base.RegisteredObserverType;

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
        self.document = try newDocument(self);
        self.html = try interfaces.Document.call_createElement(self.document, str("html"), .notPassed());
        _ = try interfaces.Node.call_appendChild(self.document, self.html);
    }

    fn close(self: *Page) void {
        interfaces.Document.deinit(self.document);
        dom.teardown_sweeps.runAll(&self.scope);
        self.scope.deinit();
        self.ctx.deinit();
    }

    fn element(self: *Page, document: Node, name: []const u8) !Node {
        _ = self;
        return interfaces.Document.call_createElement(document, str(name), .notPassed());
    }
};

fn newDocument(page: *Page) !Node {
    const document = try interfaces.Document.init(testing.allocator, &page.ctx);
    try dom.document_internals.setContentType(document, "text/html");
    try dom.document_internals.setDocumentType(document, .html);
    return document;
}

fn base(node: Node) *NodeBase {
    return dom.instance_bridge.getNodeBase(node).?;
}

fn bits(document: Node) NodeBase.DocumentBits {
    return base(document).documentBits().*;
}

/// An observer, never dereferenced: a registration names its observer by address only.
var observer_slot: u64 = 0;

fn registration(options: RegisteredObserver.Options) RegisteredObserver {
    return RegisteredObserver.initFromPtr(@ptrCast(&observer_slot), options);
}

test "each document bit is set by its first registration and never cleared" {
    var page: Page = undefined;
    try page.open(testing.allocator);
    defer page.close();
    const fresh = bits(page.document);
    try testing.expect(!fresh.mutation_observers_seen and !fresh.live_ranges_seen and !fresh.node_iterators_seen);

    // A registered observer: set by the registration, kept after it goes.
    const div = try page.element(page.document, "div");
    _ = try interfaces.Node.call_appendChild(page.html, div);
    const registered = try base(div).appendRegisteredObserver(registration(.{ .child_list = true }));
    try testing.expect(bits(page.document).mutation_observers_seen);
    base(div).removeRegisteredObserver(registered);
    try testing.expect(bits(page.document).mutation_observers_seen);
    try testing.expect(!bits(page.document).live_ranges_seen and !bits(page.document).node_iterators_seen);

    // A live range: set when it registers, kept after it goes.
    const range = try interfaces.Document.call_createRange(page.document);
    try testing.expect(bits(page.document).live_ranges_seen);
    runtime.Instance.deinit(range);
    try testing.expect(bits(page.document).live_ranges_seen);

    // A NodeIterator: likewise.
    const iterator = try interfaces.Document.call_createNodeIterator(page.document, page.html, .notPassed(), .notPassed());
    try testing.expect(bits(page.document).node_iterators_seen);
    runtime.Instance.deinit(iterator);
    try testing.expect(bits(page.document).node_iterators_seen);
}

test "a transient registration sets its node document's bit" {
    var page: Page = undefined;
    try page.open(testing.allocator);
    defer page.close();
    const other = try newDocument(&page);
    defer interfaces.Document.deinit(other);
    const node = try page.element(other, "p");
    try testing.expect(!bits(other).mutation_observers_seen);
    // DOM remove step 15's copy, as createTransientObserversForRemovedNode makes it.
    var transient = registration(.{ .child_list = true, .subtree = true });
    transient.transient_source = &observer_slot;
    const registered = try base(node).appendRegisteredObserver(transient);
    try testing.expect(bits(other).mutation_observers_seen);
    try testing.expect(!bits(page.document).mutation_observers_seen);
    base(node).removeRegisteredObserver(registered);
    dom.node_creation.destroyUninserted(node);
}

test "adoption carries the old document's bits to the new one" {
    var page: Page = undefined;
    try page.open(testing.allocator);
    defer page.close();
    const div = try page.element(page.document, "div");
    _ = try interfaces.Node.call_appendChild(page.html, div);
    const child = try page.element(page.document, "span");
    _ = try interfaces.Node.call_appendChild(div, child);
    const registered = try base(child).appendRegisteredObserver(registration(.{ .child_list = true }));
    const range = try interfaces.Document.call_createRange(page.document);
    defer runtime.Instance.deinit(range);
    const iterator = try interfaces.Document.call_createNodeIterator(page.document, page.html, .notPassed(), .notPassed());
    defer runtime.Instance.deinit(iterator);

    const other = try newDocument(&page);
    defer interfaces.Document.deinit(other);
    const other_html = try page.element(other, "html");
    _ = try interfaces.Node.call_appendChild(other, other_html);
    const before = bits(other);
    try testing.expect(!before.mutation_observers_seen and !before.live_ranges_seen and !before.node_iterators_seen);
    // Appending into the other document adopts the subtree, its registered observer with it.
    _ = try interfaces.Node.call_appendChild(other_html, div);
    const after = bits(other);
    try testing.expect(after.mutation_observers_seen and after.live_ranges_seen and after.node_iterators_seen);
    // The registration still answers a record's question in its new document.
    try testing.expect(dom.mutation_observer_algorithms.hasInterestedObservers(base(child), .child_list, null, null));
    base(child).removeRegisteredObserver(registered);
}

test "the top-layer bit is set when a document's top layer is first used, never cleared, and carried by adoption" {
    // [ruling ins653-10]: every element that enters a top layer (a modal dialog, a popover, a
    // fullscreen element) has its document's top-layer state made first (dom.top_layer.ofDocument
    // with `create`), which sets the bit; the fullscreen removing steps ask it before any lookup.
    var page: Page = undefined;
    try page.open(testing.allocator);
    defer page.close();
    try testing.expect(!bits(page.document).top_layer_seen);
    // A read that makes nothing sets nothing.
    _ = try dom.top_layer.ofDocument(page.document, false);
    try testing.expect(!bits(page.document).top_layer_seen);
    _ = try dom.top_layer.ofDocument(page.document, true);
    try testing.expect(bits(page.document).top_layer_seen);
    _ = try dom.top_layer.ofDocument(page.document, false);
    try testing.expect(bits(page.document).top_layer_seen);

    const div = try page.element(page.document, "div");
    _ = try interfaces.Node.call_appendChild(page.html, div);
    const other = try newDocument(&page);
    defer interfaces.Document.deinit(other);
    const other_html = try page.element(other, "html");
    _ = try interfaces.Node.call_appendChild(other, other_html);
    try testing.expect(!bits(other).top_layer_seen);
    _ = try interfaces.Node.call_appendChild(other_html, div);
    try testing.expect(bits(other).top_layer_seen);
}

test "the designations bit is set when a pointer state or the focused area first names an element, never cleared, and carried by adoption" {
    // [ruling ins653-16]: dom.pointer_states.set and dom.focused_area.set - the one way each
    // designation is made - set it; the pointer-state and focus removing steps ask it first.
    var page: Page = undefined;
    try page.open(testing.allocator);
    defer page.close();
    const div = try page.element(page.document, "div");
    _ = try interfaces.Node.call_appendChild(page.html, div);
    try testing.expect(!bits(page.document).designations_seen);
    // Naming nothing names no element.
    dom.pointer_states.set(page.document, .hovered, null);
    dom.focused_area.set(page.document, null);
    try testing.expect(!bits(page.document).designations_seen);
    dom.pointer_states.set(page.document, .hovered, div);
    try testing.expect(bits(page.document).designations_seen);
    dom.pointer_states.set(page.document, .hovered, null);
    try testing.expect(bits(page.document).designations_seen);

    // The focused area alone sets it in another document.
    const other = try newDocument(&page);
    defer interfaces.Document.deinit(other);
    const other_html = try page.element(other, "html");
    _ = try interfaces.Node.call_appendChild(other, other_html);
    const input = try page.element(other, "input");
    _ = try interfaces.Node.call_appendChild(other_html, input);
    try testing.expect(!bits(other).designations_seen);
    dom.focused_area.set(other, input);
    try testing.expect(bits(other).designations_seen);
    dom.focused_area.set(other, null);
    try testing.expect(bits(other).designations_seen);

    // A third document, never designated, gets the bit with an adopted subtree.
    const third = try newDocument(&page);
    defer interfaces.Document.deinit(third);
    const third_html = try page.element(third, "html");
    _ = try interfaces.Node.call_appendChild(third, third_html);
    try testing.expect(!bits(third).designations_seen);
    _ = try interfaces.Node.call_appendChild(third_html, div);
    try testing.expect(bits(third).designations_seen);
}

test "a focused element removed from a document that only focused still has its focus fixed up" {
    // The bit set by focus alone (no pointer state ever) lets the focus removing steps run.
    var page: Page = undefined;
    try page.open(testing.allocator);
    defer page.close();
    const body = try page.element(page.document, "body");
    _ = try interfaces.Node.call_appendChild(page.html, body);
    const input = try page.element(page.document, "input");
    _ = try interfaces.Node.call_appendChild(body, input);
    dom.focused_area.set(page.document, input);
    try testing.expect(dom.focused_area.get(page.document).?.element == input);
    _ = try interfaces.Node.call_removeChild(body, input);
    // HTML removing step 2: the document's focused area becomes its viewport.
    try testing.expect(dom.focused_area.get(page.document) == null);
    _ = try interfaces.Node.call_appendChild(body, input);
}

test "a hovered element that is removed passes the hover to its parent" {
    var page: Page = undefined;
    try page.open(testing.allocator);
    defer page.close();
    const parent = try page.element(page.document, "section");
    _ = try interfaces.Node.call_appendChild(page.html, parent);
    const child = try page.element(page.document, "span");
    _ = try interfaces.Node.call_appendChild(parent, child);
    dom.pointer_states.set(page.document, .hovered, child);
    try testing.expect(dom.pointer_states.get(page.document, .hovered) == child);
    _ = try interfaces.Node.call_removeChild(parent, child);
    try testing.expect(dom.pointer_states.get(page.document, .hovered) == parent);
    _ = try interfaces.Node.call_appendChild(parent, child);
}

test "a hover in one document carries the bit into the document its element is adopted into" {
    var page: Page = undefined;
    try page.open(testing.allocator);
    defer page.close();
    const other = try newDocument(&page);
    defer interfaces.Document.deinit(other);
    const other_html = try page.element(other, "html");
    _ = try interfaces.Node.call_appendChild(other, other_html);
    const hovered = try page.element(other, "p");
    _ = try interfaces.Node.call_appendChild(other_html, hovered);
    dom.pointer_states.set(other, .hovered, hovered);
    try testing.expect(bits(other).designations_seen);
    try testing.expect(!bits(page.document).designations_seen);
    // Adopted into the page's document (adoptHeld): the bit comes along.
    _ = try interfaces.Node.call_appendChild(page.html, hovered);
    try testing.expect(bits(page.document).designations_seen);
}

test "with the bit clear no observer is asked for, and with it set the observers are found" {
    var page: Page = undefined;
    try page.open(testing.allocator);
    defer page.close();
    const list = try page.element(page.document, "ul");
    _ = try interfaces.Node.call_appendChild(page.html, list);
    const item = try page.element(page.document, "li");
    _ = try interfaces.Node.call_appendChild(list, item);
    try testing.expect(!dom.mutation_observer_algorithms.hasInterestedObservers(base(item), .child_list, null, null));
    // A subtree observer on an ancestor is found for a descendant's record.
    const registered = try base(list).appendRegisteredObserver(registration(.{ .child_list = true, .subtree = true }));
    try testing.expect(dom.mutation_observer_algorithms.hasInterestedObservers(base(item), .child_list, null, null));
    base(list).removeRegisteredObserver(registered);
    try testing.expect(!dom.mutation_observer_algorithms.hasInterestedObservers(base(item), .child_list, null, null));
}
