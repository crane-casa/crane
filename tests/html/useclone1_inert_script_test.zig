//! Lane useclone1: "Within a use-element shadow tree, script elements are inert (do not execute)" (SVG 2 5.5.1). An instanced script is never
//! prepared: Gecko returns from ScriptElement::MaybeProcessScript for an element in a use shadow tree before "already started" is set (firefox
//! 8f4b9076fe39, dom/script/ScriptElement.cpp). Ruling useclone1-1's filter leaves out every element outside SVG, so the script here is SVG's.
//!
//! The use-element shadow tree is built here by hand, as dom.svg_use_shadow builds it in its rebuild task (which needs a Window): a closed
//! user-agent shadow root on the use element holding a deep clone of the referenced element. What an instanced style element does not do is
//! tests/dom/useclone1_use_tree_inert_test.zig's.
const std = @import("std");
const dom = @import("dom");
const html = @import("html");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const testing = std.testing;
const allocator = testing.allocator;

const svg_ns = "http://www.w3.org/2000/svg";

fn str(text: []const u8) runtime.DOMString {
    return runtime.DOMString.initInterned(text);
}

/// A document with no engine, and in it an svg element that has a script in its `defs` and one element beside, whose shadow tree a test makes.
const Page = struct {
    scope: runtime.BrowserScope,
    context: runtime.ContextData,
    document: *runtime.Instance = undefined,
    svg: *runtime.Instance = undefined,
    shadow: ?*runtime.Instance = null,

    fn init(self: *Page) !void {
        interfaces.process_hooks.startHooksForTest();
        self.* = .{ .scope = .init(allocator), .context = try runtime.ContextData.init(allocator, .{}) };
        self.context.browser_scope = &self.scope;
        self.document = try interfaces.Document.init(allocator, &self.context);
        try dom.document_internals.setContentType(self.document, "text/html");
        try dom.document_internals.setDocumentType(self.document, .html);
        const root = try interfaces.Document.call_createElement(self.document, str("html"), .notPassed());
        _ = try interfaces.Node.call_appendChild(self.document, root);
        self.svg = try self.element(root, "svg", &.{});
    }

    fn deinit(self: *Page) void {
        interfaces.Document.deinit(self.document);
        // Native fixtures have no wrapper collector: the host goes with the document, then its independently owned shadow tree.
        if (self.shadow) |shadow| interfaces.ShadowRoot.deinit(shadow);
        dom.teardown_sweeps.runAll(&self.scope);
        self.scope.deinit();
        self.context.deinit();
    }

    /// An SVG element `name` appended to `parent`, with `attributes` as name/value pairs.
    fn element(self: *Page, parent: *runtime.Instance, name: []const u8, attributes: []const [2][]const u8) !*runtime.Instance {
        const made = try interfaces.Document.call_createElementNS(self.document, str(svg_ns), str(name), .notPassed());
        for (attributes) |pair| try interfaces.Element.call_setAttribute(made, str(pair[0]), .{ .domstring = str(pair[1]) });
        _ = try interfaces.Node.call_appendChild(parent, made);
        return made;
    }

    /// A user-agent shadow tree of `host` with `content` in it. The document records that it has a use tree first, as the rebuild does before
    /// it clones (dom.svg_use_shadow recordEntry: the document's sticky use_trees_seen bit).
    fn shadowOf(self: *Page, host: *runtime.Instance, content: *runtime.Instance) !void {
        const node = dom.instance_bridge.getNodeBase(self.document) orelse return error.NoDocumentNode;
        node.documentBits().use_trees_seen = true;
        const shadow = try dom.custom_elements.attachUserAgentShadow(host);
        self.shadow = shadow;
        _ = try interfaces.Node.call_appendChild(shadow, content);
    }
};

fn hasStarted(script: *runtime.Instance) !bool {
    return (html.script_element.of(script) orelse return error.NotAScript).already_started;
}

test "an instanced script is never prepared: it stays not started" {
    var page: Page = undefined;
    try page.init();
    defer page.deinit();
    const defs = try page.element(page.svg, "defs", &.{});
    // Not JavaScript when it became connected: prepared, not started. An external script (href) - an inline one's text would ask the Trusted
    // Types check for a global this engine-less page does not have, and return before "already started" either way.
    const original = try page.element(defs, "script", &.{ .{ "type", "text/x-not-js" }, .{ "href", "inert.js" } });
    try interfaces.Element.call_setAttribute(original, str("type"), .{ .domstring = str("text/javascript") });
    try testing.expect(!try hasStarted(original));
    const use = try page.element(page.svg, "use", &.{});

    // The clone copies "already started" (unset) and becomes connected in the use-element shadow tree: no preparation sets it.
    const script = try interfaces.Document.call_importNode(page.document, original, .{ .was_passed = true, .value = .{ .boolean = true } });
    try page.shadowOf(use, script);
    try testing.expect(!try hasStarted(script));
    // A change of its children, which prepares a connected script, does not either.
    _ = try interfaces.Node.call_appendChild(script, try interfaces.Document.call_createTextNode(page.document, str("void 1")));
    try testing.expect(!try hasStarted(script));
}

test "the same script outside a use-element shadow tree is prepared (control)" {
    var page: Page = undefined;
    try page.init();
    defer page.deinit();
    // A user-agent shadow root whose host is not a use element: no instance.
    const host = try page.element(page.svg, "g", &.{});
    const script = try interfaces.Document.call_createElementNS(page.document, str(svg_ns), str("script"), .notPassed());
    try interfaces.Element.call_setAttribute(script, str("href"), .{ .domstring = str("inert.js") });
    try page.shadowOf(host, script);
    try testing.expect(try hasStarted(script));
}
