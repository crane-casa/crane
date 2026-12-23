//! Lane evt657 round 16 (GitHub #941): a document keeps the document of another file that its SVG names - a mask, a filter, the
//! target of a `use` - by a counted reference and nothing else.
//!
//! The resource held it twice: by the count (dom.style.svg_resources Resource.parsed), and by an edge from the page's document
//! for the collector, which dates from before nodes were counted. No script sees a node of that document, so the edge kept
//! nothing for script, made a wrapper that nobody asked for, and in a Debug build is an edge to a node that says not why, which
//! ends the process (engine.TracedSlot.to_node).
//!
//! The resource here is a mask's, at a data: URL, which CSS may name. The page collects while nothing but the resource holds it.

const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const engine = @import("engine");
const interfaces = @import("interfaces");
const browser_mod = @import("browser");
const dom = @import("dom");
const give_up = @import("give_up");
const Fixture = @import("bind621_page.zig").Fixture;

const Resource = dom.style.engine.resource_loading.svg_resources.Resource;

fn isOver(erased: *anyopaque) bool {
    const resource: *const Resource = @ptrCast(@alignCast(erased));
    return resource.status != .pending;
}

test "evt657 r16: the document of an SVG resource is kept by its count, without a wrapper, through every collection" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    const realm = try fixture.realm();
    const value = try fixture.browser.evaluateScript("document");
    defer value.release();
    const document = engine.convertToPlatformObject(realm, value.borrow()) orelse return error.NoDocument;
    const styles = dom.style.hooks.engineOf(document) orelse return error.NoStyleEngine;
    const state = try styles.ensureResourceState(document);
    const resource = try state.svg.getOrStart(document, .{
        .url = "data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg'%3E%3Cmask id='m'/%3E%3C/svg%3E",
    });
    try testing.expectEqual(browser_mod.Browser.SpinOutcome.met, try fixture.browser.spinEventLoopUntil(.{ .context = resource, .met = isOver }, give_up.default_ms));
    try testing.expectEqual(.complete, resource.status);
    for (0..2) |_| {
        const root = resource.lookup("", .image) orelse return error.NoRoot;
        const parsed = (try interfaces.Node.get_ownerDocument(root)) orelse return error.NoDocument;
        try testing.expect(!engine.hasWrapper(parsed));
        try testing.expect(resource.lookup("m", .mask) != null);
        try fixture.collect();
    }
    // The page goes with it, and the test's allocator finds nothing left (`Fixture.stop`).
}
