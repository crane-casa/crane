//! What a page says of a control that keeps its own look (GitHub #2571), and what is inline in a `-webkit-box` (GitHub #2575).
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

fn controls() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\globalThis.one = (kind, css) => { document.body.innerHTML = `<input type=${kind} style="${css}">`; const e = document.body.firstChild, r = e.getBoundingClientRect(), s = getComputedStyle(e);
        \\  return [r.width + 'x' + r.height, 'in it ' + e.clientWidth + 'x' + e.clientHeight, s.width, s.paddingLeft, s.borderLeftWidth].join(', '); };
    );
    const padded = "padding: 9px 10px; border: 1px solid red; ";
    for ([_][]const u8{ "checkbox", "radio", "CheckBox" }) |kind| for ([_][2][]const u8{
        .{ "", "13x13, in it 13x13, 13px, 0px, 0px" },
        .{ padded, "13x13, in it 13x13, 13px, 0px, 1px" },
        .{ padded ++ "box-sizing: content-box", "13x13, in it 13x13, 13px, 0px, 1px" },
        .{ padded ++ "width: 40px; height: 30px", "40x30, in it 40x30, 40px, 0px, 1px" },
        .{ padded ++ "width: 40px; height: 30px; box-sizing: content-box", "40x30, in it 40x30, 40px, 0px, 1px" },
        .{ padded ++ "appearance: none", "22x20, in it 20x18, 22px, 10px, 1px" },
        .{ padded ++ "-webkit-appearance: none; width: 40px", "40x20, in it 38x18, 40px, 10px, 1px" },
    }) |row| {
        const ask = try std.fmt.allocPrint(testing.allocator, "one('{s}', '{s}')", .{ kind, row[0] });
        defer testing.allocator.free(ask);
        try expect(page, ask, row[1]);
    };
    for ([_][2][]const u8{
        .{ "", "50x27, in it 48x25, 50px, 2px, 1px" },
        .{ padded, "50x27, in it 48x25, 50px, 10px, 1px" },
        .{ padded ++ "appearance: none", "50x27, in it 48x25, 50px, 10px, 1px" },
        .{ "border: 5px solid", "50x27, in it 40x17, 50px, 2px, 5px" },
        .{ padded ++ "box-sizing: content-box", "72x47, in it 70x45, 50px, 10px, 1px" },
        .{ padded ++ "width: 40px; height: 30px", "40x30, in it 38x28, 40px, 10px, 1px" },
    }) |row| {
        const ask = try std.fmt.allocPrint(testing.allocator, "one('color', '{s}')", .{row[0]});
        defer testing.allocator.free(ask);
        try expect(page, ask, row[1]);
    }
    // It gets and loses its look, and becomes another control.
    try page.run("one('checkbox', 'padding: 9px 10px; border: 1px solid'); globalThis.e = document.body.firstChild;");
    try expect(page, "[() => {}, () => e.style.appearance = 'none', () => e.style.appearance = '', () => e.type = 'color', () => e.type = 'radio'].map((change) => (change(), e.offsetWidth + 'x' + e.offsetHeight)).join()", "13x13,22x20,13x13,50x27,13x13");
}

test "a check has no border and no padding as long as it has its own look (GitHub #2571)" {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    try controls();
}

fn boxes() !void {
    const page = try helpers.Page.open();
    defer page.close();
    // Of each element of the class: its `display`, and on which row and in which place of it it begins, of those that there are.
    try page.run(
        \\globalThis.seen = (display, html, css = '') => { document.body.innerHTML = `<div style="width: 500px; font: 16px/20px monospace"><div style="display: ${display}; ${css}">${html}</div></div>`;
        \\  const all = [...document.querySelectorAll('.k')].map((e) => [getComputedStyle(e).display, e.getBoundingClientRect()]), row = ([, r]) => Math.round((r.top + r.bottom) / 40), rows = all.map(row);
        \\  return all.map((one, i) => one[0] + ' ' + (rows[i] - Math.min(...rows)) + '.' + all.filter((other, k) => rows[k] == rows[i] && other[1].left < one[1].left).length).join(', '); };
    );
    const Row = struct { []const u8, []const u8, []const u8, []const u8 };
    for ([_][]const u8{ "-webkit-box", "-webkit-inline-box" }) |display| for ([_]Row{
        .{ "<a class=k>one</a>", "", "inline 0.0", "inline 0.0" },
        .{ "aa <a class=k>one</a> <b class=k>two</b> bb", "", "inline 0.0, inline 0.1", "inline 0.0, inline 0.1" },
        .{ "<a class=k>one</a><div class=k>mid</div><a class=k>two</a>", "", "inline 0.0, block 1.0, inline 2.0", "inline 0.0, block 0.1, inline 0.2" },
        .{ "<span class=k style=\"display: inline-block\">one</span><span class=k>two</span>", "", "inline-block 0.0, inline 0.1", "inline-block 0.0, inline 0.1" },
        .{ "<span class=k style=\"float: left\">one</span><span class=k>two</span>", "", "block 0.0, inline 1.0", "block 0.0, inline 0.1" },
        .{ "<span style=\"display: contents\"><a class=k>one</a><div class=k>two</div></span><a class=k>three</a>", "", "inline 0.0, block 1.0, inline 2.0", "inline 0.0, block 0.1, inline 0.2" },
        .{ "<a class=k>one</a><br><a class=k>two</a>", "", "inline 0.0, inline 1.0", "inline 0.0, inline 1.0" },
        .{ "<a class=k>one</a><li class=k>two", "", "inline 0.0, list-item 1.0", "inline 0.0, list-item 0.1" },
    }) |row| for ([_][]const u8{ "vertical", "horizontal" }, [_][]const u8{ row[2], row[3] }) |way, wanted| {
        const ask = try std.fmt.allocPrint(testing.allocator, "seen('{s}', '{s}', '-webkit-box-orient: {s}; {s}')", .{ display, row[0], way, row[1] });
        defer testing.allocator.free(ask);
        try expect(page, ask, wanted);
    };
    // As before: in a flex container, and where the lines are counted.
    try expect(page, "seen('flex', '<a class=k>one</a><b class=k>two</b>')", "block 0.0, block 0.1");
    try expect(page, "seen('flex', '<span style=\"display: contents\"><a class=k>one</a></span>')", "block 0.0");
    try expect(page, "seen('-webkit-box', '<a class=k>one</a>', '-webkit-box-orient: vertical; -webkit-line-clamp: 2')", "inline 0.0");
    // The container becomes another one, and the elements in it do too.
    try expect(page,
        \\seen('flex', '<a class=k>one</a><span style="display: contents"><b class=k>two</b></span>'); globalThis.box = document.body.firstChild.firstChild;
        \\['flex', '-webkit-box', 'grid', '-webkit-inline-box', 'block', 'inline-flex', '-webkit-box'].map((display) => (box.style.display = display, [...document.querySelectorAll('.k')].map((e) => getComputedStyle(e).display[0]).join(''))).join()
    , "bb,ii,bb,ii,ii,bb,ii");
}

test "what is inline in a -webkit-box stays so (GitHub #2575)" {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    try boxes();
}
