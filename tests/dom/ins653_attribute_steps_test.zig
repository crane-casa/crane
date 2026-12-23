//! ins653 D16 (GitHub #653; [ruling ins653-27]): the steps of an attribute change are found by the
//! attribute's name id and by the element's type (dom.attribute_change_steps), not by comparing
//! names as strings.
//!
//! - Each static name has exactly the steps the standards give it; a name no static table has
//!   (data-*, a custom one) has none. The three form steps have a bit each: only the third may
//!   wait for a form-associated custom element.
//! - A type's own steps are declared by the type. A div, a span or an a declares none.
//! - A step for an attribute in no namespace is not called for one in a namespace, whatever its
//!   local name; one that takes both (SVG's href) is.
//! - A name made at run time that spells a static one carries the static id, by whatever route.
//! - The steps run in the order they always did, the type's own last: a Debug build compares each
//!   change with the search by name, here and in every other test.
const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const infra = @import("infra");
const dom = @import("dom");

const steps = dom.attribute_change_steps;
const names = dom.attribute_names;
const Node = *runtime.Instance;

fn str(text: []const u8) runtime.DOMString {
    return runtime.DOMString.initInterned(text);
}

fn oneOf(name: []const u8, list: []const []const u8) bool {
    for (list) |item| if (std.mem.eql(u8, item, name)) return true;
    return false;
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
        self.document = try self.newDocument(true);
        self.html = try interfaces.Document.call_createElement(self.document, str("html"), .notPassed());
        _ = try interfaces.Node.call_appendChild(self.document, self.html);
    }

    fn close(self: *Page) void {
        interfaces.Document.deinit(self.document);
        dom.teardown_sweeps.runAll(&self.scope);
        self.scope.deinit();
        self.ctx.deinit();
    }

    fn newDocument(self: *Page, html: bool) !Node {
        const document = try interfaces.Document.init(self.ctx.allocator, &self.ctx);
        try dom.document_internals.setContentType(document, if (html) "text/html" else "application/xml");
        try dom.document_internals.setDocumentType(document, if (html) .html else .xml);
        return document;
    }

    fn add(self: *Page, namespace: []const u8, name: []const u8) !Node {
        const element = try interfaces.Document.call_createElementNS(self.document, str(namespace), str(name), .notPassed());
        _ = try interfaces.Node.call_appendChild(self.html, element);
        return element;
    }
};

fn set(element: Node, name: []const u8, value: []const u8) !void {
    try interfaces.Element.call_setAttribute(element, str(name), .{ .domstring = str(value) });
}

fn setNS(element: Node, namespace: ?[]const u8, name: []const u8, value: []const u8) !void {
    try interfaces.Element.call_setAttributeNS(element, if (namespace) |ns| str(ns) else null, str(name), .{ .domstring = str(value) });
}

/// The name id of `element`'s attribute at `index`.
fn nameId(element: Node, index: usize) !names.NameId {
    const data = dom.element_data.of(element) orelse return error.NoElement;
    return (data.data.storedAt(index) orelse return error.NoAttribute).name;
}

test "each static attribute name has the steps the standards give it, and no other name has any" {
    const reference = [_][]const u8{ "aria-activedescendant", "popovertarget", "aria-controls", "aria-describedby", "aria-details", "aria-errormessage", "aria-flowto", "aria-labelledby", "aria-owns" };
    const resource = [_][]const u8{ "style", "background", "fill", "stroke", "marker", "marker-start", "marker-mid", "marker-end", "clip-path", "mask", "filter", "cursor" };
    var with_steps: usize = 0;
    for (names.names) |name| {
        const id = names.staticLocalId(name).?;
        const own = steps.Key.of(id, names.staticRecord(id)).own();
        errdefer std.debug.print("the steps of \"{s}\": {any}\n", .{ name, own });
        try testing.expectEqual(oneOf(name, &reference), own.references);
        try testing.expectEqual(std.mem.eql(u8, name, "id"), own.id);
        try testing.expectEqual(std.mem.eql(u8, name, "name"), own.name);
        try testing.expectEqual(std.mem.eql(u8, name, "slot"), own.slot);
        try testing.expectEqual(std.mem.startsWith(u8, name, "on"), own.event_handler);
        try testing.expectEqual(std.mem.eql(u8, name, "style"), own.style);
        try testing.expectEqual(std.mem.eql(u8, name, "background"), own.background);
        try testing.expectEqual(oneOf(name, &resource), own.resource);
        // The form steps, one by one ([ruling ins653-27] 2): the first two are a plain input's too.
        try testing.expectEqual(std.mem.eql(u8, name, "form"), own.form_association);
        try testing.expectEqual(oneOf(name, &.{ "form", "id" }), own.form_past_names);
        try testing.expectEqual(oneOf(name, &.{ "form", "id", "disabled" }), own.form_owner);
        if (own.any()) with_steps += 1;
    }
    // Most names have none: class, title, href, src, value, type, role, width ...
    try testing.expect(with_steps > 100 and with_steps < names.names.len / 3);
    // The parser's xlink:href and xml:lang name no step of an attribute in no namespace.
    for (names.static_records[names.names.len..], names.names.len..) |*record, i| {
        const key = steps.Key.of(names.NameId.ofStatic(@intCast(i)), record);
        try testing.expect(key.namespaced);
        try testing.expect(!key.own().any());
    }
    const dynamic: names.QualifiedName = .{ .local_name = "data-id" };
    const unknown = steps.Key.of(@fromBackingInt(1 << 31), &dynamic);
    try testing.expect(!unknown.own().any() and !unknown.namespaced);
    // "id" in a namespace no static table has is still in a namespace.
    const foreign: names.QualifiedName = .{ .namespace_uri = "urn:x", .prefix = "p", .local_name = "id" };
    const key = steps.Key.of(@fromBackingInt(1 << 31), &foreign);
    try testing.expect(key.namespaced and !key.own().any());
}

test "the types with attribute change steps declare them, and the types the tree rows make have none" {
    inline for (.{
        interfaces.HTMLIFrameElement,          interfaces.HTMLFrameElement,    interfaces.HTMLObjectElement,
        interfaces.HTMLEmbedElement,           interfaces.HTMLImageElement,    interfaces.HTMLSourceElement,
        interfaces.HTMLTrackElement,           interfaces.HTMLAudioElement,    interfaces.HTMLVideoElement,
        interfaces.HTMLCanvasElement,          interfaces.HTMLScriptElement,   interfaces.HTMLStyleElement,
        interfaces.HTMLLinkElement,            interfaces.HTMLMetaElement,     interfaces.HTMLBaseElement,
        interfaces.HTMLInputElement,           interfaces.HTMLButtonElement,   interfaces.HTMLSelectElement,
        interfaces.HTMLOptionElement,          interfaces.HTMLOptGroupElement, interfaces.HTMLDialogElement,
        interfaces.HTMLDetailsElement,         interfaces.HTMLSlotElement,     interfaces.SVGFEImageElement,
        interfaces.SVGSetElement,              interfaces.SVGAnimateElement,   interfaces.SVGAnimateMotionElement,
        interfaces.SVGAnimateTransformElement,
    }) |Interface| {
        errdefer std.debug.print("{s} declares no attribute change steps\n", .{@typeName(Interface)});
        const declared: *const dom.node_steps.Steps = @ptrCast(@alignCast(Interface.vtable.node_steps orelse return error.NoSteps));
        const own = declared.attribute_changed orelse return error.NoSteps;
        // Each says which attributes they are for; the animation elements' are for every one, by its text. The
        // attributes a page writes most are none of any other's: such a change calls nothing for the type.
        const all = std.mem.startsWith(u8, @typeName(Interface), @typeName(interfaces.SVGSetElement)) or
            std.mem.indexOf(u8, @typeName(Interface), "SVGAnimate") != null;
        try testing.expectEqual(all, own.names == null);
        inline for (.{ "class", "title", "style", "role", "tabindex", "slot", "hidden", "lang" }) |name| {
            try testing.expectEqual(all, own.takes(.inNoNamespace(names.comptimeLocalId(name))));
        }
        try testing.expectEqual(all, own.takes(.inNoNamespace(@fromBackingInt(1 << 31))));
    }
    inline for (.{
        interfaces.HTMLDivElement,    interfaces.HTMLSpanElement,      interfaces.HTMLLIElement,
        interfaces.HTMLAnchorElement, interfaces.HTMLParagraphElement, interfaces.HTMLUListElement,
        interfaces.HTMLElement,       interfaces.HTMLTableCellElement, interfaces.SVGPathElement,
    }) |Interface| {
        if (Interface.vtable.node_steps) |found| {
            const declared: *const dom.node_steps.Steps = @ptrCast(@alignCast(found));
            try testing.expect(declared.attribute_changed == null);
        }
    }
}

/// The installed steps' calls, by their owner.
const Calls = struct {
    var plain: usize = 0;
    var both: usize = 0;
    var last_namespace: ?[]const u8 = null;

    fn reset() void {
        plain = 0;
        both = 0;
        last_namespace = null;
    }
    fn plainStep(_: Node, _: []const u8, _: ?[]const u8, _: ?[]const u8, _: ?[]const u8) void {
        plain += 1;
    }
    fn bothStep(_: Node, _: []const u8, _: ?[]const u8, _: ?[]const u8, namespace: ?[]const u8) void {
        both += 1;
        last_namespace = namespace;
    }
};

test "a step for an attribute in no namespace is not called for one in a namespace" {
    var page: Page = undefined;
    try page.open(testing.allocator);
    defer page.close();
    const override = steps.overrideForTest();
    defer override.restore();
    Calls.reset();
    const html = infra.namespaces.HTML_NAMESPACE;
    const svg = infra.namespaces.SVG_NAMESPACE;
    const xlink = infra.namespaces.XLINK_NAMESPACE;
    for ([_][]const u8{ "id", "class", "style", "slot" }) |name| steps.installForAttribute(html, name, .{ .change = &Calls.plainStep });
    steps.installForAttribute(svg, "href", .{ .change = &Calls.bothStep, .namespaced = true });

    const div = try page.add(html, "div");
    for ([_][]const u8{ "id", "class", "style", "slot" }) |name| {
        var buffer: [16]u8 = undefined;
        try setNS(div, "urn:x", try std.fmt.bufPrint(&buffer, "p:{s}", .{name}), "a");
        try setNS(div, "urn:x", name, "b");
        try interfaces.Element.call_removeAttributeNS(div, str("urn:x"), str(name));
    }
    try testing.expectEqual(@as(usize, 0), Calls.plain);
    // Nor do Element's own: the tree's id map does not hold it.
    try setNS(div, "urn:x", "p:id", "named");
    try testing.expect((try interfaces.Document.call_getElementById(page.document, str("named"))) == null);
    try testing.expectEqualStrings("", dom.element_data.of(div).?.idValue());

    // In no namespace each runs, by either setter.
    for ([_][]const u8{ "id", "class", "style", "slot" }) |name| try set(div, name, "a");
    try testing.expectEqual(@as(usize, 4), Calls.plain);
    try setNS(div, null, "id", "named");
    try testing.expectEqual(@as(usize, 5), Calls.plain);
    try testing.expect((try interfaces.Document.call_getElementById(page.document, str("named"))) == div);

    // SVG's href runs for both: the parser's own name for it (a static id), another prefix's (this
    // Browser's), and none.
    const use = try page.add(svg, "g");
    try setNS(use, xlink, "xlink:href", "#a");
    try testing.expectEqual(@as(usize, 1), Calls.both);
    try testing.expectEqualStrings(xlink, Calls.last_namespace.?);
    try interfaces.Element.call_removeAttributeNS(use, str(xlink), str("href"));
    try setNS(use, xlink, "other:href", "#b");
    try testing.expectEqual(@as(usize, 3), Calls.both);
    try set(use, "href", "#c");
    try testing.expectEqual(@as(usize, 4), Calls.both);
    try testing.expect(Calls.last_namespace == null);
    // And only for the elements of its namespace.
    try set(div, "href", "#c");
    try testing.expectEqual(@as(usize, 4), Calls.both);
}

test "a name made at run time that spells a static one carries the static id, by every route" {
    var page: Page = undefined;
    try page.open(testing.allocator);
    defer page.close();
    const html = infra.namespaces.HTML_NAMESPACE;
    const id = names.comptimeLocalId("id");

    // On an HTML element of an HTML document the name is lowercased first.
    const upper = try page.add(html, "div");
    try set(upper, "ID", "a");
    try testing.expectEqual(id, try nameId(upper, 0));
    try testing.expect((try interfaces.Document.call_getElementById(page.document, str("a"))) == upper);
    // Set in no namespace, and by an Attr node made from a string.
    const by_ns = try page.add(html, "div");
    try setNS(by_ns, null, "id", "b");
    try testing.expectEqual(id, try nameId(by_ns, 0));
    const by_node = try page.add(html, "div");
    const attr = try interfaces.Document.call_createAttribute(page.document, str("iD"));
    _ = try interfaces.Element.call_setAttributeNode(by_node, attr);
    try testing.expectEqual(id, try nameId(by_node, 0));
    // The parser's tokens: a name on the page's heap, not the table's string.
    const parsed = try page.add(html, "div");
    var spelled: [2]u8 = "id".*;
    try dom.element_attributes.setParsed(parsed, &.{
        .{ .namespace = null, .prefix = null, .local_name = &spelled, .value = "c" },
        .{ .namespace = null, .prefix = null, .local_name = "data-id", .value = "d" },
    }, null);
    try testing.expectEqual(id, try nameId(parsed, 0));
    try testing.expect(!(try nameId(parsed, 1)).isStatic());
    // A clone's, and an adopted element's.
    const clone = try interfaces.Node.call_cloneNode(parsed, .passed(true));
    _ = try interfaces.Node.call_appendChild(page.html, clone);
    try testing.expectEqual(id, try nameId(clone, 0));
    const other = try page.newDocument(true);
    defer interfaces.Document.deinit(other);
    _ = try interfaces.Document.call_adoptNode(other, upper);
    try testing.expectEqual(id, try nameId(upper, 0));

    // In an XML document "ID" is another name: no static table has it, and it is no ID.
    const xml = try page.newDocument(false);
    defer interfaces.Document.deinit(xml);
    const root = try interfaces.Document.call_createElementNS(xml, str(html), str("div"), .notPassed());
    _ = try interfaces.Node.call_appendChild(xml, root);
    try set(root, "ID", "x");
    try testing.expect(!(try nameId(root, 0)).isStatic());
    try testing.expectEqualStrings("", dom.element_data.of(root).?.idValue());
    try testing.expect((try interfaces.Document.call_getElementById(xml, str("x"))) == null);
    // Adopted into an HTML document it keeps its spelling.
    _ = try interfaces.Node.call_appendChild(page.html, root);
    try testing.expect(!(try nameId(root, 0)).isStatic());
    try set(root, "id", "y");
    try testing.expectEqual(id, try nameId(root, 1));
    try testing.expect((try interfaces.Document.call_getElementById(page.document, str("y"))) == root);
}

/// Which steps ran, in order, and what the last one did to the element.
const Order = struct {
    var ran: [8]u8 = undefined;
    var len: usize = 0;
    var elsewhere: ?Node = null;

    fn note(which: u8) void {
        if (len < ran.len) ran[len] = which;
        len += 1;
    }
    fn first(_: Node, _: []const u8, _: ?[]const u8, _: ?[]const u8, _: ?[]const u8) void {
        note('1');
    }
    fn second(_: Node, _: []const u8, _: ?[]const u8, _: ?[]const u8, _: ?[]const u8) void {
        note('2');
    }
    /// The type's own, as an image's: it runs "script" that takes the attribute away and moves the
    /// element into another document.
    fn ownType(element: Node, local_name: []const u8, _: ?[]const u8, value: ?[]const u8, _: ?[]const u8) void {
        note('t');
        const document = elsewhere orelse return;
        if (value == null) return;
        dom.element_attributes.remove(element, null, local_name);
        _ = interfaces.Document.call_adoptNode(document, element) catch @panic("adopt");
        const root = interfaces.Node.get_firstChild(document) catch @panic("root");
        _ = interfaces.Node.call_appendChild(root.?, element) catch @panic("append");
    }
};

test "the element type's own steps run last, and what they did to the element stands for the steps after" {
    var page: Page = undefined;
    try page.open(testing.allocator);
    defer page.close();
    const other = try page.newDocument(true);
    defer interfaces.Document.deinit(other);
    _ = try interfaces.Node.call_appendChild(other, try interfaces.Document.call_createElement(other, str("html"), .notPassed()));
    // A document that has seen a use tree asks for one after the type's steps; the old one never did.
    dom.instance_bridge.getNodeBase(other).?.documentBits().use_trees_seen = true;

    const override = steps.overrideForTest();
    defer override.restore();
    const html = infra.namespaces.HTML_NAMESPACE;
    steps.installForAttribute(html, "id", .{ .change = &Order.first });
    steps.installForAttribute(html, "id", .{ .change = &Order.second });
    // A type of the test's own: a div whose vtable declares the step, as the search is told.
    steps.install("div", .ofEvery(Order.ownType));
    const own: dom.node_steps.Steps = .{ .attribute_changed = .ofEvery(Order.ownType) };
    const div = try page.add(html, "div");
    var vtable = div.vtable.*;
    vtable.node_steps = &own;
    const real = div.vtable;
    div.vtable = &vtable;
    defer div.vtable = real;
    Order.len = 0;
    Order.elsewhere = null;

    // The two owners' steps in their order, then the type's.
    try set(div, "id", "a");
    try testing.expectEqualStrings("12t", Order.ran[0..Order.len]);
    // For a name with no step of its own, the type's alone; for one in a namespace, none.
    Order.len = 0;
    try set(div, "data-a", "a");
    try setNS(div, "urn:x", "p:id", "a");
    try testing.expectEqualStrings("t", Order.ran[0..Order.len]);

    // The type's step removes the attribute and moves the element: the maps of both trees follow,
    // and the change ends with no complaint from the comparison.
    Order.len = 0;
    Order.elsewhere = other;
    try set(div, "id", "b");
    Order.elsewhere = null;
    try testing.expectEqualStrings("12t12t", Order.ran[0..Order.len]);
    try testing.expect((try interfaces.Document.call_getElementById(page.document, str("b"))) == null);
    try testing.expect((try interfaces.Document.call_getElementById(other, str("b"))) == null);
    try testing.expect((try interfaces.Node.get_ownerDocument(div)) == other);
    try testing.expect(dom.instance_bridge.getNodeBase(div).?.is_connected);
}

/// A type of the tests' own, whose steps are for two attributes.
const Two = struct {
    const Name = enum { open, @"http-equiv" };
    var heard: [8]struct { name: Name, old: ?[]const u8, value: ?[]const u8, namespace: ?[]const u8 = null } = undefined;
    var len: usize = 0;

    fn plain(_: Node, name: Name, old: ?[]const u8, value: ?[]const u8) void {
        heard[len] = .{ .name = name, .old = old, .value = value };
        len += 1;
    }
    fn anywhere(_: Node, name: Name, old: ?[]const u8, value: ?[]const u8, namespace: ?[]const u8) void {
        heard[len] = .{ .name = name, .old = old, .value = value, .namespace = namespace };
        len += 1;
    }
};

test "a type's steps are given the attributes they name, by the tag, and are not called for any other" {
    var page: Page = undefined;
    try page.open(testing.allocator);
    defer page.close();
    const override = steps.overrideForTest();
    defer override.restore();
    const html = infra.namespaces.HTML_NAMESPACE;
    const svg = "http://www.w3.org/2000/svg";
    // An HTML type's, and one of an SVG type, whose steps are given an attribute in a namespace too.
    inline for (.{ .{ html, "div", steps.TypeSteps.of(Two.Name, Two.plain) }, .{ svg, "g", steps.TypeSteps.inAnyNamespace(Two.Name, Two.anywhere) } }) |case| {
        const uri, const local_name, const type_steps = case;
        const is_svg = comptime std.mem.eql(u8, uri, svg);
        if (is_svg) steps.installForSvgElement(local_name, type_steps) else steps.install(local_name, type_steps);
        const own: dom.node_steps.Steps = .{ .attribute_changed = type_steps };
        const element = try page.add(uri, local_name);
        var vtable = element.vtable.*;
        vtable.node_steps = &own;
        const real = element.vtable;
        element.vtable = &vtable;
        defer element.vtable = real;
        Two.len = 0;

        try set(element, "open", "a");
        try set(element, "http-equiv", "b");
        // A static name that is not theirs, and one that is no static name.
        try set(element, "class", "c");
        try set(element, "data-open", "d");
        try testing.expectEqual(@as(usize, 2), Two.len);
        try testing.expectEqual(Two.Name.open, Two.heard[0].name);
        try testing.expect(Two.heard[0].old == null);
        try testing.expectEqualStrings("a", Two.heard[0].value.?);
        try testing.expectEqual(Two.Name.@"http-equiv", Two.heard[1].name);

        // "open" in a namespace: another attribute, which only the SVG type's hear of.
        try setNS(element, "urn:x", "p:open", "e");
        try testing.expectEqual(@as(usize, if (is_svg) 3 else 2), Two.len);
        if (is_svg) try testing.expectEqualStrings("urn:x", Two.heard[2].namespace.?);
        Two.len = 0;
        try set(element, "open", "f");
        try testing.expectEqual(@as(usize, 1), Two.len);
        try testing.expectEqualStrings("a", Two.heard[0].old.?);
    }
}
