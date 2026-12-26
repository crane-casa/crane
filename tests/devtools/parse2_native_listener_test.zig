//! An SVG animation that begins with a click listens at the element that is clicked with a listener of the platform's own (GitHub #1195): a client
//! that asks for the element's listeners is told of the page's alone, as in Chrome.
const std = @import("std");
const testing = std.testing;
const harness = @import("cdpd1_harness.zig");
const replay = @import("cdpr_replay.zig");

test "parse2_native_listener: a client is told of the page's listeners, and not of an animation's" {
    var gpa = replay.LeakChecked.init;
    defer testing.expectEqual(.ok, gpa.deinit()) catch {};
    var h: harness.Harness = undefined;
    try h.init(gpa.allocator());
    defer h.deinit();
    _ = try h.call("Page.enable", "{}");
    const before = h.seen.items.len;
    _ = try h.call("Page.navigate", "{\"url\":\"data:text/html,<svg><rect id=r onclick='begun=1'><set id=a attributeName=fill to=red begin=click /></rect></svg><script>a.onbegin=()=>console.log(1)</script>\"}");
    _ = try h.waitEvent("Page.loadEventFired", before);
    const found = try h.call("Runtime.evaluate", "{\"expression\":\"r\"}");
    const id = found.object.get("result").?.object.get("objectId").?.string;
    const told = try h.call("DOMDebugger.getEventListeners", try std.fmt.allocPrint(h.arena(), "{{\"objectId\":{f}}}", .{std.json.fmt(id, .{})}));
    const listeners = told.object.get("listeners").?.array.items;
    try testing.expectEqual(1, listeners.len);
    try testing.expectEqualStrings("click", listeners[0].object.get("type").?.string);
    // The attribute's, which is a function that the page wrote.
    try testing.expect(listeners[0].object.get("lineNumber") != null);
}
