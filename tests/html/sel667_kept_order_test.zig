//! What the rules said of the element whose style attribute script writes over and over is kept (dom.style.engine `KeptMatch`), with the place of each rule
//! among the others. A rule or a sheet that comes before them moves those places: what is kept is let go then, and found anew.
//!
//! Debug builds match the element in full at each read that takes what is kept, and panic on any difference: they did at each step here.
const std = @import("std");
const testing = std.testing;
const helpers = @import("edges_node_holders_helpers.zig");

fn steps() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\document.head.innerHTML = '<style>.x { color: rgb(1, 1, 1) } .y { color: rgb(2, 2, 2) }</style>';
        \\document.body.innerHTML = '<div id=e class="x y">text</div>';
        \\const e = document.getElementById('e'), cs = getComputedStyle(e), sheet = document.styleSheets[0];
        \\// Four writes and reads: from the second on, the rules are those that the first one found.
        \\const writes = () => { for (let i = 0; i < 4; i++) { e.style.left = `${i}px`; cs.left; } return cs.color; };
        \\const before = (rule) => { const s = document.createElement('style'); s.textContent = rule; document.head.prepend(s); return s; };
    );
    for ([_]struct { []const u8, []const u8, []const u8 }{
        .{ "nothing", "", "rgb(2, 2, 2)" },
        .{ "a rule in front that it does not match", "sheet.insertRule('.nobody { color: red }', 0);", "rgb(2, 2, 2)" },
        .{ "and it goes", "sheet.deleteRule(0);", "rgb(2, 2, 2)" },
        .{ "a rule between", "sheet.insertRule('.nobody { color: red }', 1);", "rgb(2, 2, 2)" },
        .{ "a sheet in front that it does not match", "globalThis.first = before('.nobody { color: red }');", "rgb(2, 2, 2)" },
        .{ "it is off", "first.sheet.disabled = true;", "rgb(2, 2, 2)" },
        .{ "and on again", "first.sheet.disabled = false;", "rgb(2, 2, 2)" },
        .{ "a sheet in front that it matches", "globalThis.other = before('.y { color: rgb(3, 3, 3) }');", "rgb(2, 2, 2)" },
        .{ "that one behind all others", "document.head.append(other);", "rgb(3, 3, 3)" },
        .{ "and in front again", "document.head.prepend(other);", "rgb(2, 2, 2)" },
    }) |step| {
        errdefer std.debug.print("{s}\n", .{step[0]});
        try page.run(step[1]);
        const answer = try page.evaluate("writes()");
        defer testing.allocator.free(answer);
        try testing.expectEqualStrings(step[2], answer);
    }
}

test "what is kept of the match of an element goes when a rule or a sheet comes before the others" {
    try helpers.onFreshThread(steps);
}
