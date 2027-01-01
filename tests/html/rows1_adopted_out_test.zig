//! A document that nobody has any more goes when the last node of it that somebody has goes to another document, and not only when that node is let
//! go of. (A tree that is adopted takes its holds along: dom.refcount.rootChangedDocument.)
const h = @import("refcount_holders_helpers.zig");
const std = h.std;
const testing = h.testing;

/// A document, and what the page keeps of it.
const kept = [_][]const u8{
    "d.body.firstChild",
    "d.createElement('p')",
    "d.body",
    "d.createTextNode('t')",
    "(() => { const f = d.createDocumentFragment(); f.append(d.body.firstChild); return f; })()",
};

fn goesWithItsLastNode() !void {
    const page = try h.Page.open();
    defer page.close();
    const stats = struct {
        fn live(of: h.Page) usize {
            return of.browser.scope.slab.stats().currently_allocated;
        }
    };
    for (kept) |what| for ([_][]const u8{ "document.adoptNode(node);", "document.body.append(node); node.remove?.();", "other.adoptNode(node);" }) |goes| {
        errdefer std.debug.print("{s}, and {s}\n", .{ what, goes });
        var source: [512]u8 = undefined;
        try page.run("globalThis.nodes = []; globalThis.other = document.implementation.createHTMLDocument('other');");
        try page.collect();
        const before = stats.live(page);
        try page.run(try std.fmt.bufPrint(&source, "for (let i = 0; i < 50; i++) {{ const d = document.implementation.createHTMLDocument('t'); d.body.innerHTML = '<b>one</b><i>two</i>'; nodes.push({s}); }}", .{what}));
        // The documents' wrappers go; each has a node that the page has.
        try page.collect();
        try testing.expect(stats.live(page) >= before + 50 * 8);
        try page.run(try std.fmt.bufPrint(&source, "for (const node of nodes) {{ {s} }}", .{goes}));
        try page.collect();
        try page.run("nodes = null; other = null; document.body.textContent = '';");
        try page.collect();
        _ = try page.browser.runEventLoopBlocking(20);
        const left = stats.live(page) -| before;
        errdefer std.debug.print("{d} objects are left of 50 documents\n", .{left});
        try testing.expect(left < 50);
    };
}

test "rows1: a document that nobody has goes when its last node that somebody has is adopted by another" {
    try h.onFreshThread(goesWithItsLastNode);
}
