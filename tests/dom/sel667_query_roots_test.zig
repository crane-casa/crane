//! Lane sel667 round 4 (GitHub #689): querySelector and querySelectorAll
//! from the document, for a selector whose subject compound has nothing the
//! query index keys (`article .items > li span`), take their candidates
//! from the subtrees of the elements an ANCESTOR compound needs - the
//! nearest compound left of a descendant or child combinator, with no
//! sibling combinator between it and the subject, that has a class or an
//! attribute name the index lists. Every match descends from an element
//! that compound matches, so only those subtrees are walked, each once
//! (a root inside another root's subtree is walked with it).
//!
//! Every answer must be the general walk's (`querySelectorAllGeneral`: a
//! fresh parse, every descendant walked), in every scope, at the first ask
//! of a tree version (which walks) and the second (which makes the list and
//! reads it), and after each kind of change.
const std = @import("std");
const dom = @import("dom");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const testing = std.testing;
const sm = dom.selector_matching;

const html_ns = "http://www.w3.org/1999/xhtml";

fn str(value: []const u8) runtime.DOMString {
    return runtime.DOMString.initInterned(value);
}

const Fixture = struct {
    ctx: runtime.ContextData,
    document: *runtime.Instance,
    body: *runtime.Instance,
    named: std.StringHashMapUnmanaged(*runtime.Instance) = .empty,

    fn init(self: *Fixture) !void {
        interfaces.process_hooks.startHooksForTest();
        runtime.initializeRuntime(testing.allocator);
        self.ctx = try runtime.ContextData.init(testing.allocator, .{});
        self.named = .empty;
        self.document = try interfaces.Document.init(testing.allocator, &self.ctx);
        try dom.document_internals.setContentType(self.document, "text/html");
        try dom.document_internals.setDocumentType(self.document, .html);
        const html = try self.make("html");
        _ = try interfaces.Node.call_appendChild(self.document, html);
        self.body = try self.make("body");
        _ = try interfaces.Node.call_appendChild(html, self.body);
        try self.build();
    }

    fn deinit(self: *Fixture) void {
        self.named.deinit(testing.allocator);
        interfaces.Document.deinit(self.document);
        self.ctx.deinit();
        runtime.deinitializeRuntime();
    }

    fn make(self: *Fixture, tag: []const u8) !*runtime.Instance {
        return interfaces.Document.call_createElementNS(self.document, str(html_ns), str(tag), .notPassed());
    }

    fn add(self: *Fixture, parent: *runtime.Instance, name: ?[]const u8, tag: []const u8, attributes: []const [2][]const u8) !*runtime.Instance {
        const element = try self.make(tag);
        _ = try interfaces.Node.call_appendChild(parent, element);
        for (attributes) |pair| try set(element, pair[0], pair[1]);
        if (name) |key| try self.named.put(testing.allocator, key, element);
        return element;
    }

    fn get(self: *Fixture, name: []const u8) *runtime.Instance {
        return self.named.get(name).?;
    }

    /// Roots nested in roots, roots side by side, a root that is a list's
    /// item, a child step, a sibling step left and right of the root's
    /// compound, and text between the elements.
    fn build(self: *Fixture) !void {
        const s1 = try self.add(self.body, "s1", "section", &.{.{ "class", "a" }});
        const d1 = try self.add(s1, null, "div", &.{});
        _ = try self.add(d1, null, "span", &.{});
        const s2 = try self.add(d1, "s2", "section", &.{ .{ "class", "a b" }, .{ "data-k", "v" } });
        _ = try self.add(s2, null, "span", &.{.{ "class", "c" }});
        const p2 = try self.add(s2, null, "p", &.{});
        _ = try interfaces.Node.call_appendChild(p2, try interfaces.Document.call_createTextNode(self.document, str("text")));
        _ = try self.add(p2, null, "span", &.{});
        _ = try self.add(s1, null, "span", &.{});
        const s3 = try self.add(self.body, "s3", "section", &.{.{ "data-k", "w" }});
        _ = try self.add(s3, null, "span", &.{});
        const d4 = try self.add(self.body, "d4", "div", &.{.{ "class", "a" }});
        const pb = try self.add(d4, null, "p", &.{.{ "class", "b" }});
        _ = try self.add(pb, null, "span", &.{.{ "class", "c" }});
        const p4 = try self.add(d4, null, "p", &.{});
        _ = try self.add(p4, null, "em", &.{});
        const ul = try self.add(self.body, "ul", "ul", &.{.{ "class", "a" }});
        const li = try self.add(ul, null, "li", &.{.{ "class", "a b" }});
        _ = try self.add(li, null, "span", &.{});
        _ = try self.add(ul, null, "li", &.{});
        _ = try self.add(self.body, null, "p", &.{.{ "class", "a" }});
        const after = try self.add(self.body, "after", "p", &.{});
        _ = try self.add(after, null, "span", &.{});
        _ = try self.add(self.body, null, "span", &.{});
    }

    fn scopes(self: *Fixture) [4]*runtime.Instance {
        return .{ self.document, self.body, self.get("s1"), self.get("s2") };
    }
};

fn set(element: *runtime.Instance, name: []const u8, value: []const u8) !void {
    try interfaces.Element.call_setAttribute(element, str(name), .{ .domstring = str(value) });
}

const selectors = [_][]const u8{
    ".a span",
    ".a > span",
    ".a p > span",
    ".a .b span",
    "section.a span",
    ".a div span",
    ".a .a",
    ".a .a span",
    ".a *",
    "body .a span",
    ".b span",
    "div.a > p.b > span.c",
    ".nothing-has-this span",
    "[data-k] span",
    "[data-k=v] span",
    "[data-k=w] > span",
    "[nothing-has-this] span",
    // A sibling combinator right of the compound with a class: no roots.
    ".a + p span",
    ".a ~ p > span",
    // A sibling combinator left of it: the roots still hold.
    "section ~ .a span",
    "ul ~ p span",
    // The subject's own class answers first (the index path of qperf1).
    ".a > .b",
    // Two selectors, a :not(), and the scope.
    ".a span, em",
    ":not(.a) > span",
    ":scope .a span",
};

fn nodeListItems(list: *runtime.Instance, out: *std.ArrayList(*runtime.Instance)) !void {
    const n = try interfaces.NodeList.get_length(list);
    for (0..n) |i| try out.append(testing.allocator, (try interfaces.NodeList.call_item(list, @intCast(i))).?);
}

fn queryAll(scope: *runtime.Instance, selector: []const u8, out: *std.ArrayList(*runtime.Instance)) !void {
    const node_type = try interfaces.Node.get_nodeType(scope);
    const list = switch (node_type) {
        9 => try interfaces.Document.call_querySelectorAll(scope, str(selector)),
        else => try interfaces.Element.call_querySelectorAll(scope, str(selector)),
    };
    defer runtime.gc.onObjectFreed(list);
    try nodeListItems(list, out);
}

fn queryFirst(scope: *runtime.Instance, selector: []const u8) !?*runtime.Instance {
    const node_type = try interfaces.Node.get_nodeType(scope);
    return switch (node_type) {
        9 => try interfaces.Document.call_querySelector(scope, str(selector)),
        else => try interfaces.Element.call_querySelector(scope, str(selector)),
    };
}

fn generalAll(scope: *runtime.Instance, selector: []const u8, out: *std.ArrayList(*runtime.Instance)) !void {
    var bases: std.ArrayList(*dom.NodeBase) = .empty;
    defer bases.deinit(testing.allocator);
    try sm.querySelectorAllGeneral(testing.allocator, scope, selector, &bases);
    for (bases.items) |base| try out.append(testing.allocator, base.instance());
}

fn expectAgree(scope: *runtime.Instance, selector: []const u8) !void {
    var fast: std.ArrayList(*runtime.Instance) = .empty;
    defer fast.deinit(testing.allocator);
    var general: std.ArrayList(*runtime.Instance) = .empty;
    defer general.deinit(testing.allocator);
    try queryAll(scope, selector, &fast);
    try generalAll(scope, selector, &general);
    testing.expectEqualSlices(*runtime.Instance, general.items, fast.items) catch |err| {
        std.debug.print("querySelectorAll('{s}') differs from the general walk\n", .{selector});
        return err;
    };
    const first = try queryFirst(scope, selector);
    const expected: ?*runtime.Instance = if (general.items.len > 0) general.items[0] else null;
    testing.expectEqual(expected, first) catch |err| {
        std.debug.print("querySelector('{s}') differs from the general walk\n", .{selector});
        return err;
    };
}

/// Every scope and selector twice at one tree version: the first ask walks,
/// the second makes the lists and reads them.
fn round(f: *Fixture) !void {
    for (0..2) |_| {
        for (f.scopes()) |scope| {
            for (selectors) |selector| try expectAgree(scope, selector);
        }
    }
}

/// One querySelectorAll from the document: a requirement's first ask.
fn firstAsk(f: *Fixture, selector: []const u8) !void {
    var items: std.ArrayList(*runtime.Instance) = .empty;
    defer items.deinit(testing.allocator);
    try queryAll(f.document, selector, &items);
}

fn stats(f: *Fixture) dom.query_index.Stats {
    return dom.tree_ordered_map.queryIndexStats(f.document);
}

test "a document query whose subject the index cannot key reads the list of an ancestor compound's class, made at the second ask" {
    var f: Fixture = undefined;
    try f.init();
    defer f.deinit();
    // The first ask of `a` at this version walks and makes no list.
    try firstAsk(&f, ".a span");
    try testing.expectEqual(@as(usize, 0), stats(&f).lists);
    // The second makes the list of the six elements with class `a`, and of
    // the nine spans the first walked the document for (round 5).
    try expectAgree(f.document, ".a span");
    try testing.expectEqual(2, stats(&f).lists);
    try testing.expectEqual(6 + 9, stats(&f).nodes);
    // With the nine spans to read, a query pays for no other list.
    try firstAsk(&f, "[data-k] span");
    try expectAgree(f.document, "[data-k] span");
    try testing.expectEqual(2, stats(&f).lists);
    // An attribute name keys an ancestor compound as a class does.
    try firstAsk(&f, "[data-k] *");
    try expectAgree(f.document, "[data-k] *");
    try testing.expectEqual(3, stats(&f).lists);
    try testing.expectEqual(6 + 9 + 2, stats(&f).nodes);
    // A sibling combinator between the class and the subject asks for no
    // list: the matches are not in its elements' subtrees.
    try firstAsk(&f, ".b + p span");
    try expectAgree(f.document, ".b + p span");
    try testing.expectEqual(@as(usize, 3), stats(&f).lists);
}

test "an ancestor compound's roots answer as the general walk in every scope, nested roots walked once" {
    var f: Fixture = undefined;
    try f.init();
    defer f.deinit();
    try round(&f);
}

test "after each kind of change an ancestor compound's roots see the new tree" {
    var f: Fixture = undefined;
    try f.init();
    defer f.deinit();
    try round(&f);
    // A new root, and a new match under an old one.
    const fresh = try f.add(f.body, null, "aside", &.{.{ "class", "a" }});
    _ = try f.add(fresh, null, "span", &.{});
    try round(&f);
    _ = try f.add(f.get("s3"), null, "span", &.{});
    try round(&f);
    // A root loses its class; another gains it.
    try interfaces.Element.set_className(f.get("d4"), str("x"));
    try round(&f);
    try interfaces.Element.set_className(f.get("s3"), str("a"));
    try round(&f);
    // A root moved inside another root, then removed.
    _ = try interfaces.Node.call_appendChild(f.get("s2"), f.get("ul"));
    try round(&f);
    _ = try interfaces.Node.call_removeChild(f.body, fresh);
    try round(&f);
    dom.node_creation.destroyUninserted(fresh);
}
