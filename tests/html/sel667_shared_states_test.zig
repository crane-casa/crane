//! An element that takes the answers of an earlier one like it (style/match_sharing.zig) has the rules asked again that say more than their path does. A rule for the pointer in
//! an `@container` is asked for the pointer first there, as in a full match: the container that it names is not read for an element that the pointer is not over, whose style
//! would hang on the size of that container from then on.
//!
//! Debug builds match each such element in full as well, and panic where one read the pointer or the container and the other did not: they did here.
const std = @import("std");
const builtin = @import("builtin");
const testing = std.testing;
const dom = @import("dom");
const helpers = @import("edges_node_holders_helpers.zig");

fn states() !void {
    if (comptime builtin.mode != .debug) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\document.head.innerHTML = `<style>#wide { container-type: inline-size; width: 600px } .a { color: rgb(1, 2, 3) }
        \\  @container (min-width: 900px) { .a:hover { color: rgb(4, 5, 6) } } @container (max-width: 900px) { .a:active { order: 1 } }</style>`;
        \\document.body.innerHTML = '<div id=wide>' + '<p class=a>x</p>'.repeat(40) + '</div>';
        \\document.body.innerText;
    );
    const rare = (dom.style.engine.engineOf(page.browser.current_context.?.document_instance.?) orelse return error.NoStyleEngine).rare orelse return error.NoRareState;
    if (rare.shared_matches < 30 or rare.path_retests < 30) std.debug.print("of 40 elements {d} shared a match, for which {d} rules were asked again\n", .{ rare.shared_matches, rare.path_retests });
    try testing.expect(rare.shared_matches >= 30 and rare.path_retests >= 30);
    const answer = try page.evaluate(
        \\(() => {
        \\  const all = [...document.querySelectorAll('.a')], wide = document.getElementById('wide');
        \\  const said = () => [...new Set(all.map((e) => { const s = getComputedStyle(e); return `${s.color} ${s.order}`; }))].join();
        \\  const first = said(); wide.style.width = '1000px';
        \\  return `${first}; ${said()}`;
        \\})()
    );
    defer testing.allocator.free(answer);
    try testing.expectEqualStrings("rgb(1, 2, 3) 0; rgb(1, 2, 3) 0", answer);
}

test "a rule for the pointer in an @container reads no container for an element that takes another one's match" {
    try helpers.onFreshThread(states);
}
