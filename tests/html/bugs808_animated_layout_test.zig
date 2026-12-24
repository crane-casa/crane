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

fn own() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\document.body.style.margin = 0;
        \\document.head.innerHTML = '<style>#o::before{content:"";display:block;height:5px}#o{transition:width 100s linear}</style>';
        \\document.body.innerHTML = '<div id=o style="width:10px"></div><p id=p style="margin:0;height:3px"></p>';
        \\globalThis.size = () => o.getBoundingClientRect().width + ' ' + getComputedStyle(o).width + ' ' + p.getBoundingClientRect().y;
        \\globalThis.at = (animation, time) => { animation.pause(); animation.currentTime = time; };
    );
    try expect(page, "size()", "10 10px 5");
    // No style is read between the steps: the layout asks what the animation moved.
    try page.run("globalThis.wide = o.animate({ width: ['100px', '300px'] }, 1000); at(wide, 0);");
    try expect(page, "size()", "100 100px 5");
    try page.run("at(wide, 500)");
    try expect(page, "size()", "200 200px 5");
    // With one of its pseudo-element beside it.
    try page.run("globalThis.high = o.animate({ height: ['5px', '45px'] }, { duration: 1000, pseudoElement: '::before' }); at(high, 500);");
    try expect(page, "size()", "200 200px 25");
    // Another effect, and none: what it was for is laid out without it.
    try page.run("wide.effect.setKeyframes({ width: ['0px', '20px'] })");
    try expect(page, "size()", "10 10px 25");
    try page.run("wide.effect.target = p; high.cancel()");
    try expect(page, "size() + ' ' + p.getBoundingClientRect().width", "10 10px 5 10");
    try page.run("at(wide, 750); wide.cancel()");
    try expect(page, "size() + ' ' + (p.getBoundingClientRect().width > 100)", "10 10px 5 true");
    // A transition is one of them.
    try page.run("getComputedStyle(o).width; o.style.width = '110px'; getComputedStyle(o).width; globalThis.slow = o.getAnimations()[0]; at(slow, 50000);");
    try expect(page, "size()", "60 60px 5");
    try page.run("slow.finish()");
    try expect(page, "size()", "110 110px 5");
}

test "an animated box is laid out at the time that its animation has" {
    try helpers.onFreshThread(own);
}
