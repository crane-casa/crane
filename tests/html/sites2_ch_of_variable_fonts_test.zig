//! `ch` is as wide as the "0" that a text in the element has (CSS Values 4 6.1.1: "the used advance measure of the '0' glyph found in the font used to render it"), also
//! in a variable font, whose "0" is another one at another weight, width or size (GitHub #2385). Crane had taken the one of the font as it is drawn itself.
//!
//! `expected` is Chrome 160's and Safari 27.3's, who are within a third of a px of one another. Firefox 162 has the same where the weight and the width alone ask for
//! it, and goes by neither `font-variation-settings` nor `font-optical-sizing`.
const std = @import("std");
const testing = std.testing;
const fonts = @import("evt657_web_fonts_test.zig");
const give_up = @import("give_up");
const helpers = @import("edges_node_holders_helpers.zig");

const expected = [_]struct { []const u8, f64 }{
    .{ "font: 100 100px inter", 576.69 },
    .{ "font: 400 100px inter", 582.38 },
    .{ "font: 700 100px inter", 597.64 },
    .{ "font: 900 100px inter", 607.94 },
    .{ "font: 900 100px some", 592.67 },
    .{ "font: 100px inter; font-variation-settings: \"wght\" 700", 597.64 },
    .{ "font: 900 100px inter; font-variation-settings: \"wght\" 100", 576.69 },
    .{ "font: 100px roboto; font-stretch: 75%", 265.13 },
    .{ "font: 100px roboto; font-stretch: 100%", 448.23 },
    .{ "font: 100px roboto; font-stretch: 125%", 591.80 },
    .{ "font: 10px roboto", 53.70 },
    .{ "font: 40px roboto", 198.23 },
    .{ "font: 100px roboto", 448.23 },
    .{ "font: 40px roboto; font-optical-sizing: none", 207.03 },
    .{ "font: 100px roboto; font-variation-settings: \"opsz\" 10", 537.11 },
};

fn rows() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try fonts.giveFiles(page);
    try page.run(@embedFile("sites2_ch_of_variable_fonts.js"));
    try page.run("globalThis.said = null; rows.then((r) => { said = r.join('\\n'); }, (e) => { said = String(e.stack); });");
    const give: give_up.Deadline = .default();
    while (true) {
        const ready = try page.evaluate("String(said !== null)");
        defer testing.allocator.free(ready);
        if (std.mem.eql(u8, ready, "true")) break;
        try give.check("the page's rows");
        try page.turn();
    }
    const said = try page.evaluate("said");
    defer testing.allocator.free(said);
    var off: usize = 0;
    var had = std.mem.splitScalar(u8, said, '\n');
    for (expected) |want| {
        const got = had.next() orelse "";
        const at = std.mem.lastIndexOf(u8, got, ": ") orelse got.len;
        var numbers = std.mem.splitScalar(u8, got[@min(at + 2, got.len)..], ' ');
        const ten = std.fmt.parseFloat(f64, numbers.next() orelse "") catch std.math.nan(f64);
        const zeros = std.fmt.parseFloat(f64, numbers.next() orelse "") catch std.math.nan(f64);
        // (A letter's width is kept in 1/2048 em: ten of them are within a quarter of a px at 100 px. The letters themselves are not in question.)
        if (std.mem.eql(u8, got[0..at], want[0]) and @abs(ten - want[1]) <= 0.35 and @abs(ten - zeros) <= 0.05) continue;
        off += 1;
        std.debug.print("want {s}: {d}\n got {s}\n", .{ want[0], want[1], got });
    }
    try testing.expectEqual(0, off);
}

test "ch goes by the weight, the width and the size of an element in a variable font, and by its font-variation-settings" {
    try helpers.onFreshThread(rows);
}
