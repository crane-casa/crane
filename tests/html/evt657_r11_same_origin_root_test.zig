//! Long Animation Frames §3.2.1 "nearest same-origin root" (GitHub #851): of
//! a document's ancestor documents, from the outermost down, the first that
//! is same-origin with it, else the document itself.
//!
//! Every task asks it twice, so a page in no frame is answered without a walk
//! up its frames, and a page in one keeps no list of them. What is found is
//! what a list searched from its outermost end finds: these frames have the
//! answer at the top, in the middle, right above, and nowhere.

const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const engine = @import("engine");
const interfaces = @import("interfaces");
const dom = @import("dom");
const browser_mod = @import("browser");
const loop_settle = @import("loop_settle.zig");

const page_url = "http://evt657-r11.test/page.html";

/// The document in `document`'s frame with the id `id`: through its window,
/// as one of another origin is no contentDocument.
fn framed(document: *runtime.Instance, comptime id: []const u8) !*runtime.Instance {
    const frame = (try interfaces.Document.call_querySelector(document, runtime.DOMString.initInterned("#" ++ id))) orelse return error.NoFrame;
    const window = (try interfaces.HTMLIFrameElement.get_contentWindow(frame)) orelse return error.NoWindow;
    return interfaces.Window.get_document(window);
}

fn documentOf(browser: *browser_mod.Browser) !*runtime.Instance {
    const held = try browser.evaluateScript("document");
    defer held.release();
    const realm = browser.getRealm() orelse return error.NoRealm;
    return engine.convertToPlatformObject(realm, held.borrow()) orelse error.NotAPlatformObject;
}

fn expectRoot(expected: *runtime.Instance, document: *runtime.Instance) !void {
    try testing.expectEqual(expected, dom.frame_timing.nearestSameOriginRoot(document));
}

test "evt657 r11: a document's nearest same-origin root is its outermost ancestor of its own origin, whatever is between" {
    const browser = try browser_mod.Browser.init(testing.allocator, .{ .snapshot_path = "" });
    defer browser.deinit();
    try browser.navigateWithOptions(page_url, .window, .{ .skip_load = true });
    const context = browser.current_context orelse return error.NoPage;
    // `same` and `inner` are of the page's origin. `other` is a data:
    // document, of an origin of its own, which `below` and `deepest`, made
    // in it, share.
    try context.loadHTML(
        \\<!doctype html><body>
        \\<iframe id=same srcdoc="<iframe id=inner srcdoc='<p>inner</p>'></iframe>"></iframe>
        \\<iframe id=other src="data:text/html,<iframe id=below srcdoc='<iframe id=deepest srcdoc=deepest></iframe>'></iframe>"></iframe>
    , .{ .base_url = page_url });
    try loop_settle.settle(browser);

    const page = try documentOf(browser);
    // In no frame: itself.
    try expectRoot(page, page);
    // Of the page's origin, one frame down and two: the page.
    const same = try framed(page, "same");
    try expectRoot(page, same);
    try expectRoot(page, try framed(same, "inner"));
    // Of its own origin, right below the page: itself.
    const other = try framed(page, "other");
    try expectRoot(other, other);
    // Of that origin, below it: the outermost of that origin, not the page,
    // and not the one right above.
    const below = try framed(other, "below");
    try expectRoot(other, below);
    try expectRoot(other, try framed(below, "deepest"));
}
