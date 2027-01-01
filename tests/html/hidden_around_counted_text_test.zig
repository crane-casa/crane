//! An element is hidden in the same step in which something in it got another style, whose ::before shows a counter (GitHub #2581). The layout reads the one inside
//! first. Its ::before says nothing any more, for in a hidden element nothing counts (CSS Lists 3 4.5), while its box stands until the report of the element around it
//! is read. A Debug build took that for an answer of the style that was wrong, and ended.
//!
//! - Asked: each way in which the element around it goes, and what the page shows when it comes back.
const std = @import("std");
const helpers = @import("edges_node_holders_helpers.zig");

const a = std.testing.allocator;

const Case = struct { what: []const u8, around: []const u8, step: []const u8 };

const cases = [_]Case{
    .{ .what = "an animation hides it, and a style in it was read before", .around = "d", .step = "p.className = 'c k'; getComputedStyle(b).color; hide()" },
    .{ .what = "a style in it is read after that", .around = "d", .step = "p.className = 'c k'; hide(); getComputedStyle(b).color" },
    .{ .what = "the whole body goes", .around = "document.body", .step = "p.className = 'c k'; getComputedStyle(b).color; hide()" },
    .{ .what = "the animation has the last word of a style attribute", .around = "d", .step = "p.style.counterIncrement = 'k 8'; getComputedStyle(b).color; hide()" },
    .{ .what = "nothing counts in it", .around = "d", .step = "p.style.color = 'red'; getComputedStyle(b).color; hide()" },
};

fn hidden() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run("document.head.innerHTML = '<style>.c::before { content: counter(k, lower-roman) } .k { counter-increment: k 8 }</style>';");
    for (cases) |case| {
        errdefer std.debug.print("{s}\n", .{case.what});
        const script = try std.fmt.allocPrint(a,
            \\document.body.innerHTML = '<div id=d><p class=c id=p>text<b id=b>b</b></p></div>';
            \\var moves = {s}.animate({{ display: ['none', 'block'] }}, 1e9); moves.currentTime = 4e8;
            \\var hide = () => {{ moves.currentTime = 0; }};
            \\var before = b.getBoundingClientRect().x;
            \\{s};
            \\var gone = document.body.offsetHeight + ' ' + b.getClientRects().length;
            \\moves.currentTime = 4e8;
            \\var back = b.getBoundingClientRect().x;
            \\moves.cancel();
            \\{{ const anew = document.createElement('div'); anew.innerHTML = d.innerHTML.replaceAll(' id=', ' title='); d.replaceWith(anew); globalThis.made = anew.querySelector('b').getBoundingClientRect().x; }}
        , .{ case.around, case.step });
        defer a.free(script);
        try page.run(script);
        const says = try page.evaluate("gone + (back === made ? ' as it is made anew' : ' ' + back + ' and made anew ' + made)");
        defer a.free(says);
        try std.testing.expectEqualStrings("0 0 as it is made anew", says);
    }
}

test "an element that is hidden while something in it that shows a counter has another style takes that with it" {
    try helpers.onFreshThread(hidden);
}
