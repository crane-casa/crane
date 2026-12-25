//! What Selection.direction says of what a script selects (GitHub #1329): a caret has none, however it was made, and what is open runs forward
//! or backward. A range that a page opened from a caret had none, and a range that it collapsed kept its own.
//!
//! The answers are Chrome 160's and Firefox 162's, asked on December 25, 2026. They part where a page changes the range of a backward
//! selection: Chrome turns it round, Firefox leaves the anchor on its side, and Crane does as Firefox: `anchorNode` stays with it.
const std = @import("std");
const testing = std.testing;
const helpers = @import("edges_node_holders_helpers.zig");

const page =
    \\document.body.innerHTML = '<p id=p>one two three</p><p id=q>four five</p>';
    \\globalThis.t = p.firstChild; globalThis.u = q.firstChild; globalThis.s = getSelection();
    \\globalThis.says = () => [s.type, s.direction, s.anchorOffset, s.focusOffset].join(' ');
    \\globalThis.one = (from, to) => { const r = document.createRange(); r.setStart(t, from); r.setEnd(t, to); s.removeAllRanges(); s.addRange(r); return r; };
;

fn directions() !void {
    var shown = try helpers.Page.open();
    defer shown.close();
    try shown.run(page);
    for ([_][2][]const u8{
        .{ "s.collapse(t, 2)", "Caret none 2 2" },
        // The page opens the caret's range, at its end or its start.
        .{ "s.collapse(t, 2), s.getRangeAt(0).setEnd(t, 5)", "Range forward 2 5" },
        .{ "s.collapse(t, 5), s.getRangeAt(0).setStart(t, 1)", "Range forward 1 5" },
        .{ "s.setBaseAndExtent(t, 2, t, 5)", "Range forward 2 5" },
        .{ "s.setBaseAndExtent(t, 5, t, 2)", "Range backward 5 2" },
        .{ "s.setBaseAndExtent(t, 5, t, 5)", "Caret none 5 5" },
        // It collapses the range, and opens it again.
        .{ "s.setBaseAndExtent(t, 2, t, 5), s.getRangeAt(0).collapse(true)", "Caret none 2 2" },
        .{ "s.setBaseAndExtent(t, 2, t, 5), s.getRangeAt(0).collapse(true), s.getRangeAt(0).setEnd(u, 2)", "Range forward 2 2" },
        .{ "s.setBaseAndExtent(t, 5, t, 2), s.getRangeAt(0).collapse(true)", "Caret none 2 2" },
        .{ "s.setBaseAndExtent(t, 5, t, 2), s.collapseToEnd()", "Caret none 5 5" },
        // A range that it brings.
        .{ "one(3, 3)", "Caret none 3 3" },
        .{ "one(3, 3).setEnd(t, 6)", "Range forward 3 6" },
        .{ "one(3, 6)", "Range forward 3 6" },
        // The end that moves.
        .{ "one(3, 6), s.modify('extend', 'backward', 'character')", "Range forward 3 5" },
        .{ "s.collapse(t, 4), s.modify('extend', 'backward', 'character')", "Range backward 4 3" },
        .{ "s.collapse(t, 4), s.extend(t, 4)", "Caret none 4 4" },
        // Firefox's answer, where Chrome has the range run forward.
        .{ "s.setBaseAndExtent(t, 5, t, 2), s.getRangeAt(0).setStart(t, 1)", "Range backward 5 1" },
        .{ "s.selectAllChildren(p), s.deleteFromDocument()", "Caret none 0 0" },
        .{ "s.removeAllRanges()", "None none 0 0" },
    }) |row| {
        errdefer std.debug.print("{s}\n", .{row[0]});
        const source = try std.fmt.allocPrint(testing.allocator, "{s}, says()", .{row[0]});
        defer testing.allocator.free(source);
        const got = try shown.evaluate(source);
        defer testing.allocator.free(got);
        try testing.expectEqualStrings(row[1], got);
    }
}

test "a caret has no direction, and what a script selects has one (GitHub #1329)" {
    try helpers.onFreshThread(directions);
}
