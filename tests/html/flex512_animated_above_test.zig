//! What an animation of an element makes of the values that are inherited from it begins no transition below it (GitHub #2481, which the random pages of
//! flex512_restyle_memo_test.zig found: whether one began there hung on how exactly a change was told).
const std = @import("std");
const testing = std.testing;
const helpers = @import("edges_node_holders_helpers.zig");

/// Each of 12 pages in which the color of a list's parent, or of what is around that, is animated by a script, while something else changes too, or nothing
/// does; and 8 in which the animation goes on between two looks, or ends. What is said of each is its color and what has begun a transition. Chrome 159 and
/// Firefox 162 begin no transition of the color in the first ten, and Safari 27.3 in each (December 31, 2026); in the last two all three do, from the color
/// that the list had of its own: to rgb(9, 9, 9) in Firefox and Safari, to what there is without the animation in Chrome.
fn eachChange() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\document.head.innerHTML = '<style>.x { margin-left: 6px } .y { padding-left: 1px } span :has(.c) { margin-left: 4px } .k { color: rgb(60, 60, 60) }</style>';
        \\document.body.innerHTML = '<div id=host></div>';
        \\globalThis.color = (e) => getComputedStyle(e).color.match(/\d+/)[0];
        \\globalThis.changes = [() => {}, () => gone.remove(), () => p.classList.add('x'), () => g.classList.add('x'), () => u.classList.add('y'), () => u.classList.remove('k')];
        \\globalThis.build = (own) => {
        \\  host.innerHTML = '<div id=g><div id=p><ul id=u style="transition: 1000000s steps(3, jump-start)"></ul><div id=gone><i class=c></i></div></div></div>';
        \\  if (own) u.className = 'k';
        \\  for (const e of [g, p, u]) color(e);
        \\};
        \\globalThis.begun = () => color(u) + u.getAnimations().map((a) => ' ' + a.transitionProperty).join('');
    );
    for (0..6) |change| for ([_][]const u8{ "g", "p" }) |on| {
        errdefer std.debug.print("change {d}, on {s}\n", .{ change, on });
        const source = try std.fmt.allocPrint(testing.allocator, "build({d} === 5); {s}.animate({{ color: ['rgb(9, 9, 9)', 'rgb(9, 9, 9)'] }}, 1e9); changes[{d}](); begun()", .{ change, on, change });
        defer testing.allocator.free(source);
        const got = try page.evaluate(source);
        defer testing.allocator.free(got);
        try testing.expectEqualStrings(switch (change) {
            4 => "9 padding-left",
            // (A third of the way from 60 to 9.)
            5 => "43 color",
            else => "9",
        }, got);
    };
    // It goes on, from 10 to 50, and is over.
    for (1..5) |change| for ([_][]const u8{ "g", "p" }) |on| {
        errdefer std.debug.print("while it goes on: change {d}, on {s}\n", .{ change, on });
        const source = try std.fmt.allocPrint(testing.allocator,
            \\(() => {{ build(false); const moves = {s}.animate({{ color: ['rgb(0, 0, 0)', 'rgb(100, 100, 100)'] }}, {{ duration: 1000, easing: 'steps(10)' }}); moves.pause(); moves.currentTime = 100;
            \\const first = begun(); moves.currentTime = 500; changes[{d}](); const second = begun(); moves.cancel(); {s}.classList.toggle('x'); return first + ', ' + second + ', ' + begun(); }})()
        , .{ on, change, on });
        defer testing.allocator.free(source);
        const got = try page.evaluate(source);
        defer testing.allocator.free(got);
        try testing.expectEqualStrings(if (change == 4) "10, 50 padding-left, 0 padding-left" else "10, 50, 0", got);
    };
}

test "an animation above an element begins no transition of what it inherits, whatever else of it changes (GitHub #2481)" {
    try helpers.onFreshThread(eachChange);
}
