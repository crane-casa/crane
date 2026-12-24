//! Lane bst598 (GitHub #1100): what an element's match asks is the same for each element of its path, whichever of them is the first.
//!
//! A walk has a filter of the names above the element that it is at, which rejects a rule for `.menu :hover` where nothing above is a `.menu`
//! (dom.style.ancestor_filter). It begins with the thirty-third rule that names an ancestor, as what it saves on fewer is less than it costs. An
//! element that recorded what its path's rules say (dom.style.match_sharing) before that was asked for its focus by a rule that the filter
//! rejects, and those after it are asked too. A Debug build matches each of them in full beside it, and found that the full match, which had the
//! filter by then, asks for less.
//!
//! The rules are those of css/selectors/invalidation/focus-pseudo-classes-when-ancestor-changes.html, one at a time, so that some thirty elements
//! come before the filter.
const std = @import("std");
const testing = std.testing;
const helpers = @import("edges_node_holders_helpers.zig");

fn statesBelowNothing() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\document.head.innerHTML = '<style></style>'; document.body.innerHTML = '<section id="all">' + '<div><p>text</p></div>'.repeat(60) + '<div><p id="last" tabindex="0">text</p></div></section>';
        \\const [sheet, all, last, first] = ['style', '#all', '#last', 'p'].map((one) => document.querySelector(one));
        \\const is = (what, want) => { void document.body.offsetHeight; void document.body.innerText; const got = getComputedStyle(last).order + getComputedStyle(first).order; if (got !== want) throw new Error(what + ': ' + got + ', not ' + want); };
        \\for (const [state, focused, blurred] of [[':focus', '10', '00'], [':focus-within', '10', '00'], [':is(:focus, .other)', '10', '00'], [':not(:focus)', '01', '11'], [':hover', '00', '00'], [':active', '00', '00'], [':target', '00', '00']]) {
        \\  sheet.textContent = `.menu ${state} { order: 1 }`; last.focus(); is(state + ' below nothing', '00');
        \\  all.className = 'menu'; is(state + ' below a menu', focused); last.blur(); is(state + ' without the focus', blurred);
        \\  all.className = ''; is(state + ' below nothing again', '00');
        \\}
    );
}

test "bst598 filtered path: the elements of a path ask for the states that rules ask for which may match them, from the first on" {
    try helpers.onFreshThread(statesBelowNothing);
}

comptime {
    _ = testing;
}
