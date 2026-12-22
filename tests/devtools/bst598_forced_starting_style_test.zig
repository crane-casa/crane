//! CSS.forceStartingStyle: the element is styled as in its starting style -
//! its @starting-style rules join its cascade - until the command is sent
//! again with `forced: false`, the domain is disabled or the session goes
//! (GitHub #769). Before, the command was answered and recorded, and nothing
//! read the record.
//!
//! What Chrome 159 answers for the same page, asked over its protocol: the
//! rules match as any other (order and specificity decide against the
//! element's other rules), `display: none` among them applies, children
//! inherit and ::before takes them, and a transition runs to the forced
//! style and back.

const std = @import("std");
const testing = std.testing;
const give_up = @import("give_up");
const harness = @import("cdpd1_harness.zig");
const Harness = harness.Harness;

/// No double quotes: the harness puts the URL into its JSON as it is.
const page = "data:text/html,<style>p{color:rgb(1,1,1)} p::before{content:'x';color:rgb(3,3,3)}" ++
    "@starting-style{p{color:rgb(200,0,0)} p::before{color:rgb(123,0,0)} %23gone{display:none} %23late{color:rgb(0,0,200);background-color:rgb(0,0,100)}}" ++
    "%23late{color:rgb(9,9,9)} %23moving{transition:color 10s linear}</style>" ++
    "<p id=t>t<b id=child>child</b></p><p id=other>o</p><p id=gone>g</p><p id=late>l</p><p id=moving>m</p>" ++
    "<iframe srcdoc='<style>p{color:rgb(1,1,1)} @starting-style{p{color:rgb(200,0,0)}}</style><p id=f>f</p>'></iframe>";

fn expectRead(h: *Harness, source: []const u8, expected: []const u8) !void {
    const got = try h.host.evaluate(h.allocator, h.tab, source, .{}, give_up.hostCall(give_up.default_ms));
    defer got.deinit(h.allocator);
    const value = try std.fmt.allocPrint(h.arena(), "{{\"type\":\"string\",\"value\":\"{s}\"}}", .{expected});
    try testing.expectEqualStrings(value, got.json);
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

/// The page loaded with DOM and CSS enabled: its described tree.
fn setUp(h: *Harness) !std.json.Value {
    try h.load(page);
    // The starting style's own transition, at the first style, ends here.
    try h.run("getComputedStyle(moving).color; document.getAnimations().forEach((a) => a.finish())");
    _ = try h.call("DOM.enable", "{}");
    const document = try h.call("DOM.getDocument", "{\"depth\":-1,\"pierce\":true}");
    _ = try h.call("CSS.enable", "{}");
    return document.object.get("root").?;
}

fn force(h: *Harness, root: std.json.Value, id: []const u8, forced: bool) !void {
    const node_id = nodeIdOf(root, id) orelse return error.NoSuchNode;
    const params = try std.fmt.allocPrint(h.arena(), "{{\"nodeId\":{d},\"forced\":{}}}", .{ node_id, forced });
    _ = try h.call("CSS.forceStartingStyle", params);
}

const color_of = "((e, pseudo) => getComputedStyle(e, pseudo).color)";
const top_color = color_of ++ "(t)";
const frame_color = "frames[0].getComputedStyle(frames[0].f).color";
const plain = "rgb(1, 1, 1)";
const starting = "rgb(200, 0, 0)";

test "CSS.forceStartingStyle gives the element its starting style, and its children and ::before theirs, until it is unforced; no other element" {
    var h: Harness = undefined;
    try h.init(testing.allocator);
    defer h.deinit();
    const root = try setUp(&h);
    try expectRead(&h, top_color, plain);
    try expectRead(&h, color_of ++ "(t, '::before')", "rgb(3, 3, 3)");
    try force(&h, root, "t", true);
    try expectRead(&h, top_color, starting);
    try expectRead(&h, color_of ++ "(child)", starting);
    try expectRead(&h, color_of ++ "(t, '::before')", "rgb(123, 0, 0)");
    try expectRead(&h, color_of ++ "(other)", plain);
    try force(&h, root, "t", false);
    try expectRead(&h, top_color, plain);
    try expectRead(&h, color_of ++ "(child)", plain);
    try expectRead(&h, color_of ++ "(t, '::before')", "rgb(3, 3, 3)");
}

test "a forced starting style is the cascade's: a later rule wins over it, and its display: none applies" {
    var h: Harness = undefined;
    try h.init(testing.allocator);
    defer h.deinit();
    const root = try setUp(&h);
    const late = "((s) => s.color + ' ' + s.backgroundColor)(getComputedStyle(late))";
    const gone = "getComputedStyle(gone).display";
    try expectRead(&h, late, "rgb(9, 9, 9) rgba(0, 0, 0, 0)");
    try expectRead(&h, gone, "block");
    try force(&h, root, "late", true);
    try force(&h, root, "gone", true);
    try expectRead(&h, late, "rgb(9, 9, 9) rgb(0, 0, 100)");
    try expectRead(&h, gone, "none");
    try force(&h, root, "late", false);
    try force(&h, root, "gone", false);
    try expectRead(&h, late, "rgb(9, 9, 9) rgba(0, 0, 0, 0)");
    try expectRead(&h, gone, "block");
}

test "an element with a transition moves to its forced starting style, and back" {
    var h: Harness = undefined;
    try h.init(testing.allocator);
    defer h.deinit();
    const root = try setUp(&h);
    const moving = "getComputedStyle(moving).color";
    const running = "getComputedStyle(moving).color && String(moving.getAnimations().length)";
    try expectRead(&h, moving, plain);
    try force(&h, root, "moving", true);
    try expectRead(&h, running, "1");
    try h.run("moving.getAnimations().forEach((a) => a.finish())");
    try expectRead(&h, moving, starting);
    try force(&h, root, "moving", false);
    try expectRead(&h, running, "1");
    try h.run("moving.getAnimations().forEach((a) => a.finish())");
    try expectRead(&h, moving, plain);
}

test "a starting style forced in a frame's document, and one that ends with the domain or the session" {
    for ([_]bool{ false, true }) |detach| {
        var h: Harness = undefined;
        try h.init(testing.allocator);
        defer h.deinit();
        const root = try setUp(&h);
        try expectRead(&h, frame_color, plain);
        try force(&h, root, "f", true);
        try force(&h, root, "t", true);
        try expectRead(&h, frame_color, starting);
        try expectRead(&h, top_color, starting);
        if (detach) h.detach(0) else _ = try h.call("CSS.disable", "{}");
        try expectRead(&h, frame_color, plain);
        try expectRead(&h, top_color, plain);
    }
}
