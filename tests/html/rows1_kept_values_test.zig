//! A style that is made of the values that are kept of a transition has each as the cascade computes it (GitHub #2634). The kept way took what came of the interpolation as
//! it was: a rotation about a negative axis is written by its angle alone, so `getComputedStyle()` said that it turns the other way, and commitStyles() turned it. And it
//! did not say that a control has a background or a border of the page's, which one is drawn by.
//!
//! Each transition runs in two elements at the same place: as it is, and beside an important declaration, which sends its style through the cascade. Their texts are the
//! same; and that the values are the same to the last bit, and the flags of the style with them, a Debug build looks at for each (engine.zig `checkMoved`).
const std = @import("std");
const testing = std.testing;
const dom = @import("dom");
const give_up = @import("give_up");
const helpers = @import("edges_node_holders_helpers.zig");
const Page = helpers.Page;

const Case = struct { property: []const u8, ends: []const [2][]const u8 };

const cases = [_]Case{
    .{ .property = "rotate", .ends = &.{
        .{ "1 0 -1 90deg", "-1 0 -1 90deg" },         .{ "-1 1 0 80deg", "-1 -1 0 80deg" }, .{ "-1 -1 0 80deg", "1 -1 0 80deg" }, .{ "100deg", "180deg" },       .{ "45deg", "-1 1 0 60deg" },
        .{ "none", "0 0 -1 45deg" },                  .{ "45deg", "-45deg" },               .{ "x 30deg", "y 50deg" },            .{ "none", "7 -8 9 400grad" }, .{ "1 2 3 1turn", "none" },
        .{ "calc(1rad + 3deg)", "calc(-2turn / 7)" },
    } },
    .{ .property = "scale", .ends = &.{ .{ "1 -1", "-1 1" }, .{ "0 1", "-0 -1" }, .{ "none", "3 2 7" }, .{ "-1", "1" }, .{ "2 30 400", "10 110 1200" } } },
    .{ .property = "translate", .ends = &.{ .{ "10px -10px", "-10px 10px" }, .{ "10px", "50%" }, .{ "-50% 0", "50% 0" }, .{ "none", "8px 80% 800px" }, .{ "calc(1em + 7%)", "-1em 2px -3px" } } },
    .{ .property = "transform", .ends = &.{
        .{ "matrix(1, 0, 0, 1, 0, -6)", "matrix(0, 7, -1, 0, 6, 0)" },    .{ "none", "matrix(7, 0, 2, 2, 6, 0)" },                       .{ "scale(1, -1)", "scale(-1, 1)" },      .{ "rotate(10deg)", "rotate(-10deg)" },
        .{ "rotate3d(1, 0, -1, 90deg)", "rotate3d(-1, 0, -1, 90deg)" },   .{ "translate(10px, -10px)", "translate(50%, 10px)" },         .{ "skewX(10rad)", "skewX(20rad)" },      .{ "perspective(400px)", "perspective(none)" },
        .{ "translateX(5%) rotate(-30deg)", "translateX(-5%) scale(2)" }, .{ "matrix(1, 0, 0, 1, 0, 0)", "matrix(-1, 0, 0, -1, 0, 0)" }, .{ "rotateY(900deg)", "rotateZ(50deg)" }, .{ "none", "rotate(-90deg) translate(0)" },
    } },
    .{ .property = "transform-origin", .ends = &.{ .{ "10px -10px", "-10px 10px" }, .{ "0% 20px", "100% 10% 5px" } } },
    .{ .property = "perspective", .ends = &.{ .{ "10px", "500px" }, .{ "1em", "0px" } } },
    .{ .property = "perspective-origin", .ends = &.{ .{ "-10px 10px", "10px -10px" }, .{ "left 20%", "calc(50% - 1em) 7px" } } },
    .{ .property = "offset-path", .ends = &.{ .{ "ray(-20deg sides)", "ray(20deg sides)" }, .{ "path('M 1 -1 H 5')", "path('M -1 1 H 9')" } } },
    .{ .property = "offset-distance", .ends = &.{ .{ "-10px", "10px" }, .{ "10%", "40px" } } },
    .{ .property = "offset-rotate", .ends = &.{ .{ "-20deg", "20deg" }, .{ "auto -1rad", "auto 1rad" }, .{ "reverse 10deg", "reverse -400deg" } } },
    .{ .property = "offset-anchor", .ends = &.{ .{ "-10px 10px", "10px -10px" }, .{ "10% 0", "10px 50%" } } },
    .{ .property = "offset-position", .ends = &.{ .{ "-10px 10px", "10px -10px" }, .{ "10% 0", "10px 50%" } } },
    .{ .property = "opacity", .ends = &.{ .{ "0", "1" }, .{ "1", "0.3" } } },
    .{ .property = "color", .ends = &.{ .{ "rgb(1, 2, 3)", "rgba(250, 0, 9, 0.3)" }, .{ "color(srgb 1 0 0)", "blue" }, .{ "currentcolor", "lab(50 -20 20)" } } },
    .{ .property = "background-color", .ends = &.{ .{ "transparent", "currentcolor" }, .{ "oklch(50% 0.2 350)", "oklch(60% 0.1 10)" } } },
    .{ .property = "border-top-color", .ends = &.{ .{ "currentcolor", "red" }, .{ "#1234", "color-mix(in srgb, currentcolor, red)" } } },
    .{ .property = "outline-color", .ends = &.{.{ "red", "rgba(0, 0, 255, 0)" }} },
    .{ .property = "filter", .ends = &.{ .{ "none", "hue-rotate(-90deg) blur(3px)" }, .{ "hue-rotate(-10deg)", "hue-rotate(10deg)" }, .{ "drop-shadow(-1px 1px 2px red)", "drop-shadow(1px -1px 2px currentcolor)" }, .{ "opacity(0.5)", "opacity(1)" } } },
    .{ .property = "backdrop-filter", .ends = &.{.{ "blur(1em)", "blur(0px)" }} },
    .{ .property = "clip-path", .ends = &.{ .{ "inset(-10px 10px)", "inset(10px -10px)" }, .{ "circle(10% at -5px 5px)", "circle(20px at 5px -5px)" }, .{ "polygon(0 -1px, 9px 9px, 0 50%)", "polygon(0 1px, 9% 9px, 5px 50%)" } } },
    .{ .property = "width", .ends = &.{ .{ "10px", "50%" }, .{ "1em", "0px" }, .{ "calc(10% + 3px)", "calc(20% - 3px)" } } },
    .{ .property = "margin-left", .ends = &.{ .{ "-10px", "10px" }, .{ "-10%", "10%" }, .{ "1em", "-50%" } } },
    .{ .property = "top", .ends = &.{ .{ "-10px", "10px" }, .{ "0%", "7px" } } },
    .{ .property = "outline-offset", .ends = &.{.{ "-5px", "5px" }} },
    .{ .property = "z-index", .ends = &.{.{ "-3", "4" }} },
    .{ .property = "flex-grow", .ends = &.{.{ "0", "3" }} },
    .{ .property = "column-gap", .ends = &.{ .{ "normal", "5px" }, .{ "0px", "10%" } } },
    .{ .property = "stroke-dashoffset", .ends = &.{ .{ "-5px", "5px" }, .{ "5", "20%" } } },
    .{ .property = "background-position-x", .ends = &.{ .{ "-5px", "5px" }, .{ "5%, 9px", "20px, right 4px" } } },
    .{ .property = "background-size", .ends = &.{ .{ "5px 0%", "20% 5px" }, .{ "1px", "9px, 7%" } } },
    .{ .property = "border-top-left-radius", .ends = &.{ .{ "5px", "20% 3px" }, .{ "0", "1em" } } },
};

fn until(page: Page, source: []const u8) !void {
    const waiting: give_up.Deadline = .default();
    while (waiting.on(source)) {
        const got = try page.evaluate(source);
        defer testing.allocator.free(got);
        if (std.mem.eql(u8, got, "true")) return;
        _ = try page.browser.runEventLoopBlocking(5);
    }
    return error.NeverHappened;
}

fn areTheCascades() !void {
    const page = try Page.open();
    defer page.close();
    var counts: dom.work_counts.Counts = .{};
    const counting = dom.work_counts.overrideForTest(&counts);
    defer counting.restore();
    try page.run(
        \\document.head.innerHTML = '<style>div, button { position: absolute; font-size: 10px; outline: 1px solid; margin-bottom: 1px } div { border: 1px solid } .cascade { margin-bottom: 1px !important }</style>';
        \\globalThis.differs = [];
        \\// Of a box and of a control, which says of itself whether the page or the browser draws it: to the value, and to what there is without one. (So no
        \\// rule says anything of the border of a button.) Each is
        \\// halfway when it begins, and goes to its place and back: that style is made of what the one before has left.
        \\globalThis.pairs = [];
        \\// (Each stay is half as long again as the one before, so that frames fall into some of them however long one takes.)
        \\const stays = [0]; for (let k = 0; k < 18; k++) stays.push(stays[k] + 20 * 1.5 ** k);
        \\const turning = (at) => `linear(0.5, ${stays.slice(1).map((end, k) => [stays[k], end].map((n) => `${k % 2 ? at : 0.5} ${50 + n / 1000}%`).join()).join()}, ${at})`;
        \\globalThis.begin = (property, ends) => { for (const [from, to] of ends) for (const [tag, end] of [['div', to], ['button', to], ['button', '']]) for (const at of [-1, -0.25, 0, 0.25, 0.5, 0.875, 1, 2]) {
        \\  const both = ['', 'cascade'].map((name) => { const e = document.createElement(tag); e.className = name; e.style.setProperty(property, from); document.body.append(e); getComputedStyle(e).color; return e; });
        \\  for (const e of both) { e.style.transition = `${property} 100s ${turning(at)} -50s`; e.style.setProperty(property, end); }
        \\  pairs.push({ both, property, what: `${tag}: ${property} from ${from} to ${end || 'nothing'} at ${at}` });
        \\} compare('first'); come(); };
        \\globalThis.compare = (when) => { for (const { both, property, what } of pairs) {
        \\  const [kept, cascade] = both.map((e) => getComputedStyle(e).getPropertyValue(property));
        \\  if (kept !== cascade) differs.push(`${what}, ${when}: ${kept}, and the cascade ${cascade}`);
        \\} };
        \\globalThis.end = () => { for (const { both } of pairs) for (const e of both) e.remove(); pairs.length = 0; };
        \\// Until they have gone there and back four times in the frames that there were.
        \\globalThis.come = () => { globalThis.came = false; const probe = document.createElement('p'); probe.style.opacity = 0; document.body.append(probe); getComputedStyle(probe).opacity;
        \\  probe.style.transition = 'opacity 100s -50s'; probe.style.opacity = 1; const [time] = probe.getAnimations(); let last = 0, turns = 0;
        \\  requestAnimationFrame(function go() { const now = stays.findLastIndex((end) => end <= time.currentTime); if (now % 2 !== last % 2) turns++; last = now; compare(`after ${turns} turns`); if (turns < 4) requestAnimationFrame(go); else { probe.remove(); globalThis.came = true; } }); };
    );
    for (cases) |case| {
        const before = counts.styles_moved;
        // (In one script: an element that comes has the styles of the others looked at again.)
        var source: std.ArrayList(u8) = .empty;
        defer source.deinit(testing.allocator);
        try source.print(testing.allocator, "begin(\"{s}\", [", .{case.property});
        for (case.ends) |ends| try source.print(testing.allocator, "[\"{s}\", \"{s}\"], ", .{ ends[0], ends[1] });
        try source.appendSlice(testing.allocator, "])");
        try page.run(source.items);
        try until(page, "came");
        try page.run("end()");
        errdefer std.debug.print("no style was made of the kept values of {s}\n", .{case.property});
        // (A color is not kept: what is below its element goes by it.)
        try testing.expect(counts.styles_moved > before or std.mem.eql(u8, case.property, "color"));
    }
    const got = try page.evaluate("differs.join('\\n')");
    defer testing.allocator.free(got);
    try testing.expectEqualStrings("", got);
}

test "a style that is made of the kept values of a transition has them as the cascade computes them" {
    try helpers.onFreshThread(areTheCascades);
}

fn commitsWhatItShows() !void {
    const page = try Page.open();
    defer page.close();
    try page.run(
        \\globalThis.said = [['1 0 -1 90deg', '-1 0 -1 90deg'], ['-1 1 0 80deg', '-1 -1 0 80deg'], ['-1 -1 0 80deg', '1 -1 0 80deg'], ['none', '0 0 -1 90deg']].map((ends) => {
        \\  const e = document.createElement('div'); e.style.cssText = 'position: absolute; left: 300px; top: 300px; width: 200px; height: 50px';
        \\  e.innerHTML = '<i style="position: absolute; right: 0; top: 0; width: 2px; height: 2px"></i>'; document.body.append(e);
        \\  const corner = () => { const box = e.firstChild.getBoundingClientRect(); return [Math.round(box.x), Math.round(box.y)].join(); };
        \\  const animation = e.animate({ rotate: ends }, { duration: 1000, fill: 'both' }); animation.pause(); animation.currentTime = 500;
        \\  const before = corner(); animation.commitStyles(); animation.cancel();
        \\  return [e.style.rotate, before === corner() ? 'stays' : `was at ${before}, and is at ${corner()}`].join(' ');
        \\}).join('; ');
    );
    const got = try page.evaluate("said");
    defer testing.allocator.free(got);
    try testing.expectEqualStrings("-70.5288deg stays; x -61.3641deg stays; y -61.3641deg stays; -45deg stays", got);
}

test "an element stays where its rotation has it when commitStyles() writes that down" {
    try helpers.onFreshThread(commitsWhatItShows);
}
