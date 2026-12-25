//! Boxes that are held to so many lines: `-webkit-line-clamp` and `line-clamp` (CSS Overflow 4 5.1 to 5.3; GitHub #1326). A headline that is cut after its
//! second line was as high as all of them, and everything below it on the page too low.
//!
//! The rows are in sel667_clamp.js, which a browser runs as it stands.
const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

fn clamps() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(@embedFile("sel667_clamp.js"));
    for ([_][]const u8{ "clamped()", "clamped(lineClampRows)" }) |source| {
        const answer = try page.evaluate(source);
        defer testing.allocator.free(answer);
        testing.expectEqualStrings("ok", answer) catch |err| {
            std.debug.print("{s}\n", .{source});
            return err;
        };
    }
}

test "a box that is held to so many lines ends after the last of them, and what comes after is not there to be hit" {
    try helpers.onFreshThread(clamps);
}

fn changes() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\document.body.innerHTML = '<style>* { margin: 0 } #h { font: 10px/1 Ahem; width: 40px } #c { display: -webkit-box; -webkit-box-orient: vertical }</style><div id=h><div id=c><p id=p>AAAA</p><p id=q>BBBB CCCC</p><p id=r>DDDD</p></div><div id=n>ZZZZ</div></div>';
        \\globalThis.high = () => `${c.offsetHeight} ${q.offsetHeight} ${n.offsetTop - c.offsetTop} ${document.elementFromPoint(5, 5).id} ${document.elementFromPoint(5, 25).id}`;
    );
    // Each after the one before it, with nothing laid out but what a change reaches. Firefox 162 says the same of all of them, and Chrome 160 but that a
    // block after the cut is as high as its first line there: that of `webkitLineClamp = 1`, and the two in which `q` comes after the second line.
    for ([_][2][]const u8{
        .{ "high()", "40 20 40 p q" },
        .{ "c.style.webkitLineClamp = 2; high()", "20 10 20 p n" },
        .{ "c.style.webkitLineClamp = 1; high()", "10 20 10 p " },
        .{ "c.style.webkitLineClamp = 3; high()", "30 20 30 p q" },
        .{ "c.style.webkitLineClamp = 2; p.append(' AAAA'); high()", "20 20 20 p n" },
        .{ "p.lastChild.remove(); high()", "20 10 20 p n" },
        .{ "p.before('XXXX'); high()", "20 20 20 c n" },
        .{ "c.firstChild.remove(); high()", "20 10 20 p n" },
        .{ "q.style.overflow = 'hidden'; high()", "40 20 40 p q" },
        .{ "q.style.overflow = ''; high()", "20 10 20 p n" },
        .{ "q.firstChild.data = 'BBBB'; high()", "20 10 20 p n" },
        .{ "r.remove(); q.firstChild.data = 'BBBB CCCC DDDD'; high()", "20 10 20 p n" },
        .{ "c.style.webkitLineClamp = 3; high()", "30 20 30 p q" },
        .{ "h.style.width = '140px'; high()", "20 10 20 p n" },
        .{ "h.style.width = '40px'; high()", "30 20 30 p q" },
        .{ "c.style.webkitLineClamp = 2; high()", "20 10 20 p n" },
        .{ "c.style.webkitBoxOrient = 'horizontal'; c.offsetHeight === 20", "false" },
        .{ "c.style.webkitBoxOrient = ''; high()", "20 10 20 p n" },
        .{ "c.style.display = 'block'; high()", "40 30 40 p q" },
        .{ "c.style.display = ''; c.style.webkitLineClamp = ''; c.style.display = 'block'; high()", "40 30 40 p q" },
    }) |case| {
        const source, const expected = case;
        errdefer std.debug.print("{s}\n", .{source});
        const got = try page.evaluate(source);
        defer testing.allocator.free(got);
        try testing.expectEqualStrings(expected, got);
    }
}

test "a box is held to as many lines as its style says now, whatever changed in it" {
    try helpers.onFreshThread(changes);
}
