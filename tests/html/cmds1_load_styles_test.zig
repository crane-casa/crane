//! How often the styles of a page are made as it loads (GitHub #1378): once before its `load` event, and not again for its first frame, which
//! finds them as they are; and never where nothing of the page may start a transition or an animation, or name an image or a font (GitHub
//! #1418), which nobody could tell. The images and the fonts are looked for once as well. Nearly every page of today has a var() in its sheets,
//! and most of those stand for colours and lengths.

const std = @import("std");
const testing = std.testing;
const dom = @import("dom");
const helpers = @import("edges_node_holders_helpers.zig");

const Updates = struct { full: u32 = 0, marked: u32 = 0 };

/// The updates of the styles of `page`'s document until now, whoever asked for them.
fn updates(page: helpers.Page) Updates {
    const counts = dom.style.engine.styleUpdateCounts(page.browser.current_context.?.document_instance.?) orelse return .{};
    return .{ .full = counts.full[0] + counts.full[1], .marked = counts.marked[0] + counts.marked[1] };
}

fn load(page: helpers.Page, html: []const u8) !void {
    try page.browser.current_context.?.loadHTML(html, .{ .base_url = "about:blank" });
}

const transition = "<!doctype html><style>div { transition: opacity 0.05s } .dim { opacity: 0.5 }</style><div id=box><p>one<p>two</div>";

fn once() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try load(page, transition);
    try testing.expectEqual(Updates{ .full = 1 }, updates(page));
    try page.settle();
    try testing.expectEqual(Updates{ .full = 1 }, updates(page));
    // What a listener of the load changed is all that the first frame makes.
    try load(page, transition ++ "<script>onload = () => box.className = 'dim'</script>");
    try testing.expectEqual(Updates{ .full = 1 }, updates(page));
    try page.settle();
    try testing.expectEqual(Updates{ .full = 1, .marked = 1 }, updates(page));
}

test "a page that declares a transition has its styles made once for its load and its first frame" {
    try helpers.onFreshThread(once);
}

fn never() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try load(page, "<!doctype html><style>div { opacity: 0.9 } .dim { opacity: 0.5 }</style><div id=box><p>one<p>two</div><script>onload = () => box.className = 'dim'</script>");
    try page.settle();
    try testing.expectEqual(Updates{}, updates(page));
}

test "the styles of a page that declares no transition and no animation are made by nobody as it loads" {
    try helpers.onFreshThread(never);
}

fn neverForColours() !void {
    const page = try helpers.Page.open();
    defer page.close();
    // A var() brings nothing that is not written somewhere: no text of this page has an address, a picture or a face in it.
    try load(page, "<!doctype html><style>:root { --red: red; --wide: 3px; --all: 0 var(--wide) } div { background: var(--red); margin: calc(2 * var(--wide)) } p { color: var(--none, var(--red)); padding: var(--all) } .dim { opacity: 0.5 }</style><div id=box style='border: var(--wide) solid var(--red)'><p>one<p>two</div><script>onload = () => box.className = 'dim'</script>");
    try page.settle();
    try testing.expectEqual(Updates{}, updates(page));
}

test "the styles of a page whose custom properties are colours and lengths are made by nobody as it loads" {
    try helpers.onFreshThread(neverForColours);
}

fn lookedForOnce() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try load(page, "<!doctype html><style>div { background: url(data:image/gif;base64,R0lGODlhAQABAAAAACw=) } p { color: red }</style><div id=box><p>one<p>two</div>");
    const document = page.browser.current_context.?.document_instance.?;
    const reads = dom.style.engine.resource_loading.selectionReadsForTest(document) orelse return error.NothingLookedFor;
    try testing.expect(reads != 0);
    try testing.expectEqual(Updates{ .full = 1 }, updates(page));
    try page.settle();
    try testing.expectEqual(reads, dom.style.engine.resource_loading.selectionReadsForTest(document));
    try testing.expectEqual(Updates{ .full = 1 }, updates(page));
}

test "the images of a page are looked for once for its load and its first frame" {
    try helpers.onFreshThread(lookedForOnce);
}
