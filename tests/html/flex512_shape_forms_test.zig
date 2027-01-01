//! `shape-outside` on its way from one way of saying a shape to another one (CSS Shapes 1 3.4; GitHub #2516): "if both shapes ... use the same <'fill-rule'>, interpolate", and a shape without a
//! box is in the margin box, as one that says `margin-box` is, and a polygon without `round` is one whose corners are rounded by nothing.
const std = @import("std");
const testing = std.testing;
const helpers = @import("edges_node_holders_helpers.zig");

const page_of_it =
    \\document.body.innerHTML = '<div id=d></div>';
    \\// Half way, as an animation has it and as a transition does.
    \\globalThis.halfWay = (from, to) => {
    \\  const own = d.animate([{ shapeOutside: from }, { shapeOutside: to }], { duration: 1000 }); own.pause(); own.currentTime = 500;
    \\  const said = [getComputedStyle(d).shapeOutside]; own.cancel();
    \\  d.style.transition = 'none'; d.style.shapeOutside = from; getComputedStyle(d).shapeOutside; d.style.transition = 'shape-outside 1s linear'; getComputedStyle(d).shapeOutside;
    \\  d.style.shapeOutside = to; getComputedStyle(d).shapeOutside;
    \\  const all = d.getAnimations(); said.push(all.length); for (const one of all) { one.pause(); one.currentTime = 500; } said.push(getComputedStyle(d).shapeOutside);
    \\  for (const one of all) one.cancel(); d.style = ''; return said.join(' | '); };
    \\// Three elements whose style and whose transition are another one at once, and nobody asks in between.
    \\globalThis.atOnce = (from, to) => { document.body.innerHTML = '<div id=d></div><p></p><p></p><p></p>'; const all = [...document.querySelectorAll('p')];
    \\  for (const one of all) { one.style.shapeOutside = from; }
    \\  all.forEach((one, i) => { getComputedStyle(one).shapeOutside; one.style.transitionDuration = '100s'; one.style.transitionDelay = '-50s'; one.style.transitionTimingFunction = ['steps(1, end)', 'linear', 'steps(1, start)'][i];
    \\    one.style.transitionProperty = 'shape-outside'; one.style.shapeOutside = to; });
    \\  return all.map((one) => getComputedStyle(one).shapeOutside).join(' | '); };
;

const Row = struct { from: []const u8, to: []const u8, half: []const u8 };

fn forms() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(page_of_it);
    var is_wrong = false;
    for ([_]Row{
        // (`path()` as in Chrome 159 and Safari 27.3; Firefox 162 has none in this property.)
        .{ .from = "path(\"M 50 60 H 70\")", .to = "path(\"M 10 140 H 270\") margin-box", .half = "path(\"M 30 100 H 170\")" },
        .{ .from = "path(\"M 50 60 H 70\")", .to = "path(\"M 10 140 H 270\")", .half = "path(\"M 30 100 H 170\")" },
        // (All three.)
        .{ .from = "circle(10px at 0px 0px)", .to = "circle(20px at 0px 0px) margin-box", .half = "circle(15px at 0px 0px)" },
        .{ .from = "circle(10px at 0px 0px) margin-box", .to = "circle(20px at 0px 0px)", .half = "circle(15px at 0px 0px)" },
        // (`round` as in Chrome 159; the two others have none in a polygon.)
        .{ .from = "polygon(round 0px, 0px 0px, 9px 0px, 9px 9px)", .to = "polygon(round 20px, 0px 0px, 9px 0px, 9px 9px)", .half = "polygon(round 10px, 0px 0px, 9px 0px, 9px 9px)" },
        .{ .from = "polygon(0px 0px, 9px 0px, 9px 9px)", .to = "polygon(round 20px, 0px 0px, 9px 0px, 9px 9px)", .half = "polygon(round 10px, 0px 0px, 9px 0px, 9px 9px)" },
        .{ .from = "polygon(round 20px, 0px 0px, 9px 0px, 9px 9px)", .to = "polygon(0px 0px, 9px 0px, 9px 9px)", .half = "polygon(round 10px, 0px 0px, 9px 0px, 9px 9px)" },
    }) |row| {
        const ask = try std.fmt.allocPrint(testing.allocator, "halfWay(`{s}`, `{s}`)", .{ row.from, row.to });
        defer testing.allocator.free(ask);
        const said = try page.evaluate(ask);
        defer testing.allocator.free(said);
        const ask_three = try std.fmt.allocPrint(testing.allocator, "atOnce(`{s}`, `{s}`)", .{ row.from, row.to });
        defer testing.allocator.free(ask_three);
        const three = try page.evaluate(ask_three);
        defer testing.allocator.free(three);
        const wanted = try std.fmt.allocPrint(testing.allocator, "{s} | 1 | {s}", .{ row.half, row.half });
        defer testing.allocator.free(wanted);
        if (std.mem.eql(u8, wanted, said) and std.mem.indexOf(u8, three, row.half) != null) continue;
        std.debug.print("expected {s}\n found {s}\n and {s}\n", .{ wanted, said, three });
        is_wrong = true;
    }
    try testing.expect(!is_wrong);
}

test "shape-outside moves between two ways of saying the same box, and a polygon between no rounding and one (GitHub #2516)" {
    try helpers.onFreshThread(forms);
}
