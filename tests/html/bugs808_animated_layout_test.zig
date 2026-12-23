//! A box whose element inherits a value that an animation writes on another one is laid out with it (GitHub #710: a read of a used
//! value lays the document out between two frames of an animation).
const std = @import("std");
const testing = std.testing;
const helpers = @import("edges_node_holders_helpers.zig");

fn inherited() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\document.body.style.margin = 0;
        \\document.body.innerHTML = '<div id=o style="font-size:10px"><span id=i><b id=b style="display:inline-block;width:2em;height:1em"></b></span></div>';
        \\globalThis.size = () => { const r = b.getBoundingClientRect(); return r.width + ' ' + r.height; };
        \\globalThis.grow = o.animate({ fontSize: ['10px', '30px'] }, 1000); grow.pause(); grow.currentTime = 0;
    );
    try expect(page, "size()", "20 10");
    // The element that is animated is read first, as script does, and then the layout.
    try page.run("grow.currentTime = 500;");
    try expect(page, "getComputedStyle(o).fontSize + ' ' + size()", "20px 40 20");
    try page.run("grow.currentTime = 750;");
    try expect(page, "size()", "50 25");
    // One that begins now, from the value under it.
    try page.run("grow.cancel(); globalThis.late = o.animate({ fontSize: '30px' }, 1000); late.pause(); late.currentTime = 500;");
    try expect(page, "getComputedStyle(o).fontSize + ' ' + size()", "20px 40 20");
}

fn expect(page: helpers.Page, source: []const u8, expected: []const u8) !void {
    const got = try page.evaluate(source);
    defer testing.allocator.free(got);
    try testing.expectEqualStrings(expected, got);
}

test "a box is laid out with the value it inherits from an animated element" {
    try helpers.onFreshThread(inherited);
}
