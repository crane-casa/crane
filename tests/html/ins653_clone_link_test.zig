//! ins653 round 4 (GitHub #758, [ruling ins653-39]): a copied link's "set the url".
//!
//! HTML "set the url" runs when an a or area element's href is set, a clone's copy of it included,
//! and Crane keeps one thing of the url: the origin of its blob URL entry
//! (dom.hyperlink_url_origin). So the copy of a link has something to do only for an href that can
//! name a blob URL: one that starts with "blob:", or a fragment in a document whose base URL is
//! one. The step says so itself (attribute_change_steps.AttributeSteps.acts_on_copy).
//!
//! - A copied link that names a live blob URL has its entry, by its own scheme and by a fragment
//!   against a blob: base URL, and keeps it when the URL is revoked.
//! - The copies of links that name none ask nothing but the document's base URL, once a clone, and
//!   that only for a fragment. Red before: once for each copied fragment link.

const std = @import("std");
const testing = std.testing;
const dom = @import("dom");
const file = @import("file");
const interfaces = @import("interfaces");
const runtime = @import("runtime");

const Node = *runtime.Instance;

fn str(text: []const u8) runtime.DOMString {
    return runtime.DOMString.initInterned(text);
}

const Page = struct {
    scope: runtime.BrowserScope,
    ctx: runtime.ContextData,
    document: Node = undefined,

    fn open(self: *Page) !void {
        interfaces.process_hooks.startHooksForTest();
        self.* = .{ .scope = runtime.BrowserScope.init(testing.allocator), .ctx = try runtime.ContextData.init(testing.allocator, .{}) };
        self.ctx.browser_scope = &self.scope;
        self.document = try interfaces.Document.init(testing.allocator, &self.ctx);
        try dom.document_internals.setContentType(self.document, "text/html");
        try dom.document_internals.setDocumentType(self.document, .html);
        try dom.document_internals.setURL(self.document, "https://example.test/page");
    }

    fn close(self: *Page) void {
        interfaces.Document.deinit(self.document);
        dom.teardown_sweeps.runAll(&self.scope);
        self.scope.deinit();
        self.ctx.deinit();
    }

    /// <div> with an <a> for each of `hrefs`.
    fn links(self: *Page, hrefs: []const []const u8) !Node {
        const root = try interfaces.Document.call_createElement(self.document, str("div"), .notPassed());
        for (hrefs) |href| {
            const a = try interfaces.Document.call_createElement(self.document, str("a"), .notPassed());
            _ = try interfaces.Node.call_appendChild(root, a);
            try interfaces.Element.call_setAttribute(a, str("href"), .{ .domstring = str(href) });
        }
        return root;
    }
};

fn clone(node: Node) !Node {
    return interfaces.Node.call_cloneNode(node, .{ .was_passed = true, .value = true });
}

fn drop(node: Node) void {
    dom.node_creation.destroyUninserted(node);
}

fn child(node: Node, index: usize) Node {
    var at = dom.instance_bridge.getNodeBase(node).?.firstChild().?;
    for (0..index) |_| at = at.next_sibling.?;
    return at.instance();
}

/// The origin the link's url has, given its href.
fn expectOrigin(expected: []const u8, link: Node, href: []const u8) !void {
    const record = (try dom.hyperlink_url_origin.extract(link, href)) orelse return error.TestLinkHasNoUrl;
    defer record.release();
    try testing.expectEqualStrings(expected, record.serialized.?);
}

test "a copied link that names a live blob URL has its entry, by scheme and by fragment, and keeps it" {
    var page: Page = undefined;
    try page.open();
    defer page.close();
    const store = dom.browser_state.blobURLStoreOf(&page.ctx).?;
    const blob = try file.BlobData.init(testing.allocator, "bytes", "text/plain");
    defer blob.deinit();
    // An opaque origin: once the entry is gone, a fresh parse of the URL answers another one.
    const key = "null";
    const url = try store.createObjectURLWithOrigin(blob, key, 12, null);
    defer testing.allocator.free(url);

    const root = try page.links(&.{ url, "/other" });
    defer drop(root);
    const copy = try clone(root);
    defer drop(copy);
    const captured = dom.node_rare_data.get(dom.node_rare_data.of(child(copy, 0)), .hyperlink_url_origin);
    try testing.expect(captured != null);
    try testing.expectEqual(@as(?u128, 12), captured.?.opaque_nonce);
    try testing.expect(dom.node_rare_data.get(dom.node_rare_data.of(child(copy, 1)), .hyperlink_url_origin) == null);

    // A fragment against a blob: base URL parses to that blob URL.
    try dom.document_internals.setURL(page.document, url);
    const fragments = try page.links(&.{ "#one", "#two" });
    defer drop(fragments);
    const fragments_copy = try clone(fragments);
    defer drop(fragments_copy);
    for (0..2) |i| {
        const entry = dom.node_rare_data.get(dom.node_rare_data.of(child(fragments_copy, i)), .hyperlink_url_origin);
        try testing.expect(entry != null);
        try testing.expectEqual(@as(?u128, 12), entry.?.opaque_nonce);
    }

    // Kept when the URL is revoked: a copy made after that has none.
    store.revokeObjectURL(url, key);
    try testing.expect(dom.node_rare_data.get(dom.node_rare_data.of(child(copy, 0)), .hyperlink_url_origin) == captured);
    try expectOrigin("null", child(copy, 0), url);
    const late = try clone(root);
    defer drop(late);
    try testing.expect(dom.node_rare_data.get(dom.node_rare_data.of(child(late, 0)), .hyperlink_url_origin) == null);
}

test "copied links that can name no blob URL ask the document's base URL once a clone, for a fragment alone" {
    var page: Page = undefined;
    try page.open();
    defer page.close();
    var reads: u64 = 0;

    const plain = try page.links(&.{ "/a", "https://example.test/b", "blo", "" });
    defer drop(plain);
    const fragments = try page.links(&.{ "#a", "/b", "#c", " #d" });
    defer drop(fragments);
    const counting = dom.hyperlink_url_origin.base_reads.overrideForTest(&reads);
    defer counting.restore();
    {
        const copy = try clone(plain);
        defer drop(copy);
        try testing.expectEqual(@as(u64, 0), reads);
    }
    {
        const copy = try clone(fragments);
        defer drop(copy);
        try testing.expectEqual(@as(u64, 1), reads);
        // The copy of a link is a link: its url is its own.
        try expectOrigin("https://example.test", child(copy, 0), "#a");
    }
    // Asked again by the next clone: the base URL can change between two.
    {
        const copy = try clone(fragments);
        defer drop(copy);
        try testing.expectEqual(@as(u64, 2), reads);
    }
}
