//! GitHub #2495: a class that goes from an element changes the box of one further down, and the layout hears of that where the element in between is one of which
//! an update has everything to do: it got its first style from a read, and has a ::before, or is a slot, in a page that declares a transition.
//!
//! In such a page the elements that a change reaches are told to the layout by the next update of the styles. A read that asks for a used size and makes no update,
//! as `getComputedStyle(e).height` does, has the layout look for them itself, by the marks on what is above them. It stopped at a mark that says "all that is in
//! here", so the box below it kept its old size until something else moved it. (Found by random pages.)
const std = @import("std");
const helpers = @import("edges_node_holders_helpers.zig");

const pages = [_]struct { what: []const u8, script: []const u8 }{
    .{ .what = "the element has a ::before", .script =
    \\document.body.innerHTML = '<div class=a><div><p class=c></p></div></div>'; root = document.body;
    },
    .{ .what = "one further down has a ::before", .script =
    \\document.body.innerHTML = '<div class=a><div class=m><div><p class=c></p></div></div></div>'; root = document.body;
    },
    .{ .what = "a slot is in between, which shows what it has itself", .script =
    \\document.body.innerHTML = '<div></div>'; root = document.body.firstChild.attachShadow({ mode: 'open' });
    \\root.innerHTML = '<style>p { margin: 0; height: 10px } .a .c { height: 50px }</style><div class=a><slot><div><p class=c></p></div></slot></div>';
    },
};

fn heard() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\document.head.innerHTML = '<style>p { margin: 0; height: 10px } .a::before, .m::before { content: ""; display: block; height: 1px } .a .c { height: 50px } q { transition: color 1s }</style>';
        \\globalThis.root = null; globalThis.height = () => getComputedStyle(document.body).height;
    );
    for (pages) |one| {
        errdefer std.debug.print("{s}\n", .{one.what});
        try page.run(one.script);
        try page.run(
            \\{ const before = height(), a = root.querySelector('.a'); a.className = 'z'; const gone = height(); a.className = 'a'; const back = height();
            \\const own = document.querySelector('.a') ? 1 : 0, more = root.querySelector('.m') ? 1 : 0, said = [before, gone, back].join();
            \\const right = [50 + own + more, 10 + more, 50 + own + more].map((n) => n + 'px').join(); if (said !== right) throw new Error(said + ' for ' + right); }
        );
    }
}

test "the layout hears of an element that a class above reaches, through one of which all is to be styled" {
    try helpers.onFreshThread(heard);
}
