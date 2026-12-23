//! Where an absolutely positioned box is, how large it is, and what its contents are laid out in (CSS 2 10.3.7, 10.3.8, 10.6.4,
//! 10.6.5; CSS Position 3 4; GitHub #980). The values are those of Chrome 159. Firefox 161 and Safari 27.3 have the same, but that
//! Safari does not stretch a checkbox and Firefox stretches a progress bar.
const std = @import("std");
const testing = std.testing;
const helpers = @import("edges_node_holders_helpers.zig");

/// rect(markup): where `#t` in `markup` is and how large, in a positioned box of 400 by 200 with nothing around it.
const script =
    \\document.body.style = 'margin:0;font:10px/12px monospace';
    \\document.head.innerHTML = '<style>i{display:inline-block;width:30px;height:10px}</style>';
    \\globalThis.six = '<i></i>'.repeat(6);
    \\globalThis.rect = markup => {
    \\  document.body.innerHTML = '<div style="position:relative;width:400px;height:200px">' + markup + '</div>';
    \\  const r = document.getElementById('t').getBoundingClientRect();
    \\  return [r.x, r.y, r.width, r.height].map(v => Math.round(v * 100) / 100).join(' ');
    \\};
;

/// Markup, and `#t`'s rectangle.
const Case = struct { []const u8, []const u8 };

/// Every case at once, so that one failure shows them all.
fn expectRects(cases: []const Case) !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(script);
    var source: std.ArrayList(u8) = .empty;
    defer source.deinit(testing.allocator);
    try source.appendSlice(testing.allocator, "[");
    for (cases) |case| try source.print(testing.allocator, "`{s}`,", .{case[0]});
    try source.appendSlice(testing.allocator, "].map(rect).join()");
    const rects = try page.evaluate(source.items);
    defer testing.allocator.free(rects);
    var expected: std.ArrayList(u8) = .empty;
    defer expected.deinit(testing.allocator);
    var got: std.ArrayList(u8) = .empty;
    defer got.deinit(testing.allocator);
    var each = std.mem.splitScalar(u8, rects, ',');
    for (cases) |case| {
        try expected.print(testing.allocator, "{s}: {s}\n", .{ case[0], case[1] });
        try got.print(testing.allocator, "{s}: {s}\n", .{ case[0], each.next() orelse "" });
    }
    try testing.expectEqualStrings(expected.items, got.items);
}

test "an absolutely positioned box with a size takes what is left in its automatic margins (CSS 2 10.3.7, 10.6.4; GitHub #980)" {
    try expectRects(&.{
        .{ "<div id=t style='position:absolute;inset:0;width:100px;height:50px;margin:auto'></div>", "150 75 100 50" },
        .{ "<div id=t style='position:absolute;inset:10px 20px 30px 40px;width:100px;height:50px;margin:auto'></div>", "160 65 100 50" },
        .{ "<div id=t style='position:absolute;inset:0;width:100px;height:50px;margin:auto 7px 5px auto'></div>", "293 145 100 50" },
        .{ "<div id=t style='position:absolute;inset:0;width:100px;height:50px;margin:5px auto auto 7px'></div>", "7 5 100 50" },
        .{ "<div id=t style='position:absolute;inset:0;width:500px;height:250px;margin:auto'></div>", "0 -25 500 250" },
        .{ "<div id=t style='position:absolute;inset:0;width:500px;height:250px;margin:auto 0 0 auto'></div>", "-100 -50 500 250" },
        .{ "<div dir=rtl style='position:absolute;inset:0'><div id=t style='position:absolute;inset:0;width:500px;height:250px;margin:auto'></div></div>", "-100 -25 500 250" },
        .{ "<div id=t dir=rtl style='position:absolute;inset:0;width:500px;height:250px;margin:auto'></div>", "0 -25 500 250" },
        .{ "<div id=t style='position:absolute;inset:0;height:50px;margin:auto'>x</div>", "0 75 400 50" },
        .{ "<div id=t style='position:absolute;left:0;top:0;height:50px;margin:auto'><i></i></div>", "0 0 30 50" },
        .{ "<div id=t style='position:absolute;inset:0;width:50px;margin:auto'>x</div>", "175 0 50 200" },
        .{ "<div id=t style='position:absolute;inset:0;max-width:100px;max-height:50px;margin:auto'>x</div>", "150 75 100 50" },
        .{ "<img id=t width=40 height=20 style='position:absolute;inset:0'>", "0 0 40 20" },
        .{ "<img id=t width=40 height=20 style='position:absolute;inset:0;margin:auto'>", "180 90 40 20" },
        .{ "<table id=t style='position:absolute;inset:0;margin:auto;border-spacing:0'><tr><td style='padding:0;width:40px;height:20px'></table>", "180 90 40 20" },
        // Of the viewport, 1024 by 768.
        .{ "<div id=t style='position:fixed;inset:0;width:100px;height:50px;margin:auto'></div>", "462 359 100 50" },
        .{ "<div id=t style='position:absolute;inset:0;width:fit-content;height:fit-content;margin:auto;line-height:0'><i></i><i></i></div>", "170 95 60 10" },
        // Of a box that holds the fixed ones in it.
        .{ "<div style='position:fixed;left:0;top:0;width:400px;height:200px;contain:layout'><div id=t style='position:fixed;inset:0;width:100px;height:50px;margin:auto'></div></div>", "150 75 100 50" },
        .{ "<div id=t style='position:absolute;inset:0;width:100px;height:50px;margin:auto;box-sizing:border-box;padding:10px;border:1px solid'></div>", "150 75 100 50" },
        .{ "<div id=t style='position:absolute;inset:0;width:50%;height:50%;margin:auto'></div>", "100 50 200 100" },
        .{ "<div id=t style='position:absolute;inset:0;width:100px;aspect-ratio:2;margin:auto'></div>", "150 75 100 50" },
        .{ "<canvas id=t width=40 height=20 style='position:absolute;inset:0;margin:auto'></canvas>", "180 90 40 20" },
        .{ "<svg id=t width=40 height=20 style='position:absolute;inset:0;margin:auto'></svg>", "180 90 40 20" },
        .{ "<svg id=t style='position:absolute;inset:0;margin:auto'></svg>", "50 25 300 150" },
        .{ "<iframe id=t style='position:absolute;inset:0;margin:auto;border:0'></iframe>", "50 25 300 150" },
        .{ "<video id=t style='position:absolute;inset:0;margin:auto'></video>", "50 25 300 150" },
        .{ "<table id=t style='position:absolute;inset:0;width:50%;margin:auto;border-spacing:0'><tr><td style='padding:0;height:20px'></table>", "100 90 200 20" },
        .{ "<div id=t style='position:absolute;top:0;width:100px;height:50px;margin:auto'></div>", "0 0 100 50" },
        .{ "<div id=t style='position:absolute;right:0;bottom:0;width:100px;height:50px;margin:3px 5px'></div>", "295 147 100 50" },
        .{ "<div id=t style='position:absolute;inset:10px;width:100px;height:50px;margin:3px 5px'></div>", "15 13 100 50" },
        .{ "<div dir=rtl style='position:absolute;inset:0'><div id=t style='position:absolute;inset:10px;width:100px;height:50px;margin:3px 5px'></div></div>", "285 13 100 50" },
        .{ "<div style='position:absolute;inset:0;width:100px;height:50px;margin:auto'><div id=t style='position:absolute;right:0;bottom:0;width:10px;height:10px'></div></div>", "240 115 10 10" },
    });
}

test "one with no size fills what its insets leave, and what is in it is laid out in that" {
    try expectRects(&.{
        .{ "<div style='position:absolute;inset:10px 20px 30px 40px'><div id=t style='height:7px'></div></div>", "40 10 340 7" },
        .{ "<div style='position:absolute;inset:10px 20px 30px 40px'><div id=t style='height:100%'></div></div>", "40 10 340 160" },
        .{ "<div style='position:absolute;inset:0;padding:10px 20px;border:5px solid;margin:3px'><div id=t style='height:50%;width:50%'></div></div>", "28 18 172 82" },
        .{ "<div id=t style='position:absolute;inset:0 100px;padding:10%'></div>", "100 0 200 200" },
        .{ "<div id=t style='position:absolute;inset:0 100px;margin:10%'></div>", "140 40 120 120" },
        .{ "<div id=t style='position:absolute;inset:0;max-width:100px;max-height:50px'></div>", "0 0 100 50" },
        .{ "<div id=t style='position:absolute;inset:0 180px;min-width:100px'></div>", "180 0 100 200" },
        .{ "<div id=t style='position:absolute;inset:150px 250px'></div>", "250 150 0 0" },
        .{ "<div id=t style='position:absolute;inset:0 180px'><div style='width:100px;height:5px'></div></div>", "180 0 40 200" },
        .{ "<div id=t style='position:absolute;inset:0;box-sizing:border-box;padding:10px;border:1px solid'></div>", "0 0 400 200" },
        .{ "<div id=t style='position:absolute;inset:0;aspect-ratio:1'></div>", "0 0 400 400" },
        .{ "<div id=t style='position:absolute;left:0;top:0;bottom:0;aspect-ratio:1'></div>", "0 0 200 200" },
        .{ "<div style='position:fixed;inset:0'><div id=t style='height:100%'></div></div>", "0 0 1024 768" },
        // Of a box that holds the fixed ones in it.
        .{ "<div style='position:fixed;left:0;top:0;width:400px;height:200px;contain:layout'><div style='position:fixed;inset:0'><div id=t style='height:100%'></div></div></div>", "0 0 400 200" },
        .{ "<div id=t style='position:absolute;inset:0;display:flex'></div>", "0 0 400 200" },
        .{ "<fieldset id=t style='position:absolute;inset:0;margin:auto;border:0;padding:0'></fieldset>", "0 0 400 200" },
        .{ "<table id=t style='position:absolute;inset:0;border-spacing:0'><tr><td style='padding:0;width:40px;height:20px'></table>", "0 0 40 20" },
        .{ "<textarea id=t style='position:absolute;inset:0;margin:auto;border:0;padding:0'></textarea>", "0 0 400 200" },
        .{ "<select id=t style='position:absolute;inset:0;margin:auto;border:0;padding:0'></select>", "0 0 400 200" },
        .{ "<input type=checkbox id=t style='position:absolute;inset:0;margin:auto'>", "0 0 400 200" },
        .{ "<input type=range id=t style='position:absolute;inset:0;margin:auto'>", "0 0 400 200" },
        // As large as it is anywhere: 160 by 16 here, whatever its font is; 10em by 1em in the browsers.
        .{ "<progress id=t style='position:absolute;inset:0;margin:auto'></progress>", "120 92 160 16" },
    });
}

test "one whose width is from its contents wraps them in what is left beside its inset, or beside where it stands" {
    try expectRects(&.{
        .{ "<div id=t style='position:absolute;top:0;left:150px;right:150px;line-height:0'>${six}</div>", "150 0 100 20" },
        .{ "<div id=t style='position:absolute;top:0;left:300px;line-height:0'>${six}</div>", "300 0 100 20" },
        .{ "<div id=t style='position:absolute;top:0;right:300px;line-height:0'>${six}</div>", "0 0 100 20" },
        .{ "<div style='margin-left:300px'><div id=t style='position:absolute;line-height:0'>${six}</div></div>", "300 0 100 20" },
        .{ "<div id=t style='position:absolute;left:300px;width:50%;line-height:0'>${six}</div>", "300 0 200 10" },
    });
}

test "a box that is placed is placed again when what it is in, its insets or its size change" {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(script);
    const got = try page.evaluate(
        \\(() => {
        \\  document.body.innerHTML = '<div id=a style="position:relative;width:400px;height:200px"><div id=t style="position:absolute;inset:0;width:100px;height:50px;margin:auto"><div id=c style="height:50%"></div></div></div>';
        \\  const at = id => { const r = document.getElementById(id).getBoundingClientRect(); return [r.x, r.y, r.width, r.height].join(' '); };
        \\  const said = [], say = () => said.push(at('t') + ', ' + at('c'));
        \\  say();
        \\  a.style.width = '300px'; say();
        \\  a.style.height = '100px'; say();
        \\  t.style.width = 'auto'; say();
        \\  t.style.height = 'auto'; say();
        \\  a.style.height = '60px'; say();
        \\  t.style.inset = '10px 20px'; say();
        \\  t.style.width = '10px'; say();
        \\  t.style.margin = '0'; say();
        \\  return said.join('\n');
        \\})()
    );
    defer testing.allocator.free(got);
    try testing.expectEqualStrings(
        \\150 75 100 50, 150 75 100 25
        \\100 75 100 50, 100 75 100 25
        \\100 25 100 50, 100 25 100 25
        \\0 25 300 50, 0 25 300 25
        \\0 0 300 100, 0 0 300 50
        \\0 0 300 60, 0 0 300 30
        \\20 10 260 40, 20 10 260 20
        \\145 10 10 40, 145 10 10 20
        \\20 10 10 40, 20 10 10 20
    , got);
}

test "a modal dialog is in the middle of the viewport, and one that is not modal in the middle of the page across (HTML 15.3.5)" {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(script);
    const got = try page.evaluate(
        \\(() => {
        \\  document.body.innerHTML = '<div style="height:100px"></div><dialog id=t style="line-height:0"><i></i></dialog>';
        \\  const t = document.getElementById('t'), said = [];
        \\  // Its content, its padding of 1em and its border of 3px; and how far its middle is from the viewport's.
        \\  const say = () => { const r = t.getBoundingClientRect(); said.push([r.width, r.height, r.x + r.right - innerWidth, r.y + r.bottom - innerHeight, r.y].join(' ')); };
        \\  t.showModal(); say(); t.close();
        \\  t.show(); say(); t.close();
        \\  t.style = 'line-height:0;width:300px;height:100px;box-sizing:border-box'; t.showModal(); say();
        \\  t.style = 'line-height:0;width:5000px;max-width:none'; say();
        \\  return said.join('\n');
        \\})()
    );
    defer testing.allocator.free(got);
    try testing.expectEqualStrings(
        \\56 36 0 0 366
        \\56 36 0 -532 100
        \\300 100 0 0 334
        \\5026 36 4002 0 366
    , got);
}
