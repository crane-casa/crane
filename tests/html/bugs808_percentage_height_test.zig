//! What a percentage height is of where the block around the box is not the box's parent in the layout: an anonymous box around the
//! inline boxes beside a block, or an inline box that holds a block (CSS 2 9.2.1.1, 10.5; GitHub #979). The values are those of
//! Chrome 159, Firefox 161 and Safari 27.3.
const std = @import("std");
const testing = std.testing;
const helpers = @import("edges_node_holders_helpers.zig");

/// Markup, and `#t`'s top and height.
const cases = [_]struct { []const u8, []const u8 }{
    // Beside a block: in an anonymous box.
    .{ "<div style='height:100px'>x<img id=t style='height:50%;width:10px'><p></p></div>", "0 50" },
    .{ "<div style='height:100px'>x<i id=t style='height:50%'></i><p></p></div>", "0 50" },
    .{ "<div style='height:100px'>x<i style='height:50%'><b id=t style='display:block;height:50%'></b></i><p></p></div>", "0 25" },
    .{ "<div style='height:100px'>x<textarea id=t style='height:50%;width:10px;padding:0;border:0'></textarea><p></p></div>", "0 50" },
    // In an inline box, or two, whatever height that one asks for.
    .{ "<div style='height:100px'><span><div id=t style='height:50%'></div></span></div>", "0 50" },
    .{ "<div style='height:100px'><span><b><div id=t style='height:50%'></div></b></span></div>", "0 50" },
    .{ "<div style='height:100px'><span style='height:20px'><div id=t style='height:50%'></div></span></div>", "0 50" },
    .{ "<div style='height:100px'><span><div id=t style='min-height:50%'></div></span></div>", "0 50" },
    .{ "<div style='height:100px'><span><div id=t style='height:80px;max-height:50%'></div></span></div>", "0 50" },
    .{ "<div style='height:100px;box-sizing:border-box;padding:10px'><span><div id=t style='height:50%'></div></span></div>", "10 40" },
    .{ "<div style='height:100px'><span><div id=t style='position:relative;top:50%;height:10px'></div></span></div>", "50 10" },
    // The block around it has a height from its contents: there is nothing to take a part of.
    .{ "<div>x<img id=t style='height:50%;width:10px;vertical-align:top'><p></p></div>", "0 0" },
    .{ "<div><span><div id=t style='height:50%'>x</div></span></div>", "0 12" },
    .{ "<div><span><div id=t style='position:relative;top:50%;height:10px'></div></span></div>", "0 10" },
    .{ "<div style='height:100px'><div><span><div id=t style='height:50%'></div></span></div></div>", "0 0" },
};

const script =
    \\document.body.style = 'margin:0;font:10px/12px monospace';
    \\document.head.innerHTML = '<style>p{margin:0}i{display:inline-block;width:10px}</style>';
    \\globalThis.read = markup => {
    \\  document.body.innerHTML = markup;
    \\  const r = document.getElementById('t').getBoundingClientRect();
    \\  return [r.y, r.height].map(v => Math.round(v * 100) / 100).join(' ');
    \\};
;

test "a percentage height is of the block around an anonymous box, and around an inline box that holds a block (GitHub #979)" {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(script);
    var expected: std.ArrayList(u8) = .empty;
    defer expected.deinit(testing.allocator);
    var got: std.ArrayList(u8) = .empty;
    defer got.deinit(testing.allocator);
    for (cases) |case| {
        const source = try std.fmt.allocPrint(testing.allocator, "read(`{s}`)", .{case[0]});
        defer testing.allocator.free(source);
        const value = try page.evaluate(source);
        defer testing.allocator.free(value);
        try expected.print(testing.allocator, "{s}: {s}\n", .{ case[0], case[1] });
        try got.print(testing.allocator, "{s}: {s}\n", .{ case[0], value });
    }
    try testing.expectEqualStrings(expected.items, got.items);
}

test "it follows the height of that block (GitHub #979)" {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(script);
    const heights = try page.evaluate(
        \\(() => {
        \\  document.body.innerHTML = "<div id=o><span><div id=t style='height:50%'></div></span>x<img id=u style='height:50%;width:10px'><p></p></div>";
        \\  const o = document.getElementById('o'), read = () => ['t', 'u'].map(id => document.getElementById(id).getBoundingClientRect().height).join(' ');
        \\  const all = [read()];
        \\  for (const height of ['100px', '60px', '']) { o.style.height = height; all.push(read()); }
        \\  return all.join();
        \\})()
    );
    defer testing.allocator.free(heights);
    try testing.expectEqualStrings("0 0,50 50,30 30,0 0", heights);
}
