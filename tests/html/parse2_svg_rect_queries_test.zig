//! What of a drawing is within a rectangle: `getIntersectionList()`, `getEnclosureList()`, `checkIntersection()` and `checkEnclosure()` of an svg
//! element (SVG 2 5.13.2), which had none of them. Chrome 159 was asked the same (wpt-results/lanes/parse2/evidence/svg-rect-queries-chrome159.txt);
//! Firefox 162 has not got them. Where a row is not Chrome's, it says why.
const std = @import("std");
const testing = std.testing;
const helpers = @import("edges_node_holders_helpers.zig");

const drawing =
    \\document.body.innerHTML = `<svg id=s width=400 height=300>
    \\<rect id=a x=10 y=10 width=50 height=50 />
    \\<path id=b d="M 160 10 L 100 10 L 100 70" fill=none stroke=blue stroke-width=4 />
    \\<g id=g transform="translate(200 0)"><rect id=c width=50 height=50 /><circle id=d cx=100 cy=30 r=20 /></g>
    \\<rect id=e x=10 y=100 width=50 height=50 pointer-events=none />
    \\<rect id=f x=10 y=100 width=50 height=50 visibility=hidden />
    \\<rect id=h x=10 y=100 width=50 height=50 display=none />
    \\<defs><rect id=i x=10 y=100 width=50 height=50 /><rect id=j width=5 height=5 /></defs>
    \\<use id=u href=#i y=60 />
    \\<text id=t x=10 y=250 font-size=20>abc</text>
    \\<svg id=n x=200 y=100 width=100 height=100 viewBox="0 0 10 10"><rect id=k width=5 height=5 /><rect id=m x=8 y=8 width=9 height=9 /></svg>
    \\<clipPath id=p><rect x=300 y=200 width=20 height=20 /></clipPath>
    \\<rect id=q x=300 y=200 width=90 height=90 clip-path="url(#p)" />
    \\<rect id=r width=40 height=40 transform="translate(340 60) rotate(45)" />
    \\<g id=empty></g>
    \\</svg><svg id=o width=100 height=100 viewBox="0 0 10 10"><rect id=v width=5 height=5 /></svg>`;
    \\globalThis.R = (x, y, width, height, of = s) => Object.assign(of.createSVGRect(), { x, y, width, height });
    \\globalThis.ids = (list) => [...list].map((e) => e.id).join(' ');
    \\globalThis.meets = (x, y, w, h, below = null, of = s) => ids(of.getIntersectionList(R(x, y, w, h), below));
    \\globalThis.holds = (x, y, w, h, below = null, of = s) => ids(of.getEnclosureList(R(x, y, w, h), below));
;

const rows = [_][2][]const u8{
    .{ "meets(20, 20, 5, 5)", "a" },
    // The corner alone is common to both: Chrome says a.
    .{ "meets(0, 0, 10, 10)", "" },
    .{ "meets(0, 0, 11, 11)", "a" },
    // Chrome has the rect in the defs too, which is never drawn.
    .{ "holds(0, 0, 61, 61)", "a" },
    .{ "holds(10, 10, 50, 50)", "a" },
    .{ "holds(11, 10, 50, 50)", "" },
    // An outline without a fill: within its box, on its line, beside the line within its width and beyond it, and all of it.
    .{ "meets(110, 20, 10, 10)", "" },
    .{ "meets(110, 5, 10, 10)", "b" },
    .{ "meets(120, 11, 10, 10)", "b" },
    .{ "meets(120, 13, 10, 10)", "" },
    .{ "holds(90, 0, 80, 80)", "b" },
    .{ "holds(100, 10, 80, 80)", "" },
    // In what a transform moves.
    .{ "meets(210, 10, 5, 5)", "c" },
    .{ "meets(10, 100, 5, 5)", "" },
    .{ "meets(281, 11, 4, 4)", "" },
    .{ "meets(296, 26, 4, 4)", "d" },
    .{ "holds(195, 0, 130, 60)", "c d" },
    // Below another element.
    .{ "meets(210, 10, 5, 5, a)", "" },
    .{ "meets(0, 0, 400, 60, g)", "c d" },
    .{ "meets(0, 0, 400, 60.5, s)", "a b c d r" },
    // What takes no pointer, what is not displayed, and what a use element shows.
    .{ "meets(20, 110, 10, 10)", "" },
    .{ "meets(20, 170, 10, 10)", "u" },
    // A text, by its letters.
    .{ "meets(12, 240, 3, 3)", "t" },
    .{ "meets(12, 220, 3, 3)", "" },
    .{ "holds(0, 215, 200, 85)", "t" },
    // An svg element in it, which shows nothing beyond itself: the coordinates are those that it is in, not those of its viewBox.
    .{ "meets(210, 110, 5, 5)", "k" },
    .{ "meets(285, 185, 5, 5)", "m" },
    .{ "meets(301, 185, 5, 5)", "" },
    .{ "meets(1, 1, 1, 1, null, n)", "" },
    .{ "meets(210, 110, 5, 5, null, n)", "k" },
    .{ "meets(20, 20, 5, 5, null, o)", "v" },
    .{ "holds(0, 0, 5, 5, null, o)", "" },
    .{ "holds(0, 0, 50, 50, null, o)", "v" },
    // What a clip path leaves. (Chrome has the clip path's own rect in the last list too.)
    .{ "meets(305, 205, 5, 5)", "q" },
    .{ "meets(330, 230, 5, 5)", "" },
    .{ "holds(295, 195, 30, 30)", "q" },
    // One that is turned: beside it in the box around it, on it, and all of it.
    .{ "meets(313, 63, 8, 8)", "" },
    .{ "meets(336, 84, 8, 8)", "r" },
    .{ "holds(300, 50, 80, 80)", "r" },
    // A point, and a rectangle from its other corner.
    .{ "meets(20, 20, 0, 0)", "a" },
    .{ "meets(20, 20, -5, 5)", "a" },
    .{ "meets(5, 5, 0, 0)", "" },
    // One element, or all that is in one.
    .{ "s.checkIntersection(a, R(20, 20, 5, 5))", "true" },
    .{ "s.checkIntersection(a, R(70, 20, 5, 5))", "false" },
    .{ "s.checkIntersection(g, R(210, 10, 80, 30))", "true" },
    .{ "s.checkIntersection(g, R(210, 10, 5, 5))", "false" },
    // Both are in the list of what it holds, there and here; Chrome says false.
    .{ "s.checkEnclosure(g, R(195, 0, 130, 60))", "true" },
    .{ "s.checkEnclosure(g, R(195, 0, 100, 60))", "false" },
    .{ "s.checkIntersection(empty, R(0, 0, 400, 300))", "false" },
    .{ "s.checkIntersection(u, R(20, 170, 5, 5))", "true" },
    .{ "s.checkIntersection(j, R(0, 0, 400, 300))", "false" },
    .{ "n.checkIntersection(a, R(0, 0, 400, 300))", "false" },
    // The list is a static one.
    .{ "String(s.getIntersectionList(R(0, 0, 9, 9), null))", "[object NodeList]" },
    .{ "(() => { const first = a, list = s.getIntersectionList(R(20, 20, 5, 5), null); first.remove(); const n = list.length; s.prepend(first); return n; })()", "1" },
    .{ "(() => { try { s.checkIntersection(null, R(0, 0, 1, 1)); } catch (e) { return e.name; } })()", "TypeError" },
    .{ "(() => { const kept = s, r = R(20, 20, 5, 5); kept.remove(); const n = kept.getIntersectionList(r, null).length; document.body.prepend(kept); return n; })()", "0" },
};

fn queries() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(drawing);
    try page.settle();
    var wrong: usize = 0;
    for (rows) |row| {
        const said = page.evaluate(row[0]) catch |err| {
            std.debug.print("{s}: {}\n", .{ row[0], err });
            wrong += 1;
            continue;
        };
        defer testing.allocator.free(said);
        if (std.mem.eql(u8, said, row[1])) continue;
        std.debug.print("{s}: {s}, not {s}\n", .{ row[0], said, row[1] });
        wrong += 1;
    }
    try testing.expectEqual(0, wrong);
}

test "parse2_svg_rect_queries: an svg element says what of it a rectangle has" {
    try helpers.onFreshThread(queries);
}
