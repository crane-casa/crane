//! What the layout and the painter ask of a view transition (src/dom/view_transitions.zig `shown`, `isCaptured`; GitHub #2504, #2506).
const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const interfaces = @import("interfaces");
const view_transitions = @import("dom").view_transitions;
const helpers = @import("edges_node_holders_helpers.zig");

const begin =
    \\document.head.innerHTML = '<style>:root { view-transition-name: none } #a { view-transition-name: a; width: 100px; height: 50px } ::view-transition-group(*), ::view-transition-old(*), ::view-transition-new(*) { animation-duration: 10s; animation-play-state: paused }</style>';
;

/// What lays the page out and paints it asks of a transition: whether its tree shows, of whom, and which elements are painted in it.
fn answers() !void {
    if (comptime platform.capabilities.layout == .unsupported) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(begin);
    try page.run("document.body.innerHTML = '<div id=a></div><div id=b style=\"view-transition-name: b\"></div><div id=c></div>'; globalThis.one = document.startViewTransition(() => { b.style.viewTransitionName = 'none'; c.style.cssText = 'view-transition-name: c; width: 30px; height: 40px'; });");
    const document = page.browser.current_context.?.document_instance.?;
    try testing.expect(view_transitions.shown(document) == null);
    try page.settle();
    const tree = view_transitions.shown(document) orelse return error.NoTree;
    try testing.expect(tree.size()[0] > 0);
    const wanted = [_]struct { []const u8, bool, bool, f64 }{ .{ "a", true, true, 100 }, .{ "b", true, false, 0 }, .{ "c", false, true, 30 } };
    try testing.expectEqual(wanted.len, tree.captured().len);
    for (wanted, tree.captured()) |want, *captured| {
        try testing.expectEqualStrings(want[0], captured.name);
        try testing.expectEqual(.{ want[1], want[2], true }, .{ captured.has(.old), captured.has(.new), captured.has(.group) });
        try testing.expectEqual(want[3], captured.imageBox(.new).width);
        const element = (try interfaces.Document.call_getElementById(document, .initInterned(want[0]))).?;
        try testing.expectEqual(want[2], view_transitions.isCaptured(document, element));
        try testing.expectEqual(if (want[2]) element else null, captured.newElement());
    }
    const name = try view_transitions.Part.image_pair.pseudoElement(testing.allocator, "a");
    defer testing.allocator.free(name);
    try testing.expectEqualStrings("view-transition-image-pair(a)", name);
    try page.run("one.skipTransition();");
    try testing.expect(view_transitions.shown(document) == null);
    try testing.expect(!view_transitions.isCaptured(document, (try interfaces.Document.call_getElementById(document, .initInterned("a"))).?));
}

test "a view transition says what is in its tree, and which elements are painted there alone (GitHub #2504)" {
    try helpers.onFreshThread(answers);
}
