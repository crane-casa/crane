//! A Debug build makes each style the full way where it could have taken what came of the last such element, and compares the two
//! (dom.style.engine `checkKnown`). Making it writes the outcome down anew, in the place of the one that is compared, whose style
//! goes with its last holder. That was the table where the cache of styles had let go of it: the comparison read memory that was
//! given back, and the test that ran fell, on the pages that had more styles than the cache has room for (GitHub #2353).
//!
//! A build that ships takes the outcome and compares nothing.
const std = @import("std");
const builtin = @import("builtin");
const testing = std.testing;
const dom = @import("dom");
const helpers = @import("edges_node_holders_helpers.zig");

/// Three lists of the same rows. The first one's rows get another style by a class above them, which what is known of such rows is from then
/// on, and are hidden, of which nothing is written down. The cache lets go of its styles. That style has no holder left but what is
/// known. Then the rows of another list come to it, by `step`: the second of them has its style from the cache again, and what came
/// of it is written down in the place of what it is compared with.
fn comparedWithTheLastOne(step: []const u8) !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\const list = '<div class=section>' + '<div class=card><h3 class=title>Headline</h3></div>'.repeat(6) + '</div>';
        \\document.body.innerHTML = '<style>.section.zone .title { color: rgb(0, 120, 0) } .section.off .title { display: none }</style>' + list.repeat(3);
        \\globalThis.sections = [...document.querySelectorAll('.section')];
        \\globalThis.colors = (at) => String([...new Set([...sections[at].querySelectorAll('.title')].map((title) => getComputedStyle(title).color))]);
        \\document.body.clientHeight;
        \\sections[0].classList.add('zone'); document.body.clientHeight;
        \\sections[1].classList.add('zone'); document.body.clientHeight;
        \\for (const at of [0, 1]) { sections[at].classList.add('off'); document.body.clientHeight; }
    );
    const engine = dom.style.engine.engineOf(page.browser.current_context.?.document_instance.?) orelse return error.NoStyleEngine;
    const rare = engine.rare orelse return error.NoRareState;
    const cache = engine.matched_properties orelse return error.NoCache;
    const known = rare.known_restyles;
    cache.clear();
    try page.run(step);
    // There was something to compare for each of the six rows, but for the first one that a script reads: that read goes on from no other.
    const compared = rare.known_restyles - known;
    if (compared < 5) std.debug.print("{d} compared by: {s}\n", .{ compared, step });
    try testing.expect(compared >= 5);
}

fn byAnUpdateAndByReads() !void {
    if (builtin.mode != .debug) return error.SkipZigTest;
    try comparedWithTheLastOne("sections[2].classList.add('zone'); document.body.clientHeight; if (colors(2) !== 'rgb(0, 120, 0)') throw new Error(colors(2))");
    try comparedWithTheLastOne("sections[2].classList.add('zone'); if (colors(2) !== 'rgb(0, 120, 0)') throw new Error(colors(2))");
}

test "what is known of an element's next style is compared with it though nobody else holds that style any more" {
    try helpers.onFreshThread(byAnUpdateAndByReads);
}
