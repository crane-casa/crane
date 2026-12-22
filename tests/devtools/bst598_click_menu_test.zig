//! A menu that hangs out of a bar with `overflow: hidden` can be clicked
//! (GitHub #797): a positioned box is clipped by, and counts in the scroll
//! size of, the boxes of its containing block chain alone (CSS Overflow 3 2),
//! as Chrome, Firefox and Safari have it. A bar that is not positioned
//! contains no menu that is, so the menu is on the screen; before, the hit
//! test clipped it at the bar, and a click landed on what is behind it.

const std = @import("std");
const testing = std.testing;
const give_up = @import("give_up");
const harness = @import("cdpd1_harness.zig");
const Harness = harness.Harness;

/// No double quotes: the harness puts the URL into its JSON as it is. And no "#", which would start the URL's fragment.
const page = "data:text/html,<!doctype html><style>body{margin:0} [id=bar],[id=rel]{overflow:hidden;width:200px;height:20px} " ++
    "[id=rel]{position:relative;margin-top:100px} button{position:absolute;left:0;top:40px;width:80px;height:20px} [id=pinned]{position:fixed;top:70px}</style>" ++
    "<body><div id=bar><button id=item>Item</button><button id=pinned>Pin</button></div><div id=rel><button id=inside>In</button></div>" ++
    "<script>var clicked = []; document.addEventListener('click', (e) => clicked.push(e.target.id || e.target.localName));" ++
    "var at = (x, y) => { const e = document.elementFromPoint(x, y); return e.id || e.localName; };</script>";

fn expectRead(h: *Harness, source: []const u8, expected: []const u8) !void {
    const got = try h.host.evaluate(h.allocator, h.tab, source, .{}, give_up.hostCall(give_up.default_ms));
    defer got.deinit(h.allocator);
    const value = try std.fmt.allocPrint(h.arena(), "{{\"type\":\"string\",\"value\":\"{s}\"}}", .{expected});
    try testing.expectEqualStrings(value, got.json);
}

test "elementFromPoint and a DevTools click hit a menu that hangs out of a bar with overflow: hidden, absolute or fixed, but not one the bar contains" {
    var h: Harness = undefined;
    try h.init(testing.allocator);
    defer h.deinit();
    try h.load(page);
    try expectRead(&h, "[at(10, 50), at(10, 80), at(10, 170)].join()", "item,pinned,html");
    try expectRead(&h, "[bar.scrollHeight, rel.scrollHeight].join()", "20,60");
    for ([_][]const u8{ "mousePressed", "mouseReleased" }) |event| {
        const params = try std.fmt.allocPrint(h.arena(), "{{\"type\":\"{s}\",\"x\":10,\"y\":50,\"button\":\"left\",\"clickCount\":1}}", .{event});
        _ = try h.call("Input.dispatchMouseEvent", params);
    }
    try expectRead(&h, "clicked.join()", "item");
}
