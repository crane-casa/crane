//! Where a line ends between two characters. The layout had two places beside a space - behind a hyphen, and before and behind an ideograph - so
//! a line of Japanese began with a full stop or a closing bracket, `word-break: keep-all` did nothing (GitHub #1209), and a text with dashes
//! between its words ran out of its box (GitHub #1208).
//!
//! The rows are in sel667_line_ends.js, which a browser runs as it stands; line_breaks.zig has the rules, and holds them to Unicode's own test file.
const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

fn ends() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(@embedFile("sel667_line_ends.js"));
    const answer = try page.evaluate("lineEnds()");
    defer testing.allocator.free(answer);
    try testing.expectEqualStrings("ok", answer);
    // A page's text gets another language: its own, that of an element around it, or the one that the page says it is written in.
    const moved = try page.evaluate(
        \\(() => { const p = document.createElement('p'); p.style.cssText = 'font: 20px/20px Arial; width: 0; margin: 0; line-break: normal'; p.innerHTML = '<b>日〜日</b>'; document.body.append(p);
        \\  const lines = () => p.getBoundingClientRect().height / 20, is = [lines()]; p.lang = 'ja'; is.push(lines()); p.lang = 'fr'; is.push(lines()); document.documentElement.lang = 'zh'; is.push(lines()); p.removeAttribute('lang'); is.push(lines());
        \\  document.documentElement.removeAttribute('lang'); is.push(lines()); const meta = document.createElement('meta'); meta.httpEquiv = 'content-language'; meta.content = 'ja'; document.head.append(meta); is.push(lines()); return is.join(' '); })()
    );
    defer testing.allocator.free(moved);
    try testing.expectEqualStrings("2 3 2 2 3 2 3", moved);
}

test "a line ends between two characters where CSS and Unicode have it" {
    try helpers.onFreshThread(ends);
}
