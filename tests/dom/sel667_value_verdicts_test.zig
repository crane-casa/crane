//! A walk for one attribute selector whose value is not compared by its id - `[data-x="Y" i]`, `[href^="/p/"]` - compares each
//! value with the selector's bytes once, however many elements have it (dom.selector_matching `ValueVerdicts`; lane sel667,
//! GitHub #689). The matcher asked every question of the selector again at each element: 160 instructions an element.
//!
//! In a build with Debug modules each answer is compared with the general matcher's.
const std = @import("std");
const dom = @import("dom");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const testing = std.testing;

const html_ns = "http://www.w3.org/1999/xhtml";
const svg_ns = "http://www.w3.org/2000/svg";

fn str(value: []const u8) runtime.DOMString {
    return runtime.DOMString.initInterned(value);
}

const Page = struct {
    ctx: runtime.ContextData,
    document: *runtime.Instance,
    body: *runtime.Instance,

    fn init(self: *Page) !void {
        interfaces.process_hooks.startHooksForTest();
        runtime.initializeRuntime(testing.allocator);
        self.ctx = try runtime.ContextData.init(testing.allocator, .{});
        self.document = try interfaces.Document.init(testing.allocator, &self.ctx);
        try dom.document_internals.setContentType(self.document, "text/html");
        try dom.document_internals.setDocumentType(self.document, .html);
        const html = try self.make(html_ns, "html", null);
        _ = try interfaces.Node.call_appendChild(self.document, html);
        self.body = try self.make(html_ns, "body", null);
        _ = try interfaces.Node.call_appendChild(html, self.body);
    }

    fn deinit(self: *Page) void {
        interfaces.Document.deinit(self.document);
        self.ctx.deinit();
        runtime.deinitializeRuntime();
    }

    fn make(self: *Page, ns: []const u8, tag: []const u8, attribute: ?[2][]const u8) !*runtime.Instance {
        const element = try interfaces.Document.call_createElementNS(self.document, str(ns), str(tag), .notPassed());
        if (attribute) |pair| try interfaces.Element.call_setAttributeNS(element, null, str(pair[0]), .{ .domstring = str(pair[1]) });
        return element;
    }

    fn add(self: *Page, ns: []const u8, tag: []const u8, attribute: ?[2][]const u8) !void {
        _ = try interfaces.Node.call_appendChild(self.body, try self.make(ns, tag, attribute));
    }

    /// How many elements the document's `selector` finds.
    fn found(self: *Page, selector: []const u8) !u32 {
        const list = try interfaces.Document.call_querySelectorAll(self.document, str(selector));
        defer runtime.gc.onObjectFreed(list);
        return interfaces.NodeList.get_length(list);
    }

    /// The values compared by their bytes so far; null where nothing counts them.
    fn compared(self: *Page) ?usize {
        if (!@hasField(dom.tree_ordered_map.QueryStats, "values_compared")) return null;
        return @field(dom.tree_ordered_map.queryStats(self.document), "values_compared");
    }
};

const counts = @import("builtin").mode == .debug;

test "a walk compares each value with the selector's once, however many elements have it" {
    var page: Page = undefined;
    try page.init();
    defer page.deinit();
    const values = [_][]const u8{ "y", "Y", "z" };
    for (0..60) |i| {
        try page.add(html_ns, "p", .{ "data-x", values[i % values.len] });
        // Elements the walk visits and that have no such attribute.
        try page.add(html_ns, "b", if (i % 2 == 0) null else .{ "title", "y" });
    }
    const all = [_]struct { []const u8, u32 }{
        .{ "[data-x=\"Y\" i]", 40 },
        .{ "[data-x=\"y\" i]", 40 },
        .{ "[data-x=\"n\" i]", 0 },
        .{ "[data-x^=\"y\"]", 20 },
        .{ "[data-x*=\"y\" i]", 40 },
        .{ "[data-x$=\"z\"]", 20 },
        .{ "[data-x~=\"z\"]", 20 },
        .{ "[data-x|=\"Y\"]", 20 },
        .{ "[data-x^=\"\"]", 0 },
    };
    for (all) |one| {
        const before = page.compared();
        try testing.expectEqual(one[1], try page.found(one[0]));
        if (counts) try testing.expectEqual(@as(?usize, values.len), if (page.compared()) |now| now - before.? else null);
    }
}

test "a walk past more values than it keeps verdicts of finds what the general walk finds" {
    var page: Page = undefined;
    try page.init();
    defer page.deinit();
    var buffer: [24]u8 = undefined;
    // 90 values, each of three elements far apart: the places are taken by one value after another.
    for (0..270) |i| try page.add(html_ns, "p", .{ "data-n", try std.fmt.bufPrint(&buffer, "{s}{d}", .{ if (i % 90 < 45) "Row-" else "row-", i % 90 }) });
    try page.add(html_ns, "p", .{ "data-n", "" });
    try testing.expectEqual(@as(u32, 270), try page.found("[data-n^=\"ROW-\" i]"));
    try testing.expectEqual(@as(u32, 135), try page.found("[data-n^=\"Row-\"]"));
    // Row-7, row-70 to row-79, and of the rest those that end so.
    try testing.expectEqual(@as(u32, 3 * 11), try page.found("[data-n^=\"row-7\" i]"));
    try testing.expectEqual(@as(u32, 3 * 9), try page.found("[data-n$=\"7\"]"));
    try testing.expectEqual(@as(u32, 1), try page.found("[data-n=\"\" i]"));
}

test "a value HTML compares by the element's kind is asked of each element" {
    var page: Page = undefined;
    try page.init();
    defer page.deinit();
    // HTML 4.16.2: `type` is on the list of attributes whose values compare case-insensitively, on an HTML element alone.
    for (0..12) |i| try page.add(if (i % 2 == 0) html_ns else svg_ns, if (i % 2 == 0) "input" else "a", .{ "type", "TEXT" });
    try testing.expectEqual(@as(u32, 6), try page.found("[type=\"text\"]"));
    try testing.expectEqual(@as(u32, 6), try page.found("[type^=\"te\"]"));
    try testing.expectEqual(@as(u32, 12), try page.found("[type=\"text\" i]"));
    try testing.expectEqual(@as(u32, 0), try page.found("[type=\"text\" s]"));
    try testing.expectEqual(@as(u32, 12), try page.found("[type=\"TEXT\"]"));
}
