//! CSS.forcePseudoState reaches the styles of the document its element is
//! in, whichever frame that is, and a forced state that ends reaches every
//! style it was in (GitHub #765).
//!
//! Blink's InspectorCSSAgent::ForcePseudoState marks every element of the
//! named element's own document for style recalculation, and
//! ResetPseudoStates those of each document an element was forced in
//! (third_party/blink/renderer/core/inspector/inspector_css_agent.cc). Crane
//! told only the tab's top document, so a style a frame's document had
//! already computed kept its old answer.
//!
//! Each test reads the colour from script before the change, so that the
//! style it asks about is a kept one.

const std = @import("std");
const testing = std.testing;
const give_up = @import("give_up");
const harness = @import("cdpd1_harness.zig");
const Harness = harness.Harness;

/// The same sheet and paragraph in the page and in its frame. No double
/// quotes: the harness puts the URL into its JSON as it is.
const page = "data:text/html,<style>p{color:red}p:hover{color:blue}</style><p id=t>t</p>" ++
    "<iframe srcdoc='<style>p{color:red}p:hover{color:blue}</style><p id=f>f</p>'></iframe>";

const plain = "{\"type\":\"string\",\"value\":\"rgb(255, 0, 0)\"}";
const hovered = "{\"type\":\"string\",\"value\":\"rgb(0, 0, 255)\"}";

const top_color = "getComputedStyle(document.getElementById('t')).color";
const frame_color = "frames[0].getComputedStyle(frames[0].document.getElementById('f')).color";

fn expectColor(h: *Harness, source: []const u8, expected: []const u8) !void {
    const got = try h.host.evaluate(h.allocator, h.tab, source, .{}, give_up.hostCall(give_up.default_ms));
    defer got.deinit(h.allocator);
    try testing.expectEqualStrings(expected, got.json);
}

/// The nodeId of the element with id `id` in a described tree, its frames'
/// documents included.
fn nodeIdOf(value: std.json.Value, id: []const u8) ?i64 {
    const node = value.object;
    if (node.get("attributes")) |attributes| {
        const items = attributes.array.items;
        var i: usize = 0;
        while (i + 1 < items.len) : (i += 2) {
            if (std.mem.eql(u8, items[i].string, "id") and std.mem.eql(u8, items[i + 1].string, id)) return node.get("nodeId").?.integer;
        }
    }
    if (node.get("contentDocument")) |document| if (nodeIdOf(document, id)) |found| return found;
    if (node.get("children")) |children| for (children.array.items) |child| if (nodeIdOf(child, id)) |found| return found;
    return null;
}

/// The page loaded with DOM and CSS enabled, and the nodeId of the element
/// with id `id`.
fn setUp(h: *Harness, id: []const u8) !i64 {
    try h.load(page);
    _ = try h.call("DOM.enable", "{}");
    const document = try h.call("DOM.getDocument", "{\"depth\":-1,\"pierce\":true}");
    _ = try h.call("CSS.enable", "{}");
    return nodeIdOf(document.object.get("root").?, id) orelse error.NoSuchNode;
}

fn force(h: *Harness, node_id: i64, classes: []const u8) !void {
    const params = try std.fmt.allocPrint(h.arena(), "{{\"nodeId\":{d},\"forcedPseudoClasses\":[{s}]}}", .{ node_id, classes });
    _ = try h.call("CSS.forcePseudoState", params);
}

test "a pseudo-class forced on an element of the page changes its kept style, and unforced changes it back" {
    var h: Harness = undefined;
    try h.init(testing.allocator);
    defer h.deinit();
    const node = try setUp(&h, "t");
    try expectColor(&h, top_color, plain);
    try force(&h, node, "\"hover\"");
    try expectColor(&h, top_color, hovered);
    try force(&h, node, "");
    try expectColor(&h, top_color, plain);
}

test "a pseudo-class forced on an element of a frame's document changes its kept style, and unforced changes it back" {
    var h: Harness = undefined;
    try h.init(testing.allocator);
    defer h.deinit();
    const node = try setUp(&h, "f");
    try expectColor(&h, frame_color, plain);
    try force(&h, node, "\"hover\"");
    try expectColor(&h, frame_color, hovered);
    try force(&h, node, "");
    try expectColor(&h, frame_color, plain);
}

test "CSS.disable ends a pseudo-class forced in a frame's document: its kept style goes back" {
    var h: Harness = undefined;
    try h.init(testing.allocator);
    defer h.deinit();
    const node = try setUp(&h, "f");
    try force(&h, node, "\"hover\"");
    // Any change of the frame's document: its style is read with the forced
    // state in it, whatever told it of the force.
    try h.run("frames[0].document.getElementById('f').className = 'x'");
    try expectColor(&h, frame_color, hovered);
    _ = try h.call("CSS.disable", "{}");
    try expectColor(&h, frame_color, plain);
}

test "a session that detaches ends the pseudo-classes it forced, in the page and in a frame's document" {
    var h: Harness = undefined;
    try h.init(testing.allocator);
    defer h.deinit();
    _ = try setUp(&h, "f");
    const document = try h.call("DOM.getDocument", "{\"depth\":-1,\"pierce\":true}");
    const root = document.object.get("root").?;
    try force(&h, nodeIdOf(root, "f").?, "\"hover\"");
    try force(&h, nodeIdOf(root, "t").?, "\"hover\"");
    try h.run("frames[0].document.getElementById('f').className = 'x'");
    try expectColor(&h, frame_color, hovered);
    try expectColor(&h, top_color, hovered);
    h.detach(0);
    try expectColor(&h, frame_color, plain);
    try expectColor(&h, top_color, plain);
}

test "a new DOM.getDocument and DOM.disable forget the node ids, and with them the pseudo-classes forced on them: the kept styles go back" {
    for ([_][2][]const u8{ .{ "DOM.getDocument", "{\"depth\":-1}" }, .{ "DOM.disable", "{}" } }) |command| {
        var h: Harness = undefined;
        try h.init(testing.allocator);
        defer h.deinit();
        const node = try setUp(&h, "t");
        try force(&h, node, "\"hover\"");
        try expectColor(&h, top_color, hovered);
        _ = try h.call(command[0], command[1]);
        try expectColor(&h, top_color, plain);
    }
}
