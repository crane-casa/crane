//! The pieces of a drawing's texts (protocol 6.9 textBoxes; GitHub #1191): a DevTools snapshot has a box for each stretch of letters that stand side by
//! side, and which characters of the Text node they are. A letter that has a place of its own begins a new one, and so does the letter behind a space
//! that is collapsed.
//!
//! Chrome 160 has the same pieces and characters. The boxes that it answers in a snapshot are not where it paints the letters: they are twice as far and
//! twice as large in a drawing that is shown twice as large (each is scaled a second time), and so no client can use them.
const std = @import("std");
const testing = std.testing;
const browser_mod = @import("browser");
const html = @import("html");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const Browser = browser_mod.Browser;

/// The boxes of the Text nodes in the element with `id`, one after the other: "first-last x,y width by height", and a "|" behind each node.
fn boxesIn(document: *runtime.Instance, id: []const u8, out: *std.ArrayList(u8)) !void {
    const element = (try interfaces.Document.call_getElementById(document, runtime.DOMString.initInterned(id))) orelse return error.NoElement;
    var child = try interfaces.Node.get_firstChild(element);
    while (child) |node| : (child = try interfaces.Node.get_nextSibling(node)) {
        if (try interfaces.Node.get_nodeType(node) != 3) continue;
        const boxes = try html.layout_reads.textBoxes(node, .none, testing.allocator);
        defer testing.allocator.free(boxes);
        for (boxes) |box| {
            const rect = box.rect;
            try out.print(testing.allocator, "{d}-{d} {d},{d} {d} by {d} ", .{ box.first, box.last, @round(rect.x), @round(rect.y), @round(rect.width), @round(rect.height) });
        }
        try out.appendSlice(testing.allocator, "| ");
    }
}

test "each stretch of letters of a drawing's text is a box of its own, with its characters (GitHub #1191)" {
    const browser = try Browser.init(testing.allocator, .{ .snapshot_path = "" });
    defer browser.deinit();
    try browser.navigate("about:blank", .window);
    const context = browser.current_context orelse return error.NoPage;
    try context.loadHTML(
        \\<!doctype html><body style="margin: 0"><svg width="200" height="60" viewBox="0 0 100 30" font-family="Ahem" font-size="5" style="display: block">
        \\<text id="some" x="10 40" y="10">abcd <tspan id="within">ef</tspan>  g</text><text id="turned" transform="translate(50 20) rotate(90)">xy</text>
        \\<text id="none" display="none">no</text></svg><p id="page" style="margin: 0; font: 10px/1 Ahem">zz</p>
    , .{ .base_url = "http://sel667.test/drawn-texts.html" });
    const document = context.document_instance.?;
    var said: std.ArrayList(u8) = .empty;
    defer said.deinit(testing.allocator);
    for ([_][]const u8{ "some", "within", "turned", "none", "page" }) |id| {
        try boxesIn(document, id, &said);
        try said.append(testing.allocator, '\n');
    }
    // A letter is 10 px wide and high here, 8 of them over the line that it stands on.
    try testing.expectEqualStrings(
        \\0-1 20,12 10 by 10 1-5 80,12 40 by 10 | 0-1 140,12 10 by 10 2-3 150,12 10 by 10 | 
        \\0-2 120,12 20 by 10 | 
        \\0-2 98,40 10 by 20 | 
        \\| 
        \\0-2 0,60 20 by 10 | 
        \\
    , said.items);
}
