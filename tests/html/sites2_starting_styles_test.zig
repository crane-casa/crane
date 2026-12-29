//! An element that begins no transition has no starting style looked for (GitHub #2261).
//!
//! What the rules in @starting-style say is where a transition of an element begins that was not there or not shown before (CSS Transitions 2, 3.3), and nothing
//! else reads it. Each element of a page with one such rule, for a menu or a dialog that is not open, was matched by all rules a second time when it got its first
//! style, whether it has a transition or not: 143 of 1,763 million cycles until a recorded page of a note-taking service has loaded.
const std = @import("std");
const testing = std.testing;
const dom = @import("dom");
const helpers = @import("edges_node_holders_helpers.zig");

fn onlyWhereOneBegins() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run("document.head.innerHTML = '<style>@starting-style { .menu { opacity: 0 } .still { opacity: 0 } } .menu { transition: opacity 100s } .none { transition: none 100s } p::before { content: \"x\" }</style>';");
    var counts: dom.work_counts.Counts = .{};
    {
        const counting = dom.work_counts.overrideForTest(&counts);
        defer counting.restore();
        try page.run("document.body.innerHTML = '<p>x</p>'.repeat(200) + '<div class=still>x</div><div class=none>x</div><div class=menu>x</div>'; document.body.offsetHeight; " ++
            "const said = [...document.getAnimations()].map((a) => a.transitionProperty + ' of ' + a.effect.target.className).join(); if (said !== 'opacity of menu') throw 'transitions: ' + said; " ++
            "if (getComputedStyle(document.querySelector('.still')).opacity !== '1') throw 'a rule for the start stays';");
    }
    if (counts.starting_styles != 1) std.debug.print("{d} starting styles looked for, of one element with a transition\n", .{counts.starting_styles});
    try testing.expectEqual(@as(u64, 1), counts.starting_styles);
}

test "an element that begins no transition has no starting style looked for" {
    try helpers.onFreshThread(onlyWhereOneBegins);
}
