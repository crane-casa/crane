//! <wbr>, where a line may end (HTML 4.5.28; GitHub #1208): "expected to override the 'white-space' property and always provide a line-breaking
//! opportunity" (HTML 15.3.4). A long name with one behind each of its parts stayed on one line.
//!
//! How large each box is in Chrome 160 and Firefox 162 on Linux, but where one says so, whose letters are 10 px wide.
const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

const script =
    \\document.head.innerHTML = '<style>* { margin: 0; padding: 0; border: 0 } body { font: 10px/20px Ahem } .c { position: absolute; top: 0; left: 0 } u { display: inline-block; width: 20px; height: 5px }</style>';
    \\globalThis.size = (html, style) => { document.body.innerHTML = '<div class=c></div>'; const d = document.body.firstChild; d.style.cssText = style; d.innerHTML = html; return `${d.offsetWidth} by ${d.offsetHeight}`; };
;

const Row = struct { []const u8, []const u8, []const u8 };

const rows = [_]Row{
    .{ "aaa<wbr>bbb<wbr>ccc", "width: 30px", "30 by 60" },
    .{ "aaa<wbr>bbb<wbr>ccc", "width: 60px", "60 by 40" },
    .{ "aaa<wbr>bbb<wbr>ccc", "width: 90px", "90 by 20" },
    .{ "aaa<b><wbr></b>bbb", "width: 30px", "30 by 40" },
    .{ "aaa<wbr>.bbb", "width: 30px", "30 by 40" },
    .{ "aaa&nbsp;<wbr>bbb", "width: 40px", "40 by 40" },
    .{ "aaa&#x2060;<wbr>&#x2060;bbb", "width: 30px", "30 by 40" },
    .{ "aaa<wbr>bbb", "width: 30px; word-break: keep-all", "30 by 40" },
    .{ "<u></u><wbr><u></u>", "width: 30px", "30 by 40" },
    .{ "aaa <wbr>bbb", "width: 60px", "60 by 40" },
    .{ "aaa<wbr> bbb", "width: 60px", "60 by 40" },
    .{ "aaa<wbr>", "width: 30px", "30 by 20" },
    .{ "<wbr>aaa", "width: 30px", "30 by 20" },
    // It makes a line, as a letter does.
    .{ "<wbr>", "width: 30px", "30 by 20" },
    .{ "aaa<wbr>bbb", "width: min-content", "30 by 40" },
    .{ "aaa<wbr>bbb", "width: max-content", "60 by 20" },
    // Whatever `white-space` says, of it or of what is around it. (Firefox has one line of each of these.)
    .{ "aaa<wbr>bbb", "width: 30px; white-space: nowrap", "30 by 40" },
    .{ "aaa<wbr>bbb", "width: 30px; white-space: pre", "30 by 40" },
    .{ "aaa<wbr>bbb", "width: min-content; white-space: nowrap", "30 by 40" },
    .{ "<nobr>aaa<wbr>bbb</nobr>", "width: 30px", "30 by 40" },
    .{ "<b style=\"white-space: nowrap\">aaa<wbr>bbb</b>", "width: 30px", "30 by 40" },
    .{ "aaa<b style=\"white-space: nowrap\"><wbr></b>bbb", "width: 30px", "30 by 40" },
    .{ "<b style=\"white-space: nowrap\"><u></u><wbr><u></u></b>", "width: 30px", "30 by 40" },
    // One that is shown otherwise, or not at all, is none.
    .{ "aaa<wbr style=\"display: none\">bbb", "width: 30px", "30 by 20" },
    .{ "aaa<wbr style=\"display: contents\">bbb", "width: 30px", "30 by 20" },
    .{ "aaa<wbr style=\"display: inline-block; width: 10px\">bbb", "width: 70px", "70 by 20" },
    // Beside a soft hyphen, which is seen where the line ends at it.
    .{ "ab&shy;<wbr>cd", "width: 30px", "30 by 40" },
    .{ "ab<wbr>&shy;cd", "width: 30px", "30 by 40" },
};

fn breaks() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(script);
    var wrong: usize = 0;
    for (rows) |row| {
        const source = try std.fmt.allocPrint(testing.allocator, "size(`{s}`, `{s}`)", .{ row[0], row[1] });
        defer testing.allocator.free(source);
        const got = try page.evaluate(source);
        defer testing.allocator.free(got);
        if (std.mem.eql(u8, got, row[2])) continue;
        wrong += 1;
        std.debug.print("{s} with \"{s}\" is {s}, not {s}\n", .{ row[0], row[1], got, row[2] });
    }
    try testing.expectEqual(0, wrong);
}

test "a line may end at a <wbr>, whatever white-space says, and a <wbr> alone makes a line" {
    if (comptime platform.capabilities.layout == .unsupported) return error.SkipZigTest;
    try helpers.onFreshThread(breaks);
}
