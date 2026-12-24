//! A document with no doctype, whose classes match whatever the case of their letters (Selectors 4 6.6), is asked for them by script as any
//! other is: its query index (dom.query_index) lists the elements of a class, by the class in lower case, and the queries read that list
//! (GitHub #1113). They walked the document each time: 77,000 instructions for `querySelectorAll('.x')` on a page of 900 elements, where the
//! same page with a doctype takes 5,400.
//!
//! Every answer is the general walk's (`querySelectorAllGeneral`), and every list a new walk's (`auditQueryIndex`).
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

    fn init(self: *Page, mode: dom.document_internals.Mode) !void {
        interfaces.process_hooks.startHooksForTest();
        runtime.initializeRuntime(testing.allocator);
        self.ctx = try runtime.ContextData.init(testing.allocator, .{});
        self.document = try interfaces.Document.init(testing.allocator, &self.ctx);
        try dom.document_internals.setContentType(self.document, "text/html");
        try dom.document_internals.setDocumentType(self.document, .html);
        try dom.document_internals.setMode(self.document, mode);
        const html = try self.make("html", "");
        _ = try interfaces.Node.call_appendChild(self.document, html);
        self.body = try self.make("body", "");
        _ = try interfaces.Node.call_appendChild(html, self.body);
    }

    fn deinit(self: *Page) void {
        interfaces.Document.deinit(self.document);
        self.ctx.deinit();
        runtime.deinitializeRuntime();
    }

    fn make(self: *Page, tag: []const u8, class: []const u8) !*runtime.Instance {
        const element = try interfaces.Document.call_createElementNS(self.document, str(html_ns), str(tag), .notPassed());
        if (class.len > 0) try set(element, "class", class);
        return element;
    }

    fn add(self: *Page, parent: *runtime.Instance, tag: []const u8, class: []const u8) !*runtime.Instance {
        const element = try self.make(tag, class);
        _ = try interfaces.Node.call_appendChild(parent, element);
        return element;
    }

    /// Forty rows of a table, written as pages with no doctype are: 160 elements, their classes in either case.
    fn rows(self: *Page) ![40]*runtime.Instance {
        const table = try self.add(self.body, "table", "Main");
        var out: [40]*runtime.Instance = undefined;
        for (&out, 0..) |*row, i| {
            row.* = try self.add(table, "tr", if (i % 3 == 0) "Row athing" else "row AThing");
            const cell = try self.add(row.*, "td", if (i % 2 == 0) "title" else "Title");
            const line = try self.add(cell, "span", "titleline");
            _ = try self.add(line, "a", if (i % 5 == 0) "Link last" else "link");
        }
        return out;
    }

    /// The elements the queries' walks and the lists' making visited so far (Debug).
    fn walked(self: *Page) usize {
        const stats = dom.tree_ordered_map.queryStats(self.document);
        return stats.visited + stats.listed;
    }

    fn expectAgree(self: *Page, selector: []const u8) !void {
        errdefer std.debug.print("'{s}' differs from the general walk\n", .{selector});
        const list = try interfaces.Document.call_querySelectorAll(self.document, str(selector));
        defer runtime.gc.onObjectFreed(list);
        var bases: std.ArrayList(*dom.NodeBase) = .empty;
        defer bases.deinit(testing.allocator);
        try dom.selector_matching.querySelectorAllGeneral(testing.allocator, self.document, selector, &bases);
        try testing.expectEqual(bases.items.len, try interfaces.NodeList.get_length(list));
        for (bases.items, 0..) |base, i| try testing.expectEqual(base.instance(), (try interfaces.NodeList.call_item(list, @intCast(i))).?);
        const first = try interfaces.Document.call_querySelector(self.document, str(selector));
        try testing.expectEqual(if (bases.items.len > 0) bases.items[0].instance() else null, first);
    }
};

fn set(element: *runtime.Instance, name: []const u8, value: []const u8) !void {
    try interfaces.Element.call_setAttribute(element, str(name), .{ .domstring = str(value) });
}

/// Each asks for a class, of its subject or of what is above it, in some case of its letters.
const asked = [_][]const u8{ ".athing", ".ATHING", ".title .link", ".Row > td", "a.last.Link", "tr:nth-child(2n of .Row)", ".Title, .last", "a.link, #none", ".gone" };

test "a query for a class reads the list of its elements in a document with no doctype" {
    for ([_]dom.document_internals.Mode{ .quirks, .no_quirks }) |mode| {
        var page: Page = undefined;
        try page.init(mode);
        defer page.deinit();
        const all = try page.rows();
        // The first ones walk, and pay for the lists.
        for (0..4) |_| for (asked[0..6]) |selector| try page.expectAgree(selector);
        const before = page.walked();
        for (0..10) |_| {
            const list = try interfaces.Document.call_querySelectorAll(page.document, str(".athing"));
            defer runtime.gc.onObjectFreed(list);
            try testing.expectEqual(if (mode == .quirks) all.len else 14, try interfaces.NodeList.get_length(list));
        }
        if (builtin.mode == .debug) testing.expect(page.walked() - before < 160) catch |err| {
            std.debug.print("ten queries for a class visited {d} elements of a document in {t} mode\n", .{ page.walked() - before, mode });
            return err;
        };
        try testing.expect(dom.tree_ordered_map.auditQueryIndex(page.document).lists > 0);
    }
}

test "the lists of a document with no doctype follow its changes, whatever the case of a class's letters" {
    for ([_]dom.document_internals.Mode{ .quirks, .limited_quirks }) |mode| {
        var page: Page = undefined;
        try page.init(mode);
        defer page.deinit();
        const all = try page.rows();
        for (0..4) |_| for (asked) |selector| try page.expectAgree(selector);
        var random: std.Random.DefaultPrng = .init(0x1113);
        const next = random.random();
        const classes = [_][]const u8{ "athing", "ATHING row", "Row", "row link", "LINK", "last Link", "title", "x", "" };
        for (0..400) |step| {
            const at = all[next.uintLessThan(usize, all.len)];
            switch (next.uintLessThan(u8, 5)) {
                0, 1 => try set(at, "class", classes[next.uintLessThan(usize, classes.len)]),
                2 => try interfaces.Element.call_removeAttribute(at, str("class")),
                3 => {
                    // Out of the page, and in again somewhere else.
                    const parent = (try interfaces.Node.get_parentNode(at)).?;
                    _ = try interfaces.Node.call_removeChild(parent, at);
                    const other = all[next.uintLessThan(usize, all.len)];
                    _ = try interfaces.Node.call_insertBefore(parent, at, if (other == at) null else other);
                },
                4 => _ = try page.add(at, "a", classes[next.uintLessThan(usize, classes.len)]),
                else => unreachable,
            }
            if (step % 3 == 0) try page.expectAgree(asked[next.uintLessThan(usize, asked.len)]);
            if (step % 50 == 49) _ = dom.tree_ordered_map.auditQueryIndex(page.document);
        }
        for (asked) |selector| try page.expectAgree(selector);
    }
}

test "a document whose mode is another than it was finds its classes by the new one's rule" {
    var page: Page = undefined;
    try page.init(.no_quirks);
    defer page.deinit();
    _ = try page.rows();
    for ([_]dom.document_internals.Mode{ .no_quirks, .quirks, .limited_quirks, .quirks, .no_quirks }) |mode| {
        try dom.document_internals.setMode(page.document, mode);
        for (0..4) |_| for (asked) |selector| try page.expectAgree(selector);
        const list = try interfaces.Document.call_querySelectorAll(page.document, str(".ATHING"));
        defer runtime.gc.onObjectFreed(list);
        try testing.expectEqual(@as(u32, if (mode == .quirks) 40 else 0), try interfaces.NodeList.get_length(list));
        _ = dom.tree_ordered_map.auditQueryIndex(page.document);
    }
}

test "an element's own query looks through the few elements below it before it looks for a list of the page" {
    if (builtin.mode != .debug) return error.SkipZigTest;
    for ([_]dom.document_internals.Mode{ .quirks, .no_quirks }) |mode| {
        var page: Page = undefined;
        try page.init(mode);
        defer page.deinit();
        const all = try page.rows();
        // The page's own queries make the lists, which each hold more than a row's query would read.
        for (0..4) |_| for (asked[0..6]) |selector| try page.expectAgree(selector);
        const queries = [_][]const u8{ ".link", "td .link", ".title > span", "a.none", "[class]" };
        for (queries) |selector| {
            errdefer std.debug.print("'{s}'\n", .{selector});
            const before = dom.tree_ordered_map.queryStats(page.document);
            for (all) |row| {
                const list = try interfaces.Element.call_querySelectorAll(row, str(selector));
                defer runtime.gc.onObjectFreed(list);
                var bases: std.ArrayList(*dom.NodeBase) = .empty;
                defer bases.deinit(testing.allocator);
                try dom.selector_matching.querySelectorAllGeneral(testing.allocator, row, selector, &bases);
                try testing.expectEqual(bases.items.len, try interfaces.NodeList.get_length(list));
                for (bases.items, 0..) |base, i| try testing.expectEqual(base.instance(), (try interfaces.NodeList.call_item(list, @intCast(i))).?);
            }
            try testing.expectEqual(all.len, dom.tree_ordered_map.queryStats(page.document).walked_first - before.walked_first);
        }
        // The same text below an element with many, and one with few, in turn.
        for (0..12) |_| {
            for ([_]*runtime.Instance{ page.body, all[3], page.body, all[4], all[5] }) |scope| {
                const list = try interfaces.Element.call_querySelectorAll(scope, str(".link"));
                defer runtime.gc.onObjectFreed(list);
                var bases: std.ArrayList(*dom.NodeBase) = .empty;
                defer bases.deinit(testing.allocator);
                try dom.selector_matching.querySelectorAllGeneral(testing.allocator, scope, ".link", &bases);
                try testing.expectEqual(bases.items.len, try interfaces.NodeList.get_length(list));
                for (bases.items, 0..) |base, i| try testing.expectEqual(base.instance(), (try interfaces.NodeList.call_item(list, @intCast(i))).?);
            }
        }
    }
}
