//! A query whose elements come from a list of the document's index does not ask them again what the list says of them all, and
//! what it looked up to find the list it does not look up again to test them (dom.selector_matching `IndexPlan`; lane sel667,
//! GitHub #689). `article.card.k3[data-rank="3"]` reads the elements of class `k3` and asks each for the rest.
//!
//! In a build with Debug modules the plain matcher tests each element too, and its reads are among those counted here.
const std = @import("std");
const builtin = @import("builtin");
const dom = @import("dom");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const testing = std.testing;

const html_ns = "http://www.w3.org/1999/xhtml";

fn str(value: []const u8) runtime.DOMString {
    return runtime.DOMString.initInterned(value);
}

const Page = struct {
    ctx: runtime.ContextData,
    document: *runtime.Instance,
    body: *runtime.Instance,

    /// 72 paragraphs of class `a`, each with a rank from 0 to 5, 12 of them of class `b` too.
    fn init(self: *Page) !void {
        interfaces.process_hooks.startHooksForTest();
        runtime.initializeRuntime(testing.allocator);
        self.ctx = try runtime.ContextData.init(testing.allocator, .{});
        self.document = try interfaces.Document.init(testing.allocator, &self.ctx);
        try dom.document_internals.setContentType(self.document, "text/html");
        try dom.document_internals.setDocumentType(self.document, .html);
        const html = try self.make("html");
        _ = try interfaces.Node.call_appendChild(self.document, html);
        self.body = try self.make("body");
        _ = try interfaces.Node.call_appendChild(html, self.body);
        for (0..72) |i| {
            const element = try self.make("p");
            try interfaces.Element.call_setAttribute(element, str("class"), .{ .domstring = str(if (i % 6 == 0) "a b c" else "a d") });
            try interfaces.Element.call_setAttribute(element, str("data-rank"), .{ .domstring = str(&.{@as(u8, @intCast('0' + i / 6 % 6))}) });
            _ = try interfaces.Node.call_appendChild(self.body, element);
        }
    }

    fn deinit(self: *Page) void {
        interfaces.Document.deinit(self.document);
        self.ctx.deinit();
        runtime.deinitializeRuntime();
    }

    fn make(self: *Page, tag: []const u8) !*runtime.Instance {
        return interfaces.Document.call_createElementNS(self.document, str(html_ns), str(tag), .notPassed());
    }

    fn values(self: *Page) *const dom.attribute_values.Table {
        return dom.attribute_values.tableOf(runtime.BrowserScope.ofInstance(self.document)).?;
    }

    /// How many elements `selector` finds, once the document has the lists it reads.
    fn found(self: *Page, selector: []const u8) !u32 {
        const list = try interfaces.Document.call_querySelectorAll(self.document, str(selector));
        defer runtime.gc.onObjectFreed(list);
        return interfaces.NodeList.get_length(list);
    }
};

test "the class a list is of is not asked of its elements" {
    if (builtin.mode != .debug) return error.SkipZigTest;
    var page: Page = undefined;
    try page.init();
    defer page.deinit();
    for (0..8) |_| try testing.expectEqual(12, try page.found("p.a.b"));
    const before = page.values().class_names_reads;
    try testing.expectEqual(12, try page.found("p.a.b"));
    // `.a` of each of the 12 that have `b`, and both classes by the plain matcher.
    try testing.expectEqual(12 * 3, page.values().class_names_reads - before);
}

test "the class a list is of is not asked of its elements before their ancestors are" {
    if (builtin.mode != .debug) return error.SkipZigTest;
    var page: Page = undefined;
    try page.init();
    defer page.deinit();
    for (0..8) |_| try testing.expectEqual(12, try page.found("html body p.a.b"));
    const before = page.values().class_names_reads;
    try testing.expectEqual(12, try page.found("html body p.a.b"));
    try testing.expectEqual(12 * 3, page.values().class_names_reads - before);
}

test "an exact value is looked up once for the list of its elements and for its test" {
    if (builtin.mode != .debug) return error.SkipZigTest;
    var page: Page = undefined;
    try page.init();
    defer page.deinit();
    for ([_]struct { []const u8, u32 }{ .{ "p.b[data-rank=\"3\"]", 2 }, .{ "p[data-rank=\"3\"].c", 2 }, .{ "p[data-rank=\"9\"].c", 0 } }) |one| {
        for (0..8) |_| try testing.expectEqual(one[1], try page.found(one[0]));
        const before = page.values().finds;
        try testing.expectEqual(one[1], try page.found(one[0]));
        try testing.expectEqual(1, page.values().finds - before);
    }
}

test "a value that no attribute has any more matches nothing" {
    var page: Page = undefined;
    try page.init();
    defer page.deinit();
    const element = (try interfaces.Document.call_querySelector(page.document, str("p"))).?;
    try interfaces.Element.call_setAttribute(element, str("title"), .{ .domstring = str("gone") });
    try testing.expectEqual(1, try page.found("[title=\"gone\"]"));
    try interfaces.Element.call_setAttribute(element, str("title"), .{ .domstring = str("here") });
    // The record of "gone" waits for its next use.
    try testing.expect(page.values().find("gone") != null);
    for (0..8) |_| {
        try testing.expectEqual(0, try page.found("[title=\"gone\"]"));
        try testing.expectEqual(0, try page.found("p:not(.b)[title=\"gone\"], b[title=\"gone\"]"));
        try testing.expectEqual(1, try page.found("p[title=\"here\"]"));
    }
    try interfaces.Element.call_setAttribute(element, str("title"), .{ .domstring = str("gone") });
    try testing.expectEqual(1, try page.found("[title=\"gone\"]"));
    try testing.expectEqual(1, try page.found("p[title=\"gone\"], b[title=\"gone\"]"));
}

test "an answer that is a list the index has is copied once, in its order" {
    var page: Page = undefined;
    try page.init();
    defer page.deinit();
    // Every element with a class, with an attribute, and with a value of it.
    for ([_]struct { []const u8, usize }{ .{ ".a", 72 }, .{ "[data-rank]", 72 }, .{ "[data-rank=\"3\"]", 12 } }) |one| {
        for (0..8) |_| try testing.expectEqual(one[1], try page.found(one[0]));
        var counting = testing.FailingAllocator.init(testing.allocator, .{});
        var out: std.ArrayList(*dom.NodeBase) = .empty;
        defer out.deinit(counting.allocator());
        try dom.selector_matching.querySelectorAll(counting.allocator(), page.document, one[0], &out);
        try testing.expectEqual(one[1], out.items.len);
        try testing.expectEqual(1, counting.allocations);
        try testing.expectEqual(0, counting.resize_index);
        // The document's order: each is found walking on from the one before it.
        var at = dom.instance_bridge.getNodeBase(page.body).?.firstChild();
        for (out.items) |node| {
            while (at != null and at != node) at = at.?.next_sibling;
            try testing.expect(at != null);
        }
    }
}
