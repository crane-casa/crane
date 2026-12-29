//! A scroll container comes to rest on what it snaps to (GitHub #1656; CSS Scroll Snap 1): as the page opens, after a scroll of a script's, and when the layout changes. Crane left it
//! where it was told to go, so that a carousel stood between two cards, and the first one of a page 8 pixels from where the page had it.
//!
//! The rows are in sel667_scroll_snap.js, which a browser runs as it stands.
const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

fn rows() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(@embedFile("sel667_scroll_snap.js"));
    const answer = try page.evaluate("snapAnswers()");
    defer testing.allocator.free(answer);
    try testing.expectEqualStrings("ok", answer);
}

test "a scroll container rests on what it snaps to, and stays with it when the layout changes" {
    try helpers.onFreshThread(rows);
}

/// Nobody reads where anything is: the next frame has the container go with what it was snapped to, and the page hears of it.
fn unread() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\document.body.innerHTML = `<div id=s style="position: relative; width: 200px; height: 200px; overflow: auto; scroll-snap-type: y mandatory"><div id=a style="position: absolute; top: 0; width: 100px; height: 100px; scroll-snap-align: start"></div><div style="height: 1000px"></div></div>`;
        \\globalThis.heard = [s.scrollTop];
        \\s.onscrollend = () => heard.push('end ' + s.scrollTop);
    );
    try page.settle();
    try page.run("a.style.top = '10px'");
    try page.settle();
    const answer = try page.evaluate("heard.join()");
    defer testing.allocator.free(answer);
    try testing.expectEqualStrings("0,end 10", answer);
}

test "a scroll container goes with what it is snapped to in the next frame, also where nobody asks where that is" {
    try helpers.onFreshThread(unread);
}
