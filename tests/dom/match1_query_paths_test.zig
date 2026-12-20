//! Lane match1 (GitHub #649, [rulings match1-3, match1-4]): what one
//! matches() or closest() call does besides the match.
//! - It reads its document's state ONCE (whether it is an HTML document,
//!   its mode, its parsed-selector cache), where it read it three times.
//! - It finds its tree's shadow root only when a match reaches that root
//!   (a top-level element's featureless host, `:host:has()`), never by a
//!   walk to the root on every call.
//! - One simple selector, and a single complex selector whose subject
//!   compound starts with a type, class or ID selector, are answered by a
//!   fast path - as querySelector's are - and anything else by the full
//!   matcher.
//! Every answer stays the general path's (match1_matches_closest_test.zig
//! compares them on every selector kind); these tests count that each path
//! engaged (lesson testing-a-fast-reject-that-only-skips-work-needs-a-test-
//! that-it-engaged.md), on Debug builds' counters.
const std = @import("std");
const dom = @import("dom");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const testing = std.testing;
const sm = dom.selector_matching;
const tom = dom.tree_ordered_map;

const html_ns = "http://www.w3.org/1999/xhtml";

fn str(value: []const u8) runtime.DOMString {
    return runtime.DOMString.initInterned(value);
}

const Fixture = struct {
    ctx: runtime.ContextData,
    document: *runtime.Instance,
    body: *runtime.Instance,
    article: *runtime.Instance = undefined,
    leaf: *runtime.Instance = undefined,
    host: *runtime.Instance = undefined,
    shadow: *runtime.Instance = undefined,
    inner_leaf: *runtime.Instance = undefined,
    shadow_p: *runtime.Instance = undefined,

    fn init(self: *Fixture) !void {
        interfaces.process_hooks.startHooksForTest();
        runtime.initializeRuntime(testing.allocator);
        self.ctx = try runtime.ContextData.init(testing.allocator, .{});
        self.document = try interfaces.Document.init(testing.allocator, &self.ctx);
        try dom.document_internals.setContentType(self.document, "text/html");
        try dom.document_internals.setDocumentType(self.document, .html);
        const html = try self.make("html", null, null);
        _ = try interfaces.Node.call_appendChild(self.document, html);
        self.body = try self.add(html, "body", null, null);
        // body > article#a.card[data-x] > div.w > ul > li > span.leaf
        self.article = try self.add(self.body, "article", "a", "card");
        try interfaces.Element.call_setAttribute(self.article, str("data-x"), .{ .domstring = str("y") });
        const w = try self.add(self.article, "div", null, "w");
        const ul = try self.add(w, "ul", null, null);
        const li = try self.add(ul, "li", null, "item");
        self.leaf = try self.add(li, "span", null, "leaf");
        // A shadow tree: section.inner > span.leaf, and a p beside it.
        self.host = try self.add(self.body, "div", "host", "host");
        self.shadow = try interfaces.Element.call_attachShadow(self.host, .{ .mode = ._open_ });
        try dom.node_document.set(self.shadow, self.document);
        const inner = try self.add(self.shadow, "section", null, "inner");
        self.inner_leaf = try self.add(inner, "span", null, "leaf");
        self.shadow_p = try self.add(self.shadow, "p", null, null);
    }

    fn deinit(self: *Fixture) void {
        interfaces.ShadowRoot.deinit(self.shadow);
        interfaces.Document.deinit(self.document);
        self.ctx.deinit();
        runtime.deinitializeRuntime();
    }

    fn make(self: *Fixture, tag: []const u8, id: ?[]const u8, class: ?[]const u8) !*runtime.Instance {
        const element = try interfaces.Document.call_createElementNS(self.document, str(html_ns), str(tag), .notPassed());
        errdefer dom.node_creation.destroyUninserted(element);
        if (id) |value| try interfaces.Element.call_setAttribute(element, str("id"), .{ .domstring = str(value) });
        if (class) |value| try interfaces.Element.call_setAttribute(element, str("class"), .{ .domstring = str(value) });
        return element;
    }

    fn add(self: *Fixture, parent: *runtime.Instance, tag: []const u8, id: ?[]const u8, class: ?[]const u8) !*runtime.Instance {
        const element = try self.make(tag, id, class);
        _ = try interfaces.Node.call_appendChild(parent, element);
        return element;
    }

    fn matches(_: *Fixture, element: *runtime.Instance, selector: []const u8) !bool {
        return interfaces.Element.call_matches(element, str(selector));
    }

    fn closest(_: *Fixture, element: *runtime.Instance, selector: []const u8) !?*runtime.Instance {
        return interfaces.Element.call_closest(element, str(selector));
    }
};

fn delta(after: tom.QueryStats, before: tom.QueryStats, comptime field: []const u8) usize {
    return @field(after, field) - @field(before, field);
}

test "matches() and closest() read their document's state once a call" {
    if (@import("builtin").mode != .debug) return error.SkipZigTest;
    var f: Fixture = undefined;
    try f.init();
    defer f.deinit();
    // The first call makes the document's caches; count the calls after it.
    _ = try f.matches(f.leaf, "span");
    var before = tom.queryStats(f.document);
    try testing.expect(try f.matches(f.leaf, "span"));
    try testing.expectEqual(@as(usize, 1), delta(tom.queryStats(f.document), before, "context_reads"));
    before = tom.queryStats(f.document);
    try testing.expectEqual(f.article, (try f.closest(f.leaf, "article")).?);
    try testing.expectEqual(@as(usize, 1), delta(tom.queryStats(f.document), before, "context_reads"));
    before = tom.queryStats(f.document);
    try testing.expectEqual(@as(?*runtime.Instance, null), try f.closest(f.leaf, ".nothing-has-this"));
    try testing.expectEqual(@as(usize, 1), delta(tom.queryStats(f.document), before, "context_reads"));
}

test "a query finds its tree's shadow root only when a match reaches it" {
    if (@import("builtin").mode != .debug) return error.SkipZigTest;
    var f: Fixture = undefined;
    try f.init();
    defer f.deinit();
    _ = try f.matches(f.leaf, "span");
    const before = tom.queryStats(f.document);
    // Calls in the document's tree and in the shadow tree whose matches
    // never reach the host: no walk.
    for (0..50) |_| {
        _ = try f.matches(f.leaf, "article .leaf");
        _ = try f.closest(f.leaf, ".nothing-has-this");
        _ = try f.matches(f.inner_leaf, "section > span");
        _ = try f.closest(f.inner_leaf, "section");
    }
    try testing.expectEqual(@as(usize, 0), delta(tom.queryStats(f.document), before, "root_walks"));
    // A top-level element's parent is the featureless host (CSS Scoping
    // 3.1.1): reaching it needs no walk either.
    try testing.expect(try f.matches(f.shadow_p, ":host > p"));
    try testing.expect(try f.matches(f.inner_leaf, ":host(.host) .leaf"));
    try testing.expect(!try f.matches(f.inner_leaf, ":host(.nope) .leaf"));
    try testing.expectEqual(@as(usize, 0), delta(tom.queryStats(f.document), before, "root_walks"));
    // :host:has() anchors at the host and walks its shadow tree: the one
    // place the root is found, once a call that reaches it.
    try testing.expect(try f.matches(f.inner_leaf, ":host:has(.leaf) .leaf"));
    try testing.expect(!try f.matches(f.inner_leaf, ":host:has(.nope) .leaf"));
    try testing.expectEqual(f.inner_leaf, (try f.closest(f.inner_leaf, ":host:has(> p) span")).?);
    try testing.expect(delta(tom.queryStats(f.document), before, "root_walks") >= 1);
}

test ":host:has() and a match from inside a shadow tree answer as the general path does" {
    var f: Fixture = undefined;
    try f.init();
    defer f.deinit();
    const cases = [_][]const u8{
        ":host:has(.leaf) .leaf",  ":host:has(> p) > section", ":host:has(> section > .leaf) p", ":host:has(.nope) .leaf",
        ":host(:has(.leaf)) span", ":host > section > span",   ":host span",                     "section span",
        "div section",             ":scope",                   ".leaf",                          "#host span",
    };
    for ([_]*runtime.Instance{ f.inner_leaf, f.shadow_p, f.leaf }) |element| {
        for (cases) |selector| {
            for (0..2) |_| {
                testing.expectEqual(try sm.matchesGeneral(element, selector), try f.matches(element, selector)) catch |err| {
                    std.debug.print("matches('{s}') differs from the general path\n", .{selector});
                    return err;
                };
                testing.expectEqual(try sm.closestGeneral(element, selector), try f.closest(element, selector)) catch |err| {
                    std.debug.print("closest('{s}') differs from the general path\n", .{selector});
                    return err;
                };
            }
        }
    }
    // closest() stops at the shadow root: the host is no ancestor element.
    try testing.expectEqual(@as(?*runtime.Instance, null), try f.closest(f.inner_leaf, "#host"));
    try testing.expectEqual(@as(?*runtime.Instance, null), try f.closest(f.inner_leaf, "body *"));
}

test "matches() and closest() answer one simple selector, and a subject filter, by the fast path" {
    if (@import("builtin").mode != .debug) return error.SkipZigTest;
    var f: Fixture = undefined;
    try f.init();
    defer f.deinit();
    const Case = struct { selector: []const u8, field: []const u8, hit: bool };
    const cases = [_]Case{
        .{ .selector = "span", .field = "fast_tag", .hit = true },
        .{ .selector = ".leaf", .field = "fast_class", .hit = true },
        .{ .selector = "#a", .field = "fast_id", .hit = false },
        .{ .selector = "[class]", .field = "fast_attribute", .hit = true },
        .{ .selector = "*", .field = "fast_all", .hit = true },
        .{ .selector = "span.leaf", .field = "fast_filtered", .hit = true },
        .{ .selector = "article .leaf", .field = "fast_filtered", .hit = true },
        .{ .selector = ":not(.w)", .field = "general", .hit = true },
        .{ .selector = "span, em", .field = "general", .hit = true },
    };
    inline for (cases) |case| {
        const before = tom.queryStats(f.document);
        try testing.expectEqual(case.hit, try f.matches(f.leaf, case.selector));
        try testing.expect(delta(tom.queryStats(f.document), before, case.field) >= 1);
        const before_closest = tom.queryStats(f.document);
        _ = try f.closest(f.leaf, case.selector);
        try testing.expect(delta(tom.queryStats(f.document), before_closest, case.field) >= 1);
    }
    // closest() tries each ancestor by the fast path: seven from the leaf to
    // <html> for a class nothing has.
    const before = tom.queryStats(f.document);
    try testing.expectEqual(@as(?*runtime.Instance, null), try f.closest(f.leaf, ".nothing-has-this"));
    try testing.expectEqual(@as(usize, 7), delta(tom.queryStats(f.document), before, "fast_class"));
    try testing.expectEqual(@as(usize, 0), delta(tom.queryStats(f.document), before, "general"));
}
