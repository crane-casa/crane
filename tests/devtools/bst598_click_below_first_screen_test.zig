//! A click sent by coordinates reaches what is on the screen, below a page's
//! first screen too, when the body has a height of its own and hides its
//! overflow (GitHub #788): `html, body { height: 100% }` with `body {
//! overflow-x: hidden }`, as many sites have it. The body's overflow is then
//! the viewport's (CSS Overflow 3 3.1.4) and clips nothing. Before, the hit
//! test clipped at the body's box, one screen tall, and answered the root
//! element for everything below it.

const std = @import("std");
const testing = std.testing;
const give_up = @import("give_up");
const harness = @import("cdpd1_harness.zig");
const Harness = harness.Harness;

/// No double quotes: the harness puts the URL into its JSON as it is.
const page = "data:text/html,<!doctype html><style>html,body{height:100%25;margin:0} body{overflow-x:hidden} " ++
    "button{display:block;margin:1200px 0 0 20px;width:200px;height:40px}</style>" ++
    "<body><button id=buy>Buy</button><div style='height:2000px'></div>" ++
    "<script>var clicked = []; document.addEventListener('click', (e) => clicked.push(e.target.id || e.target.localName));</script>";

fn expectRead(h: *Harness, source: []const u8, expected: []const u8) !void {
    const got = try h.host.evaluate(h.allocator, h.tab, source, .{}, give_up.hostCall(give_up.default_ms));
    defer got.deinit(h.allocator);
    const value = try std.fmt.allocPrint(h.arena(), "{{\"type\":\"string\",\"value\":\"{s}\"}}", .{expected});
    try testing.expectEqualStrings(value, got.json);
}

test "elementFromPoint and a DevTools click hit the button on the screen of a scrolled page whose body is one screen tall and hides its overflow" {
    var h: Harness = undefined;
    try h.init(testing.allocator);
    defer h.deinit();
    try h.load(page);
    try h.run("scrollTo(0, 1100)");
    try expectRead(&h, "scrollY + ' ' + buy.getBoundingClientRect().top", "1100 100");
    try expectRead(&h, "document.elementFromPoint(120, 120).id || document.elementFromPoint(120, 120).localName", "buy");
    for ([_][]const u8{ "mousePressed", "mouseReleased" }) |event| {
        const params = try std.fmt.allocPrint(h.arena(), "{{\"type\":\"{s}\",\"x\":120,\"y\":120,\"button\":\"left\",\"clickCount\":1}}", .{event});
        _ = try h.call("Input.dispatchMouseEvent", params);
    }
    try expectRead(&h, "clicked.join()", "buy");
}
