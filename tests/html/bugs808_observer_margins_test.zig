//! What an IntersectionObserver looks at: its root's rectangle with rootMargin, each scroll container on the way with scrollMargin, and
//! for the implicit root the top-level page with every frame in between (Intersection Observer 2.2 and 3.2.7; GitHub #1021). The values
//! are what Chrome 159, Firefox 161 and Safari 27.3 agree on; where they do not, the text's, which are Safari's.
const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

/// see(name, options, target): what an observer says first of it: whether it intersects, the root's rectangle, the common one and the ratio.
/// box(above, style): `#t`, of 300 by 40 px that far down the contents of `#s`, which shows 200 by 100 px of them in a border of 2.
const script =
    \\document.head.innerHTML = '<style>body{margin:0;height:3000px}</style>';
    \\document.body.innerHTML = '<div id=h></div>';
    \\const H = document.getElementById('h');
    \\globalThis.$ = id => document.getElementById(id);
    \\globalThis.said = {};
    \\const r = b => b ? [b.x, b.y, b.width, b.height].map(v => Math.round(v * 100) / 100).join() : 'null';
    \\globalThis.see = (name, options, target = $('t')) => { const io = new IntersectionObserver(entries => { const e = entries[0]; said[name] ??= `${e.isIntersecting} ${r(e.rootBounds)} / ${r(e.intersectionRect)} ${Math.round(e.intersectionRatio * 100) / 100}`; io.disconnect(); }, options); io.observe(target); };
    \\globalThis.box = (above, style = '') => { H.innerHTML = `<div id=s style="width:200px;height:100px;border:2px solid;overflow:auto;${style}"><div style="height:${above}px"></div><div id=t style="height:40px;width:300px"></div><div style="height:300px"></div></div>`; return $('s'); };
    \\globalThis.below = by => { H.innerHTML = `<div style="height:${innerHeight + by}px"></div><div id=t style="height:40px;width:300px"></div>`; };
;

const Case = struct {
    name: []const u8,
    /// The page of the case; empty: the one before stays.
    page: []const u8 = "",
    options: []const u8 = "{}",
    expected: []const u8,
};

fn check(cases: []const Case) !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(script);
    var failures: usize = 0;
    for (cases) |case| {
        const code = try std.fmt.allocPrint(testing.allocator, "{s}; see('{s}', {s})", .{ case.page, case.name, case.options });
        defer testing.allocator.free(code);
        try page.run(code);
        try page.settle();
        const answer = try std.fmt.allocPrint(testing.allocator, "String(said['{s}'])", .{case.name});
        defer testing.allocator.free(answer);
        const got = try page.evaluate(answer);
        defer testing.allocator.free(got);
        if (std.mem.eql(u8, case.expected, got)) continue;
        failures += 1;
        std.debug.print("\n{s}\n  expected {s}\n  got      {s}\n", .{ case.name, case.expected, got });
    }
    try testing.expectEqual(@as(usize, 0), failures);
}

const root = "{ root: $('s') }";

fn rootMargins() !void {
    try check(&.{
        .{ .name = "none", .page = "box(150)", .options = root, .expected = "false 2,2,200,100 / 0,0,0,0 0" },
        .{ .name = "to its edge", .options = "{ root: $('s'), rootMargin: '50px' }", .expected = "true -48,-48,300,200 / 2,152,250,0 0" },
        .{ .name = "not to it", .options = "{ root: $('s'), rootMargin: '48px' }", .expected = "false -46,-46,296,196 / 0,0,0,0 0" },
        .{ .name = "less than all", .page = "box(70)", .options = "{ root: $('s'), rootMargin: '-20px' }", .expected = "true 22,22,160,60 / 22,72,160,10 0.13" },
        // Nothing is left of it: nothing is in it.
        .{ .name = "less than nothing", .page = "box(20)", .options = "{ root: $('s'), rootMargin: '-60px' }", .expected = "false 62,62,80,-20 / 0,0,0,0 0" },
        // Two sides that meet leave a line, whatever the last digits are.
        .{ .name = "a line", .page = "box(40)", .options = "{ root: $('s'), rootMargin: '-59.00000000000001% 0px -41%' }", .expected = "true 2,61,200,0 / 2,61,200,0 0" },
        // The top's and the bottom's percentages are of the height (docs/deviations.md).
        .{ .name = "percentages", .page = "box(105)", .options = "{ root: $('s'), rootMargin: '10% 20%' }", .expected = "true -38,-8,280,120 / 2,107,240,5 0.1" },
        .{ .name = "four sides", .page = "box(50)", .options = "{ root: $('s'), rootMargin: '1px 2px 3px 4px' }", .expected = "true -2,1,206,104 / 2,52,202,40 0.67" },
        // A root that shows what is outside is its border box; one that clips, its padding area.
        .{ .name = "visible", .page = "box(150, 'overflow:visible')", .options = "{ root: $('s'), rootMargin: '60px' }", .expected = "true -60,-60,324,224 / 2,152,262,12 0.26" },
        .{ .name = "clip", .page = "box(150, 'overflow:clip')", .options = "{ root: $('s'), rootMargin: '60px' }", .expected = "true -58,-58,320,220 / 2,152,260,10 0.22" },
        // The page's viewport, of 1024 by 768.
        .{ .name = "page", .page = "below(50)", .expected = "false 0,0,1024,768 / 0,0,0,0 0" },
        .{ .name = "page 49", .options = "{ rootMargin: '49px' }", .expected = "false -49,-49,1122,866 / 0,0,0,0 0" },
        .{ .name = "page 50", .options = "{ rootMargin: '50px' }", .expected = "true -50,-50,1124,868 / 0,818,300,0 0" },
        .{ .name = "page below", .options = "{ rootMargin: '0px 0px 100px 0px' }", .expected = "true 0,0,1024,868 / 0,818,300,40 1" },
        .{ .name = "page 100%", .options = "{ rootMargin: '100%' }", .expected = "true -1024,-768,3072,2304 / 0,818,300,40 1" },
        .{ .name = "document", .options = "{ root: document, rootMargin: '60px' }", .expected = "true -60,-60,1144,888 / 0,818,300,10 0.25" },
        .{ .name = "its middle", .page = "H.innerHTML = '<div style=\"height:380px\"></div><div id=t style=\"height:40px\"></div>'", .options = "{ rootMargin: '-50% 0px' }", .expected = "true 0,384,1024,0 / 0,384,1024,0 0" },
    });
}

test "an IntersectionObserver's rootMargin grows or shrinks its root's rectangle" {
    try helpers.onFreshThread(rootMargins);
}

fn scrollMargins() !void {
    try check(&.{
        // On the root that scrolls, with rootMargin.
        .{ .name = "root", .page = "box(150)", .options = "{ root: $('s'), scrollMargin: '50px' }", .expected = "true -48,-48,300,200 / 2,152,250,0 0" },
        .{ .name = "root, both", .options = "{ root: $('s'), rootMargin: '25px', scrollMargin: '25px' }", .expected = "true -48,-48,300,200 / 2,152,250,0 0" },
        .{ .name = "root, percentages", .options = "{ root: $('s'), scrollMargin: '60% 10%' }", .expected = "true -18,-58,240,220 / 2,152,220,10 0.18" },
        // On each scroll container on the way; rootMargin goes through none.
        .{ .name = "on the way", .options = "{ root: document, scrollMargin: '60px' }", .expected = "true -60,-60,1144,888 / 2,152,260,10 0.22" },
        .{ .name = "on the way, of the root", .options = "{ rootMargin: '60px' }", .expected = "false -60,-60,1144,888 / 0,0,0,0 0" },
        .{ .name = "on the way, percentages", .options = "{ root: document, scrollMargin: '60% 0px' }", .expected = "true 0,-460.8,1024,1689.6 / 2,152,200,10 0.17" },
        .{ .name = "on the way, less", .page = "box(70)", .options = "{ root: document, scrollMargin: '-10px' }", .expected = "true 10,10,1004,748 / 12,72,180,20 0.3" },
        // A box that clips and does not scroll has none.
        .{ .name = "clip", .page = "box(150, 'overflow:clip')", .options = "{ root: document, scrollMargin: '60px' }", .expected = "false -60,-60,1144,888 / 0,0,0,0 0" },
        .{ .name = "page", .page = "below(50)", .options = "{ scrollMargin: '60px' }", .expected = "true -60,-60,1144,888 / 0,818,300,10 0.25" },
    });
}

test "an IntersectionObserver's scrollMargin shows more of what each scroll container around the target holds" {
    try helpers.onFreshThread(scrollMargins);
}

fn frames() !void {
    const framed = "H.innerHTML = '<iframe id=f style=\"width:200px;height:100px;border:0;margin:20px 0 0 30px;display:block\"></iframe>'; const d = $('f').contentDocument; globalThis.d = d; d.body.innerHTML = '<div style=\"height:150px\"></div><div id=t style=\"height:40px\"></div>'; d.body.style.margin = 0; globalThis.$ = id => document.getElementById(id) || d.getElementById(id)";
    try check(&.{
        // The top-level page's viewport is the root of a target in a frame, and the frame shows only what it shows.
        .{ .name = "root margin", .page = framed, .options = "{ rootMargin: '60px' }", .expected = "false -60,-60,1144,888 / 0,0,0,0 0" },
        .{ .name = "scroll margin", .options = "{ scrollMargin: '60px' }", .expected = "true -60,-60,1144,888 / 0,150,200,10 0.25" },
        .{ .name = "document root margin", .options = "{ root: d, rootMargin: '60px' }", .expected = "true -60,-60,320,220 / 0,150,200,10 0.25" },
        .{ .name = "document root", .options = "{ root: d }", .expected = "false 0,0,200,100 / 0,0,0,0 0" },
        .{ .name = "scrolled", .page = "$('f').contentWindow.scrollTo(0, 80)", .expected = "true 0,0,1024,768 / 0,70,200,30 0.75" },
        // The frame is off the page.
        .{ .name = "frame below", .page = "$('f').style.marginTop = '1000px'", .expected = "false 0,0,1024,768 / 0,0,0,0 0" },
        .{ .name = "frame below, root margin", .options = "{ rootMargin: '0px 0px 400px 0px' }", .expected = "true 0,0,1024,1168 / 0,70,200,30 0.75" },
    });
}

test "an IntersectionObserver without a root looks from the top-level page through the frames around its target" {
    try helpers.onFreshThread(frames);
}
