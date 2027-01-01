//! Sizes in a drawing as a script reads them: the used width and height of a rect, an image and a foreignObject, lengths that cannot be negative, the `ch` of upright text, a list of points that ends in a comma, and a
//! style element of SVG whose type changes.
const std = @import("std");
const testing = std.testing;
const helpers = @import("edges_node_holders_helpers.zig");

const Row = struct { is: []const u8, source: []const u8 };

fn expectRows(markup: []const u8, rows: []const Row) !void {
    const page = try helpers.Page.open();
    defer page.close();
    const script = try std.fmt.allocPrint(testing.allocator, "document.body.innerHTML = `{s}`; globalThis.size = (element) => {{ const style = getComputedStyle(element); return style.width + ' ' + style.height; }};", .{markup});
    defer testing.allocator.free(script);
    try page.run(script);
    var wrong: usize = 0;
    for (rows) |row| {
        const said = try page.evaluate(row.source);
        defer testing.allocator.free(said);
        if (std.mem.eql(u8, said, row.is)) continue;
        wrong += 1;
        std.debug.print("{s}: {s}, not {s}\n", .{ row.source, said, row.is });
    }
    try testing.expectEqual(0, wrong);
}

fn used() !void {
    try expectRows("<svg width=200 height=100><rect id=a /><rect id=b height=42 style='width: 40%'/><rect id=c width=5% height=5% /><image id=d height=10 style='width: 25%'/><foreignObject id=e style='width: 50%; height: calc(10% + 1px)'></foreignObject><g id=f style='width: 10%'/><svg id=g style='height: 50%'/><rect id=h style='width: 42%; display: none'/><text id=i style='width: 30%'>x</text><defs><rect id=j style='width: 42%'/><pattern><foreignObject id=k><p></p></foreignObject></pattern></defs></svg>", &.{
        .{ .is = "0px 0px", .source = "size(a)" },
        .{ .is = "80px 42px", .source = "size(b)" },
        .{ .is = "10px 5px", .source = "size(c)" },
        .{ .is = "50px 10px", .source = "size(d)" },
        .{ .is = "100px 11px", .source = "size(e)" },
        .{ .is = "10% auto", .source = "size(f)" },
        .{ .is = "auto 50%", .source = "size(g)" },
        .{ .is = "42% auto", .source = "size(h)" },
        .{ .is = "30% auto", .source = "size(i)" },
        .{ .is = "42% auto", .source = "size(j)" },
        .{ .is = "auto auto", .source = "size(k)" },
        .{ .is = "0px 10px", .source = "b.setAttribute('style', 'width: -1px'), b.setAttribute('height', '10'), size(b)" },
    });
}

test "a rect, an image and a foreignObject have their used size in the computed style (Refs #2480)" {
    try helpers.onFreshThread(used);
}

fn kept() !void {
    try expectRows("<svg width=200 height=100><rect id=a /><ellipse id=b /><circle id=c /><polygon id=d /><text id=e x=10ch style='font-size: 20px; text-orientation: upright'>x</text></svg>", &.{
        // No negative size and no negative radius: the attribute is as if it were not there.
        .{ .is = "0 0 0 0", .source = "for (const name of ['width', 'height', 'rx', 'ry']) a.setAttribute(name, '-10'); [a.width, a.height, a.rx, a.ry].map((one) => one.baseVal.value).join(' ')" },
        .{ .is = "0 0 0 -10", .source = "b.setAttribute('rx', '-10px'); b.setAttribute('ry', '-10%'); c.setAttribute('r', '-10'); c.setAttribute('cx', '-10'); [b.rx, b.ry, c.r, c.cx].map((one) => one.baseVal.value).join(' ')" },
        // A point that has no y is none, with a comma behind its x too; one comma more makes the list wrong.
        .{ .is = "2 2 0 0", .source = "['0,0 100,0 20', '0,0 100,0 20,', '0,0 100,0,', '0,0 100,0 20,,'].map((points) => { d.setAttribute('points', points); return d.points.numberOfItems; }).join(' ')" },
        // A "0" that stands upright in a vertical line is as long as it is high.
        .{ .is = "true", .source = "const ch = e.x.baseVal[0], across = ch.value; e.style.writingMode = 'vertical-rl'; const down = ch.value; e.style.textOrientation = 'mixed'; String(down === 200 && across < 200 && ch.value === across)" },
    });
}

test "a length, a point and a ch in a drawing are what their text says (Refs #2480)" {
    try helpers.onFreshThread(kept);
}

fn typed() !void {
    try expectRows("<svg><style id=s type=no/mime>#r { fill: rgb(1, 2, 3) }</style><rect id=r /></svg>", &.{
        .{ .is = "0 rgb(0, 0, 0)", .source = "globalThis.now = () => document.styleSheets.length + ' ' + getComputedStyle(r).fill; now()" },
        .{ .is = "1 rgb(1, 2, 3)", .source = "s.type = 'text/css'; now()" },
        .{ .is = "0 rgb(0, 0, 0)", .source = "s.type = 'no/mime'; now()" },
        .{ .is = "1 rgb(1, 2, 3)", .source = "s.removeAttribute('type'); now()" },
        .{ .is = "true", .source = "const was = s.sheet; s.setAttribute('type', 'text/css'); s.setAttribute('type', 'text/css'); String(s.sheet !== null && document.styleSheets.length === 1)" },
    });
}

test "a style element of SVG has a sheet when its type comes to be CSS, and none when it goes (Refs #2480)" {
    try helpers.onFreshThread(typed);
}
