//! What the animations of a page's drawings say (dom.smil.document_animations) is found before the styles of the page are made, all of which have one key: the state of the page
//! as it was when the walk over it began. Whoever asked for these values first made them anew, and that was the walk itself, at the first svg element that it came to: every
//! style of the page was an old one then, those made a moment before too, and the next update made each of them again.
//!
//! Debug builds hold a walk to its key, and panic where that moves in the middle: they did in each of these steps. A release build said so on its error output, and began anew.
const std = @import("std");
const builtin = @import("builtin");
const testing = std.testing;
const helpers = @import("edges_node_holders_helpers.zig");

fn stepsOf(html: []const u8, change: []const u8, expected: []const u8) !void {
    if (comptime builtin.mode != .debug) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    const make = try std.fmt.allocPrint(testing.allocator, "document.body.innerHTML = `{s}<svg width=40 height=40><rect id=last width=10 height=10 /></svg><p>after</p>`; const $ = (id) => document.getElementById(id), read = () => document.documentElement.getBoundingClientRect().height;", .{html});
    defer testing.allocator.free(make);
    try page.run(make);
    // (At one second of each, where they stand still: the page is done with its frames.)
    try page.run("for (const svg of document.querySelectorAll('svg')) { svg.pauseAnimations(); svg.setCurrentTime(1); }");
    try page.settle();
    const ask = try std.fmt.allocPrint(testing.allocator, "(() => {{ read(); {s}; read(); return [...document.querySelectorAll('svg *')].map((e) => getComputedStyle(e).display === 'inline' ? 1 : 0).join(''); }})()", .{change});
    defer testing.allocator.free(ask);
    const answer = try page.evaluate(ask);
    defer testing.allocator.free(answer);
    try testing.expectEqualStrings(expected, answer);
}

const drawing = "<div id=x><svg width=40 height=40><rect id=r width=10 height=10><animate attributeName=fill from=red to=blue dur=9s repeatCount=indefinite /></rect></svg></div>";

fn removed() !void {
    try stepsOf(drawing, "$('x').remove()", "1");
}

test "a drawing with an animation leaves the page, and the styles are made once" {
    try helpers.onFreshThread(removed);
}

fn inserted() !void {
    try stepsOf("<div id=x></div>", "$('x').innerHTML = '<svg width=40 height=40><rect width=10 height=10><animate attributeName=fill from=red to=blue dur=9s repeatCount=indefinite /></rect></svg>'", "111");
}

test "the first drawing with an animation comes to a page that has loaded" {
    try helpers.onFreshThread(inserted);
}

fn moved() !void {
    try stepsOf(
        "<svg width=40 height=40><g id=g transform='translate(1)'><animateTransform attributeName=transform type=translate from=0 to=5 dur=9s repeatCount=indefinite additive=sum /><rect width=10 height=10 /></g></svg>",
        "$('g').setAttribute('transform', 'translate(3)')",
        "1111",
    );
}

test "the attribute that an animation adds to is another one" {
    try helpers.onFreshThread(moved);
}
