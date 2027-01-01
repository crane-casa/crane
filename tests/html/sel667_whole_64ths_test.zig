//! A length in percent is in whole 64ths of a px (GitHub #2569): what Chrome 160 and Safari 27.3 read of the same boxes, to the digit, and Firefox 162 in its 60ths. One without is as the page says.
const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

fn expect(page: helpers.Page, source: []const u8, wanted: []const u8) !void {
    errdefer std.debug.print("{s}\n", .{source});
    const said = try page.evaluate(source);
    defer testing.allocator.free(said);
    try testing.expectEqualStrings(wanted, said);
}

fn rows() !void {
    const page = try helpers.Page.open();
    defer page.close();
    // On how many lines `count` such boxes are in 1,256 px, and how wide the first is.
    try page.run(
        \\document.body.style.margin = 0;
        \\globalThis.row = (kind, count, css, width = 1256) => { document.body.innerHTML = `<div style="width: ${width}px; font-size: 0">` + `<div style="${kind}; height: 10px; ${css}"></div>`.repeat(count) + '</div>';
        \\  const all = [...document.body.firstChild.children]; return new Set(all.map((e) => e.getBoundingClientRect().top)).size + ' of ' + all[0].getBoundingClientRect().width; };
    );
    for ([_][]const u8{ "float: left", "float: right", "display: inline-block" }) |kind| for ([_]struct { usize, []const u8, []const u8 }{
        .{ 6, "width: 16.66667%", "1 of 209.328125" },
        .{ 6, "width: 16.6667%", "1 of 209.328125" },
        .{ 6, "width: 16.667%", "1 of 209.328125" },
        .{ 6, "width: 16.67%", "2 of 209.375" },
        .{ 3, "width: 33.3334%", "1 of 418.65625" },
        .{ 7, "width: 14.2858%", "1 of 179.421875" },
        .{ 12, "width: 8.33334%", "1 of 104.65625" },
        .{ 6, "width: calc(16.667% + 0px)", "1 of 209.328125" },
        .{ 6, "width: 209.34px", "2 of 209.34" },
        .{ 6, "width: 200.34px", "1 of 200.34" },
        .{ 6, "width: 14.667%; margin: 0 1%", "1 of 184.203125" },
        .{ 6, "width: 14.667%; padding: 0 1%", "1 of 209.296875" },
        .{ 6, "width: 16.667%; padding: 0 1%; box-sizing: border-box", "1 of 209.328125" },
        .{ 3, "width: 100%; max-width: 33.3334%", "1 of 418.65625" },
        .{ 3, "width: 1px; min-width: 33.3334%", "1 of 418.65625" },
    }) |one| {
        const ask = try std.fmt.allocPrint(testing.allocator, "row('{s}', {d}, '{s}')", .{ kind, one[0], one[1] });
        defer testing.allocator.free(ask);
        try expect(page, ask, one[2]);
    };
}

test "a row of boxes is as wide as the sum of whole 64ths of a px (GitHub #2569)" {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    try rows();
}

fn lengths() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\document.body.style.margin = 0;
        \\globalThis.one = (css, name) => { document.body.innerHTML = `<div style="width: 1000px; height: 777px; position: relative"><div style="${css}"></div></div>`; const e = document.body.firstChild.firstChild, r = e.getBoundingClientRect();
        \\  return [getComputedStyle(e)[name], r.left, r.top, r.width, r.height].join(' '); };
    );
    const absolute = "position: absolute; width: 10px; height: 10px; ";
    for ([_][3][]const u8{
        .{ absolute ++ "margin-left: 12.345px", "marginLeft", "12.345px 12.345 0 10 10" },
        .{ absolute ++ "margin-left: -1.2345%", "marginLeft", "-12.3438px -12.34375 0 10 10" },
        .{ absolute ++ "left: -12.345px", "left", "-12.345px -12.345 0 10 10" },
        .{ absolute ++ "top: 1.2345%", "top", "9.57813px 0 9.578125 10 10" },
        .{ absolute ++ "left: calc(1.2345% + 1.11px)", "left", "13.4531px 13.453125 0 10 10" },
        .{ "width: 12.345px; height: 12.345px", "width", "12.345px 0 0 12.345 12.345" },
        .{ "height: 1.2345%", "height", "9.57813px 0 0 1000 9.578125" },
        .{ "padding-top: 12.345px", "paddingTop", "12.345px 0 0 1000 12.345" },
        .{ "padding-top: 1.2345%", "paddingTop", "12.3438px 0 0 1000 12.34375" },
        .{ "max-width: 12.345px", "maxWidth", "12.345px 0 0 12.345 0" },
        .{ "width: 33.333%; aspect-ratio: 3 / 2", "width", "333.328px 0 0 333.328125 222.21875" },
    }) |one| {
        const ask = try std.fmt.allocPrint(testing.allocator, "one('{s}', '{s}')", .{ one[0], one[1] });
        defer testing.allocator.free(ask);
        try expect(page, ask, one[2]);
    }
    // No length of a box, and all of what the box is in.
    try page.run("one('width: 10px; height: 10px; transform: translate(33.333%, 1.111px)', 'transform')");
    try expect(page, "document.body.firstChild.firstChild.getBoundingClientRect().x.toFixed(6)", "3.333300");
    try page.run("one('width: fit-content; font: 13.37px monospace', 'width'); document.body.firstChild.firstChild.innerHTML = 'words<p style=\"width: 100%\"></p>'");
    try expect(page, "(([a, b]) => a.width == b.width)(['div > div', 'p'].map((one) => document.querySelector(one).getBoundingClientRect()))", "true");
}

test "what a page reads of a length that is no whole 64th of a px (GitHub #2569)" {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    try lengths();
}
