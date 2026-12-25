//! Lane useclone1: what an element instance of a use-element shadow tree does
//! not do (SVG 2 5.5.3). That an instanced script never runs (5.5.1) is
//! tests/html/useclone1_inert_script_test.zig's.
//!
//! - An instanced style element makes no style sheet (ruling useclone1-4):
//!   the shadow tree's sheets are the referenced element's document's
//!   ("the same document stylesheets will apply in both the original
//!   document and the shadow tree"), so a sheet of the clone's own would
//!   add a second copy of the original's rules, :host rules on the use
//!   element - and in Crane's cascade (style/engine.zig collectMatched) it
//!   would make the shadow tree a scope of its own, whose sheets replace the
//!   referenced tree's for every instance. Gecko disables it
//!   (LinkStyle::DoUpdateStyleSheet; rule_collector.rs "We allow no
//!   stylesheets in <svg:use> subtrees"); Blink and WebKit never clone it.
//!
//! The use-element shadow tree is built here by hand, as dom.svg_use_shadow
//! builds it in its rebuild task (which needs a Window): a closed user-agent
//! shadow root on the use element holding a deep clone of the referenced
//! element (as tests/dom/svguse1_use_style_test.zig does).
const std = @import("std");
const dom = @import("dom");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const testing = std.testing;
const allocator = testing.allocator;

const svg_ns = "http://www.w3.org/2000/svg";

fn str(text: []const u8) runtime.DOMString {
    return runtime.DOMString.initInterned(text);
}

const Page = struct {
    scope: runtime.BrowserScope,
    context: runtime.ContextData,
    document: *runtime.Instance = undefined,
    root: *runtime.Instance = undefined,
    shadows: [4]*runtime.Instance = undefined,
    shadow_count: usize = 0,

    fn init(self: *Page) !void {
        interfaces.process_hooks.startHooksForTest();
        self.* = .{ .scope = .init(allocator), .context = try runtime.ContextData.init(allocator, .{}) };
        self.context.browser_scope = &self.scope;
        self.document = try interfaces.Document.init(allocator, &self.context);
        try dom.document_internals.setContentType(self.document, "text/html");
        try dom.document_internals.setDocumentType(self.document, .html);
        self.root = try interfaces.Document.call_createElement(self.document, str("html"), .notPassed());
        _ = try interfaces.Node.call_appendChild(self.document, self.root);
    }

    fn deinit(self: *Page) void {
        interfaces.Document.deinit(self.document);
        // Native fixtures have no wrapper collector: the hosts go with the
        // document, then their independently owned shadow trees.
        for (self.shadows[0..self.shadow_count]) |shadow| interfaces.ShadowRoot.deinit(shadow);
        dom.teardown_sweeps.runAll(&self.scope);
        self.scope.deinit();
        self.context.deinit();
    }

    fn sheet(self: *Page, parent: *runtime.Instance, text: []const u8) !void {
        const element = try interfaces.Document.call_createElement(self.document, str("style"), .notPassed());
        try interfaces.Node.set_textContent(element, str(text));
        _ = try interfaces.Node.call_appendChild(parent, element);
    }

    /// An SVG element `name` appended to `parent`, with `attributes` as
    /// name/value pairs and `text` as its text, if any.
    fn svg(self: *Page, parent: *runtime.Instance, name: []const u8, attributes: []const [2][]const u8, text: ?[]const u8) !*runtime.Instance {
        const element = try interfaces.Document.call_createElementNS(self.document, str(svg_ns), str(name), .notPassed());
        for (attributes) |pair| try interfaces.Element.call_setAttribute(element, str(pair[0]), .{ .domstring = str(pair[1]) });
        if (text) |t| try interfaces.Node.set_textContent(element, str(t));
        _ = try interfaces.Node.call_appendChild(parent, element);
        return element;
    }

    /// `use`'s use-element shadow tree: a closed user-agent shadow root
    /// holding a deep clone of `referenced` (the instance root). The
    /// document records that it has a use tree first, as the rebuild does
    /// before it clones (dom.svg_use_shadow recordEntry: the document's
    /// sticky use_trees_seen bit).
    fn instantiate(self: *Page, use: *runtime.Instance, referenced: *runtime.Instance) !*runtime.Instance {
        const document_node = dom.instance_bridge.getNodeBase(self.document) orelse return error.NoDocumentNode;
        document_node.documentBits().use_trees_seen = true;
        const shadow = try dom.custom_elements.attachUserAgentShadow(use);
        self.shadows[self.shadow_count] = shadow;
        self.shadow_count += 1;
        const clone = try interfaces.Document.call_importNode(self.document, referenced, .{ .was_passed = true, .value = .{ .boolean = true } });
        _ = try interfaces.Node.call_appendChild(shadow, clone);
        return clone;
    }
};

fn first(root: *runtime.Instance, selectors: []const u8) !*runtime.Instance {
    return (try interfaces.Element.call_querySelector(root, str(selectors))) orelse error.NoSuchElement;
}

fn expectComputed(element: *runtime.Instance, property: []const u8, expected: []const u8) !void {
    const held = (try dom.style.computedStyle(element, null)) orelse return error.NoComputedStyle;
    defer held.release();
    const l = switch (dom.style.css.properties.lookup(property) orelse return error.UnknownProperty) {
        .longhand => |x| x,
        .shorthand => return error.Shorthand,
    };
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(allocator);
    try held.style.serializeResolved(l, &out, allocator);
    testing.expectEqualStrings(expected, out.items) catch |err| {
        std.debug.print("{s}: expected {s}, got {s}\n", .{ property, expected, out.items });
        return err;
    };
}

test "an instanced style element makes no style sheet, and the instances keep the referenced tree's rules" {
    var page: Page = undefined;
    try page.init();
    defer page.deinit();
    try page.sheet(page.root, ".k { stroke: green }");
    const svg = try page.svg(page.root, "svg", &.{}, null);
    const defs = try page.svg(svg, "defs", &.{}, null);
    const referenced = try page.svg(defs, "g", &.{.{ "id", "ref1" }}, null);
    const original_style = try page.svg(referenced, "style", &.{}, ":host { stroke-width: 9px } .k { fill: green }");
    _ = try page.svg(referenced, "rect", &.{.{ "class", "k" }}, null);
    const use = try page.svg(svg, "use", &.{.{ "href", "#ref1" }}, null);
    // The original, in the document tree, has its sheet: the document's.
    try testing.expect(dom.style.hooks.sheetOf(original_style) != null);

    const instance_root = try page.instantiate(use, referenced);
    const style = try first(instance_root, "style");
    try testing.expect(dom.style.hooks.sheetOf(style) == null);
    // The instance matches the document's sheets - the plain style element's
    // and the original's - in its shadow tree.
    const rect = try first(instance_root, ".k");
    try expectComputed(rect, "stroke", "rgb(0, 128, 0)");
    try expectComputed(rect, "fill", "rgb(0, 128, 0)");
    // No :host rule from a sheet of the instance's own reaches the use.
    try expectComputed(use, "stroke-width", "1px");
}
